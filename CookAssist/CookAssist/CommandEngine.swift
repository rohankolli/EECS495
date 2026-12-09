import Foundation

enum CommandAction: Hashable {
    case next
    case back
    case repeatStep
    case ingredients
    case goToStep(Int)
    case startTimer(seconds: Int, label: String?)
    case cancelTimer
    case timeLeft
    case answer(big: String, detail: String)
}

struct Interpretation: Identifiable, Hashable {
    let id = UUID()
    let action: CommandAction
    let label: String        // human-readable, shown in "Did you mean?"
    let confidence: Double
}

enum ParseResult {
    case matched(Interpretation)
    case ambiguous([Interpretation])
    case none
}

/// Turns a (possibly disfluent) spoken transcript into a cooking command.
/// Pipeline: normalize stutters/fillers → intentional user word substitutions
/// → command shortcuts → rules → fuzzy fallback. Substitutions are aliases the
/// user chose, not automatic corrections learned from recognition mistakes.
enum CommandEngine {

    // MARK: Normalization (accommodates repetitions, blocks, fillers)

    static let fillers: Set<String> = ["um", "uh", "uhh", "umm", "er", "erm", "ah", "hmm", "mm"]

    static func normalize(_ raw: String) -> String {
        let lowered = raw.lowercased()
            .replacingOccurrences(of: "°", with: " degrees ")
            .replacingOccurrences(of: "’", with: "'")
        let cleaned = String(lowered.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "'" || $0 == "." ? $0 : " " })
        var tokens: [String] = []
        for var t in cleaned.split(separator: " ").map(String.init) {
            // "n-n-next" / "t-t-timer" → keep the final full part
            if t.contains("-") { t = t.split(separator: "-").last.map(String.init) ?? t }
            t = t.trimmingCharacters(in: CharacterSet(charactersIn: ".'"))
            // "nnnnext" → "next" (collapse 3+ identical letters)
            t = collapseRuns(t)
            if t.isEmpty || fillers.contains(t) { continue }
            tokens.append(t)
        }
        // drop repeated words ("next next") and short part-word fragments ("ti timer", "s set")
        var out: [String] = []
        for (i, t) in tokens.enumerated() {
            if let last = out.last, last == t, Int(t) == nil { continue }
            if i + 1 < tokens.count {
                let nxt = tokens[i + 1]
                if t.count <= 3, nxt.count > t.count, nxt.hasPrefix(t), Int(t) == nil { continue }
            }
            out.append(t)
        }
        return out.joined(separator: " ")
    }

    private static func collapseRuns(_ s: String) -> String {
        var result = ""
        var prev: Character?
        var run = 0
        for c in s {
            if c == prev { run += 1 } else { run = 1; prev = c }
            if run <= 2 || c.isNumber { result.append(c) }
        }
        // "nnext" at word start → "next"
        if result.count > 3, let f = result.first, result.dropFirst().first == f, !f.isNumber,
           !["ll", "ee", "oo"].contains(String(result.prefix(2))) {
            result.removeFirst()
        }
        return result
    }

    static func applySubstitutions(_ text: String, _ subs: [Substitution]) -> String {
        var padded = " \(text) "
        for s in subs where !s.heard.isEmpty {
            padded = padded.replacingOccurrences(of: " \(normalize(s.heard)) ", with: " \(normalize(s.meant)) ")
        }
        return padded.trimmingCharacters(in: .whitespaces)
    }

    static func expandShortcuts(_ text: String, _ shortcuts: [Shortcut]) -> String {
        for s in shortcuts.sorted(by: { $0.phrase.count > $1.phrase.count }) {
            let p = normalize(s.phrase)
            guard !p.isEmpty else { continue }
            if text == p { return normalize(s.expansion) }
            // single-word shortcuts only fire on their own ("go" ≠ "go back"); phrases can sit inside a sentence
            let padded = " \(text) "
            if p.contains(" "), padded.contains(" \(p) ") {
                return padded.replacingOccurrences(of: " \(p) ", with: " \(normalize(s.expansion)) ")
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        return text
    }

    // MARK: Entry point

    static func interpret(_ raw: String, profile: SpeechProfile) -> (prepared: String, result: ParseResult) {
        var text = normalize(raw)
        text = applySubstitutions(text, profile.substitutions)
        text = expandShortcuts(text, profile.shortcuts)
        text = wordsToNumbers(text)
        if text.isEmpty { return (text, .none) }

        if let exact = parseRules(text) {
            return (text, .matched(Interpretation(action: exact.0, label: exact.1, confidence: 1)))
        }
        let fuzzy = fuzzyCandidates(text, profile: profile)
        return (text, fuzzy.isEmpty ? .none : .ambiguous(fuzzy))
    }

    // MARK: Rules

    static func parseRules(_ text: String) -> (CommandAction, String)? {
        let words = text.split(separator: " ").map(String.init)
        let set = Set(words)
        func has(_ any: String...) -> Bool { any.contains { set.contains($0) } }

        // Timers
        if has("cancel", "stop", "clear") && has("timer", "timers", "alarm") { return (.cancelTimer, "Cancel timer") }
        if (has("how", "time") && has("long", "left", "remaining")) || text.contains("time left") {
            return (.timeLeft, "Time left on timers")
        }
        if has("timer", "alarm") || (has("set", "start") && durationSeconds(words) != nil) {
            if let secs = durationSeconds(words) {
                let label = words.firstIndex(of: "for").flatMap { i -> String? in
                    let rest = words[(i + 1)...].filter { !unitWords.keys.contains($0) && Int($0) == nil }
                    return rest.isEmpty ? nil : rest.joined(separator: " ")
                }
                return (.startTimer(seconds: secs, label: label), "Set timer for \(formatDuration(secs))")
            }
            return nil // "timer" with no number → let fuzzy offer choices
        }

        // Conversions & food safety questions
        if let conv = conversion(words) { return conv }
        if let temp = foodTemperature(words) { return temp }

        // Navigation
        if let i = words.firstIndex(of: "step"), i + 1 < words.count, let n = Int(words[i + 1]) {
            return (.goToStep(n), "Go to step \(n)")
        }
        if has("next", "forward", "continue") { return (.next, "Next step") }
        if has("back", "previous", "earlier") { return (.back, "Previous step") }
        if has("repeat", "again") || text.contains("what was that") || text.contains("say that") { return (.repeatStep, "Repeat step") }
        if has("ingredients", "ingredient") { return (.ingredients, "Read ingredients") }
        return nil
    }

    // MARK: Fuzzy fallback → "Did you mean…?"

    static let vocabulary: [String] = ["next", "back", "repeat", "ingredients", "timer", "cancel", "previous",
                                       "minutes", "seconds", "chicken", "beef", "pork", "fish", "convert", "step"]

    static func fuzzyCandidates(_ text: String, profile: SpeechProfile) -> [Interpretation] {
        let words = text.split(separator: " ").map(String.init)
        var vocab = vocabulary
        vocab += profile.shortcuts.flatMap { normalize($0.phrase).split(separator: " ").map(String.init) }
        var results: [Interpretation] = []

        for (i, w) in words.enumerated() where Int(w) == nil && !vocab.contains(w) {
            let ranked = vocab.map { ($0, similarity(w, $0)) }.filter { $0.1 >= 0.4 }.sorted { $0.1 > $1.1 }.prefix(3)
            for (candidate, score) in ranked {
                var fixed = words; fixed[i] = candidate
                let fixedText = expandShortcuts(fixed.joined(separator: " "), profile.shortcuts)
                if let r = parseRules(fixedText), !results.contains(where: { $0.action == r.0 }) {
                    results.append(Interpretation(action: r.0, label: r.1, confidence: score))
                }
            }
        }
        // "timer" with no duration → offer common durations
        if results.isEmpty, words.contains(where: { $0 == "timer" || similarity($0, "timer") > 0.6 }) {
            for m in [5, 10, 15] {
                results.append(Interpretation(action: .startTimer(seconds: m * 60, label: nil), label: "Set timer for \(m) min", confidence: 0.5))
            }
        }
        return Array(results.sorted { $0.confidence > $1.confidence }.prefix(3))
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        let d = levenshtein(Array(a), Array(b))
        return 1 - Double(d) / Double(max(a.count, b.count, 1))
    }

    private static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }

    // MARK: Numbers & durations

    static let numberWords: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
        "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
        "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30,
        "forty": 40, "fifty": 50, "sixty": 60, "ninety": 90, "a": 1, "an": 1,
    ]

    static func wordsToNumbers(_ text: String) -> String {
        var out: [String] = []
        let words = text.split(separator: " ").map(String.init)
        let measureWords: Set<String> = ["minute", "hour", "second", "cup", "tablespoon", "teaspoon", "pound", "ounce",
                                         "tbsp", "tsp", "liter", "gram", "kilogram", "half"]
        for (i, w) in words.enumerated() {
            // "a"/"an" only count as 1 before a unit ("a minute", "a cup"), not in "set a timer"
            if w == "a" || w == "an", !(i + 1 < words.count && measureWords.contains(words[i + 1])) { out.append(w); continue }
            guard let n = numberWords[w] else { out.append(w); continue }
            if let last = out.last, let prevN = Int(last), prevN >= 20, prevN % 10 == 0, n < 10, w != "a", w != "an" {
                out[out.count - 1] = String(prevN + n)   // "twenty five" → 25
            } else {
                out.append(String(n))
            }
        }
        return out.joined(separator: " ")
    }

    static let unitWords: [String: Int] = [
        "second": 1, "seconds": 1, "sec": 1, "secs": 1,
        "minute": 60, "minutes": 60, "min": 60, "mins": 60,
        "hour": 3600, "hours": 3600, "hr": 3600,
    ]

    static func durationSeconds(_ words: [String]) -> Int? {
        var total = 0
        for (i, w) in words.enumerated() {
            if let mult = unitWords[w], i > 0 {
                if let n = Int(words[i - 1]) { total += n * mult }
                else if words[i - 1] == "half", i > 1, words[i - 2] == "1" { total += mult / 2 }
            }
        }
        return total > 0 ? total : nil
    }

    static func formatDuration(_ s: Int) -> String {
        if s >= 3600 { return "\(s / 3600) hr \(s % 3600 / 60) min" }
        if s >= 60 { return s % 60 == 0 ? "\(s / 60) min" : "\(s / 60) min \(s % 60) sec" }
        return "\(s) sec"
    }

    // MARK: Kitchen knowledge

    private static let foodTemps: [(keys: [String], name: String, temp: Int, note: String)] = [
        (["chicken", "turkey", "poultry"], "Chicken / poultry", 165, "USDA safe internal temp"),
        (["ground"], "Ground meat", 160, "USDA safe internal temp"),
        (["beef", "steak", "lamb"], "Beef / lamb (whole cuts)", 145, "then rest 3 minutes"),
        (["pork", "ham"], "Pork", 145, "then rest 3 minutes"),
        (["fish", "salmon", "shrimp", "seafood"], "Fish & seafood", 145, "flesh should flake easily"),
        (["egg", "eggs"], "Egg dishes", 160, "USDA safe internal temp"),
    ]

    static func foodTemperature(_ words: [String]) -> (CommandAction, String)? {
        let set = Set(words)
        let asksTemp = !set.isDisjoint(with: ["temp", "temperature", "hot", "degrees", "safe", "cooked", "internal"])
        guard asksTemp else { return nil }
        for f in foodTemps where !set.isDisjoint(with: f.keys) {
            let c = Int((Double(f.temp) - 32) * 5 / 9)
            return (.answer(big: "\(f.temp)°F", detail: "\(f.name): \(f.temp)°F / \(c)°C — \(f.note)"), "\(f.name) temperature")
        }
        return nil
    }

    private enum Dim { case volume, mass }
    private static let units: [(keys: [String], name: String, base: Double, dim: Dim)] = [
        (["teaspoon", "teaspoons", "tsp"], "tsp", 4.929, .volume),
        (["tablespoon", "tablespoons", "tbsp"], "tbsp", 14.787, .volume),
        (["cup", "cups"], "cups", 236.6, .volume),
        (["ml", "milliliter", "milliliters", "millilitres"], "mL", 1, .volume),
        (["liter", "liters", "litre"], "L", 1000, .volume),
        (["ounce", "ounces", "oz"], "oz", 28.35, .mass),
        (["pound", "pounds", "lb", "lbs"], "lb", 453.6, .mass),
        (["gram", "grams", "g"], "g", 1, .mass),
        (["kilogram", "kilograms", "kg"], "kg", 1000, .mass),
    ]

    static func conversion(_ words: [String]) -> (CommandAction, String)? {
        var found: [(idx: Int, u: (keys: [String], name: String, base: Double, dim: Dim))] = []
        for (i, w) in words.enumerated() { if let u = units.first(where: { $0.keys.contains(w) }) { found.append((i, u)) } }
        guard found.count >= 2, found[0].u.dim == found[1].u.dim, found[0].u.name != found[1].u.name else { return nil }
        let howMany = words.starts(with: ["how", "many"]) || words.starts(with: ["how", "much"])
        let (target, source) = howMany ? (found[0], found[1]) : (found[1], found[0])
        let qty = source.idx > 0 ? (Double(words[source.idx - 1]) ?? 1) : 1
        let result = qty * source.u.base / target.u.base
        let r = result >= 10 ? String(format: "%.0f", result) : String(format: "%.2g", result)
        let q = qty == qty.rounded() ? String(Int(qty)) : String(qty)
        return (.answer(big: "\(r) \(target.u.name)", detail: "\(q) \(source.u.name) = \(r) \(target.u.name)"), "Convert \(source.u.name) to \(target.u.name)")
    }
}

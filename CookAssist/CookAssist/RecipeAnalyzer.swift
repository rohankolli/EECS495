import Foundation

/// Recipe import (pasted text or link) + personalized voice-command suggestions.
enum RecipeAnalyzer {

    // MARK: Import from pasted text

    static func parse(text: String) -> Recipe {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var title = ""
        var ingredients: [String] = []
        var steps: [String] = []
        enum Section { case none, ingredients, steps }
        var section = Section.none

        for line in lines {
            let lower = line.lowercased()
            if lower.count < 30, lower.contains("ingredient") { section = .ingredients; continue }
            if lower.count < 30, ["instruction", "direction", "method", "steps", "preparation"].contains(where: lower.contains) {
                section = .steps; continue
            }
            let stripped = stripBullet(line)
            switch section {
            case .ingredients: ingredients.append(stripped)
            case .steps: steps.append(stripped)
            case .none:
                if line.range(of: #"^\d+[\.\)]\s"#, options: .regularExpression) != nil { steps.append(stripped) }
                else if line.range(of: #"^([\-•*]|\d|½|¼|¾|⅓)"#, options: .regularExpression) != nil, line.count < 60 { ingredients.append(stripped) }
                else if title.isEmpty { title = line }
                else { steps.append(stripped) }
            }
        }
        return Recipe(title: title.isEmpty ? "Imported Recipe" : title, ingredients: ingredients, steps: steps)
    }

    private static func stripBullet(_ s: String) -> String {
        s.replacingOccurrences(of: #"^(\d+[\.\)]|[\-•*])\s*"#, with: "", options: .regularExpression)
    }

    // MARK: Import from a link (schema.org Recipe JSON-LD, used by most recipe sites)

    enum ImportError: LocalizedError {
        case badURL, noRecipe
        var errorDescription: String? {
            switch self {
            case .badURL: return "That doesn't look like a valid link."
            case .noRecipe: return "Couldn't find recipe data on that page. Try pasting the recipe text instead."
            }
        }
    }

    static func fetch(urlString: String) async throws -> Recipe {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespaces)), url.scheme?.hasPrefix("http") == true else {
            throw ImportError.badURL
        }
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        let html = String(decoding: data, as: UTF8.self)
        let regex = try NSRegularExpression(pattern: #"<script[^>]*application/ld\+json[^>]*>(.*?)</script>"#,
                                            options: [.dotMatchesLineSeparators, .caseInsensitive])
        for m in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let r = Range(m.range(at: 1), in: html),
                  let json = try? JSONSerialization.jsonObject(with: Data(html[r].utf8)),
                  let node = findRecipe(json) else { continue }
            let title = clean(node["name"] as? String ?? "Imported Recipe")
            let ingredients = (node["recipeIngredient"] as? [String] ?? []).map(clean)
            let steps = instructions(node["recipeInstructions"]).map(clean).filter { !$0.isEmpty }
            if !steps.isEmpty { return Recipe(title: title, ingredients: ingredients, steps: steps) }
        }
        throw ImportError.noRecipe
    }

    private static func findRecipe(_ obj: Any) -> [String: Any]? {
        if let dict = obj as? [String: Any] {
            let type = dict["@type"]
            if (type as? String) == "Recipe" || (type as? [String])?.contains("Recipe") == true { return dict }
            if let graph = dict["@graph"] { return findRecipe(graph) }
        }
        if let arr = obj as? [Any] { for item in arr { if let r = findRecipe(item) { return r } } }
        return nil
    }

    private static func instructions(_ obj: Any?) -> [String] {
        if let s = obj as? String { return s.components(separatedBy: .newlines) }
        if let arr = obj as? [Any] { return arr.flatMap { instructions($0) } }
        if let d = obj as? [String: Any] {
            if let items = d["itemListElement"] { return instructions(items) }
            if let text = d["text"] as? String { return [text] }
        }
        return []
    }

    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&nbsp;", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Personalized suggestions

    /// Default command → easier alternatives (chosen to avoid the user's difficult sounds).
    private static let coreCommands: [(word: String, expansion: String, alternatives: [String])] = [
        ("next", "next", ["go", "forward", "okay go", "keep going"]),
        ("back", "back", ["previous", "earlier", "go back", "last one"]),
        ("repeat", "repeat", ["again", "once more", "say it", "what was that"]),
        ("ingredients", "ingredients", ["what's needed", "list", "shopping"]),
        ("cancel timer", "cancel timer", ["stop alarm", "clear alarm", "quiet"]),
    ]

    static func suggestions(for recipe: Recipe, profile: SpeechProfile) -> [Suggestion] {
        var out: [Suggestion] = []
        let existing = Set(profile.shortcuts.map { $0.phrase.lowercased() })
        func add(_ phrase: String, _ expansion: String, _ reason: String) {
            guard !existing.contains(phrase), !out.contains(where: { $0.phrase == phrase }) else { return }
            out.append(Suggestion(phrase: phrase, expansion: expansion, reason: reason))
        }
        func easiest(_ options: [String]) -> String? { options.first { !profile.isDifficult($0) } }

        // 1) Core commands that start with a difficult sound.
        for c in coreCommands where profile.isDifficult(c.word) {
            if let alt = easiest(c.alternatives) {
                add(alt, c.expansion, "“\(c.word)” has a sound you marked as difficult")
            }
        }

        // 2) One-word timer shortcuts for each timed step.
        let durRegex = try! NSRegularExpression(pattern: #"(\d+)\s*(?:-|to)?\s*(\d+)?\s*(minutes?|mins?|hours?|seconds?)"#,
                                                options: .caseInsensitive)
        for (i, step) in recipe.steps.enumerated() {
            let ns = step as NSString
            guard let m = durRegex.firstMatch(in: step, range: NSRange(location: 0, length: ns.length)) else { continue }
            let low = ns.substring(with: m.range(at: 1))
            let high = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : low
            let unit = ns.substring(with: m.range(at: 3)).lowercased()
            let verb = step.split(separator: " ").first.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) } ?? "cook"
            let options = ["\(verb) alarm", "\(verb) clock", "alarm \(i + 1)", "bell \(i + 1)", "clock \(i + 1)"]
            let phrase = easiest(options) ?? options[0]
            add(phrase, "set timer \(high) \(unit) for \(verb)",
                "Step \(i + 1) says “\(ns.substring(with: m.range))” — one short phrase starts the timer")
        }

        // 3) Food-safety shortcuts for proteins in the recipe.
        let all = (recipe.ingredients + recipe.steps).joined(separator: " ").lowercased()
        for meat in ["chicken", "beef", "pork", "salmon", "fish", "turkey", "steak", "egg"] where all.contains(meat) {
            let options = ["\(meat) safe", "\(meat) heat", "is \(meat) ready", "\(meat) check"]
            add(easiest(options) ?? options[0], "what temperature for \(meat)", "Recipe uses \(meat) — quick doneness check")
        }
        return out
    }
}

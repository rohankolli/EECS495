import Foundation
#if os(iOS)
import AudioToolbox
import UIKit
#endif

struct CookTimer: Identifiable {
    let id = UUID()
    let label: String
    let end: Date
    var remaining: Int { max(0, Int(end.timeIntervalSinceNow.rounded(.up))) }
}

struct Response: Equatable {
    var big: String          // visual-first confirmation (numbers shown large)
    var detail: String
    var icon: String
}

struct CorrectionConfirmation: Equatable {
    let original: String
    let corrected: String
    let intent: String
    let learningSaved: Bool
}

/// Executes interpreted commands for Kitchen mode, including disambiguation and error recovery.
final class KitchenModel: ObservableObject {
    @Published var stepIndex = 0
    @Published var response: Response?
    @Published var timers: [CookTimer] = []
    @Published var finishedTimers: [String] = []
    @Published var candidates: [Interpretation] = []
    @Published var lastHeard = ""          // raw transcript of last command
    @Published var lastUnderstood = ""     // what it was interpreted as
    @Published var showIngredients = false
    @Published var modelStatus = "Local command engine"
    @Published private(set) var correctionOriginal: String?
    @Published private(set) var correctionConfirmation: CorrectionConfirmation?
    @Published private(set) var correctionAttempt = 0
    @Published private(set) var correctionReplacesExecuted = false

    private var lastPrepared = ""          // normalized text of last command, for follow-up corrections
    private var lastAction: CommandAction?
    private let personalizer = PersonalizationClient()

    func checkPersonalizationService(profile: SpeechProfile) {
        personalizer.configure(urlString: profile.personalizationURL)
        Task {
            if let health = await personalizer.health() {
                await MainActor.run {
                    self.modelStatus = health.personalized
                        ? "Personalized local model \(health.modelVersion)"
                        : "Local service ready · learning \(health.examples) examples"
                }
            } else {
                await MainActor.run { self.modelStatus = "Local command engine · personalization offline" }
            }
        }
    }

    // MARK: Handle a finished utterance

    func handle(_ raw: String, state: AppState) {
        let profile = state.activeProfile
        var raw = raw
        if raw.lowercased().hasSuffix(" " + profile.doneWord.lowercased()) {
            raw = String(raw.dropLast(profile.doneWord.count + 1))
        }
        if correctionOriginal == nil {
            raw = applyLearnedCorrections(to: raw, mappings: state.learnedWordCorrections)
        }
        let normalized = CommandEngine.normalize(raw)
        guard !normalized.isEmpty else { return }
        correctionConfirmation = nil
        lastHeard = raw

        // Picking from "Did you mean…?" by voice: "one", "second", "yes", "no"
        if !candidates.isEmpty, let pick = selection(from: normalized) {
            if pick < 0 { candidates = []; lastUnderstood = "Cancelled"; return }
            guard candidates.indices.contains(pick) else {
                lastUnderstood = "That choice is not available"
                return
            }
            choose(candidates[pick], state: state)
            return
        }

        // Legacy follow-up correction: "I meant fifteen" / "no, chicken" —
        // fixes one word after a command has already executed.
        if correctionOriginal == nil, let fixed = correction(normalized) {
            let (prepared, result) = CommandEngine.interpret(fixed, profile: profile)
            if case .matched(let i) = result {
                recordCorrection(transcript: lastPrepared, correction: prepared, intent: i.label, state: state)
                lastPrepared = prepared
                lastUnderstood = "Corrected → \(i.label)"
                undoLastTimerIfNeeded()
                perform(i.action, state: state)
                return
            }
        }

        // In correction mode, a single word is always offered as a word
        // replacement before it is considered a standalone command. This is
        // important for replacements such as "back" or "repeat", which are
        // also valid Kitchen commands.
        if let original = correctionOriginal,
           normalized.split(separator: " ").count == 1 {
            if let wordFix = oneWordCorrection(replacement: normalized,
                                               original: original,
                                               profile: profile) {
                let corrected = wordFix.prepared
                let interpretation = wordFix.interpretation
                lastPrepared = corrected
                recordCorrection(transcript: original, correction: corrected,
                                 intent: interpretation.label, state: state)
                correctionOriginal = nil
                correctionAttempt = 0
                correctionReplacesExecuted = false
                showCorrectionConfirmation(original: original, corrected: corrected,
                                           intent: interpretation.label,
                                           learningSaved: profile.learningEnabled)
                lastUnderstood = "Correction saved"
                perform(interpretation.action, state: state)
            } else {
                candidates = []
                lastUnderstood = "That word did not fit the original command"
                response = Response(big: "Try another word", detail: "Say the replacement word again, repeat the full command, or say fix that to retry.", icon: "arrow.counterclockwise")
            }
            return
        }

        let (prepared, result) = CommandEngine.interpret(raw, profile: profile)
        lastPrepared = prepared
        requestPersonalizedReview(raw: raw, prepared: prepared, result: result, state: state)
        switch result {
        case .matched(let i):
            candidates = []
            if let original = correctionOriginal {
                recordCorrection(transcript: original, correction: prepared, intent: i.label, state: state)
                correctionOriginal = nil
                correctionAttempt = 0
                correctionReplacesExecuted = false
                showCorrectionConfirmation(original: original, corrected: prepared,
                                           intent: i.label, learningSaved: profile.learningEnabled)
                lastUnderstood = "Correction saved"
            } else {
                lastUnderstood = i.label
            }
            perform(i.action, state: state)
        case .ambiguous(let list):
            candidates = list
            lastUnderstood = "Not sure — pick one (say “one”, “two”…) or tap"
        case .none:
            candidates = []
            lastUnderstood = "Didn't catch a command"
            if correctionOriginal != nil {
                response = Response(big: "Try again", detail: "Say the replacement word or the complete corrected command, then say done.", icon: "arrow.counterclockwise")
            } else {
                response = Response(big: "?", detail: "Heard “\(raw)”. Before saying done, say “fix that”, repeat the full command, then say done.", icon: "questionmark.bubble")
            }
        }
    }

    private func recordCorrection(transcript: String, correction: String, intent: String, state: AppState) {
        // Pausing local learning means the correction is used for this command
        // only. Do not retain it in review history or send it to the service.
        guard state.profile.learningEnabled else { return }
        state.logError(heard: transcript, intended: correction)
        state.addLearningExample(transcript: transcript, correction: correction,
                                 intent: intent, context: state.recipe.title)
        sendFeedback(transcript: transcript, correction: correction, intent: intent, state: state)
    }

    func choose(_ i: Interpretation, state: AppState) {
        let transcript = correctionOriginal ?? lastPrepared
        let wasCorrection = correctionOriginal != nil
        // During correction mode, retain the complete corrected transcript;
        // for an ordinary ambiguous choice, the selected intent is the
        // correction target.
        let correction = wasCorrection ? lastPrepared : i.label.lowercased()
        recordCorrection(transcript: transcript, correction: correction, intent: i.label, state: state)
        correctionOriginal = nil
        correctionAttempt = 0
        correctionReplacesExecuted = false
        candidates = []
        if wasCorrection {
            showCorrectionConfirmation(original: transcript, corrected: correction,
                                       intent: i.label, learningSaved: state.profile.learningEnabled)
            lastUnderstood = "Correction saved"
        } else {
            lastUnderstood = i.label
        }
        perform(i.action, state: state)
    }

    func beginCorrection(original: String) {
        let cleaned = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let normalizedOriginal = CommandEngine.wordsToNumbers(CommandEngine.normalize(cleaned))
        let normalizedLast = CommandEngine.wordsToNumbers(CommandEngine.normalize(lastPrepared))
        let replacesExecuted = !normalizedLast.isEmpty && normalizedOriginal == normalizedLast
        correctionOriginal = cleaned
        correctionAttempt = 1
        correctionReplacesExecuted = replacesExecuted
        correctionConfirmation = nil
        candidates = []
        response = nil
        if replacesExecuted {
            // Avoid leaving an incorrect timer running while the user repairs
            // the last command. Other actions have no persistent side effect
            // that needs to be undone here.
            undoLastTimerIfNeeded()
        }
        lastUnderstood = "Correction started"
    }

    func retryCorrection() {
        guard correctionOriginal != nil else { return }
        correctionAttempt = max(1, correctionAttempt) + 1
        candidates = []
        response = nil
        lastUnderstood = "Correction attempt \(correctionAttempt)"
    }

    func cancelCorrection() {
        guard correctionOriginal != nil else { return }
        correctionOriginal = nil
        correctionAttempt = 0
        correctionReplacesExecuted = false
        candidates = []
        response = nil
        lastUnderstood = "Correction cancelled"
    }

    private func showCorrectionConfirmation(original: String, corrected: String,
                                            intent: String, learningSaved: Bool) {
        correctionConfirmation = CorrectionConfirmation(original: original, corrected: corrected,
                                                        intent: intent, learningSaved: learningSaved)
    }

    private struct WordCorrection {
        let prepared: String
        let interpretation: Interpretation
    }

    private func applyLearnedCorrections(to text: String,
                                         mappings: [LearnedWordCorrection]) -> String {
        var words = text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        for mapping in mappings.sorted(by: { $0.from.count > $1.from.count }) {
            words = words.map { $0 == mapping.from ? mapping.to : $0 }
        }
        return words.joined(separator: " ")
    }

    /// Builds a command from a one-word correction. The user is not required
    /// to repeat the whole sentence: the original transcript supplies the
    /// surrounding context, while the replacement supplies the word they
    /// meant (often a number or a word containing one of their difficult
    /// sounds).
    private func oneWordCorrection(replacement: String, original: String,
                                   profile: SpeechProfile) -> WordCorrection? {
        let replacementText = CommandEngine.wordsToNumbers(CommandEngine.normalize(replacement))
        let replacementWords = replacementText.split(separator: " ").map(String.init)
        guard replacementWords.count == 1, let replacementWord = replacementWords.first else { return nil }

        let originalText = CommandEngine.wordsToNumbers(CommandEngine.normalize(original))
        let originalWords = originalText.split(separator: " ").map(String.init)
        guard !originalWords.isEmpty else { return nil }

        let structuralWords: Set<String> = [
            "a", "an", "the", "for", "to", "of", "and", "should", "how", "what", "is", "are",
            "set", "start", "timer", "timers", "alarm", "cancel", "stop", "clear", "time", "long",
            "left", "remaining", "next", "back", "previous", "earlier", "repeat", "again",
            "ingredients", "ingredient", "step", "hot", "safe", "cooked", "internal", "temperature"
        ]

        var options: [(score: Double, prepared: String, interpretation: Interpretation)] = []
        for index in originalWords.indices {
            guard originalWords[index] != replacementWord else { continue }
            var candidateWords = originalWords
            candidateWords[index] = replacementWord
            let candidateText = candidateWords.joined(separator: " ")
            let (prepared, result) = CommandEngine.interpret(candidateText, profile: profile)
            guard case .matched(let interpretation) = result else { continue }

            let originalWord = originalWords[index]
            var score = 0.0
            let originalIsNumber = Int(originalWord) != nil
            let replacementIsNumber = Int(replacementWord) != nil
            if originalIsNumber == replacementIsNumber { score += 3.0 }
            if originalIsNumber && replacementIsNumber { score += 3.0 }
            if !structuralWords.contains(originalWord) { score += 1.0 }
            if profile.difficultyScore(originalWord) > 0 { score += 2.5 }
            score += CommandEngine.similarity(originalWord, replacementWord) * 0.5

            options.append((score: score, prepared: prepared, interpretation: interpretation))
        }

        return options.max { left, right in
            if left.score == right.score { return left.prepared.count < right.prepared.count }
            return left.score < right.score
        }.map { WordCorrection(prepared: $0.prepared, interpretation: $0.interpretation) }
    }

    private func selection(from text: String) -> Int? {
        let map: [String: Int] = ["one": 0, "1": 0, "first": 0, "yes": 0, "yeah": 0, "two": 1, "2": 1, "second": 1,
                                  "three": 2, "3": 2, "third": 2, "no": -1, "cancel": -1, "nevermind": -1]
        let words = text.split(separator: " ").map(String.init)
        guard words.count <= 3 else { return nil }
        return words.compactMap { map[$0] }.first
    }

    private func correction(_ text: String) -> String? {
        var t = text
        for prefix in ["no i meant ", "i meant ", "no i said ", "i said ", "change it to "] where t.hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count))
            let replacement = CommandEngine.wordsToNumbers(t).split(separator: " ").map(String.init)
            var words = lastPrepared.split(separator: " ").map(String.init)
            guard !words.isEmpty, !replacement.isEmpty else { return nil }
            if replacement.count == 1, Int(replacement[0]) != nil, let idx = words.firstIndex(where: { Int($0) != nil }) {
                words[idx] = replacement[0]                     // swap the number
            } else if replacement.count == 1 {
                // swap the most similar word
                guard let idx = words.indices.max(by: {
                    CommandEngine.similarity(words[$0], replacement[0]) < CommandEngine.similarity(words[$1], replacement[0])
                }) else { return nil }
                words[idx] = replacement[0]
            } else {
                return replacement.joined(separator: " ")
            }
            return words.joined(separator: " ")
        }
        return nil
    }

    /// Correction right after a timer was set → replace that timer rather than adding a second one.
    private func undoLastTimerIfNeeded() {
        if case .startTimer = lastAction, !timers.isEmpty { timers.removeLast() }
    }

    // MARK: Actions

    func perform(_ action: CommandAction, state: AppState) {
        let steps = state.recipe.steps
        lastAction = action
        switch action {
        case .next:
            stepIndex = min(stepIndex + 1, max(steps.count - 1, 0)); response = nil
        case .back:
            stepIndex = max(stepIndex - 1, 0); response = nil
        case .repeatStep:
            response = Response(big: "Step \(stepIndex + 1)", detail: "Showing the current step again.", icon: "arrow.clockwise")
        case .goToStep(let n):
            stepIndex = min(max(n - 1, 0), max(steps.count - 1, 0)); response = nil
        case .ingredients:
            showIngredients.toggle(); response = nil
        case .startTimer(let secs, let label):
            let name = label?.capitalized ?? "Timer \(timers.count + 1)"
            timers.append(CookTimer(label: name, end: Date().addingTimeInterval(Double(secs))))
            // The running timer row is the confirmation. Avoid duplicating it
            // with a second large "10 min started" response card.
            response = nil
        case .cancelTimer:
            if let t = timers.popLast() {
                response = Response(big: "Cancelled", detail: "\(t.label) stopped", icon: "xmark.circle")
            }
            finishedTimers = []
        case .timeLeft:
            if timers.isEmpty { response = Response(big: "No timers", detail: "", icon: "timer") }
            else {
                let t = timers.min { $0.remaining < $1.remaining }!
                response = Response(big: clock(t.remaining), detail: "left on \(t.label)", icon: "hourglass")
            }
        case .answer(let big, let detail):
            response = Response(big: big, detail: detail, icon: "thermometer.medium")
        }
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif
    }

    private func sendFeedback(transcript: String, correction: String, intent: String, state: AppState) {
        guard state.profile.learningEnabled, !transcript.isEmpty else { return }
        let profile = state.activeProfile
        let recipe = state.recipe
        personalizer.configure(urlString: profile.personalizationURL)
        Task {
            do {
                let response = try await personalizer.feedback(transcript: transcript, correction: correction,
                                                               intent: intent, profile: profile, context: recipe.title)
                await MainActor.run {
                    self.modelStatus = response.exampleCount >= 3
                        ? "Personalized local model \(response.modelVersion)"
                        : "Local model saved correction \(response.exampleCount)/3"
                }
            } catch {
                await MainActor.run { self.modelStatus = "Local command engine · learning service offline" }
            }
        }
    }

    private func requestPersonalizedReview(raw: String, prepared: String, result: ParseResult, state: AppState) {
        let interpretations: [Interpretation]
        switch result {
        case .matched(let interpretation): interpretations = [interpretation]
        case .ambiguous(let list): interpretations = list
        case .none: interpretations = []
        }
        let candidates = interpretations.map {
            ServiceCandidate(label: $0.label, confidence: $0.confidence, requiresConfirmation: $0.confidence < 0.82)
        }
        let profile = state.activeProfile
        let recipe = state.recipe
        personalizer.configure(urlString: profile.personalizationURL)
        Task {
            do {
                let response = try await personalizer.interpret(transcript: raw, profile: profile, recipe: recipe, candidates: candidates)
                await MainActor.run {
                    if !self.candidates.isEmpty, !response.candidates.isEmpty {
                        let byLabel = Dictionary(uniqueKeysWithValues: response.candidates.map { ($0.label, $0.confidence) })
                        self.candidates.sort { (byLabel[$0.label] ?? $0.confidence) > (byLabel[$1.label] ?? $1.confidence) }
                    }
                    self.modelStatus = response.modelVersion + " · command engine executes"
                }
            } catch {
                await MainActor.run { self.modelStatus = "Local command engine · personalization offline" }
            }
        }
    }

    func tick() {
        let done = timers.filter { $0.remaining == 0 }
        guard !done.isEmpty else { return }
        timers.removeAll { $0.remaining == 0 }
        finishedTimers += done.map(\.label)
        #if os(iOS)
        AudioServicesPlaySystemSound(1005)
        #endif
    }

    func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
}

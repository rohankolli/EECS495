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

    private var lastPrepared = ""          // normalized text of last command, for "I meant…" corrections
    private var lastAction: CommandAction?

    // MARK: Handle a finished utterance

    func handle(_ raw: String, state: AppState) {
        let profile = state.profile
        var raw = raw
        if profile.useDoneWord, raw.lowercased().hasSuffix(" " + profile.doneWord.lowercased()) {
            raw = String(raw.dropLast(profile.doneWord.count + 1))   // typed demo input may include the done word
        }
        let normalized = CommandEngine.normalize(raw)
        guard !normalized.isEmpty else { return }
        lastHeard = raw

        // Picking from "Did you mean…?" by voice: "one", "second", "yes", "no"
        if !candidates.isEmpty, let pick = selection(from: normalized) {
            if pick < 0 { candidates = []; lastUnderstood = "Cancelled"; return }
            if pick < candidates.count { choose(candidates[pick], state: state) }
            return
        }

        // Partial correction: "I meant fifteen" / "no, chicken" — fixes one word, no need to repeat everything.
        if let fixed = correction(normalized) {
            let (prepared, result) = CommandEngine.interpret(fixed, profile: profile)
            if case .matched(let i) = result {
                state.logError(heard: lastPrepared, intended: prepared)
                lastPrepared = prepared
                lastUnderstood = "Corrected → \(i.label)"
                undoLastTimerIfNeeded()
                perform(i.action, state: state)
                return
            }
        }

        let (prepared, result) = CommandEngine.interpret(raw, profile: profile)
        lastPrepared = prepared
        switch result {
        case .matched(let i):
            candidates = []
            lastUnderstood = i.label
            perform(i.action, state: state)
        case .ambiguous(let list):
            candidates = list
            lastUnderstood = "Not sure — pick one (say “one”, “two”…) or tap"
        case .none:
            candidates = []
            lastUnderstood = "Didn't catch a command"
            response = Response(big: "?", detail: "Heard “\(raw)”. Try again, or say “I meant …” to fix one word.", icon: "questionmark.bubble")
        }
    }

    func choose(_ i: Interpretation, state: AppState) {
        state.logError(heard: lastPrepared, intended: i.label.lowercased())
        candidates = []
        lastUnderstood = i.label
        perform(i.action, state: state)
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
                let idx = words.indices.max { CommandEngine.similarity(words[$0], replacement[0]) < CommandEngine.similarity(words[$1], replacement[0]) }!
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
            response = Response(big: CommandEngine.formatDuration(secs), detail: "\(name) started ✓", icon: "timer")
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

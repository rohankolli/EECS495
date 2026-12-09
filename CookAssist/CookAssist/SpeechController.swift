import Foundation
import Speech
import AVFoundation

/// Continuous, hands-free listening with an explicit, configurable "done"
/// word as the only end-of-command signal.
final class SpeechController: ObservableObject {
    enum Status { case off, listening, processing, unavailable }

    @Published var status: Status = .off
    @Published var liveCaption = ""
    @Published var uncertainWords: Set<String> = []
    @Published var errorMessage: String?

    var onCommand: ((String) -> Void)?
    var onCorrectionRequest: ((String) -> Void)?
    var onCorrectionRetry: (() -> Void)?
    var onCorrectionCancel: (() -> Void)?
    var profile = SpeechProfile()
    /// Explicit word mappings learned from confirmed corrections. These are
    /// applied to normal captions, but never to a replacement currently being
    /// supplied inside correction mode.
    var learnedCorrections: [LearnedWordCorrection] = []
    /// Onboarding uses speech recognition as caption calibration only. In this
    /// mode the done word is displayed without executing a command.
    var captureOnly = false

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var pendingCaption = ""
    private var lastCommittedCaption = ""
    private var isCommitting = false
    private var awaitingCorrection = false

    // MARK: Permissions & lifecycle

    func toggle() { status == .off || status == .unavailable ? start() : stop() }

    /// Requests both permissions without starting the audio engine. Onboarding uses this
    /// before allowing the user into the hands-free kitchen.
    func requestPermissions(completion: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { auth in
            guard auth == .authorized else {
                DispatchQueue.main.async {
                    self.errorMessage = "Speech recognition access is required. Enable it in Settings."
                    completion(false)
                }
                return
            }
            #if os(iOS)
            AVAudioApplication.requestRecordPermission { granted in
                DispatchQueue.main.async {
                    self.errorMessage = granted ? nil : "Microphone access is required. Enable it in Settings."
                    completion(granted)
                }
            }
            #else
            DispatchQueue.main.async { completion(true) }
            #endif
        }
    }

    func start() {
        requestPermissions { granted in
            guard granted else {
                self.status = .unavailable
                return
            }
            self.requestMicThenStart()
        }
    }

    private func requestMicThenStart() {
        #if os(iOS)
        AVAudioApplication.requestRecordPermission { granted in
            DispatchQueue.main.async {
                if granted { self.beginAudio() } else {
                    self.status = .unavailable
                    self.errorMessage = "Microphone permission denied."
                }
            }
        }
        #else
        beginAudio()
        #endif
    }

    private func beginAudio() {
        guard let recognizer, recognizer.isAvailable else {
            status = .unavailable; errorMessage = "Speech recognizer unavailable on this device."; return
        }
        do {
            pendingCaption = ""
            liveCaption = ""
            uncertainWords = []
            awaitingCorrection = false
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            #endif
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                guard let self else { return }
                self.lock.lock(); let r = self.request; self.lock.unlock()
                r?.append(buffer)
            }
            engine.prepare()
            try engine.start()
            errorMessage = nil
            status = .listening
            startRecognitionTask()
        } catch {
            status = .unavailable
            errorMessage = "Audio error: \(error.localizedDescription)"
        }
    }

    /// Stops listening while preserving the current caption. This is used by
    /// calibration so “Stop listening” does not erase the attempt.
    func stopListeningKeepingCaption() {
        stopAudio(clearCaption: false)
    }

    func stop() {
        stopAudio(clearCaption: true)
    }

    /// Leaves correction mode without executing or learning a replacement.
    /// This keeps the user from being trapped in a correction attempt after a
    /// false start or an interruption.
    func cancelCorrection() {
        awaitingCorrection = false
        pendingCaption = ""
        liveCaption = ""
        uncertainWords = []
        onCorrectionCancel?()
        if status == .listening { restart(after: 0.15) }
    }

    /// Discards the current replacement caption but keeps the original
    /// command pending. This lets the user retry without executing either
    /// transcript when the correction was misrecognized again.
    func retryCorrection() {
        guard awaitingCorrection else { return }
        restartCorrectionAttempt()
    }

    private func stopAudio(clearCaption: Bool) {
        task?.cancel(); task = nil
        lock.lock(); request?.endAudio(); request = nil; lock.unlock()
        if engine.isRunning { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        status = .off
        if clearCaption {
            pendingCaption = ""
            liveCaption = ""
            uncertainWords = []
        }
    }

    // MARK: Recognition

    private func startRecognitionTask() {
        task?.cancel()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        if recognizer?.supportsOnDeviceRecognition == true { req.requiresOnDeviceRecognition = true }
        // Bias recognition toward the user's own vocabulary.
        req.contextualStrings = ["next", "back", "repeat", "timer", "ingredients", profile.doneWord,
                                 "fix that", "correct that", "try again", "redo that", "cancel correction"]
            + profile.shortcuts.map(\.phrase)
        lock.lock(); request = req; lock.unlock()

        task = recognizer?.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.status != .off else { return }
                self.lock.lock(); let isCurrent = self.request === req; self.lock.unlock()
                guard isCurrent else { return }   // ignore callbacks from cancelled tasks
                if let result {
                    self.handlePartial(result.bestTranscription.formattedString)
                }
                if error != nil || result?.isFinal == true {
                    // Tasks time out after ~1 min; quietly restart while still listening.
                    if self.status == .listening { self.restart(after: 0.3) }
                }
            }
        }
    }

    private func restart(after delay: TimeInterval) {
        lock.lock(); request?.endAudio(); request = nil; lock.unlock()
        task?.cancel(); task = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.status == .listening || self.status == .processing else { return }
            self.status = .listening
            // Apple can finish a recognition task before the user says the
            // done word. Keep the caption as the pending command so a later
            // standalone "done" completes it instead of becoming a command.
            self.startRecognitionTask()
        }
    }

    private func handlePartial(_ text: String) {
        let captionText = captureOnly || awaitingCorrection ? text : applyLearnedCorrections(to: text)
        let words = captionText.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let done = profile.doneWord.lowercased()

        // Onboarding calibration observes captions without executing anything.
        if captureOnly {
            liveCaption = compactCaption(text)
            uncertainWords = Set(words.filter { $0.count <= 2 || $0.contains("-") })
            if !done.isEmpty, let idx = words.lastIndex(of: done) {
                let caption = compactCaption(words[..<idx].joined(separator: " "))
                liveCaption = caption
                uncertainWords = Set(words[..<idx].filter { $0.count <= 2 || $0.contains("-") })
            }
            return
        }

        // "Fix that" is a hands-free correction trigger. It is recognized
        // before the done word so the incorrect command is never executed.
        if awaitingCorrection, correctionCancelMarker(in: words) {
            cancelCorrection()
            return
        }
        if let marker = correctionMarker(in: words) {
            if awaitingCorrection {
                // The replacement caption is wrong too. Discard only this
                // replacement and keep the original command in correction
                // mode so the user can try again without executing either one.
                restartCorrectionAttempt()
                return
            }
            let spokenBeforeCorrection = compactCaption(words[..<marker].joined(separator: " "))
            let original = spokenBeforeCorrection.isEmpty
                ? (pendingCaption.isEmpty ? lastCommittedCaption : pendingCaption)
                : compactCaption(mergeCaption(pendingCaption, spokenBeforeCorrection))
            if !original.isEmpty {
                enterCorrectionMode(original: original)
                return
            }
        }

        // These phrases are only active during correction mode. They provide
        // a second hands-free recovery path when the replacement caption is
        // wrong, without treating the phrase as a cooking command.
        if awaitingCorrection, correctionRetryMarker(in: words) {
            retryCorrection()
            return
        }

        // Explicit "done" is the only normal end-of-command signal. A recognition
        // task may return the word by itself after an earlier task returned
        // the command, so use the retained caption in that case.
        if !done.isEmpty, let idx = words.lastIndex(of: done) {
            let spokenBeforeDone = compactCaption(words[..<idx].joined(separator: " "))
            let command = spokenBeforeDone.isEmpty ? pendingCaption : compactCaption(mergeCaption(pendingCaption, spokenBeforeDone))
            liveCaption = command
            uncertainWords = Set((spokenBeforeDone.isEmpty ? pendingCaption.split(separator: " ").map(String.init) : Array(words[..<idx]))
                .filter { $0.count <= 2 || $0.contains("-") })
            if !command.isEmpty { commit(command); return }
            return
        }

        pendingCaption = compactCaption(mergeCaption(pendingCaption, captionText))
        liveCaption = pendingCaption
        uncertainWords = Set(words.filter { $0.count <= 2 || $0.contains("-") })
    }

    private func applyLearnedCorrections(to text: String) -> String {
        var words = text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        guard !words.isEmpty, !learnedCorrections.isEmpty else { return text }

        for mapping in learnedCorrections.sorted(by: { $0.from.count > $1.from.count }) {
            words = words.map { $0 == mapping.from ? mapping.to : $0 }
        }
        return words.joined(separator: " ")
    }

    private func correctionMarker(in words: [String]) -> Int? {
        guard words.count >= 2 else { return nil }
        for index in 0..<(words.count - 1) {
            if (words[index] == "fix" || words[index] == "correct") && words[index + 1] == "that" {
                return index
            }
            if index + 2 < words.count,
               (words[index] == "fix" || words[index] == "correct"),
               words[index + 1] == "the", words[index + 2] == "command" {
                return index
            }
        }
        return nil
    }

    private func correctionCancelMarker(in words: [String]) -> Bool {
        guard words.count >= 2 else { return false }
        for index in 0..<(words.count - 1) {
            if words[index] == "cancel" && words[index + 1] == "correction" { return true }
            if words[index] == "never" && words[index + 1] == "mind" { return true }
        }
        return false
    }

    private func correctionRetryMarker(in words: [String]) -> Bool {
        guard words.count >= 2 else { return false }
        for index in 0..<(words.count - 1) {
            if words[index] == "try" && words[index + 1] == "again" { return true }
            if words[index] == "redo" && words[index + 1] == "that" { return true }
        }
        return words.contains("again") && words.contains("correction")
    }

    private func restartCorrectionAttempt() {
        awaitingCorrection = true
        pendingCaption = ""
        liveCaption = ""
        uncertainWords = []
        onCorrectionRetry?()
        restart(after: 0.15)
    }

    private func enterCorrectionMode(original: String) {
        awaitingCorrection = true
        pendingCaption = ""
        liveCaption = ""
        uncertainWords = []
        onCorrectionRequest?(original)
        // Start a clean recognition task so the replacement caption does not
        // inherit the command that the user rejected.
        restart(after: 0.15)
    }

    /// Recognition can restart after a pause. Replace a partial with its
    /// longer form, but append a genuinely new continuation so the command
    /// remains intact until the user says the done word.
    private func mergeCaption(_ previous: String, _ current: String) -> String {
        let previous = previous.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = current.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !previous.isEmpty else { return current }
        guard !current.isEmpty else { return previous }
        let previousLower = previous.lowercased()
        let currentLower = current.lowercased()
        if currentLower == previousLower || currentLower.hasPrefix(previousLower) {
            return current.count >= previous.count ? current : previous
        }
        if previousLower.hasPrefix(currentLower) {
            return previous
        }
        return previous + " " + current
    }

    /// Remove repeated words or repeated adjacent phrases that Speech can
    /// emit while it revises a partial result (for example, "quick quick
    /// time quick time"). This is display/accumulator cleanup, not a user
    /// profile substitution.
    private func compactCaption(_ text: String) -> String {
        var words = text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        var changed = true
        while changed {
            changed = false
            var deduplicated: [String] = []
            for word in words where deduplicated.last != word {
                deduplicated.append(word)
            }
            if deduplicated != words {
                words = deduplicated
                changed = true
            }
            guard words.count >= 2 else { continue }
            let maximum = min(4, words.count / 2)
            for width in stride(from: maximum, through: 1, by: -1) {
                let split = words.count - width
                if Array(words[(split - width)..<split]) == Array(words[split...]) {
                    words.removeSubrange((split - width)..<split)
                    changed = true
                    break
                }
            }
        }
        return words.joined(separator: " ")
    }

    private func commit(_ text: String) {
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, !isCommitting else { return }
        isCommitting = true
        awaitingCorrection = false
        lastCommittedCaption = command
        pendingCaption = ""
        liveCaption = ""
        uncertainWords = []
        status = .processing
        onCommand?(command)
        restart(after: 0.4)   // fresh transcript for the next command
        isCommitting = false
    }

}

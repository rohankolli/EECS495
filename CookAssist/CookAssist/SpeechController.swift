import Foundation
import Speech
import AVFoundation

/// Continuous, hands-free listening with stutter-friendly end-of-command detection:
///  • explicit "done" word (configurable), and/or
///  • silence detection that waits longer when the speaker seems mid-block/repetition (adaptive).
final class SpeechController: ObservableObject {
    enum Status { case off, listening, processing, unavailable }

    @Published var status: Status = .off
    @Published var liveCaption = ""
    @Published var errorMessage: String?

    var onCommand: ((String) -> Void)?
    var profile = SpeechProfile()

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private let lock = NSLock()

    // MARK: Permissions & lifecycle

    func toggle() { status == .off || status == .unavailable ? start() : stop() }

    func start() {
        SFSpeechRecognizer.requestAuthorization { auth in
            DispatchQueue.main.async {
                guard auth == .authorized else {
                    self.status = .unavailable
                    self.errorMessage = "Speech recognition permission denied. You can still type commands below."
                    return
                }
                self.requestMicThenStart()
            }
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

    func stop() {
        silenceTimer?.invalidate()
        task?.cancel(); task = nil
        lock.lock(); request?.endAudio(); request = nil; lock.unlock()
        if engine.isRunning { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        status = .off
        liveCaption = ""
    }

    // MARK: Recognition

    private func startRecognitionTask() {
        task?.cancel()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        if recognizer?.supportsOnDeviceRecognition == true { req.requiresOnDeviceRecognition = true }
        // Bias recognition toward the user's own vocabulary.
        req.contextualStrings = ["next", "back", "repeat", "timer", "ingredients", profile.doneWord]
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
            self.liveCaption = ""
            self.startRecognitionTask()
        }
    }

    private func handlePartial(_ text: String) {
        liveCaption = text
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)

        // 1) Explicit "done" word ends the command — no time pressure.
        let done = profile.doneWord.lowercased()
        if profile.useDoneWord, !done.isEmpty, let idx = words.lastIndex(of: done) {
            let command = words[..<idx].joined(separator: " ")
            if !command.isEmpty { commit(command); return }
        }

        // 2) Silence detection (optional), adaptive to stutter-like patterns.
        silenceTimer?.invalidate()
        guard profile.useSilenceDetection, !words.isEmpty else { return }
        var wait = profile.silenceSeconds
        if profile.adaptiveSilence, looksMidStutter(words) { wait *= 2 }
        silenceTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            guard let self, !self.liveCaption.isEmpty else { return }
            self.commit(self.liveCaption)
        }
    }

    /// Heuristic: trailing part-word, repeated word, or a single short fragment → give more time.
    private func looksMidStutter(_ words: [String]) -> Bool {
        guard let last = words.last else { return false }
        if last.count <= 2 { return true }
        if words.count >= 2, words[words.count - 2] == last { return true }
        if words.count >= 2, last.hasPrefix(words[words.count - 2]) == false,
           words[words.count - 2].count <= 2 { return true }
        return false
    }

    private func commit(_ text: String) {
        silenceTimer?.invalidate()
        status = .processing
        onCommand?(text)
        restart(after: 0.4)   // fresh transcript for the next command
    }
}

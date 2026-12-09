import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Required first-run setup. It deliberately keeps each step small so a new cook
/// can configure the speech interaction without navigating through the full app.
struct OnboardingView: View {
    @EnvironmentObject private var state: AppState
    @StateObject private var speech = SpeechController()
    @State private var page = 0
    @State private var privacyReviewed = false
    @State private var permissionMessage = ""
    @State private var permissionGranted = false
    @State private var practiceIndex = 0
    @State private var practiceConfirmed = Array(repeating: false, count: 3)

    private let practicePhrases = [
        "next",
        "set a timer for five minutes",
        "how hot should chicken be"
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(0..<7, id: \.self) { index in
                    Capsule()
                        .fill(index <= page ? CookAssistTheme.accent : CookAssistTheme.raised)
                        .frame(height: 6)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Onboarding step \(page + 1) of 7")

            Group {
                switch page {
                case 0: welcome
                case 1: completionPreferences
                case 2: speechProfile
                case 3: privacy
                case 4: permissions
                case 5: practice
                default: ready
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            navigation
        }
        .cookScreen()
        .onAppear {
            speech.profile = state.profile
            speech.captureOnly = true
        }
        .onDisappear {
            speech.captureOnly = false
            speech.stop()
        }
    }

    private var welcome: some View {
        pageContent(icon: "hands.and.sparkles", title: "Cook at your pace") {
            Text("CookAssist keeps the current step, captions, timers, and answers visible while you cook hands-free.")
            Text("You can speak with repetitions. Say your done word when you want CookAssist to finish a command.")
                .foregroundStyle(CookAssistTheme.muted)
        }
    }

    private var completionPreferences: some View {
        pageContent(icon: "waveform", title: "Choose your done word") {
            Text("Say this word after each command. It gives you control over exactly when CookAssist should act, even when you pause or repeat sounds.")
                .foregroundStyle(CookAssistTheme.muted)
            TextField("Done word", text: $state.profile.doneWord)
                .textFieldStyle(.plain)
                .cookField()
                .textInputAutocapitalization(.never)
            Text("Use one spoken word, such as “done”.")
                .font(.footnote)
                .foregroundStyle(CookAssistTheme.muted)
            if !state.profile.doneWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !validDoneWord {
                Text("Enter one word without spaces or punctuation to continue.")
                    .font(.footnote)
                    .foregroundStyle(CookAssistTheme.warning)
            }
            Text("Current completion style: Done word")
                .font(.footnote)
                .foregroundStyle(CookAssistTheme.muted)
        }
    }

    private var speechProfile: some View {
        pageContent(icon: "person.wave.2", title: "Tell us what feels difficult") {
            Text("This is optional. If certain starting sounds are harder for you, list them so CookAssist can rank easier-to-say shortcuts and commands.")
                .foregroundStyle(CookAssistTheme.muted)
            TextField("Sounds such as s, sh, or t", text: Binding(
                get: { state.profile.difficultSounds.joined(separator: ", ") },
                set: { value in state.profile.difficultSounds = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty } }))
                .textFieldStyle(.plain)
                .cookField()
            Text(state.profile.difficultSounds.isEmpty
                 ? "No sounds selected yet. You can leave this blank and add sounds later in Profile."
                 : "The local model will use: " + state.profile.difficultSounds.joined(separator: ", "))
                .font(.footnote)
                .foregroundStyle(CookAssistTheme.muted)
        }
    }

    private var privacy: some View {
        pageContent(icon: "lock.shield", title: "Private, local learning") {
            Text("CookAssist learns from transcript corrections you explicitly confirm. Raw audio is not stored or uploaded.")
            Text("The optional self-hosted service ranks text and commands on your local network. The deterministic command engine remains in charge of executing actions.")
                .foregroundStyle(CookAssistTheme.muted)
            Toggle("Enable automatic local learning", isOn: $state.profile.learningEnabled)
                .tint(CookAssistTheme.accent)
            Button {
                privacyReviewed.toggle()
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: privacyReviewed ? "checkmark.square.fill" : "square")
                        .font(.title2)
                        .foregroundStyle(privacyReviewed ? CookAssistTheme.accent : CookAssistTheme.muted)
                    Text("I have reviewed how transcript learning works")
                        .multilineTextAlignment(.leading)
                    Spacer()
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(CookAssistTheme.raised))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("I have reviewed how transcript learning works")
            .accessibilityValue(privacyReviewed ? "Reviewed" : "Not reviewed")
        }
    }

    private var permissions: some View {
        pageContent(icon: "mic.badge.plus", title: "Enable hands-free listening") {
            Text("Microphone and speech recognition access are required because CookAssist is designed for hands-free commands. There is no typed command fallback.")
            Button {
                speech.requestPermissions { granted in
                    permissionGranted = granted
                    permissionMessage = granted
                        ? "Permissions are ready."
                        : "Both permissions are required. Open Settings, enable access for CookAssist, then return here."
                }
            } label: {
                Label(permissionGranted ? "Permissions ready" : "Allow microphone and speech access", systemImage: permissionGranted ? "checkmark.circle.fill" : "mic")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(CookPrimaryButtonStyle())
            #if os(iOS)
            if !permissionGranted {
                Button("Open CookAssist Settings") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
                .buttonStyle(CookSecondaryButtonStyle(tint: CookAssistTheme.muted))
            }
            #endif
            if !permissionMessage.isEmpty { Text(permissionMessage).foregroundStyle(CookAssistTheme.muted) }
        }
    }

    private var practice: some View {
        let phrase = practicePhrases[practiceIndex]
        return pageContent(icon: "waveform.and.mic", title: "Calibrate your captions") {
            practiceContent(phrase: phrase)
        }
    }

    @ViewBuilder
    private func practiceContent(phrase: String) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            practiceExplanation
            practicePrompt(phrase: phrase)
            practiceListeningControls
            practiceCaption
            practiceReview(phrase: phrase)
        }
    }

    private var practiceExplanation: some View {
        Text("This step checks captions only. Say each phrase naturally; you do not need to say your done word yet. Tap Stop and review when you finish. Nothing will execute as a cooking command. Wrong captions become text-only calibration examples; this never creates or stores an audio voiceprint.")
            .foregroundStyle(CookAssistTheme.muted)
    }

    private func practicePrompt(phrase: String) -> some View {
        Text("“" + phrase + "”")
            .font(.title.weight(.bold))
            .frame(maxWidth: .infinity, alignment: .leading)
            .cookCard(fill: CookAssistTheme.accent.opacity(0.12), padding: 16)
    }

    private var practiceListeningControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Circle()
                    .fill(speech.status == .listening ? CookAssistTheme.mint : CookAssistTheme.faint)
                    .frame(width: 12, height: 12)
                Text(speech.status == .listening ? "Listening for a caption" : "Ready to listen")
                Spacer()
                Button(speech.status == .listening ? "Stop and review" : "Listen") {
                    speech.profile = state.profile
                    if speech.status == .listening {
                        speech.stopListeningKeepingCaption()
                    } else {
                        speech.start()
                    }
                }
                .buttonStyle(CookSecondaryButtonStyle(tint: CookAssistTheme.mint))
            }
            if let error = speech.errorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(CookAssistTheme.warning)
            }
        }
    }

    private var practiceCaption: some View {
        let caption = currentPracticeCaption
        let captionText = caption.isEmpty ? "Your caption will appear here." : "“" + caption + "”"
        let captionColor = caption.isEmpty ? CookAssistTheme.faint : CookAssistTheme.text
        let content = VStack(alignment: .leading, spacing: 8) {
            Text("LIVE CAPTION")
                .font(.caption.weight(.bold))
                .tracking(1.2)
                .foregroundStyle(CookAssistTheme.accent)
            Text(captionText)
                .font(.title3.weight(.medium))
                .foregroundStyle(captionColor)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        }
        return content.cookCard(fill: CookAssistTheme.raised, padding: 16)
    }

    private var currentPracticeCaption: String {
        speech.liveCaption.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func practiceReview(phrase: String) -> AnyView {
        let content = VStack(alignment: .leading, spacing: 12) {
            practiceReviewExplanation(phrase: phrase)
            practiceReviewButtons(phrase: phrase)
            practiceProgress
        }
        return AnyView(content)
    }

    private func practiceReviewExplanation(phrase: String) -> some View {
        let outcome = state.profile.learningEnabled
            ? "CookAssist will save that correction locally."
            : "Learning is paused, so the correction will not be saved."
        return Text("Review the caption below. If it is wrong, choose that below. " + outcome + " The intended phrase is “" + phrase + "”.")
            .font(.callout)
            .foregroundStyle(CookAssistTheme.muted)
    }

    private func practiceReviewButtons(phrase: String) -> some View {
        let hasCaption = !currentPracticeCaption.isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            Button("Caption is correct") {
                reviewPractice(phrase: phrase, wasCorrect: true)
            }
            .buttonStyle(CookPrimaryButtonStyle(tint: CookAssistTheme.mint))
            .disabled(!hasCaption)
            Button("Caption is wrong") {
                reviewPractice(phrase: phrase, wasCorrect: false)
            }
            .buttonStyle(CookSecondaryButtonStyle(tint: CookAssistTheme.warning))
            .disabled(!hasCaption)
        }
    }

    private var practiceProgress: some View {
        let current = practiceIndex + 1
        let total = practicePhrases.count
        let label = "Practice \(current) of \(total) · confirmed captions personalize future ranking"
        return Text(label)
            .font(.footnote)
            .foregroundStyle(CookAssistTheme.muted)
    }

    private var ready: some View {
        pageContent(icon: "frying.pan.fill", title: "Your kitchen is ready") {
            Text(readyProfileSummary)
            Text(readyCompletionSummary)
            Text(readyLearningSummary)
                .foregroundStyle(CookAssistTheme.muted)
            Button {
                state.completeOnboarding()
            } label: {
                Label("Enter Kitchen", systemImage: "frying.pan.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(CookPrimaryButtonStyle())
        }
    }

    private var readyProfileSummary: String {
        let sounds = state.profile.difficultSounds.isEmpty
            ? "no difficult sounds selected"
            : state.profile.difficultSounds.joined(separator: ", ")
        return "Profile: " + sounds
    }

    private var readyCompletionSummary: String {
        return "Finish style: " + state.profile.completionStyle.rawValue
    }

    private var readyLearningSummary: String {
        if state.profile.learningEnabled {
            return "Local learning is on; you can pause it anytime in Profile."
        }
        return "Local learning is paused; you can turn it on later in Profile."
    }

    private var navigation: some View {
        HStack {
            if page > 0 && page < 6 {
                Button("Back") { page -= 1 }
                    .buttonStyle(CookSecondaryButtonStyle(tint: CookAssistTheme.muted))
            }
            Spacer()
            if page < 6 {
                Button("Continue") { page += 1 }
                    .buttonStyle(CookPrimaryButtonStyle())
                    .opacity(canContinue ? 1 : 0.42)
                    .disabled(!canContinue)
            }
        }
        .padding()
    }

    private var canContinue: Bool {
        switch page {
        case 1: return validDoneWord
        case 2: return true
        case 3: return privacyReviewed
        case 4: return permissionGranted
        case 5: return practiceConfirmed.allSatisfy { $0 }
        default: return true
        }
    }

    private var validDoneWord: Bool {
        let value = state.profile.doneWord.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let words = value.split(separator: " ")
        guard words.count == 1, let word = words.first, !word.isEmpty else { return false }
        return word.allSatisfy { $0.isLetter || $0.isNumber }
    }

    private func reviewPractice(phrase: String, wasCorrect: Bool) {
        let displayed = currentPracticeCaption
        if state.profile.learningEnabled && !wasCorrect && displayed.lowercased() != phrase.lowercased() {
            let intent = CommandEngine.interpret(phrase, profile: state.profile)
            let label: String
            if case .matched(let interpretation) = intent.result { label = interpretation.label }
            else { label = phrase }
            state.addLearningExample(transcript: displayed, correction: phrase, intent: label)
            let client = PersonalizationClient()
            client.configure(urlString: state.profile.personalizationURL)
            let profile = state.profile
            Task {
                _ = try? await client.feedback(transcript: displayed, correction: phrase,
                                               intent: label, profile: profile, context: "onboarding practice")
            }
        }
        practiceConfirmed[practiceIndex] = true
        if practiceIndex < practicePhrases.count - 1 {
            practiceIndex += 1
                    speech.liveCaption = ""
                    speech.uncertainWords = []
        }
    }

    private func pageContent<Content: View>(icon: String, title: String, @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: icon)
                    .font(.system(size: 56, weight: .semibold))
                    .foregroundStyle(CookAssistTheme.accent)
                    .frame(width: 84, height: 84)
                    .background(Circle().fill(CookAssistTheme.accent.opacity(0.14)))
                Text(title)
                .font(.largeTitle.weight(.bold))
                content()
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(24)
        }
        .scrollIndicators(.hidden)
    }
}

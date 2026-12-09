import SwiftUI

struct KitchenView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var speech = SpeechController()
    @StateObject private var kitchen = KitchenModel()
    @State private var micPulse = false
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        let steps = state.recipe.steps
        VStack(spacing: 10) {
            header(steps: steps)

            ScrollView {
                VStack(spacing: 10) {
                    if !kitchen.finishedTimers.isEmpty { finishedBanner }
                    stepCard(steps: steps)
                    if let r = kitchen.response { responseCard(r) }
                    if !kitchen.candidates.isEmpty { candidatesCard }
                    if !kitchen.timers.isEmpty { timersRow }
                    if kitchen.showIngredients { ingredientsCard }
                }
                .padding(.horizontal)
            }

            captionPanel
        }
        .cookScreen()
        .onAppear {
            speech.profile = state.activeProfile
            speech.learnedCorrections = state.learnedWordCorrections
            speech.onCommand = { text in kitchen.handle(text, state: state) }
            speech.onCorrectionRequest = { original in kitchen.beginCorrection(original: original) }
            speech.onCorrectionRetry = { kitchen.retryCorrection() }
            speech.onCorrectionCancel = { kitchen.cancelCorrection() }
            kitchen.checkPersonalizationService(profile: state.activeProfile)
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = true   // keep screen on while cooking
            #endif
        }
        .onDisappear {
            speech.stop()
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = false
            #endif
        }
        .onChange(of: state.recipe) { _, _ in
            kitchen.stepIndex = 0
            speech.profile = state.activeProfile
        }
        .onChange(of: state.recipeShortcuts) { _, _ in
            speech.profile = state.activeProfile
        }
        .onChange(of: state.learningExamples) { _, _ in
            speech.learnedCorrections = state.learnedWordCorrections
        }
        .onReceive(ticker) { _ in kitchen.tick(); kitchen.objectWillChange.send() }
        .animation(.easeInOut(duration: 0.2), value: kitchen.response)
        .animation(.easeInOut(duration: 0.2), value: kitchen.candidates)
    }

    // MARK: Pieces

    private func header(steps: [String]) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.recipe.title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(CookAssistTheme.text)
                    .lineLimit(1)
                Text(stepProgress(steps: steps))
                    .font(.subheadline).foregroundStyle(CookAssistTheme.muted)
                Label(kitchen.modelStatus, systemImage: "cpu")
                    .font(.caption2).foregroundStyle(CookAssistTheme.faint)
                if !state.recipeShortcuts.isEmpty {
                    Label("\(state.recipeShortcuts.count) recipe shortcut\(state.recipeShortcuts.count == 1 ? "" : "s") active",
                          systemImage: "book.closed")
                        .font(.caption2)
                        .foregroundStyle(CookAssistTheme.faint)
                }
            }
            Spacer()
            Button { kitchen.perform(.back, state: state) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(CookSecondaryButtonStyle(tint: CookAssistTheme.muted))
                .accessibilityLabel("Previous recipe step")
            Button { kitchen.perform(.next, state: state) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(CookSecondaryButtonStyle(tint: CookAssistTheme.accent))
                .accessibilityLabel("Next recipe step")
        }
        .padding(.horizontal).padding(.top, 4)
    }

    private func stepCard(steps: [String]) -> some View {
        Text(currentStep(steps: steps))
            .font(.system(size: 25, weight: .semibold, design: .rounded))
            .minimumScaleFactor(0.6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .cookCard(fill: CookAssistTheme.surface, padding: 14)
    }

    private func stepProgress(steps: [String]) -> String {
        guard !steps.isEmpty else { return "No recipe steps" }
        let safeIndex = min(max(kitchen.stepIndex, 0), steps.count - 1)
        return "Step \(safeIndex + 1) of \(steps.count)"
    }

    private func currentStep(steps: [String]) -> String {
        guard !steps.isEmpty else { return "Import a recipe to begin." }
        let safeIndex = min(max(kitchen.stepIndex, 0), steps.count - 1)
        return steps[safeIndex]
    }

    private func responseCard(_ r: Response) -> some View {
        HStack(spacing: 16) {
            Image(systemName: r.icon).font(.system(size: 36)).foregroundStyle(CookAssistTheme.warning)
            VStack(alignment: .leading, spacing: 4) {
                Text(r.big).font(.system(size: 42, weight: .bold, design: .rounded)).minimumScaleFactor(0.5).lineLimit(1)
                if !r.detail.isEmpty { Text(r.detail).font(.callout).foregroundStyle(CookAssistTheme.muted) }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .cookCard(fill: CookAssistTheme.warning.opacity(0.15), padding: 12)
        .transition(.scale.combined(with: .opacity))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Command result: \(r.big)")
        .accessibilityValue(r.detail)
    }

    private var candidatesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(kitchen.correctionOriginal == nil ? "Did you mean…?" : "Choose the corrected command", systemImage: "questionmark.circle")
                .font(.title3.bold())
                .foregroundStyle(CookAssistTheme.warning)
            if kitchen.correctionOriginal != nil {
                Text("Choose what you meant. The correction will be saved after this choice.")
                    .font(.callout)
                    .foregroundStyle(CookAssistTheme.text)
            }
            ForEach(Array(kitchen.candidates.enumerated()), id: \.element.id) { idx, c in
                Button { kitchen.choose(c, state: state) } label: {
                    HStack {
                        Text("\(idx + 1)").font(.title.bold()).frame(width: 44, height: 44)
                            .background(Circle().fill(CookAssistTheme.sky))
                        Text(c.label).font(.title2)
                        Spacer()
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 14).fill(CookAssistTheme.sky.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Choice \(idx + 1): \(c.label)")
                .accessibilityHint(kitchen.correctionOriginal == nil ? "Double tap to run this command" : "Double tap to save this correction and run the command")
            }
            Text(kitchen.correctionOriginal == nil
                 ? "Say “one”, “two”… or “no” to dismiss"
                 : "Say the number of your choice, or tap it to save the correction")
                .font(.callout)
                .foregroundStyle(CookAssistTheme.muted)
        }
        .padding(16)
        .cookCard(fill: CookAssistTheme.sky.opacity(0.08), padding: 16)
    }

    private var timersRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(kitchen.timers) { t in
                    VStack(spacing: 3) {
                        Text(kitchen.clock(t.remaining))
                            .font(.system(size: 30, weight: .bold, design: .monospaced))
                        Text(t.label).font(.callout).foregroundStyle(CookAssistTheme.muted)
                    }
                    .frame(minWidth: 112).padding(8)
                    .background(RoundedRectangle(cornerRadius: 16).fill(CookAssistTheme.accent.opacity(0.16)))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Timer \(t.label)")
                    .accessibilityValue("\(kitchen.clock(t.remaining)) remaining")
                }
            }
        }
    }

    private var finishedBanner: some View {
        Button { kitchen.finishedTimers = [] } label: {
            Label("\(kitchen.finishedTimers.joined(separator: ", ")) done!", systemImage: "bell.fill")
                .font(.title.bold()).frame(maxWidth: .infinity).padding()
                .background(RoundedRectangle(cornerRadius: 16).fill(CookAssistTheme.danger))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Finished timer: \(kitchen.finishedTimers.joined(separator: ", "))")
        .accessibilityHint("Double tap to dismiss")
    }

    private var ingredientsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Ingredients").font(.title2.bold())
            ForEach(state.recipe.ingredients, id: \.self) { Text("• \($0)").font(.title3) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
            .cookCard(fill: CookAssistTheme.mint.opacity(0.12), padding: 16)
    }

    // MARK: Listening indicator + live captions

    private var statusColor: Color {
        switch speech.status {
        case .listening: return CookAssistTheme.mint
        case .processing: return CookAssistTheme.accent
        case .off: return CookAssistTheme.faint
        case .unavailable: return CookAssistTheme.danger
        }
    }

    private var statusText: String {
        if kitchen.correctionOriginal != nil {
            return kitchen.correctionAttempt > 1
                ? "Correction retry \(kitchen.correctionAttempt) — say the replacement word or full command, then say done"
                : "Correction started — say the replacement word or full command, then say done"
        }
        if let confirmation = kitchen.correctionConfirmation {
            return confirmation.learningSaved
                ? "Correction saved to your speech profile"
                : "Correction applied — profile learning is paused"
        }
        switch speech.status {
        case .listening:
            return "Listening — say “\(state.profile.doneWord)” when finished"
        case .processing: return "Working on it…"
        case .off: return "Mic off — tap to start hands-free"
        case .unavailable: return speech.errorMessage ?? "Microphone access is required"
        }
    }

    private var captionPanel: some View {
        VStack(spacing: 7) {
            Button {
                speech.profile = state.activeProfile
                speech.toggle()
            } label: {
                ZStack {
                    if speech.status == .listening {
                        Circle()
                            .stroke(statusColor.opacity(0.55), lineWidth: 2)
                            .frame(width: 48, height: 48)
                            .scaleEffect(reduceMotion ? 1.0 : (micPulse ? 1.42 : 1.0))
                            .opacity(reduceMotion ? 0.45 : (micPulse ? 0.05 : 0.7))
                    }
                    Circle().fill(statusColor).frame(width: 44, height: 44)
                    Image(systemName: speech.status == .off ? "mic.slash.fill" : "mic.fill")
                        .font(.headline)
                        .foregroundStyle(CookAssistTheme.background)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(speech.status == .listening ? "Stop listening" : "Start listening")
            .accessibilityHint(speech.status == .listening
                               ? "Double tap to stop listening"
                               : "Double tap to listen for commands")

            Text(statusText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(CookAssistTheme.muted)
                .accessibilityAddTraits(.updatesFrequently)

            if let original = kitchen.correctionOriginal {
                correctionInProgressCard(original: original)
            } else if let confirmation = kitchen.correctionConfirmation {
                correctionSavedCard(confirmation)
            } else {
                normalCaption
            }

            if !speech.uncertainWords.isEmpty {
                HStack(spacing: 6) {
                    Text("Check:").font(.caption).foregroundStyle(CookAssistTheme.warning)
                    ForEach(Array(speech.uncertainWords).sorted(), id: \.self) { word in
                        Text(word).font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 4)
                            .background(Capsule().fill(CookAssistTheme.warning.opacity(0.18)))
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(CookAssistTheme.surface.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(CookAssistTheme.line).frame(height: 1) }
        .onAppear { micPulse = speech.status == .listening }
        .onChange(of: speech.status) { _, status in
            micPulse = status == .listening
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: micPulse)
    }

    private var normalCaption: some View {
        VStack(spacing: 3) {
            Text(speech.liveCaption.isEmpty
                 ? (kitchen.lastHeard.isEmpty ? "Live caption" : "Last: “" + kitchen.lastHeard + "”")
                 : speech.liveCaption)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(speech.liveCaption.isEmpty ? CookAssistTheme.faint : CookAssistTheme.text)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 24)
                .accessibilityLabel("Live caption")
                .accessibilityValue(speech.liveCaption.isEmpty ? "No current caption" : speech.liveCaption)
            Text(speech.liveCaption.isEmpty
                 ? "Say a command, then finish with “\(state.profile.doneWord)”."
                 : "Caption wrong? Say “fix that” before done, or after done to replace the last command.")
                .font(.caption2)
                .foregroundStyle(CookAssistTheme.faint)
                .multilineTextAlignment(.center)
        }
    }

    private func correctionInProgressCard(original: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Label(kitchen.correctionAttempt > 1
                      ? "Correction retry \(kitchen.correctionAttempt)"
                      : "Correction started",
                      systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline.bold())
                    .foregroundStyle(CookAssistTheme.warning)
                Spacer()
                CookPill(text: kitchen.correctionReplacesExecuted ? "Replace last" : "Not executed",
                         color: CookAssistTheme.warning)
            }
            Text(kitchen.correctionAttempt > 1
                 ? "That replacement was not saved."
                 : (kitchen.correctionReplacesExecuted
                    ? "Your last command already ran; it will be replaced when this correction succeeds."
                    : "Correction request received. Your earlier command was not run."))
                .font(.caption)
                .foregroundStyle(CookAssistTheme.text)
            Text("Next: say only the word you want to replace, or repeat the full command, then say “\(state.profile.doneWord)”.")
                .font(.caption)
                .foregroundStyle(CookAssistTheme.text)
            Text("If this caption is wrong again, say “fix that” again before done.")
                .font(.caption2)
                .foregroundStyle(CookAssistTheme.muted)
            Text("To abandon this attempt, say “cancel correction”.")
                .font(.caption2)
                .foregroundStyle(CookAssistTheme.muted)
            Text("Heard: “\(original)”")
                .font(.caption2)
                .foregroundStyle(CookAssistTheme.muted)
            Text(speech.liveCaption.isEmpty ? "Waiting for the corrected command…" : "Now hearing: “\(speech.liveCaption)”")
                .font(.caption)
                .foregroundStyle(speech.liveCaption.isEmpty ? CookAssistTheme.faint : CookAssistTheme.mint)
                .lineLimit(2)
            Button("Retry correction") {
                speech.retryCorrection()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(CookAssistTheme.accent)
            .accessibilityHint("Discard the current replacement caption and listen for the corrected command again")
            Button("Cancel correction") {
                speech.cancelCorrection()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(CookAssistTheme.warning)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .cookCard(fill: CookAssistTheme.warning.opacity(0.10), padding: 10)
        .accessibilityElement(children: .contain)
    }

    private func correctionSavedCard(_ confirmation: CorrectionConfirmation) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(confirmation.learningSaved ? "Correction saved" : "Correction applied",
                  systemImage: "checkmark.circle.fill")
                .font(.subheadline.bold())
                .foregroundStyle(CookAssistTheme.mint)
            Text(confirmation.learningSaved
                 ? "The corrected transcript was added to your local speech profile. Review it in Profile → Local learning."
                 : "The command was corrected, but profile learning is paused.")
                .font(.caption)
                .foregroundStyle(CookAssistTheme.text)
            Text("Heard: “\(confirmation.original)”")
                .font(.caption2)
                .foregroundStyle(CookAssistTheme.muted)
                .lineLimit(1)
            Text("Saved as: “\(confirmation.corrected)”")
                .font(.caption2)
                .foregroundStyle(CookAssistTheme.mint)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .cookCard(fill: CookAssistTheme.mint.opacity(0.10), padding: 10)
        .accessibilityElement(children: .combine)
    }

}

import SwiftUI

struct KitchenView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var speech = SpeechController()
    @StateObject private var kitchen = KitchenModel()
    @State private var typed = ""
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private let demoPhrases = [
        "n-n-next done", "um b-back", "s-set a t-t-timer for ten minutes",
        "I meant fifteen", "how hot should chicken be", "how many teaspoons in a tablespoon",
        "go", "tymer", "repeat", "how long left", "ingredients", "cancel timer",
    ]

    var body: some View {
        let steps = state.recipe.steps
        VStack(spacing: 14) {
            header(steps: steps)

            ScrollView {
                VStack(spacing: 14) {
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
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .onAppear {
            speech.profile = state.profile
            speech.onCommand = { text in kitchen.handle(text, state: state) }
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
        .onChange(of: state.recipe) { _, _ in kitchen.stepIndex = 0 }
        .onReceive(ticker) { _ in kitchen.tick(); kitchen.objectWillChange.send() }
        .animation(.easeInOut(duration: 0.2), value: kitchen.response)
        .animation(.easeInOut(duration: 0.2), value: kitchen.candidates)
    }

    // MARK: Pieces

    private func header(steps: [String]) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.recipe.title).font(.headline).lineLimit(1)
                Text("Step \(min(kitchen.stepIndex + 1, steps.count)) of \(steps.count)")
                    .font(.subheadline).foregroundStyle(.gray)
            }
            Spacer()
            Button { kitchen.perform(.back, state: state) } label: { Image(systemName: "chevron.left.circle.fill") }
            Button { kitchen.perform(.next, state: state) } label: { Image(systemName: "chevron.right.circle.fill") }
        }
        .font(.largeTitle)
        .padding(.horizontal).padding(.top, 8)
    }

    private func stepCard(steps: [String]) -> some View {
        Text(steps.isEmpty ? "Import a recipe to begin." : steps[min(kitchen.stepIndex, steps.count - 1)])
            .font(.system(size: 32, weight: .semibold, design: .rounded))
            .minimumScaleFactor(0.6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(RoundedRectangle(cornerRadius: 20).fill(Color.white.opacity(0.08)))
    }

    private func responseCard(_ r: Response) -> some View {
        HStack(spacing: 16) {
            Image(systemName: r.icon).font(.system(size: 36)).foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 4) {
                Text(r.big).font(.system(size: 52, weight: .bold, design: .rounded)).minimumScaleFactor(0.5).lineLimit(1)
                if !r.detail.isEmpty { Text(r.detail).font(.title3).foregroundStyle(.white.opacity(0.85)) }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.yellow.opacity(0.18)))
        .transition(.scale.combined(with: .opacity))
    }

    private var candidatesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Did you mean…?", systemImage: "questionmark.circle").font(.title3.bold())
            ForEach(Array(kitchen.candidates.enumerated()), id: \.element.id) { idx, c in
                Button { kitchen.choose(c, state: state) } label: {
                    HStack {
                        Text("\(idx + 1)").font(.title.bold()).frame(width: 44, height: 44)
                            .background(Circle().fill(Color.blue))
                        Text(c.label).font(.title2)
                        Spacer()
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.blue.opacity(0.2)))
                }
                .buttonStyle(.plain)
            }
            Text("Say “one”, “two”… or “no” to dismiss").font(.callout).foregroundStyle(.gray)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20).stroke(Color.blue, lineWidth: 2))
    }

    private var timersRow: some View {
        HStack(spacing: 12) {
            ForEach(kitchen.timers) { t in
                VStack {
                    Text(kitchen.clock(t.remaining)).font(.system(size: 40, weight: .bold, design: .monospaced))
                    Text(t.label).font(.callout).foregroundStyle(.gray)
                }
                .frame(maxWidth: .infinity).padding(12)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.orange.opacity(0.25)))
            }
        }
    }

    private var finishedBanner: some View {
        Button { kitchen.finishedTimers = [] } label: {
            Label("\(kitchen.finishedTimers.joined(separator: ", ")) done!", systemImage: "bell.fill")
                .font(.title.bold()).frame(maxWidth: .infinity).padding()
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.red))
        }
        .buttonStyle(.plain)
    }

    private var ingredientsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Ingredients").font(.title2.bold())
            ForEach(state.recipe.ingredients, id: \.self) { Text("• \($0)").font(.title3) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.green.opacity(0.18)))
    }

    // MARK: Listening indicator + live captions + demo input

    private var statusColor: Color {
        switch speech.status {
        case .listening: return .green
        case .processing: return .orange
        case .off: return .gray
        case .unavailable: return .red
        }
    }

    private var statusText: String {
        switch speech.status {
        case .listening:
            var parts: [String] = []
            if state.profile.useDoneWord { parts.append("say “\(state.profile.doneWord)” when finished") }
            if state.profile.useSilenceDetection { parts.append("or pause") }
            return "Listening — take your time" + (parts.isEmpty ? "" : " · " + parts.joined(separator: " "))
        case .processing: return "Working on it…"
        case .off: return "Mic off — tap to start hands-free"
        case .unavailable: return speech.errorMessage ?? "Mic unavailable"
        }
    }

    private var captionPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button { speech.profile = state.profile; speech.toggle() } label: {
                    ZStack {
                        Circle().fill(statusColor).frame(width: 64, height: 64)
                        if speech.status == .listening {
                            Circle().stroke(statusColor, lineWidth: 3).frame(width: 64, height: 64)
                                .scaleEffect(1.25).opacity(0.5)
                        }
                        Image(systemName: speech.status == .off ? "mic.slash.fill" : "mic.fill")
                            .font(.title).foregroundStyle(.black)
                    }
                }
                Text(statusText).font(.headline)
            }

            // Live captions
            Text(speech.liveCaption.isEmpty ? (kitchen.lastHeard.isEmpty ? "Captions appear here" : "Last: “\(kitchen.lastHeard)”") : speech.liveCaption)
                .font(.title2.weight(.medium))
                .foregroundStyle(speech.liveCaption.isEmpty ? .gray : .white)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            if !kitchen.lastUnderstood.isEmpty {
                Text("→ \(kitchen.lastUnderstood)").font(.headline).foregroundStyle(.cyan)
            }

            // Demo / fallback input (works in the Simulator with no mic)
            HStack {
                TextField("Type a command (demo)", text: $typed)
                    .textFieldStyle(.roundedBorder).foregroundStyle(.black)
                    .onSubmit(sendTyped)
                Menu {
                    ForEach(demoPhrases, id: \.self) { p in Button(p) { kitchen.handle(p, state: state) } }
                } label: { Image(systemName: "text.bubble.fill").font(.title2) }
            }
        }
        .padding()
        .background(Color.white.opacity(0.06).ignoresSafeArea(edges: .bottom))
    }

    private func sendTyped() {
        guard !typed.isEmpty else { return }
        kitchen.handle(typed, state: state)
        typed = ""
    }
}

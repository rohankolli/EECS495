import SwiftUI

// MARK: - Prep: listening preferences, shortcuts, substitutions

struct SetupView: View {
    @EnvironmentObject var state: AppState
    @State private var newPhrase = ""
    @State private var newExpansion = ""
    @State private var newHeard = ""
    @State private var newMeant = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Use a “done” word", isOn: $state.profile.useDoneWord)
                    if state.profile.useDoneWord {
                        TextField("Done word", text: $state.profile.doneWord)
                    }
                    Toggle("End command after a pause", isOn: $state.profile.useSilenceDetection)
                    if state.profile.useSilenceDetection {
                        VStack(alignment: .leading) {
                            Text("Pause length: \(state.profile.silenceSeconds, specifier: "%.1f") s")
                            Slider(value: $state.profile.silenceSeconds, in: 1...6, step: 0.5)
                        }
                        Toggle("Adaptive: wait longer on repeated sounds", isOn: $state.profile.adaptiveSilence)
                    }
                } header: { Text("Listening") } footer: {
                    Text("The assistant never cuts you off mid-word: say your done word to finish, or let a pause end the command.")
                }

                Section {
                    ForEach(state.profile.shortcuts) { s in
                        HStack {
                            Text("“\(s.phrase)”").bold()
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            Text(s.expansion).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { state.profile.shortcuts.remove(atOffsets: $0) }
                    HStack {
                        TextField("I say…", text: $newPhrase)
                        TextField("It means…", text: $newExpansion)
                        Button("Add") {
                            state.profile.shortcuts.append(Shortcut(phrase: newPhrase.lowercased(), expansion: newExpansion.lowercased()))
                            newPhrase = ""; newExpansion = ""
                        }.disabled(newPhrase.isEmpty || newExpansion.isEmpty)
                    }
                } header: { Text("Voice shortcuts") } footer: {
                    Text("e.g. “go” → next, “bell” → set timer 5 minutes")
                }

                Section {
                    ForEach(state.profile.substitutions) { s in
                        HStack {
                            Text("heard “\(s.heard)”")
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            Text(s.meant).bold()
                        }
                    }
                    .onDelete { state.profile.substitutions.remove(atOffsets: $0) }
                    HStack {
                        TextField("Heard as…", text: $newHeard)
                        TextField("Means…", text: $newMeant)
                        Button("Add") {
                            state.profile.substitutions.append(Substitution(heard: newHeard.lowercased(), meant: newMeant.lowercased()))
                            newHeard = ""; newMeant = ""
                        }.disabled(newHeard.isEmpty || newMeant.isEmpty)
                    }
                } header: { Text("Word substitutions") }

                Section {
                    Button("Reset demo data", role: .destructive) { state.resetAll() }
                }
            }
            .navigationTitle("Prep")
        }
    }
}

// MARK: - Recipe import + suggestions

struct RecipeImportView: View {
    @EnvironmentObject var state: AppState
    @State private var link = ""
    @State private var pasted = ""
    @State private var preview: Recipe?
    @State private var suggestions: [Suggestion] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Import from link") {
                    TextField("https://…", text: $link)
                        #if os(iOS)
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                        #endif
                    Button {
                        Task { await importLink() }
                    } label: { loading ? AnyView(ProgressView()) : AnyView(Text("Fetch recipe")) }
                    .disabled(link.isEmpty || loading)
                }
                Section("…or paste recipe text") {
                    TextEditor(text: $pasted).frame(minHeight: 120)
                    Button("Analyze text") { analyze(RecipeAnalyzer.parse(text: pasted)) }.disabled(pasted.isEmpty)
                    Button("Use sample recipe") { analyze(.sample) }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }

                if let r = preview {
                    Section("Preview: \(r.title)") {
                        Text("\(r.ingredients.count) ingredients · \(r.steps.count) steps").foregroundStyle(.secondary)
                        ForEach(Array(r.steps.prefix(3).enumerated()), id: \.offset) { i, s in
                            Text("\(i + 1). \(s)").font(.callout).lineLimit(2)
                        }
                    }
                    Section {
                        if suggestions.isEmpty { Text("No changes needed — your shortcuts already cover this recipe.") }
                        ForEach($suggestions) { $s in
                            Toggle(isOn: $s.accepted) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        TextField("phrase", text: $s.phrase).bold()
                                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                                        Text(s.expansion).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Text(s.reason).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: { Text("Suggested voice commands") } footer: {
                        Text("Based on your speech profile (difficult sounds: \(state.profile.difficultSounds.joined(separator: ", "))). Edit the phrase or untick to skip.")
                    }
                    Section {
                        Button {
                            state.profile.shortcuts += suggestions.filter(\.accepted).map { Shortcut(phrase: $0.phrase.lowercased(), expansion: $0.expansion) }
                            state.recipe = r
                            preview = nil; suggestions = []
                            state.selectedTab = 2
                        } label: { Label("Save & start cooking", systemImage: "frying.pan.fill").bold() }
                    }
                }
            }
            .navigationTitle("Recipe")
        }
    }

    private func analyze(_ r: Recipe) {
        error = nil
        preview = r
        suggestions = RecipeAnalyzer.suggestions(for: r, profile: state.profile)
    }

    @MainActor private func importLink() async {
        loading = true; defer { loading = false }
        do { analyze(try await RecipeAnalyzer.fetch(urlString: link)) }
        catch { self.error = error.localizedDescription }
    }
}

// MARK: - Speech profile & recognition review

struct ProfileView: View {
    @EnvironmentObject var state: AppState
    @State private var newSound = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(state.profile.difficultSounds, id: \.self) { Text($0.uppercased()).font(.title3.bold()) }
                        .onDelete { state.profile.difficultSounds.remove(atOffsets: $0) }
                    HStack {
                        TextField("Add a sound (e.g. b, st, th)", text: $newSound)
                        Button("Add") {
                            state.profile.difficultSounds.append(newSound.lowercased()); newSound = ""
                        }.disabled(newSound.isEmpty)
                    }
                } header: { Text("Sounds that are harder for me") } footer: {
                    Text("Used to suggest easier commands when you import a recipe.")
                }

                Section {
                    if state.profile.errorLog.isEmpty { Text("No recognition mistakes logged yet.").foregroundStyle(.secondary) }
                    ForEach(state.profile.errorLog) { e in
                        VStack(alignment: .leading) {
                            Text("Heard: “\(e.heard)”")
                            Text("Meant: \(e.intended)").bold()
                            Button("Always treat as this") {
                                state.profile.substitutions.append(Substitution(heard: e.heard, meant: e.intended))
                            }.font(.caption)
                        }
                    }
                    .onDelete { state.profile.errorLog.remove(atOffsets: $0) }
                } header: { Text("Recognition review") } footer: {
                    Text("Corrections you make while cooking show up here so you can turn them into substitutions.")
                }
            }
            .navigationTitle("Speech Profile")
        }
    }
}

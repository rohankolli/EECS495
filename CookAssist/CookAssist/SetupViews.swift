import SwiftUI

// MARK: - Prep: listening preferences, shortcuts, substitutions

struct SetupView: View {
    @EnvironmentObject var state: AppState
    @State private var newPhrase = ""
    @State private var newExpansion = ""
    @State private var newHeard = ""
    @State private var newMeant = ""

    private var canAddSubstitution: Bool {
        !newHeard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !newMeant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Done word", text: $state.profile.doneWord)
                        .textFieldStyle(.plain)
                        .cookField()
                } header: { Text("Listening") } footer: {
                    Text("The assistant listens until you say your done word, so pauses and repeated sounds do not end a command early.")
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
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("I say…", text: $newPhrase)
                            .textFieldStyle(.plain)
                            .cookField()
                        TextField("It means…", text: $newExpansion)
                            .textFieldStyle(.plain)
                            .cookField()
                        Button("Add") {
                            state.profile.shortcuts.append(Shortcut(phrase: newPhrase.lowercased(), expansion: newExpansion.lowercased()))
                            newPhrase = ""; newExpansion = ""
                        }
                        .disabled(newPhrase.isEmpty || newExpansion.isEmpty)
                    }
                } header: { Text("Voice shortcuts") } footer: {
                    Text("Use this for a command shortcut or multi-word action, such as “go” → next or “bell” → set timer 5 minutes. Use Word substitutions below for a speech-friendly replacement word.")
                }

                Section {
                    ForEach(state.profile.substitutions) { s in
                        HStack {
                            Text("say “\(s.heard)”")
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            Text(s.meant).bold()
                        }
                    }
                    .onDelete { state.profile.substitutions.remove(atOffsets: $0) }
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("I say…", text: $newHeard)
                            .textFieldStyle(.plain)
                            .cookField()
                        TextField("It means…", text: $newMeant)
                            .textFieldStyle(.plain)
                            .cookField()
                        Button("Add") {
                            let spoken = newHeard.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            let command = newMeant.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            guard !spoken.isEmpty, !command.isEmpty else { return }
                            state.profile.substitutions.append(Substitution(heard: spoken, meant: command))
                            newHeard = ""
                            newMeant = ""
                        }.disabled(!canAddSubstitution)
                    }
                } header: { Text("Word substitutions") } footer: {
                    Text("Choose a different word or phrase that is easier for you to say. For example, “forward” → “next”. These are intentional aliases, not recognition mistakes.")
                }

                Section {
                    Button("Reset app data", role: .destructive) { state.resetAll() }
                }
            }
            .navigationTitle("Prep")
            .scrollContentBackground(.hidden)
            .background(CookAssistTheme.background)
            .foregroundStyle(CookAssistTheme.text)
            .tint(CookAssistTheme.accent)
            .listRowBackground(CookAssistTheme.surface)
            .listRowSeparator(.hidden)
            .listSectionSpacing(16)
            .toolbarBackground(CookAssistTheme.surface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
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
    @State private var showFacts = false
    @State private var serviceStatus = "Built-in recipe analysis"

    var body: some View {
        NavigationStack {
            Form {
                Section("Import from link") {
                    TextField("https://…", text: $link)
                        .textFieldStyle(.plain)
                        .cookField()
                        #if os(iOS)
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                        #endif
                    Button {
                        Task { await importLink() }
                    } label: { loading ? AnyView(ProgressView()) : AnyView(Text("Fetch recipe")) }
                    .buttonStyle(CookSecondaryButtonStyle())
                    .disabled(link.isEmpty || loading)
                }
                Section("…or paste recipe text") {
                    TextEditor(text: $pasted)
                        .frame(minHeight: 120)
                        .scrollContentBackground(.hidden)
                        .cookField()
                    Button("Analyze text") { analyze(RecipeAnalyzer.parse(text: pasted)) }
                        .buttonStyle(CookPrimaryButtonStyle())
                        .disabled(pasted.isEmpty)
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
                        DisclosureGroup("Detected cooking facts", isExpanded: $showFacts) {
                            ForEach(RecipeAnalyzer.events(for: r)) { event in
                                HStack(alignment: .top) {
                                    Text(event.kind).font(.caption.bold()).frame(width: 120, alignment: .leading)
                                    Text(event.value).bold()
                                    Spacer()
                                    if let step = event.step { Text("Step \(step)").font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                        }
                    } footer: {
                        Text("Facts are suggestions for timers, answers, and local recommendations. Review them with the recipe before saving.")
                    }
                    Section {
                        if suggestions.isEmpty {
                            Text(state.profile.difficultSounds.isEmpty
                                 ? "No speech-profile suggestions yet. Add a difficult sound in Profile if you want recipe-specific alternatives."
                                 : "No new alternatives were found for the sounds in your profile.")
                        }
                        ForEach($suggestions) { $s in
                            HStack(alignment: .top, spacing: 12) {
                                VStack(alignment: .leading, spacing: 5) {
                                    TextField("Suggested phrase", text: $s.phrase)
                                        .bold()
                                        .textFieldStyle(.plain)
                                        .cookField()
                                    Label("Means: \(s.expansion)", systemImage: "arrow.right")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                    Text(s.reason)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Toggle("Use for this recipe", isOn: $s.accepted)
                                    .labelsHidden()
                                    .accessibilityLabel("Use \(s.phrase) for this recipe")
                            }
                        }
                    } header: { Text("Suggested voice commands") } footer: {
                        Text("Suggestions are generated only from your selected difficult sounds and avoid those sounds where possible. They are optional aliases for this recipe only. Edit or untick any suggestion before saving; they will not become permanent Profile shortcuts.")
                    }
                    Text(serviceStatus).font(.caption).foregroundStyle(.secondary)
                    Section {
                        Button {
                            saveAndStart(r)
                        } label: { Label("Save & start cooking", systemImage: "frying.pan.fill").bold() }
                        .buttonStyle(CookPrimaryButtonStyle())
                    }
                }
            }
            .navigationTitle("Recipe")
            .scrollContentBackground(.hidden)
            .background(CookAssistTheme.background)
            .foregroundStyle(CookAssistTheme.text)
            .tint(CookAssistTheme.accent)
            .listRowBackground(CookAssistTheme.surface)
            .listRowSeparator(.hidden)
            .listSectionSpacing(16)
            .toolbarBackground(CookAssistTheme.surface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
    }

    private func analyze(_ r: Recipe) {
        error = nil
        preview = r
        suggestions = RecipeAnalyzer.suggestions(for: r, profile: state.profile)
        guard !state.profile.difficultSounds.isEmpty else {
            serviceStatus = "Recipe facts analyzed · no speech-profile alternatives requested"
            return
        }
        serviceStatus = "Speech-profile suggestions · checking local recommendations…"
        Task {
            let client = PersonalizationClient()
            client.configure(urlString: state.profile.personalizationURL)
            do {
                let response = try await client.recommendations(recipe: r, profile: state.profile)
                await MainActor.run {
                    guard preview?.title == r.title else { return }
                    let existing = Set(suggestions.map { $0.phrase.lowercased() })
                    suggestions += response.recommendations
                        .filter {
                            $0.conflict == nil &&
                            !existing.contains($0.phrase.lowercased()) &&
                            state.profile.difficultyScore($0.phrase) == 0
                        }
                        .map { Suggestion(phrase: $0.phrase, expansion: $0.expansion, reason: $0.reason) }
                    serviceStatus = "Speech-profile suggestions reviewed (" + response.modelVersion + ")"
                }
            } catch {
                await MainActor.run { serviceStatus = "Speech-profile suggestions · local service unavailable; built-in profile matching remains active" }
            }
        }
    }

    @MainActor private func importLink() async {
        loading = true; defer { loading = false }
        do { analyze(try await RecipeAnalyzer.fetch(urlString: link)) }
        catch { self.error = error.localizedDescription }
    }

    @MainActor private func saveAndStart(_ imported: Recipe) {
        // A recipe must have at least one instruction before Kitchen mode can
        // display a current step. Keep the failure visible instead of allowing
        // a transient empty array to reach the cooking view.
        let cleanedSteps = imported.steps
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleanedSteps.isEmpty else {
            error = "This recipe has no readable instructions. Paste the recipe text instead."
            return
        }

        let cleanedRecipe = Recipe(
            title: imported.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Imported Recipe" : imported.title,
            ingredients: imported.ingredients.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            steps: cleanedSteps
        )
        let acceptedShortcuts = suggestions
            .filter(\.accepted)
            .map { Shortcut(phrase: $0.phrase.lowercased(), expansion: $0.expansion) }

        // Switch tabs first so SwiftUI is no longer rendering the editable
        // suggestions bindings while the recipe state changes.
        state.selectedTab = 0
        // Suggestions are derived from this recipe's language and steps.
        // Keep them active for this recipe only; permanent profile shortcuts
        // remain an explicit user choice in Profile.
        state.recipeShortcuts = acceptedShortcuts
        state.recipe = cleanedRecipe
        preview = nil
        error = nil
    }
}

// MARK: - Speech profile & recognition review

struct ProfileView: View {
    @EnvironmentObject var state: AppState
    @State private var newSound = ""
    @State private var newPhrase = ""
    @State private var newExpansion = ""
    @State private var newHeard = ""
    @State private var newMeant = ""
    @State private var showingReset = false
    @State private var serviceStatus = "Local service not checked"

    private var canAddSubstitution: Bool {
        !newHeard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !newMeant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Commands finish with the done word")
                        .font(.headline)
                    TextField("Done word", text: $state.profile.doneWord)
                        .textFieldStyle(.plain)
                        .cookField()
                    Picker("Preferred measurements", selection: $state.profile.preferredUnit) {
                        ForEach(MeasurementUnit.allCases) { unit in Text(unit.rawValue).tag(unit) }
                    }
                    TextField("Local personalization service URL", text: $state.profile.personalizationURL)
                        .textInputAutocapitalization(.never)
                        .textFieldStyle(.plain)
                        .cookField()
                } header: { Text("Listening") } footer: {
                    Text("Use http://127.0.0.1:8000 in Simulator, or your computer's LAN address on a physical iPhone. Kitchen shows visual numeric answers, so you never have to rely on spoken confirmation.")
                }

                Section {
                    ForEach(state.profile.difficultSounds, id: \.self) { Text($0.uppercased()).font(.title3.bold()) }
                        .onDelete { state.profile.difficultSounds.remove(atOffsets: $0) }
                    HStack {
                        TextField("Add a sound (e.g. b, st, th)", text: $newSound)
                            .textFieldStyle(.plain)
                            .cookField()
                        Button("Add") {
                            state.profile.difficultSounds.append(newSound.lowercased()); newSound = ""
                        }.disabled(newSound.isEmpty)
                    }
                } header: { Text("Sounds that are harder for me") } footer: {
                    Text("Used by the local model to rank alternatives and suggest easier-to-say commands when you import a recipe.")
                }

                Section {
                    ForEach(state.profile.shortcuts) { shortcut in
                        HStack {
                            Text("“" + shortcut.phrase + "”").bold()
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            Text(shortcut.expansion).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { state.profile.shortcuts.remove(atOffsets: $0) }
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("I say…", text: $newPhrase)
                            .textFieldStyle(.plain)
                            .cookField()
                        TextField("It means…", text: $newExpansion)
                            .textFieldStyle(.plain)
                            .cookField()
                        Button("Add") {
                            state.profile.shortcuts.append(Shortcut(phrase: newPhrase.lowercased(), expansion: newExpansion.lowercased()))
                            newPhrase = ""; newExpansion = ""
                        }
                        .disabled(newPhrase.isEmpty || newExpansion.isEmpty)
                    }
                } header: { Text("Shortcuts — say this → run that") } footer: {
                    Text("Shortcuts run an action. Single-word shortcuts only expand when said alone; multi-word shortcuts must match exactly. Use Word substitutions below when you want a different, easier-to-pronounce word to stand for a command word.")
                }

                Section {
                    ForEach(state.profile.substitutions) { substitution in
                        HStack {
                            Text("say “" + substitution.heard + "”")
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            Text(substitution.meant).bold()
                        }
                    }
                    .onDelete { state.profile.substitutions.remove(atOffsets: $0) }
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("I say…", text: $newHeard)
                            .textFieldStyle(.plain)
                            .cookField()
                        TextField("It means…", text: $newMeant)
                            .textFieldStyle(.plain)
                            .cookField()
                        Button("Add") {
                            let spoken = newHeard.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            let command = newMeant.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            guard !spoken.isEmpty, !command.isEmpty else { return }
                            state.profile.substitutions.append(Substitution(heard: spoken, meant: command))
                            newHeard = ""
                            newMeant = ""
                        }
                        .disabled(!canAddSubstitution)
                    }
                } header: { Text("Word substitutions") } footer: {
                    Text("Choose a different word or phrase that is easier for you to say. For example, “forward” → “next”. These are intentional aliases, not recognition mistakes.")
                }

                Section {
                    if state.profile.errorLog.isEmpty { Text("No recognition mistakes logged yet.").foregroundStyle(.secondary) }
                    ForEach(state.profile.errorLog) { e in
                        VStack(alignment: .leading) {
                            Text("Heard: “\(e.heard)”")
                            Text("Meant: \(e.intended)").bold()
                        }
                    }
                    .onDelete { state.profile.errorLog.remove(atOffsets: $0) }
                } header: { Text("Recognition review") } footer: {
                    Text("These are recognition mistakes that were explicitly corrected while local learning was enabled. They remain separate from intentional word substitutions.")
                }

                Section {
                    Toggle("Automatic local learning", isOn: $state.profile.learningEnabled)
                    Text("Confirmed corrections on this device: \(state.learningExamples.count)")
                        .font(.callout).foregroundStyle(.secondary)
                    Text(serviceStatus).font(.caption).foregroundStyle(.secondary)
                    Button("Check local personalization service") {
                        let client = PersonalizationClient()
                        client.configure(urlString: state.profile.personalizationURL)
                        Task {
                            if let health = await client.health() {
                                await MainActor.run {
                                    serviceStatus = health.personalized
                                        ? "Personalized model active (\(health.examples) examples, \(health.modelVersion))"
                                        : "Service reachable; deterministic fallback active (\(health.examples) examples)"
                                }
                            } else {
                                await MainActor.run { serviceStatus = "Service unavailable; deterministic command engine is active" }
                            }
                        }
                    }
                    if state.learningExamples.isEmpty {
                        Text("No confirmed corrections yet. Say “fix that” in Kitchen or correct a practice caption during onboarding.").foregroundStyle(.secondary)
                    } else {
                        ForEach(state.learningExamples) { example in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("“" + example.transcript + "” → “" + example.correction + "”").font(.callout)
                                Text(example.intent).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .onDelete { state.learningExamples.remove(atOffsets: $0) }
                        Button("Delete learning examples", role: .destructive) {
                            state.clearLearningExamples()
                            resetServiceLearning()
                        }
                    }
                    Button("Reset learned model", role: .destructive) {
                        state.resetLearnedModel()
                        resetServiceLearning()
                    }
                } header: { Text("Local learning") } footer: {
                    Text("When learning is on, confirmed transcript corrections are stored locally and sent to the optional local service. When learning is paused, corrections are used for the current command only and are not retained. Raw audio is never saved by CookAssist.")
                }

                Section {
                    Button("Reset setup and profile", role: .destructive) { showingReset = true }
                } footer: {
                    Text("Resetting returns the app to required onboarding and clears the current recipe.")
                }
            }
            .navigationTitle("Speech Profile")
            .scrollContentBackground(.hidden)
            .background(CookAssistTheme.background)
            .foregroundStyle(CookAssistTheme.text)
            .tint(CookAssistTheme.accent)
            .listRowBackground(CookAssistTheme.surface)
            .listRowSeparator(.hidden)
            .listSectionSpacing(16)
            .toolbarBackground(CookAssistTheme.surface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .confirmationDialog("Reset CookAssist setup?", isPresented: $showingReset, titleVisibility: .visible) {
                Button("Reset", role: .destructive) { state.resetAll() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your local profile, learning examples, and recipe will be cleared.")
            }
        }
    }

    private func resetServiceLearning() {
        let client = PersonalizationClient()
        client.configure(urlString: state.profile.personalizationURL)
        Task { _ = await client.reset() }
    }
}

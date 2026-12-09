import Foundation
import SwiftUI

// MARK: - Speech profile & personalization

struct Shortcut: Identifiable, Codable, Hashable {
    var id = UUID()
    var phrase: String      // what the user says, e.g. "go"
    var expansion: String   // what it means, e.g. "next"
}

struct Substitution: Identifiable, Codable, Hashable {
    var id = UUID()
    // An intentional alias chosen by the user: a phrase that is easier to
    // pronounce and the command phrase it should mean.
    var heard: String       // what the user chooses to say, e.g. "forward"
    var meant: String       // the command phrase it stands for, e.g. "next"
}

enum CompletionStyle: String, Codable, CaseIterable, Identifiable {
    case doneWord = "Done word"

    var id: String { rawValue }
    var explanation: String {
        "Say your done word whenever you want CookAssist to finish listening."
    }
}

enum MeasurementUnit: String, Codable, CaseIterable, Identifiable {
    case imperial = "US customary"
    case metric = "Metric"

    var id: String { rawValue }
}

struct ErrorEntry: Identifiable, Codable, Hashable {
    var id = UUID()
    var heard: String
    var intended: String
    var date = Date()
}

struct LearningExample: Identifiable, Codable, Hashable {
    var id = UUID()
    var transcript: String
    var correction: String
    var intent: String
    var context: String
    var date = Date()
    var modelVersion = "command-engine"
}

struct LearnedWordCorrection: Hashable {
    let from: String
    let to: String
}

struct SpeechProfile: Codable {
    // Set during required onboarding; an empty value means the user has not
    // chosen a completion word yet.
    var doneWord = ""
    /// Optional sounds the user identifies during setup. An empty list is the
    /// neutral default; the personalization service uses these only when the
    /// user explicitly provides them.
    var difficultSounds: [String] = []
    /// User-created command aliases. Built-in command words remain part of
    /// the command grammar, but are not treated as this user's profile.
    var shortcuts: [Shortcut] = []
    /// Intentional user-defined aliases. Recognition mistakes are kept in
    /// errorLog/learningExamples and are never silently added here.
    var substitutions: [Substitution] = []
    var errorLog: [ErrorEntry] = []
    var completionStyle: CompletionStyle = .doneWord
    var learningEnabled = true
    var preferredUnit: MeasurementUnit = .imperial
    var personalizationURL = "http://127.0.0.1:8000"

    private enum CodingKeys: String, CodingKey {
        case doneWord, difficultSounds, shortcuts, substitutions, errorLog, completionStyle, learningEnabled, preferredUnit, personalizationURL
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        doneWord = try c.decodeIfPresent(String.self, forKey: .doneWord) ?? ""
        let savedSounds = try c.decodeIfPresent([String].self, forKey: .difficultSounds) ?? []
        // t/n were the old app defaults, not user-provided preferences. Do not
        // silently present those assumptions as this user's speech profile.
        difficultSounds = savedSounds == ["t", "n"] ? [] : savedSounds
        let savedShortcuts = try c.decodeIfPresent([Shortcut].self, forKey: .shortcuts) ?? []
        // These were shipped convenience aliases, not user-created profile
        // data. Do not carry them into a profile that should start neutral.
        let shippedShortcuts = Set(["go|next", "again|repeat"])
        shortcuts = savedShortcuts.filter {
            !shippedShortcuts.contains("\($0.phrase.lowercased())|\($0.expansion.lowercased())")
        }
        let savedSubstitutions = try c.decodeIfPresent([Substitution].self, forKey: .substitutions) ?? []
        // These entries were shipped as recognition-error workarounds rather
        // than user choices. Remove them during migration so they do not
        // become permanent word substitutions.
        let shippedRecognitionFixes = Set(["tie mur|timer", "nest|next"])
        substitutions = savedSubstitutions.filter {
            !shippedRecognitionFixes.contains("\($0.heard.lowercased())|\($0.meant.lowercased())")
        }
        errorLog = try c.decodeIfPresent([ErrorEntry].self, forKey: .errorLog) ?? []
        // Older profiles may contain a different completion choice. They now
        // migrate to the only supported behavior: an explicit done word.
        completionStyle = .doneWord
        learningEnabled = try c.decodeIfPresent(Bool.self, forKey: .learningEnabled) ?? true
        preferredUnit = try c.decodeIfPresent(MeasurementUnit.self, forKey: .preferredUnit) ?? .imperial
        personalizationURL = try c.decodeIfPresent(String.self, forKey: .personalizationURL) ?? "http://127.0.0.1:8000"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(doneWord, forKey: .doneWord)
        try c.encode(difficultSounds, forKey: .difficultSounds)
        try c.encode(shortcuts, forKey: .shortcuts)
        try c.encode(substitutions, forKey: .substitutions)
        try c.encode(errorLog, forKey: .errorLog)
        try c.encode(completionStyle, forKey: .completionStyle)
        try c.encode(learningEnabled, forKey: .learningEnabled)
        try c.encode(preferredUnit, forKey: .preferredUnit)
        try c.encode(personalizationURL, forKey: .personalizationURL)
    }

    func isDifficult(_ phrase: String) -> Bool {
        difficultyScore(phrase) > 0
    }

    /// Counts user-entered difficult sound patterns in a phrase. This is used
    /// by recipe recommendations; it is deliberately based on the profile,
    /// not on a built-in list of presumed speech difficulties.
    func difficultyScore(_ phrase: String) -> Int {
        let text = phrase.lowercased()
        return difficultSounds.reduce(0) { total, sound in
            let pattern = sound.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !pattern.isEmpty else { return total }
            return total + text.components(separatedBy: pattern).count - 1
        }
    }
}

// MARK: - Recipe

struct Recipe: Codable, Hashable {
    var title: String
    var ingredients: [String]
    var steps: [String]

    static let empty = Recipe(title: "No recipe selected", ingredients: [], steps: [])
}

struct Suggestion: Identifiable, Hashable {
    var id = UUID()
    var phrase: String
    var expansion: String
    var reason: String
    var accepted = true
}

struct RecipeEvent: Identifiable, Hashable, Codable {
    var id = UUID()
    var kind: String
    var value: String
    var step: Int?
    var source: String
}

// MARK: - App state (persisted)

final class AppState: ObservableObject {
    @Published var profile: SpeechProfile { didSet { save() } }
    @Published var recipe: Recipe { didSet { save() } }
    /// Accepted recipe suggestions are scoped to the current recipe. They are
    /// not permanent profile shortcuts unless the user adds an equivalent
    /// shortcut explicitly in Profile.
    @Published var recipeShortcuts: [Shortcut] { didSet { save() } }
    @Published var selectedTab = 0
    @Published private(set) var onboardingComplete: Bool
    @Published var learningExamples: [LearningExample] { didSet { save() } }

    private let profileKey = "speechProfile.v1"
    private let recipeKey = "recipe.v1"
    private let recipeShortcutsKey = "recipeShortcuts.v1"
    private let onboardingKey = "onboardingComplete.v1"
    private let examplesKey = "learningExamples.v1"

    init() {
        let d = UserDefaults.standard
        profile = d.data(forKey: profileKey).flatMap { try? JSONDecoder().decode(SpeechProfile.self, from: $0) } ?? SpeechProfile()
        let savedRecipe = d.data(forKey: recipeKey).flatMap { try? JSONDecoder().decode(Recipe.self, from: $0) }
        // Clear the old prototype recipe if it was persisted by an earlier
        // build. Recipes are now user-imported only.
        let loadedRecipe: Recipe
        if let savedRecipe, savedRecipe.title != "Garlic Butter Chicken & Rice" {
            loadedRecipe = savedRecipe
        } else {
            loadedRecipe = .empty
        }
        recipe = loadedRecipe
        recipeShortcuts = loadedRecipe.steps.isEmpty
            ? []
            : d.data(forKey: recipeShortcutsKey)
                .flatMap { try? JSONDecoder().decode([Shortcut].self, from: $0) } ?? []
        onboardingComplete = d.bool(forKey: onboardingKey)
        learningExamples = d.data(forKey: examplesKey).flatMap { try? JSONDecoder().decode([LearningExample].self, from: $0) } ?? []
    }

    var activeProfile: SpeechProfile {
        var active = profile
        let existing = Set(active.shortcuts.map { "\($0.phrase.lowercased())|\($0.expansion.lowercased())" })
        active.shortcuts += recipeShortcuts.filter {
            !existing.contains("\($0.phrase.lowercased())|\($0.expansion.lowercased())")
        }
        return active
    }

    /// Extracts only explicit word-level changes from confirmed corrections.
    /// These mappings drive future captions and command parsing; they are not
    /// built-in vocabulary or intentional Profile substitutions.
    var learnedWordCorrections: [LearnedWordCorrection] {
        var mappings: [LearnedWordCorrection] = []
        var sources = Set<String>()

        // Newest examples win if the user later corrects the same transcript
        // word differently.
        for example in learningExamples {
            let oldWords = correctionWords(example.transcript)
            let newWords = correctionWords(example.correction)
            guard !oldWords.isEmpty, !newWords.isEmpty else { continue }

            var prefix = 0
            while prefix < oldWords.count && prefix < newWords.count && oldWords[prefix] == newWords[prefix] {
                prefix += 1
            }
            var oldEnd = oldWords.count
            var newEnd = newWords.count
            while oldEnd > prefix && newEnd > prefix && oldWords[oldEnd - 1] == newWords[newEnd - 1] {
                oldEnd -= 1
                newEnd -= 1
            }

            let oldChanged = Array(oldWords[prefix..<oldEnd])
            let newChanged = Array(newWords[prefix..<newEnd])
            guard newChanged.count == 1, let target = newChanged.first else { continue }

            // Handles both a direct recognition error (kitchen → chicken)
            // and a stutter fragment that disappeared before the expected
            // word (chick chicken → chicken).
            for source in oldChanged where source != target && !sources.contains(source) {
                let isFragment = target.hasPrefix(source) && source.count < target.count
                let isDirectReplacement = oldChanged.count == 1
                guard isFragment || isDirectReplacement else { continue }
                mappings.append(LearnedWordCorrection(from: source, to: target))
                sources.insert(source)
            }
        }
        return mappings
    }

    private func correctionWords(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    private func save() {
        let d = UserDefaults.standard
        if let p = try? JSONEncoder().encode(profile) { d.set(p, forKey: profileKey) }
        if let r = try? JSONEncoder().encode(recipe) { d.set(r, forKey: recipeKey) }
        if let shortcuts = try? JSONEncoder().encode(recipeShortcuts) { d.set(shortcuts, forKey: recipeShortcutsKey) }
        if let examples = try? JSONEncoder().encode(learningExamples) { d.set(examples, forKey: examplesKey) }
        d.set(onboardingComplete, forKey: onboardingKey)
    }

    func logError(heard: String, intended: String) {
        guard heard != intended else { return }
        profile.errorLog.insert(ErrorEntry(heard: heard, intended: intended), at: 0)
    }

    func addLearningExample(transcript: String, correction: String, intent: String, context: String = "practice") {
        guard profile.learningEnabled, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !correction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        learningExamples.insert(LearningExample(transcript: transcript, correction: correction,
                                                intent: intent, context: context), at: 0)
    }

    func completeOnboarding() {
        onboardingComplete = true
        selectedTab = 0
        save()
    }

    func clearLearningExamples() {
        learningExamples = []
    }

    func resetLearnedModel() {
        learningExamples = []
        profile.errorLog = []
    }

    func resetAll() {
        profile = SpeechProfile()
        recipe = .empty
        recipeShortcuts = []
        learningExamples = []
        onboardingComplete = false
        selectedTab = 0
        save()
        Task { _ = await PersonalizationClient().reset() }
    }
}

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
    var heard: String       // what the recognizer tends to hear, e.g. "tie mur"
    var meant: String       // what it should be, e.g. "timer"
}

struct ErrorEntry: Identifiable, Codable, Hashable {
    var id = UUID()
    var heard: String
    var intended: String
    var date = Date()
}

struct SpeechProfile: Codable {
    var doneWord = "done"
    var useDoneWord = true
    var useSilenceDetection = true
    var silenceSeconds = 2.5
    var adaptiveSilence = true
    var difficultSounds: [String] = ["t", "n"]
    var shortcuts: [Shortcut] = [
        Shortcut(phrase: "go", expansion: "next"),
        Shortcut(phrase: "again", expansion: "repeat"),
    ]
    var substitutions: [Substitution] = [
        Substitution(heard: "tie mur", meant: "timer"),
        Substitution(heard: "nest", meant: "next"),
    ]
    var errorLog: [ErrorEntry] = []

    func isDifficult(_ phrase: String) -> Bool {
        let words = phrase.lowercased().split(separator: " ")
        return words.contains { w in difficultSounds.contains { !$0.isEmpty && w.hasPrefix($0.lowercased()) } }
    }
}

// MARK: - Recipe

struct Recipe: Codable, Hashable {
    var title: String
    var ingredients: [String]
    var steps: [String]

    static let sample = Recipe(
        title: "Garlic Butter Chicken & Rice",
        ingredients: [
            "2 chicken breasts",
            "1 cup jasmine rice",
            "2 cups water",
            "3 tbsp butter",
            "4 cloves garlic, minced",
            "1 tsp salt",
            "1/2 tsp black pepper",
        ],
        steps: [
            "Rinse the rice, then add it to a pot with 2 cups of water and a pinch of salt.",
            "Bring the rice to a boil, cover, and simmer on low for 15 minutes.",
            "Season the chicken on both sides with salt and pepper.",
            "Melt 2 tbsp butter in a skillet over medium-high heat.",
            "Cook the chicken 6 minutes per side until it reaches 165°F inside.",
            "Add the garlic and remaining butter; cook 1 minute, spooning butter over the chicken.",
            "Rest the chicken for 5 minutes, then slice and serve over the rice.",
        ]
    )
}

struct Suggestion: Identifiable, Hashable {
    var id = UUID()
    var phrase: String
    var expansion: String
    var reason: String
    var accepted = true
}

// MARK: - App state (persisted)

final class AppState: ObservableObject {
    @Published var profile: SpeechProfile { didSet { save() } }
    @Published var recipe: Recipe { didSet { save() } }
    @Published var selectedTab = 0

    private let profileKey = "speechProfile.v1"
    private let recipeKey = "recipe.v1"

    init() {
        let d = UserDefaults.standard
        profile = d.data(forKey: profileKey).flatMap { try? JSONDecoder().decode(SpeechProfile.self, from: $0) } ?? SpeechProfile()
        recipe = d.data(forKey: recipeKey).flatMap { try? JSONDecoder().decode(Recipe.self, from: $0) } ?? .sample
    }

    private func save() {
        let d = UserDefaults.standard
        if let p = try? JSONEncoder().encode(profile) { d.set(p, forKey: profileKey) }
        if let r = try? JSONEncoder().encode(recipe) { d.set(r, forKey: recipeKey) }
    }

    func logError(heard: String, intended: String) {
        guard heard != intended else { return }
        profile.errorLog.insert(ErrorEntry(heard: heard, intended: intended), at: 0)
    }

    func resetAll() {
        profile = SpeechProfile()
        recipe = .sample
    }
}

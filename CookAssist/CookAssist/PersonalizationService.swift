import Foundation

struct ServiceCandidate: Codable, Hashable {
    var label: String
    var confidence: Double
    var requiresConfirmation: Bool
}

struct InterpretServiceResponse: Codable {
    var correctedText: String
    var candidates: [ServiceCandidate]
    var modelVersion: String
}

struct FeedbackServiceResponse: Codable {
    var stored: Bool
    var exampleCount: Int
    var modelVersion: String
}

struct ServiceHealth: Codable {
    var status: String
    var modelVersion: String
    var examples: Int
    var personalized: Bool = false
}

struct ServiceRecommendation: Codable, Hashable {
    var phrase: String
    var expansion: String
    var reason: String
    var confidence: Double
    var conflict: String?
}

struct RecommendationServiceResponse: Codable {
    var recommendations: [ServiceRecommendation]
    var modelVersion: String
}

struct ResetServiceResponse: Codable {
    var deleted: Int
}

/// Thin, optional client for the local FastAPI service. The app never sends audio;
/// it sends text, profile features, and deterministic candidates only.
final class PersonalizationClient {
    enum ClientError: Error { case unavailable, malformedResponse }

    var baseURL: URL = URL(string: "http://127.0.0.1:8000")!

    func configure(urlString: String) {
        if let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme != nil {
            baseURL = url
        }
    }

    func health() async -> ServiceHealth? {
        guard let response: ServiceHealth = try? await request(path: "/health", body: Optional<String>.none, method: "GET") else { return nil }
        return response
    }

    func interpret(transcript: String, profile: SpeechProfile, recipe: Recipe,
                  candidates: [ServiceCandidate]) async throws -> InterpretServiceResponse {
        let body = InterpretRequest(transcript: transcript, speechProfile: profile,
                                    recipeContext: RecipeContext(recipe: recipe), candidates: candidates)
        return try await request(path: "/v1/interpret", body: body, method: "POST")
    }

    func feedback(transcript: String, correction: String, intent: String,
                  profile: SpeechProfile, context: String) async throws -> FeedbackServiceResponse {
        let body = FeedbackRequest(transcript: transcript, correction: correction, intent: intent,
                                   context: context, speechProfile: profile)
        return try await request(path: "/v1/feedback", body: body, method: "POST")
    }

    func recommendations(recipe: Recipe, profile: SpeechProfile) async throws -> RecommendationServiceResponse {
        let body = RecommendationRequest(
            recipe: RecipeContext(recipe: recipe),
            difficultSounds: profile.difficultSounds,
            activeShortcuts: profile.shortcuts.map { ["phrase": $0.phrase, "expansion": $0.expansion] },
            substitutions: profile.substitutions.map { ["heard": $0.heard, "meant": $0.meant] },
            preferredUnit: profile.preferredUnit.rawValue
        )
        return try await request(path: "/v1/recommendations", body: body, method: "POST")
    }

    func reset() async -> ResetServiceResponse? {
        try? await request(path: "/v1/reset", body: Optional<String>.none, method: "POST")
    }

    private func request<Body: Encodable, Response: Decodable>(path: String, body: Body?, method: String) async throws -> Response {
        guard let url = URL(string: path, relativeTo: baseURL) else { throw ClientError.unavailable }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 1.2
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body, method != "GET" { request.httpBody = try JSONEncoder().encode(body) }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ClientError.unavailable
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            throw ClientError.malformedResponse
        }
        return decoded
    }
}

private struct InterpretRequest: Codable {
    var transcript: String
    var speechProfile: SpeechProfile
    var recipeContext: RecipeContext
    var candidates: [ServiceCandidate]
}

private struct FeedbackRequest: Codable {
    var transcript: String
    var correction: String
    var intent: String
    var context: String
    var speechProfile: SpeechProfile
}

private struct RecipeContext: Codable {
    var title: String
    var steps: [String]
    var ingredients: [String]
    var events: [RecipeEvent]

    init(recipe: Recipe) {
        title = recipe.title
        steps = recipe.steps
        ingredients = recipe.ingredients
        events = RecipeAnalyzer.events(for: recipe)
    }
}

private struct RecommendationRequest: Codable {
    var recipe: RecipeContext
    var difficultSounds: [String]
    var activeShortcuts: [[String: String]]
    var substitutions: [[String: String]]
    var preferredUnit: String
}

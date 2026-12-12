import Foundation

enum CloudVisionError: LocalizedError {
    case missingKey
    case http(Int, String)
    case malformedResponse

    var errorDescription: String? {
        switch self {
        case .missingKey: return "No API key configured."
        case .http(let code, let message): return "Server returned \(code): \(message)"
        case .malformedResponse: return "The server reply could not be understood."
        }
    }
}

/// OpenAI / Gemini vision calls. Images are only sent when the user has chosen a cloud provider and
/// stored a key in Settings.
enum CloudVisionClient {
    static let systemPrompt = "You are SpatialOS Vision Co-Pilot running in a spatial-computing headset. " +
        "You receive camera pictures of the user's room and/or the window they are looking at. " +
        "Answer concisely (at most four sentences) in the same language as the user's question."

    static func ask(provider: AssistantSettings.Provider, model: String, apiKey: String,
                    question: String, images: [Data]) async throws -> String {
        switch provider {
        case .openAI: return try await askOpenAI(model: model, apiKey: apiKey, question: question, images: images)
        case .gemini: return try await askGemini(model: model, apiKey: apiKey, question: question, images: images)
        case .local: throw CloudVisionError.missingKey
        }
    }

    private static func askOpenAI(model: String, apiKey: String, question: String, images: [Data]) async throws -> String {
        var content: [[String: Any]] = [["type": "text", "text": question]]
        for image in images {
            content.append(["type": "image_url",
                            "image_url": ["url": "data:image/jpeg;base64," + image.base64EncodedString()]])
        }
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 500,
            "messages": [["role": "system", "content": systemPrompt],
                         ["role": "user", "content": content]]
        ]
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let json = try await send(request)
        guard let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let text = message["content"] as? String else { throw CloudVisionError.malformedResponse }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func askGemini(model: String, apiKey: String, question: String, images: [Data]) async throws -> String {
        var parts: [[String: Any]] = [["text": systemPrompt + "\n\n" + question]]
        for image in images {
            parts.append(["inline_data": ["mime_type": "image/jpeg", "data": image.base64EncodedString()]])
        }
        let body: [String: Any] = ["contents": [["role": "user", "parts": parts]],
                                   "generationConfig": ["maxOutputTokens": 500]]
        let allowed = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
        var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(allowed):generateContent")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let json = try await send(request)
        guard let candidates = json["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let resultParts = content["parts"] as? [[String: Any]],
              let text = resultParts.compactMap({ $0["text"] as? String }).first else { throw CloudVisionError.malformedResponse }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func send(_ request: URLRequest) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CloudVisionError.malformedResponse }
        guard (200..<300).contains(http.statusCode) else {
            var message = String(data: data, encoding: .utf8) ?? ""
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let err = obj["error"] as? [String: Any], let m = err["message"] as? String { message = m }
            throw CloudVisionError.http(http.statusCode, String(message.prefix(200)))
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CloudVisionError.malformedResponse
        }
        return json
    }
}

import Foundation

enum StreamEvent {
    case text(String)
    case reasoning(String)
}

/// Единый интерфейс поверх разных API: проверка ключа и список моделей
/// делаются через fetchModels, чат — через stream с общими событиями.
enum ProviderAPI {

    // MARK: Модели

    static func fetchModels(profile: KeyProfile, key: String) async throws -> [AIModel] {
        switch profile.provider {
        case .anthropic:
            let data = try await getData(
                urlString: profile.baseURL + "/models",
                headers: anthropicHeaders(key: key),
                key: key
            )
            let decoded = try JSONDecoder().decode(AnthropicModelsResponse.self, from: data)
            let models = decoded.data.map {
                AIModel(id: $0.id, name: $0.displayName ?? $0.id)
            }
            return finish(models, provider: profile.provider)

        case .gemini:
            let data = try await getData(
                urlString: profile.baseURL + "/models?pageSize=1000",
                headers: ["x-goog-api-key": key],
                key: key
            )
            let decoded = try JSONDecoder().decode(GeminiModelsResponse.self, from: data)
            let models = (decoded.models ?? []).compactMap { model -> AIModel? in
                if let methods = model.supportedGenerationMethods,
                   !methods.contains("generateContent") {
                    return nil
                }
                let id = model.name.hasPrefix("models/")
                    ? String(model.name.dropFirst("models/".count))
                    : model.name
                return AIModel(id: id, name: model.displayName ?? id)
            }
            return finish(models, provider: profile.provider)

        default:
            let data = try await getData(
                urlString: profile.baseURL + "/models",
                headers: bearerHeaders(profile: profile, key: key),
                key: key
            )
            let decoded = try JSONDecoder().decode(OpenAIModelsResponse.self, from: data)
            let models = decoded.data.map {
                AIModel(id: $0.id, name: $0.name ?? $0.id)
            }
            return finish(models, provider: profile.provider)
        }
    }

    private static func finish(_ models: [AIModel], provider: AIProvider) -> [AIModel] {
        var seen = Set<String>()
        return models
            .filter { isChatModel(id: $0.id) && seen.insert($0.id).inserted }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Отсекаем очевидные не-чат модели, чтобы список не тонул в embeddings и аудио.
    private static func isChatModel(id: String) -> Bool {
        let lower = id.lowercased()
        let excluded = ["embedding", "whisper", "tts", "dall-e", "moderation",
                        "realtime", "transcribe", "imagen", "veo", "sora",
                        "rerank", "-image", "image-", "audio-preview"]
        return !excluded.contains { lower.contains($0) }
    }

    // MARK: Стриминг чата

    static func stream(
        profile: KeyProfile,
        key: String,
        model: String,
        history: [ChatTurn],
        systemPrompt: String,
        onEvent: @escaping @MainActor (StreamEvent) -> Void
    ) async throws {
        let request = try makeChatRequest(
            profile: profile, key: key, model: model,
            history: history, systemPrompt: systemPrompt
        )
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 600 { break }
            }
            throw APIError.http(status: status, body: sanitized(body, key: key))
        }
        for try await line in bytes.lines {
            if Task.isCancelled { throw CancellationError() }
            try await handle(line: line, provider: profile.provider, onEvent: onEvent)
        }
    }

    private static func makeChatRequest(
        profile: KeyProfile,
        key: String,
        model: String,
        history: [ChatTurn],
        systemPrompt: String
    ) throws -> URLRequest {
        let system = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        var urlString: String
        var headers: [String: String]
        var body: [String: Any]

        switch profile.provider {
        case .anthropic:
            urlString = profile.baseURL + "/messages"
            headers = anthropicHeaders(key: key)
            body = [
                "model": model,
                "max_tokens": 4096,
                "stream": true,
                "messages": history.map { ["role": $0.role, "content": $0.content] }
            ]
            if !system.isEmpty { body["system"] = system }

        case .gemini:
            urlString = profile.baseURL + "/models/" + model + ":streamGenerateContent?alt=sse"
            headers = ["x-goog-api-key": key]
            body = [
                "contents": history.map { turn in
                    [
                        "role": turn.role == "assistant" ? "model" : "user",
                        "parts": [["text": turn.content]]
                    ] as [String: Any]
                }
            ]
            if !system.isEmpty {
                body["systemInstruction"] = ["parts": [["text": system]]]
            }

        default:
            urlString = profile.baseURL + "/chat/completions"
            headers = bearerHeaders(profile: profile, key: key)
            var messages: [[String: String]] = []
            if !system.isEmpty {
                messages.append(["role": "system", "content": system])
            }
            messages += history.map { ["role": $0.role, "content": $0.content] }
            body = ["model": model, "messages": messages, "stream": true]
        }

        guard let url = URL(string: urlString) else { throw APIError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private static func handle(
        line: String,
        provider: AIProvider,
        onEvent: @escaping @MainActor (StreamEvent) -> Void
    ) async throws {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("data:") else { return }
        let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        guard payload != "[DONE]", let data = payload.data(using: .utf8) else { return }

        switch provider {
        case .anthropic:
            guard let chunk = try? JSONDecoder().decode(AnthropicChunk.self, from: data) else { return }
            if let message = chunk.error?.message { throw APIError.server(message) }
            guard let delta = chunk.delta else { return }
            if delta.type == "thinking_delta", let thinking = delta.thinking, !thinking.isEmpty {
                await onEvent(.reasoning(thinking))
            } else if let text = delta.text, !text.isEmpty {
                await onEvent(.text(text))
            }

        case .gemini:
            guard let chunk = try? JSONDecoder().decode(GeminiChunk.self, from: data) else { return }
            if let message = chunk.error?.message { throw APIError.server(message) }
            let parts = chunk.candidates?.first?.content?.parts ?? []
            for part in parts {
                guard let text = part.text, !text.isEmpty else { continue }
                await onEvent(part.thought == true ? .reasoning(text) : .text(text))
            }

        default:
            guard let chunk = try? JSONDecoder().decode(OpenAIChunk.self, from: data) else { return }
            if let message = chunk.error?.message { throw APIError.server(message) }
            guard let delta = chunk.choices?.first?.delta else { return }
            if let reasoning = delta.reasoningContent ?? delta.reasoning, !reasoning.isEmpty {
                await onEvent(.reasoning(reasoning))
            }
            if let text = delta.content, !text.isEmpty {
                await onEvent(.text(text))
            }
        }
    }

    // MARK: Служебное

    private static func bearerHeaders(profile: KeyProfile, key: String) -> [String: String] {
        var headers = ["Authorization": "Bearer " + key]
        if profile.provider == .openRouter {
            headers["X-Title"] = "Luma"
        }
        return headers
    }

    private static func anthropicHeaders(key: String) -> [String: String] {
        ["x-api-key": key, "anthropic-version": "2023-06-01"]
    }

    private static func getData(urlString: String, headers: [String: String], key: String) async throws -> Data {
        guard let url = URL(string: urlString) else { throw APIError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw APIError.http(status: status, body: sanitized(body, key: key))
        }
        return data
    }

    /// Тело ошибки показываем пользователю, но ключ в него попасть не должен.
    private static func sanitized(_ body: String, key: String) -> String {
        var text = body
        if !key.isEmpty {
            text = text.replacingOccurrences(of: key, with: "•••")
        }
        return String(text.prefix(400))
    }

    // MARK: DTO

    private struct ErrorDTO: Decodable { let message: String? }

    private struct OpenAIModelsResponse: Decodable {
        struct Model: Decodable { let id: String; let name: String? }
        let data: [Model]
    }

    private struct AnthropicModelsResponse: Decodable {
        struct Model: Decodable {
            let id: String
            let displayName: String?
            enum CodingKeys: String, CodingKey {
                case id
                case displayName = "display_name"
            }
        }
        let data: [Model]
    }

    private struct GeminiModelsResponse: Decodable {
        struct Model: Decodable {
            let name: String
            let displayName: String?
            let supportedGenerationMethods: [String]?
        }
        let models: [Model]?
    }

    private struct OpenAIChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
                let reasoning: String?
                let reasoningContent: String?
                enum CodingKeys: String, CodingKey {
                    case content, reasoning
                    case reasoningContent = "reasoning_content"
                }
            }
            let delta: Delta?
        }
        let choices: [Choice]?
        let error: ErrorDTO?
    }

    private struct AnthropicChunk: Decodable {
        struct Delta: Decodable {
            let type: String?
            let text: String?
            let thinking: String?
        }
        let type: String?
        let delta: Delta?
        let error: ErrorDTO?
    }

    private struct GeminiChunk: Decodable {
        struct Candidate: Decodable {
            struct Content: Decodable {
                struct Part: Decodable {
                    let text: String?
                    let thought: Bool?
                }
                let parts: [Part]?
            }
            let content: Content?
        }
        let candidates: [Candidate]?
        let error: ErrorDTO?
    }
}

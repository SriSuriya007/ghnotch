import Foundation

/// A single turn in a command-bar conversation.
struct ChatMessage: Codable, Equatable {
    let role: String
    let content: String
}

/// Sends a free-form prompt to a configured AI backend and returns the reply.
protocol AIDispatching {
    func complete(prompt: String) async throws -> String
    func complete(prompt: String, history: [ChatMessage]) async throws -> String
    func stream(prompt: String, history: [ChatMessage]) -> AsyncThrowingStream<String, Error>
}

extension AIDispatching {
    func complete(prompt: String, history: [ChatMessage]) async throws -> String {
        try await complete(prompt: prompt)
    }

    func stream(prompt: String, history: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let answer = try await complete(prompt: prompt, history: history)
                    continuation.yield(answer)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Errors surfaced to the user when remote dispatch fails.
enum AIDispatchError: LocalizedError, Equatable {
    case notConfigured
    case invalidURL
    case http(Int)
    case serverMessage(Int, String)
    case responseTooLarge
    case emptyResponse
    case decoding

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "No AI endpoint configured. Open Settings to add one."
        case .invalidURL: return "The endpoint URL is invalid (use http:// or https://)."
        case .http(let code): return "The server returned HTTP \(code)."
        case .serverMessage(let code, let message): return "HTTP \(code): \(message)"
        case .responseTooLarge: return "The server response exceeded the 16 MB safety limit."
        case .emptyResponse: return "The model returned an empty response."
        case .decoding: return "Could not read the model's response."
        }
    }
}

/// Dispatcher for any OpenAI-compatible `/chat/completions` endpoint.
///
/// Supports streaming (SSE), multi-turn history, system prompts, configurable
/// temperature/max_tokens, explicit request timeouts, response-size guards, and
/// retry with exponential backoff on transient failures (429 / 502 / 503 / 504
/// / lost connection). Works with OpenAI, Ollama, LM Studio, Groq, OpenRouter,
/// and any compatible proxy.
struct OpenAICompatibleDispatcher: AIDispatching {
    static let maxResponseBytes = 16 * 1024 * 1024
    static let defaultMaxRetries = 2

    let endpoint: AIEndpoint
    let apiKey: String
    let session: URLSession
    let maxRetries: Int

    init(
        endpoint: AIEndpoint,
        apiKey: String,
        session: URLSession = .shared,
        maxRetries: Int = OpenAICompatibleDispatcher.defaultMaxRetries
    ) {
        self.endpoint = endpoint
        self.apiKey = apiKey
        self.session = session
        self.maxRetries = max(0, maxRetries)
    }

    func complete(prompt: String) async throws -> String {
        try await complete(prompt: prompt, history: [])
    }

    func complete(prompt: String, history: [ChatMessage]) async throws -> String {
        let request = try buildRequest(prompt: prompt, history: history, streaming: false)
        let (data, _) = try await performWithRetry(request: request)
        guard data.count <= Self.maxResponseBytes else { throw AIDispatchError.responseTooLarge }

        guard let decoded = try? JSONDecoder().decode(ResponseBody.self, from: data) else {
            throw AIDispatchError.decoding
        }
        let content = decoded.choices.first?.message.content?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let content, !content.isEmpty else { throw AIDispatchError.emptyResponse }
        return content
    }

    func stream(prompt: String, history: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard endpoint.streamingEnabled else {
                        let full = try await complete(prompt: prompt, history: history)
                        continuation.yield(full)
                        continuation.finish()
                        return
                    }
                    let request = try buildRequest(prompt: prompt, history: history, streaming: true)
                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw AIDispatchError.emptyResponse
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        var errorBytes = Data()
                        for try await byte in bytes {
                            errorBytes.append(byte)
                            if errorBytes.count >= 16_384 { break }
                        }
                        throw Self.httpError(status: http.statusCode, data: errorBytes)
                    }

                    let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
                    // Some proxies ignore `stream: true` and return plain JSON.
                    if !contentType.contains("event-stream") && contentType.contains("json") {
                        var payload = Data()
                        for try await byte in bytes {
                            payload.append(byte)
                            if payload.count > Self.maxResponseBytes {
                                throw AIDispatchError.responseTooLarge
                            }
                        }
                        guard let decoded = try? JSONDecoder().decode(ResponseBody.self, from: payload),
                              let text = decoded.choices.first?.message.content?
                                .trimmingCharacters(in: .whitespacesAndNewlines),
                              !text.isEmpty
                        else {
                            throw AIDispatchError.emptyResponse
                        }
                        continuation.yield(text)
                        continuation.finish()
                        return
                    }

                    var emittedAny = false
                    var totalBytes = 0
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard let chunk = Self.parseSSEChunk(line: line) else { continue }
                        totalBytes += chunk.utf8.count
                        if totalBytes > Self.maxResponseBytes {
                            throw AIDispatchError.responseTooLarge
                        }
                        emittedAny = true
                        continuation.yield(chunk)
                    }
                    if !emittedAny {
                        throw AIDispatchError.emptyResponse
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - SSE parsing (pure, unit-testable)

    /// Parse one Server-Sent Events `data: ...` line from an OpenAI-compatible
    /// stream. Returns `nil` for comments, keep-alives, empty deltas, or `[DONE]`.
    static func parseSSEChunk(line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return nil }
        let body = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty, body != "[DONE]" else { return nil }
        guard let data = body.data(using: .utf8),
              let chunk = try? JSONDecoder().decode(StreamChunk.self, from: data)
        else {
            return nil
        }
        let delta = chunk.choices.first?.delta.content ?? chunk.choices.first?.text
        guard let delta, !delta.isEmpty else { return nil }
        return delta
    }

    /// True for HTTP status codes worth retrying with backoff.
    static func isRetryableStatus(_ code: Int) -> Bool {
        code == 429 || code == 502 || code == 503 || code == 504
    }

    // MARK: - Request building & retry

    private func buildRequest(
        prompt: String,
        history: [ChatMessage],
        streaming: Bool
    ) throws -> URLRequest {
        guard endpoint.isConfigured else { throw AIDispatchError.notConfigured }
        guard let url = endpoint.chatCompletionsURL else { throw AIDispatchError.invalidURL }

        var messages: [ChatMessage] = []
        let system = endpoint.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !system.isEmpty {
            messages.append(ChatMessage(role: "system", content: system))
        }
        messages.append(contentsOf: history)
        messages.append(ChatMessage(role: "user", content: prompt))

        var request = URLRequest(url: url, timeoutInterval: endpoint.clampedTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if streaming {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        }
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let body = RequestBody(
            model: endpoint.model.trimmingCharacters(in: .whitespacesAndNewlines),
            messages: messages,
            temperature: endpoint.temperature,
            maxTokens: endpoint.maxTokens,
            stream: streaming ? true : nil
        )
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    private func performWithRetry(request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw AIDispatchError.emptyResponse
                }
                if (200..<300).contains(http.statusCode) {
                    return (data, http)
                }
                if Self.isRetryableStatus(http.statusCode), attempt < maxRetries {
                    let delay = Self.retryDelay(attempt: attempt, response: http)
                    attempt += 1
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                throw Self.httpError(status: http.statusCode, data: data)
            } catch let error as URLError {
                let retryable = error.code == .timedOut
                    || error.code == .networkConnectionLost
                    || error.code == .notConnectedToInternet
                if retryable, attempt < maxRetries {
                    let delay = Self.retryDelay(attempt: attempt, response: nil)
                    attempt += 1
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                throw error
            }
        }
    }

    private static func retryDelay(attempt: Int, response: HTTPURLResponse?) -> TimeInterval {
        if let raw = response?.value(forHTTPHeaderField: "Retry-After"),
           let seconds = TimeInterval(raw.trimmingCharacters(in: .whitespaces)),
           seconds.isFinite, seconds >= 0 {
            return min(seconds, 10)
        }
        return min(pow(2.0, Double(attempt)) * 0.4, 8.0)
    }

    private static func httpError(status: Int, data: Data) -> AIDispatchError {
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data),
           let message = envelope.error?.message?.trimmingCharacters(in: .whitespacesAndNewlines),
           !message.isEmpty {
            return .serverMessage(status, String(message.prefix(200)))
        }
        return .http(status)
    }

    // MARK: - Wire format (OpenAI chat-completions subset)

    private struct RequestBody: Encodable {
        let model: String
        let messages: [ChatMessage]
        let temperature: Double?
        let maxTokens: Int?
        let stream: Bool?

        enum CodingKeys: String, CodingKey {
            case model
            case messages
            case temperature
            case maxTokens = "max_tokens"
            case stream
        }
    }

    private struct ResponseBody: Decodable {
        let choices: [Choice]
        struct Choice: Decodable {
            let message: ResponseMessage
        }
        struct ResponseMessage: Decodable {
            let content: String?
        }
    }

    private struct StreamChunk: Decodable {
        let choices: [StreamChoice]
        struct StreamChoice: Decodable {
            let delta: StreamDelta
            let text: String?
        }
        struct StreamDelta: Decodable {
            let content: String?
        }
    }

    private struct ErrorEnvelope: Decodable {
        let error: ErrorDetail?
        struct ErrorDetail: Decodable {
            let message: String?
        }
    }
}

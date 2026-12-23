import Foundation

/// User-configured AI backend for the command bar's remote dispatch.
///
/// Targets any OpenAI-compatible `/chat/completions` endpoint — OpenAI itself,
/// a local Ollama server (`http://localhost:11434/v1`), LM Studio, Groq,
/// OpenRouter, or any compatible proxy. The API key is stored separately
/// (Keychain), never in this value.
struct AIEndpoint: Codable, Equatable {
    /// Base URL including the API version segment, e.g.
    /// `https://api.openai.com/v1` or `http://localhost:11434/v1`.
    var baseURL: String
    /// Model identifier, e.g. `gpt-4o-mini` or `llama3`.
    var model: String
    /// Optional system prompt prepended to every remote conversation.
    var systemPrompt: String
    /// Optional sampling temperature (nil = provider default).
    var temperature: Double?
    /// Optional max completion tokens (nil = provider default / unrestricted).
    var maxTokens: Int?
    /// Stream tokens via Server-Sent Events when supported by the endpoint.
    var streamingEnabled: Bool
    /// Request timeout in seconds (clamped to 5...300).
    var timeoutSeconds: TimeInterval

    init(
        baseURL: String,
        model: String,
        systemPrompt: String = "",
        temperature: Double? = nil,
        maxTokens: Int? = nil,
        streamingEnabled: Bool = true,
        timeoutSeconds: TimeInterval = 60
    ) {
        self.baseURL = baseURL
        self.model = model
        self.systemPrompt = systemPrompt
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.streamingEnabled = streamingEnabled
        self.timeoutSeconds = timeoutSeconds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        self.model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
        self.systemPrompt = try container.decodeIfPresent(String.self, forKey: .systemPrompt) ?? ""
        self.temperature = try container.decodeIfPresent(Double.self, forKey: .temperature)
        self.maxTokens = try container.decodeIfPresent(Int.self, forKey: .maxTokens)
        self.streamingEnabled = try container.decodeIfPresent(Bool.self, forKey: .streamingEnabled) ?? true
        self.timeoutSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .timeoutSeconds) ?? 60
    }

    static let empty = AIEndpoint(baseURL: "", model: "")

    /// Common OpenAI-compatible presets surfaced in Settings.
    static let openAI = AIEndpoint(baseURL: "https://api.openai.com/v1", model: "gpt-4o-mini")
    static let ollama = AIEndpoint(baseURL: "http://localhost:11434/v1", model: "llama3")
    static let lmStudio = AIEndpoint(baseURL: "http://localhost:1234/v1", model: "local-model")
    static let groq = AIEndpoint(baseURL: "https://api.groq.com/openai/v1", model: "llama-3.3-70b-versatile")
    static let openRouter = AIEndpoint(baseURL: "https://openrouter.ai/api/v1", model: "openai/gpt-4o-mini")

    /// Safe timeout clamped to `[5, 300]` seconds.
    var clampedTimeout: TimeInterval {
        guard timeoutSeconds.isFinite else { return 60 }
        return min(max(timeoutSeconds, 5), 300)
    }

    /// The chat-completions URL, or `nil` if `baseURL` is not a valid HTTP(S) URL.
    var chatCompletionsURL: URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        let target = normalized.hasSuffix("/chat/completions")
            ? normalized
            : normalized + "/chat/completions"
        guard let url = URL(string: target),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty
        else {
            return nil
        }
        return url
    }

    /// Whether this endpoint is complete enough to dispatch to.
    var isConfigured: Bool {
        !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && chatCompletionsURL != nil
    }
}

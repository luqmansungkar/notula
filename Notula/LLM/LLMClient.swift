import Foundation

/// Where completions come from.
///
/// OpenRouter, Ollama, LM Studio, llama.cpp's server, vLLM and most corporate
/// gateways all speak the same `/v1/chat/completions` dialect, so they are one
/// code path that differs only by base URL, key and model name. That is the
/// whole reason the app can be model-agnostic without carrying an SDK per
/// vendor.
struct LLMEndpoint: Codable, Sendable, Hashable, Identifiable {
    var id: String { baseURL.absoluteString + "|" + model }

    var name: String
    var baseURL: URL
    var model: String
    /// Looked up in the Keychain by this account name. Never the key itself.
    var keychainAccount: String?

    var isLocal: Bool {
        guard let host = baseURL.host() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host.hasSuffix(".local")
    }

    static let openRouter = LLMEndpoint(
        name: "OpenRouter",
        baseURL: URL(string: "https://openrouter.ai/api/v1")!,
        model: "anthropic/claude-sonnet-5",
        keychainAccount: "openrouter"
    )

    static let ollama = LLMEndpoint(
        name: "Ollama",
        baseURL: URL(string: "http://localhost:11434/v1")!,
        model: "qwen3:8b",
        keychainAccount: nil
    )
}

struct LLMMessage: Codable, Sendable {
    enum Role: String, Codable, Sendable { case system, user, assistant }
    let role: Role
    let content: String
}

enum LLMError: LocalizedError {
    case http(Int, String)
    case malformedResponse
    case missingAPIKey(String)

    var errorDescription: String? {
        switch self {
        case let .http(code, body):
            body.isEmpty
                ? "The model endpoint returned HTTP \(code)."
                : "The model endpoint returned HTTP \(code): \(body)"
        case .malformedResponse:
            "The model endpoint returned a response this app could not parse."
        case let .missingAPIKey(account):
            "No API key stored for \(account). Add one in Settings."
        }
    }
}

/// Streaming client for OpenAI-compatible chat completions.
actor LLMClient {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// Stream a completion token by token.
    ///
    /// Streaming is not cosmetic here: mid-meeting answers need to start
    /// appearing while the user is still on the call, and a summary that renders
    /// progressively feels far faster than one that appears all at once.
    func stream(
        messages: [LLMMessage],
        endpoint: LLMEndpoint,
        apiKey: String?,
        temperature: Double = 0.3
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try Self.makeRequest(
                        messages: messages,
                        endpoint: endpoint,
                        apiKey: apiKey,
                        temperature: temperature,
                        stream: true
                    )
                    let (bytes, response) = try await session.bytes(for: request)
                    try await Self.validate(response, bytes: bytes)

                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let data = payload.data(using: .utf8) else { continue }
                        if let delta = Self.decodeDelta(data), !delta.isEmpty {
                            continuation.yield(delta)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Collect a full completion. Convenience over `stream`.
    func complete(
        messages: [LLMMessage],
        endpoint: LLMEndpoint,
        apiKey: String?,
        temperature: Double = 0.3
    ) async throws -> String {
        var result = ""
        for try await delta in stream(
            messages: messages, endpoint: endpoint, apiKey: apiKey, temperature: temperature
        ) {
            result += delta
        }
        return result
    }

    // MARK: - Wire format

    private static func makeRequest(
        messages: [LLMMessage],
        endpoint: LLMEndpoint,
        apiKey: String?,
        temperature: Double,
        stream: Bool
    ) throws -> URLRequest {
        var request = URLRequest(url: endpoint.baseURL.appending(path: "chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        } else if let account = endpoint.keychainAccount, !endpoint.isLocal {
            throw LLMError.missingAPIKey(account)
        }

        // OpenRouter uses these for attribution; harmless everywhere else.
        if endpoint.baseURL.host()?.contains("openrouter") == true {
            request.setValue("https://github.com/luqman/notula", forHTTPHeaderField: "HTTP-Referer")
            request.setValue("Notula", forHTTPHeaderField: "X-Title")
        }

        let body: [String: Any] = [
            "model": endpoint.model,
            "temperature": temperature,
            "stream": stream,
            "messages": messages.map { ["role": $0.role.rawValue, "content": $0.content] },
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private static func validate(_ response: URLResponse, bytes: URLSession.AsyncBytes) async throws {
        guard let http = response as? HTTPURLResponse else { throw LLMError.malformedResponse }
        guard (200..<300).contains(http.statusCode) else {
            // Read the body before giving up. A rejected request says why —
            // "insufficient credits", "model not found", "rate limited" — and a
            // bare status code leaves the user with a retry button and no idea
            // whether pressing it can possibly work.
            var detail = ""
            if let body = try? await bytes.reduce(into: Data(), { $0.append($1) }) {
                detail = String(decoding: body.prefix(500), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            throw LLMError.http(http.statusCode, detail)
        }
    }

    private static func decodeDelta(_ data: Data) -> String? {
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = root["choices"] as? [[String: Any]],
            let delta = choices.first?["delta"] as? [String: Any]
        else { return nil }
        return delta["content"] as? String
    }
}

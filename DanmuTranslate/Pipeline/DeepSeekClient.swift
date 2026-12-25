import Foundation

/// Minimal DeepSeek-compatible streaming client for a single translation.
/// The request always carries the explicit thinking/temperature/stream/max_tokens
/// fields required by the app contract.
final class DeepSeekClient: @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 30
            self.session = URLSession(configuration: configuration)
        }
    }

    func translate(source: String, options: TranslationOptions) async throws -> String {
        guard !options.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DeepSeekError.missingAPIKey
        }
        guard options.endpoint.scheme == "https", options.endpoint.host != nil else {
            throw DeepSeekError.invalidEndpoint
        }

        // Stream in an unstructured task so a total wall-clock timeout can be
        // enforced even while waiting for headers or the first SSE byte.
        let streamTask = Task { try await self.streamTranslation(source: source, options: options) }
        defer { streamTask.cancel() }
        let timeout = max(0.05, options.timeout)

        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: RaceOutcome.self) { group in
                group.addTask {
                    return RaceOutcome.value(try await streamTask.value)
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    return .timedOut
                }
                guard let first = try await group.next() else {
                    streamTask.cancel()
                    throw DeepSeekError.timeout
                }
                group.cancelAll()
                switch first {
                case .value(let text):
                    return text
                case .timedOut:
                    // Cancel before the group scope exits, otherwise it would
                    // keep waiting for the value child to finish the HTTP read.
                    streamTask.cancel()
                    throw DeepSeekError.timeout
                }
            }
        } onCancel: {
            streamTask.cancel()
        }
    }

    private func streamTranslation(source: String, options: TranslationOptions) async throws -> String {
        let userPayload = UserPayload(text: source, style: options.customPrompt)
        let userPayloadData = try JSONEncoder().encode(userPayload)
        guard let userPayloadString = String(data: userPayloadData, encoding: .utf8) else {
            throw DeepSeekError.invalidOutput("无法编码请求文本")
        }

        let body = RequestBody(
            model: options.model,
            messages: [
                Message(role: "system", content: TranslationContract.systemPrompt),
                Message(role: "user", content: userPayloadString)
            ],
            thinking: Thinking(type: "disabled"),
            temperature: TranslationContract.temperature,
            stream: true,
            maxTokens: TranslationContract.maxTokens
        )
        let requestData = try JSONEncoder().encode(body)

        var request = URLRequest(url: options.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = options.timeout + 0.25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(options.apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = requestData

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DeepSeekError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            var bodyData = Data()
            for try await byte in bytes {
                bodyData.append(byte)
                if bodyData.count >= 2048 { break }
            }
            let message = String(data: bodyData, encoding: .utf8) ?? ""
            throw DeepSeekError.http(status: http.statusCode, body: message)
        }

        var collected = ""
        var finishReason: String?
        let decoder = JSONDecoder()

        for try await line in bytes.lines {
            if Task.isCancelled { throw CancellationError() }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("data:") else { continue }
            let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payload.isEmpty { continue }
            if payload == "[DONE]" { break }
            guard let chunkData = payload.data(using: .utf8) else { continue }

            if let chunk = try? decoder.decode(ChatChunk.self, from: chunkData) {
                if let choice = chunk.choices?.first {
                    if let delta = choice.delta?.content {
                        collected += delta
                    }
                    if let reason = choice.finishReason, !reason.isEmpty {
                        finishReason = reason
                    }
                }
            } else if let errorChunk = try? decoder.decode(ErrorChunk.self, from: chunkData),
                      let message = errorChunk.error?.message, !message.isEmpty {
                throw DeepSeekError.invalidOutput(message)
            }
        }

        if finishReason == "length" { throw DeepSeekError.truncated }
        if finishReason == "content_filter" { throw DeepSeekError.invalidOutput("内容被服务端过滤") }

        let result = collected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw DeepSeekError.empty }
        return result
    }

    private enum RaceOutcome: Sendable {
        case value(String)
        case timedOut
    }

    private struct UserPayload: Encodable {
        let text: String
        let style: String
    }

    private struct Message: Encodable {
        let role: String
        let content: String
    }

    private struct Thinking: Encodable {
        let type: String
    }

    private struct RequestBody: Encodable {
        let model: String
        let messages: [Message]
        let thinking: Thinking
        let temperature: Double
        let stream: Bool
        let maxTokens: Int

        enum CodingKeys: String, CodingKey {
            case model
            case messages
            case thinking
            case temperature
            case stream
            case maxTokens = "max_tokens"
        }
    }

    private struct ChatChunk: Decodable {
        let choices: [Choice]?

        struct Choice: Decodable {
            let delta: Delta?
            let finishReason: String?

            enum CodingKeys: String, CodingKey {
                case delta
                case finishReason = "finish_reason"
            }
        }

        struct Delta: Decodable {
            let content: String?
        }
    }

    private struct ErrorChunk: Decodable {
        let error: ErrorBody?

        struct ErrorBody: Decodable {
            let message: String?
        }
    }
}

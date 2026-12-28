import Foundation

public enum ProviderKind: String, Codable, Sendable, CaseIterable {
    case responses, chatCompletions, anthropic, chatGPT
    /// Claude Code on this Mac. Never reached over HTTP by Spaceleap itself.
    case claudeCode
}

public enum Thinking: String, Codable, Sendable, CaseIterable {
    /// `off` is what ChatGPT calls Instant. Its app turns Instant into the effort "none", and Light, Medium and High into low, medium and high.
    case automatic, off, low, medium, high
}

public struct ProviderConfig: Codable, Sendable, Equatable {
    public var kind: ProviderKind
    public var baseURL: String
    public var model: String
    /// Empty uses the provider's usual header. Otherwise the bare key is sent in this header.
    public var apiKeyHeader: String
    public var thinking: Thinking
    /// Optional JSON object merged into every request, for providers with their own switches.
    public var extraFields: String
    public var imageWidth: Int
    public var coordinates: CoordinateSpace
    /// OpenAI's quicker service for more usage. Optional, so settings saved before it existed still open.
    private var fast: Bool?
    public var isFast: Bool {
        get { fast == true }
        set { fast = newValue ? true : nil }
    }
    /// Only OpenAI's own service is known to have it. Others may refuse the whole request.
    public var offersFast: Bool { kind == .chatGPT || (![.anthropic, .claudeCode].contains(kind) && URL(string: baseURL)?.host() == "api.openai.com") }

    public init(kind: ProviderKind, baseURL: String? = nil, model: String = "", apiKeyHeader: String = "", thinking: Thinking = .automatic,
                extraFields: String = "", imageWidth: Int = 1280, coordinates: CoordinateSpace = .pixels) {
        self.kind = kind
        self.baseURL = baseURL ?? kind.defaultBaseURL
        self.model = model
        self.apiKeyHeader = apiKeyHeader
        self.thinking = thinking
        self.extraFields = extraFields
        self.imageWidth = imageWidth
        self.coordinates = coordinates
    }
}

extension ProviderConfig {
    /// Other ways the same model might be reached. "OpenAI compatible" covers two APIs, many models support only one of
    /// them, and Amazon Bedrock serves its models from two different paths.
    public var alternatives: [ProviderConfig] {
        guard kind == .responses || kind == .chatCompletions else { return [] }
        var bases = [baseURL]
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if URL(string: trimmed)?.host()?.hasPrefix("bedrock-mantle.") == true {
            if trimmed.hasSuffix("/openai/v1") { bases.append(trimmed.dropLast("/openai/v1".count) + "/v1") }
            else if trimmed.hasSuffix("/v1") { bases.append(trimmed.dropLast("/v1".count) + "/openai/v1") }
        }
        let other: ProviderKind = kind == .responses ? .chatCompletions : .responses
        return bases.flatMap { base in
            [other, kind].map { kind in
                var config = self
                config.kind = kind
                config.baseURL = base
                return config
            }
        }.filter { $0 != self }
    }
}

extension ProviderKind {
    public var title: String {
        switch self {
        case .responses, .chatGPT: "Responses"
        case .chatCompletions: "Chat Completions"
        case .anthropic: "Messages"
        case .claudeCode: "Claude Code"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .anthropic: "https://api.anthropic.com/v1"
        case .claudeCode: ""
        default: "https://api.openai.com/v1"
        }
    }

    var path: String {
        switch self {
        case .responses, .chatGPT: "/responses"
        case .chatCompletions: "/chat/completions"
        case .anthropic, .claudeCode: "/messages"
        }
    }
}

public struct ProviderError: LocalizedError, Sendable, Equatable {
    public let message: String
    public let status: Int?
    public let code: String?
    public let isRetryable: Bool

    public init(_ message: String, status: Int? = nil, code: String? = nil, isRetryable: Bool = false) {
        self.message = message
        self.status = status
        self.code = code
        self.isRetryable = isRetryable
    }

    public var errorDescription: String? { message }

    /// The text arrived but nothing confirmed that it was all of it.
    public static let unannouncedEnd = ProviderError("The model's reply ended early.", code: "unannounced_end", isRetryable: true)

    /// Whether another API or path could still work. A rejected key or a reached limit would fail everywhere.
    public var mayWorkElsewhere: Bool { status.map { [400, 404, 405, 422, 501].contains($0) } ?? false }

    /// Reads the error shapes used by OpenAI, Anthropic and most compatible servers.
    public static func from(status: Int, body: Data) -> ProviderError {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let error = json["error"] as? [String: Any]
        let message = error?["message"] as? String ?? json["error"] as? String ?? json["detail"] as? String ?? json["message"] as? String
        let code = error?["code"] as? String ?? error?["type"] as? String
        let fallback = switch status {
        case 401: "The API key or sign-in was not accepted."
        case 403: "This account can't use that model."
        case 404: "Model or address not found. Check the base URL and model name."
        case 429: "The provider's usage limit was reached."
        default: "The provider returned an error (\(status))."
        }
        return ProviderError(message ?? fallback, status: status, code: code, isRetryable: status == 408 || status >= 500)
    }
}

public enum RequestBuilder {
    /// Fields the ChatGPT plan route rejects.
    static let planRestricted = [
        "background", "conversation", "max_output_tokens", "max_tool_calls", "metadata", "moderation", "multi_agent", "prompt",
        "prompt_cache_retention", "safety_identifier", "temperature", "top_logprobs", "top_p", "truncation", "user", "previous_response_id",
    ]

    public static func url(base: String, path: String) throws -> URL {
        var base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base.hasSuffix(path) ? base : base + path), let host = url.host(), let scheme = url.scheme?.lowercased() else {
            throw ProviderError("The base URL isn't valid.")
        }
        let isLocal = ["localhost", "127.0.0.1", "::1"].contains(host) || host.hasSuffix(".local")
        guard scheme == "https" || (scheme == "http" && isLocal) else {
            throw ProviderError("Use an https address. Plain http is allowed only for a model on this Mac or local network name.")
        }
        return url
    }

    public static func build(_ request: ModelRequest, config: ProviderConfig, secret: String) throws -> URLRequest {
        guard !config.model.isEmpty else { throw ProviderError("Choose a model in Settings.") }
        guard config.kind != .claudeCode else { throw ProviderError("Claude Code isn't reached over the web.") }
        var body = body(for: request, config: config)
        let extra = config.extraFields.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty {
            guard let fields = try? JSONSerialization.jsonObject(with: Data(extra.utf8)) as? [String: Any] else {
                throw ProviderError("Extra request fields must be a JSON object.")
            }
            body.merge(fields) { _, new in new }
        }
        if config.kind == .chatGPT {
            planRestricted.forEach { body[$0] = nil }
            body["store"] = false
        }
        if config.isFast, config.offersFast { body["service_tier"] = "priority" }
        body["stream"] = true

        var result = URLRequest(url: try url(base: config.kind == .chatGPT ? ProviderKind.chatGPT.defaultBaseURL : config.baseURL, path: config.kind.path))
        result.httpMethod = "POST"
        result.timeoutInterval = 1800
        result.setValue("application/json", forHTTPHeaderField: "Content-Type")
        result.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        authorize(&result, config: config, secret: secret)
        result.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        return result
    }

    public static func authorize(_ request: inout URLRequest, config: ProviderConfig, secret: String) {
        if config.kind == .anthropic { request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
        guard !secret.isEmpty else { return }
        let custom = config.kind == .chatGPT ? "" : config.apiKeyHeader.trimmingCharacters(in: .whitespaces)
        if !custom.isEmpty { request.setValue(secret, forHTTPHeaderField: custom) }
        else if config.kind == .anthropic { request.setValue(secret, forHTTPHeaderField: "x-api-key") }
        else { request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization") }
    }

    private static func body(for request: ModelRequest, config: ProviderConfig) -> [String: Any] {
        let images = request.images.map { $0.jpeg.base64EncodedString() }
        let effort: String? = switch config.thinking {
        case .automatic: nil
        case .off: "none"
        default: config.thinking.rawValue
        }

        switch config.kind {
        case .responses, .chatGPT:
            var content: [[String: Any]] = [["type": "input_text", "text": request.text]]
            content += images.map { ["type": "input_image", "image_url": "data:image/jpeg;base64,\($0)", "detail": "high"] }
            var body: [String: Any] = [
                "model": config.model, "instructions": request.instructions, "store": false,
                "input": [["role": "user", "content": content] as [String: Any]],
            ]
            if let effort { body["reasoning"] = ["effort": effort] }
            return body

        case .chatCompletions:
            var content: [[String: Any]] = [["type": "text", "text": request.text]]
            // Only OpenAI's own service is sure to know "detail". Compatible servers may refuse the whole request over it.
            let isOpenAI = URL(string: config.baseURL)?.host() == "api.openai.com"
            content += images.map { image in
                var part = ["url": "data:image/jpeg;base64,\(image)"]
                if isOpenAI { part["detail"] = "high" }
                return ["type": "image_url", "image_url": part]
            }
            var body: [String: Any] = [
                "model": config.model,
                "messages": [["role": "system", "content": request.instructions], ["role": "user", "content": content]] as [[String: Any]],
            ]
            if let effort { body["reasoning_effort"] = effort }
            return body

        case .anthropic, .claudeCode:
            var content: [[String: Any]] = images.map {
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0]]
            }
            content.append(["type": "text", "text": request.text])
            var body: [String: Any] = [
                "model": config.model, "max_tokens": 16000,
                "system": [["type": "text", "text": request.instructions, "cache_control": ["type": "ephemeral"]] as [String: Any]],
                "messages": [["role": "user", "content": content] as [String: Any]],
            ]
            switch config.thinking {
            case .automatic: break
            case .off: body["thinking"] = ["type": "disabled"]
            default: body["output_config"] = ["effort": config.thinking.rawValue]
            }
            return body
        }
    }
}

/// Splits a byte stream into the `data:` payloads of server-sent events.
/// Every provider here puts one complete JSON value on each data line.
public struct SSEDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func feed(_ data: Data) -> [String] {
        buffer.append(data)
        var payloads: [String] = []
        while let end = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeSubrange(buffer.startIndex...end)
            if line.hasPrefix("data:") { payloads.append(line.dropFirst(5).trimmingCharacters(in: .whitespaces)) }
        }
        return payloads
    }

    /// Whatever is left once the connection has closed. Some servers leave out the last line break.
    public mutating func finish() -> [String] { buffer.isEmpty ? [] : feed(Data([0x0A])) }
}

public enum StreamUpdate: Sendable, Equatable {
    case text(String)
    case completed
}

public struct StreamDecoder: Sendable {
    public let kind: ProviderKind
    public init(kind: ProviderKind) { self.kind = kind }

    public func decode(_ payload: String) throws -> StreamUpdate? {
        if payload == "[DONE]" { return .completed }
        guard let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { return nil }
        let type = json["type"] as? String
        if type == "error" || (type == nil && json["error"] is [String: Any]) {
            throw Self.failure(json["error"] as? [String: Any] ?? json)
        }
        if type == nil, let message = json["error"] as? String { throw ProviderError(message) }

        switch kind {
        case .responses, .chatGPT:
            switch type {
            case "response.output_text.delta": return (json["delta"] as? String).map(StreamUpdate.text)
            case "response.completed": return .completed
            case "response.incomplete": throw Self.truncated
            case "response.failed":
                throw Self.failure((json["response"] as? [String: Any])?["error"] as? [String: Any] ?? [:])
            default: return nil
            }

        case .chatCompletions:
            guard let choice = (json["choices"] as? [[String: Any]])?.first else { return nil }
            if let text = Self.text(in: choice["delta"]), !text.isEmpty { return .text(text) }
            switch choice["finish_reason"] as? String {
            case "length": throw Self.truncated
            case "content_filter": throw ProviderError("The model declined this request.")
            case nil: return nil
            default: return .completed
            }

        case .anthropic, .claudeCode:
            let delta = json["delta"] as? [String: Any]
            switch type {
            case "content_block_delta": return (delta?["text"] as? String).map(StreamUpdate.text)
            case "message_delta":
                switch delta?["stop_reason"] as? String {
                case "max_tokens": throw Self.truncated
                case "refusal": throw ProviderError("The model declined this request.")
                default: return nil
                }
            case "message_stop": return .completed
            default: return nil
            }
        }
    }

    /// Compatible servers may put the last words and the end of the reply in the same message.
    func updates(_ payload: String) throws -> [StreamUpdate] {
        guard let update = try decode(payload) else { return [] }
        guard kind == .chatCompletions, case .text = update,
              let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              let reason = (json["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String, !reason.isEmpty else { return [update] }
        if reason == "length" { throw Self.truncated }
        return [update, .completed]
    }

    /// The content of a message, given either as text or as a list of parts.
    static func text(in message: Any?) -> String? {
        let content = (message as? [String: Any])?["content"]
        if let text = content as? String { return text }
        return (content as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
    }

    static let truncated = ProviderError("The model's reply was cut short.", isRetryable: true)

    private static func failure(_ error: [String: Any]) -> ProviderError {
        let code = error["code"] as? String ?? error["type"] as? String
        let retryable = ["overloaded_error", "api_error", "server_error"].contains(code)
        return ProviderError(error["message"] as? String ?? "The model stopped with an error.", code: code, isRetryable: retryable)
    }
}

/// Reads a whole reply and decides whether it ended properly.
public struct ReplyReader: Sendable {
    private let decoder: StreamDecoder
    private var events = SSEDecoder()
    /// The start of the reply, for servers that don't stream and for explaining what went wrong.
    private var opening = Data()
    private var hasText = false
    private var isComplete = false
    private var lastLine = ""

    public init(kind: ProviderKind) { decoder = StreamDecoder(kind: kind) }

    public mutating func feed(_ data: Data) throws -> [String] {
        if !hasText, opening.count < 1_000_000 { opening.append(data) }
        return try read(events.feed(data))
    }

    /// Text still waiting for a line break when the connection closed. Call before `finish`, which may throw.
    public mutating func flush() throws -> [String] { try read(events.finish()) }

    /// Call when the connection has closed without an error. Throws if the reply can't be trusted to be whole.
    public mutating func finish() throws -> [String] {
        var texts = try read(events.finish())
        if isComplete { return texts }
        if !hasText, let json = try? JSONSerialization.jsonObject(with: opening) as? [String: Any] {
            // The server ignored the request to stream and sent one ordinary reply.
            if json["error"] != nil || json["message"] is String { throw ProviderError.from(status: 200, body: opening) }
            if let choice = (json["choices"] as? [[String: Any]])?.first, let text = StreamDecoder.text(in: choice["message"]), !text.isEmpty {
                if choice["finish_reason"] as? String == "length" { throw StreamDecoder.truncated }
                texts.append(text)
                return texts
            }
        }
        if hasText {
            // Chat Completions servers don't all announce the end, and a dropped connection looks just the same. The last
            // line is trusted only if it can't be the start of a longer one: "click e1" may have been "click e12".
            let end = lastLine.trimmingCharacters(in: .whitespaces)
            if decoder.kind == .chatCompletions, end.isEmpty || end.hasSuffix("\"") || end.hasPrefix("```") { return texts }
            throw ProviderError.unannouncedEnd
        }
        let start = String(decoding: opening.prefix(200), as: UTF8.self).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        throw ProviderError(start.isEmpty ? "The provider sent an empty reply." : "The provider sent a reply that couldn't be read: \(start)")
    }

    private mutating func read(_ payloads: [String]) throws -> [String] {
        var texts: [String] = []
        for payload in payloads {
            for update in try decoder.updates(payload) {
                switch update {
                case .text(let text):
                    hasText = true
                    texts.append(text)
                    lastLine += text
                    if let end = lastLine.lastIndex(where: \.isNewline) { lastLine = String(lastLine[lastLine.index(after: end)...]) }
                case .completed: isComplete = true
                }
            }
        }
        return texts
    }
}

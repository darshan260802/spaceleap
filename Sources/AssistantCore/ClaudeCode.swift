import Foundation

/// How Spaceleap talks to Claude Code, the command line program the user installed and signed in to.
///
/// It only ever answers with text. Its own tools, plugins, hooks and settings are off, and every action is Spaceleap's.
public enum ClaudeCode {
    /// A model the user's own Claude Code offers.
    public struct Model: Sendable, Equatable, Identifiable {
        /// "opus" always means the newest Opus, "claude-opus-5-5" that version for good.
        public var id: String
        public var name: String
        /// Replaced by a newer one of its family.
        public var isEarlier = false
        /// The newest models always think a little.
        public var canSkipThinking = false
    }

    /// Shown until Claude Code has said what it offers.
    public static let usual = [Model(id: "opus", name: "Opus"), Model(id: "sonnet", name: "Sonnet"), Model(id: "haiku", name: "Haiku")]

    /// Asks what there is. Nothing goes to a model, so it costs nothing.
    public static let listing = (try? line(["type": "control_request", "request_id": "models", "request": ["subtype": "initialize"]])) ?? Data()

    /// The models in one line of its answer. Nil when the line is about something else.
    public static func models(in line: Data) -> [Model]? {
        guard let json = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], json["type"] as? String == "control_response",
              let answer = (json["response"] as? [String: Any])?["response"] as? [String: Any], let list = answer["models"] as? [[String: Any]] else { return nil }
        return list.compactMap { entry in
            // "Default" is one of the others under a second name.
            guard let id = entry["value"] as? String, id != "default", let name = entry["displayName"] as? String else { return nil }
            return Model(id: id, name: name, isEarlier: entry["overflow"] as? Bool == true, canSkipThinking: entry["supportsThinkingOff"] as? Bool == true)
        }
    }

    /// Judges whether words were meant for Spaceleap. Quick, and it was measured for this.
    public static let judge = "haiku"

    public static func arguments(model: String, thinking: Thinking, instructions: String) -> [String] {
        let effort = switch thinking {
        case .automatic, .off, .low: "low"
        case .medium: "medium"
        case .high: "high"
        }
        return ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                "--no-session-persistence", "--permission-mode", "dontAsk", "--permission-prompts", "none", "--tools", "", "--strict-mcp-config",
                "--safe-mode", "--disable-slash-commands", "--model", model, "--effort", effort, "--system-prompt", instructions]
    }

    /// Only what it needs to find the user's sign-in. An API key or another address in the surroundings would change who pays, so none is passed on.
    public static func environment(_ all: [String: String], thinking: Thinking = .automatic) -> [String: String] {
        var kept = all.filter { ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "SHELL"].contains($0.key) }
        kept["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        kept["DISABLE_AUTOUPDATER"] = "1"
        if thinking == .off { kept["MAX_THINKING_TOKENS"] = "0" }
        return kept
    }

    /// One line for its input.
    public static func message(_ text: String, images: [Data]) throws -> Data {
        var content: [[String: Any]] = images.map { ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0.base64EncodedString()]] }
        content.append(["type": "text", "text": text])
        return try line(["type": "user", "message": ["role": "user", "content": content] as [String: Any]])
    }

    public static func interrupt(_ id: Int) -> Data {
        (try? line(["type": "control_request", "request_id": "stop-\(id)", "request": ["subtype": "interrupt"]])) ?? Data()
    }

    private static func line(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) + Data([0x0A])
    }

    /// How much one conversation may hold before it starts afresh with a summary. Haiku costs more beyond 100,000.
    public static func room(for model: String) -> Int { model.contains("haiku") ? 90_000 : 150_000 }

    public struct Account: Sendable, Equatable {
        public var email: String
        public var plan: String
    }

    /// Reads `claude auth status`. Nil when signed out. Throws when requests would be paid for in another way than by a plan.
    public static func account(from status: Data) throws -> Account? {
        guard let json = (try? JSONSerialization.jsonObject(with: status)) as? [String: Any] else { throw ProviderError("Claude Code gave an answer that couldn't be read. Update it and try again.") }
        guard json["loggedIn"] as? Bool == true else { return nil }
        guard json["authMethod"] as? String == "claude.ai", json["apiProvider"] as? String ?? "firstParty" == "firstParty" else {
            throw ProviderError("Claude Code is set to use an API key or another service, which is billed separately. Sign in there with your Claude plan.")
        }
        return Account(email: json["email"] as? String ?? "Claude account", plan: (json["subscriptionType"] as? String ?? "").capitalized)
    }
}

/// Reads what Claude Code writes, one JSON object on each line.
public struct ClaudeReader: Sendable {
    public enum Event: Sendable, Equatable {
        case text(String)
        /// The reply is whole. Holds how much the conversation has grown to, in tokens.
        case finished(size: Int)
        /// The reply was stopped or went wrong. The conversation may go on.
        case failed(ProviderError)
        /// It started in a way that isn't allowed, so it must be closed.
        case refused(ProviderError)
    }

    private var buffer = Data()
    private var trouble: ProviderError?

    public init() {}

    public mutating func feed(_ data: Data) -> [Event] {
        buffer.append(data)
        var events: [Event] = []
        while let end = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<end])
            buffer.removeSubrange(buffer.startIndex...end)
            if let event = read(line) { events.append(event) }
        }
        // No line of a text reply comes near this.
        if buffer.count > 8_000_000 {
            buffer = Data()
            events.append(.refused(ProviderError("Claude Code sent something that couldn't be read.")))
        }
        return events
    }

    private mutating func read(_ line: Data) -> Event? {
        guard let json = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return nil }
        switch json["type"] as? String {
        case "system" where json["subtype"] as? String == "init":
            if let tools = json["tools"] as? [Any], !tools.isEmpty { return .refused(ProviderError("Claude Code started with tools of its own, so it wasn't used.")) }
            if let key = json["apiKeySource"] as? String, key != "none" { return .refused(ProviderError("Claude Code would use an API key instead of your plan, so it wasn't used.")) }
            return nil
        case "stream_event":
            guard let event = json["event"] as? [String: Any], let delta = event["delta"] as? [String: Any] else { return nil }
            if event["type"] as? String == "content_block_delta" { return (delta["text"] as? String).map(Event.text) }
            switch delta["stop_reason"] as? String {
            case "max_tokens": trouble = ProviderError("The model's reply was cut short.", isRetryable: true)
            case "refusal": trouble = ProviderError("The model declined this request.")
            default: break
            }
            return nil
        case "result":
            defer { trouble = nil }
            if let trouble { return .failed(trouble) }
            if json["is_error"] as? Bool == true || json["subtype"] as? String != "success" {
                let words = json["result"] as? String ?? (json["errors"] as? [String])?.first ?? ""
                return .failed(ProviderError(words.isEmpty ? "Claude Code stopped with an error." : String(words.prefix(300)), code: json["subtype"] as? String))
            }
            let usage = json["usage"] as? [String: Any] ?? [:]
            return .finished(size: ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"].reduce(0) { $0 + (usage[$1] as? Int ?? 0) })
        default: return nil
        }
    }
}

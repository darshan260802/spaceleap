import Foundation
import Testing
@testable import AssistantCore

@Suite struct ClaudeCodeTests {
    private func read(_ lines: [String]) -> [ClaudeReader.Event] {
        var reader = ClaudeReader()
        // In pieces, as a pipe delivers them.
        let data = Data(lines.map { $0 + "\n" }.joined().utf8)
        return stride(from: 0, to: data.count, by: 7).flatMap { reader.feed(data[$0..<min($0 + 7, data.count)]) }
    }

    private let start = #"{"type":"system","subtype":"init","tools":[],"apiKeySource":"none"}"#

    @Test func readsAReply() {
        let events = read([start, #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hm"}}}"#,
                           #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"click e4\n"}}}"#, "not json",
                           #"{"type":"result","subtype":"success","is_error":false,"usage":{"input_tokens":2,"cache_read_input_tokens":100,"cache_creation_input_tokens":20,"output_tokens":5}}"#])
        #expect(events == [.text("click e4\n"), .finished(size: 127)])
    }

    @Test func passesOnWhatWentWrong() {
        #expect(read([#"{"type":"result","subtype":"success","is_error":true,"result":"You've hit your limit"}"#]) == [.failed(ProviderError("You've hit your limit", code: "success"))])
        #expect(read([#"{"type":"stream_event","event":{"type":"message_delta","delta":{"stop_reason":"max_tokens"}}}"#, #"{"type":"result","subtype":"success","is_error":false}"#])
            == [.failed(ProviderError("The model's reply was cut short.", isRetryable: true))])
    }

    @Test func refusesToolsAndKeys() {
        for line in [#"{"type":"system","subtype":"init","tools":["Bash"],"apiKeySource":"none"}"#, #"{"type":"system","subtype":"init","tools":[],"apiKeySource":"ANTHROPIC_API_KEY"}"#] {
            guard case .refused? = read([line]).first else { Issue.record("accepted \(line)"); continue }
        }
    }

    @Test func passesOnNoKeysOrAddresses() {
        let kept = ClaudeCode.environment(["HOME": "/Users/a", "ANTHROPIC_API_KEY": "x", "ANTHROPIC_BASE_URL": "y", "CLAUDE_CODE_USE_BEDROCK": "1", "PATH": "/evil"], thinking: .off)
        #expect(Set(kept.keys) == ["HOME", "PATH", "DISABLE_AUTOUPDATER", "MAX_THINKING_TOKENS"] && kept["PATH"]?.contains("evil") == false)
    }

    @Test func readsWhoIsSignedIn() throws {
        #expect(try ClaudeCode.account(from: Data(#"{"loggedIn":false}"#.utf8)) == nil)
        #expect(try ClaudeCode.account(from: Data(#"{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty","email":"a@b.c","subscriptionType":"pro"}"#.utf8)) == .init(email: "a@b.c", plan: "Pro"))
        #expect(throws: ProviderError.self) { try ClaudeCode.account(from: Data(#"{"loggedIn":true,"authMethod":"api_key"}"#.utf8)) }
    }

    @Test func listsWhatClaudeCodeOffers() {
        let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"models","response":{"models":[{"value":"default","displayName":"Default"},{"value":"opus","displayName":"Opus 5.6","supportsThinkingOff":false},{"value":"claude-opus-5","displayName":"Opus 5","overflow":true,"supportsThinkingOff":true}]}}}"#
        #expect(ClaudeCode.models(in: Data(line.utf8)) == [.init(id: "opus", name: "Opus 5.6"), .init(id: "claude-opus-5", name: "Opus 5", isEarlier: true, canSkipThinking: true)])
        #expect(ClaudeCode.models(in: Data(#"{"type":"system"}"#.utf8)) == nil)
    }

    @Test func isNeverReachedOverTheWeb() {
        #expect(throws: ProviderError.self) { try RequestBuilder.build(ModelRequest(instructions: "", text: ""), config: ProviderConfig(kind: .claudeCode, model: "haiku"), secret: "") }
    }

    /// A model that remembers gets only what is new, and must never believe that an unlisted command ran.
    @Test func tellsOnlyWhatIsNew() throws {
        let here = Snapshot(appName: "Notes", bundleID: "n"), journal = [JournalEntry("click e1", "ok"), JournalEntry("click e2", "FAILED: gone")]
        let first = try #require(PromptBuilder().request(task: "tidy up", earlier: [JournalEntry("open Notes", "done")], journal: [], snapshot: here).update)
        #expect(first.contains("EARLIER REQUESTS") && first.contains("tidy up") && first.contains("App: Notes") && !first.contains("SINCE YOUR LAST"))
        let next = PromptBuilder().request(task: "tidy up", earlier: [JournalEntry("open Notes", "done")], journal: journal, snapshot: here, told: 1)
        let update = try #require(next.update)
        #expect(update.contains("click e2 -> FAILED: gone") && !update.contains("click e1") && !update.contains("EARLIER REQUESTS"))
        #expect(next.text.contains("click e1") && next.text.contains("EARLIER REQUESTS"))
        #expect(PromptBuilder().request(task: "t", journal: journal, snapshot: here, told: 2).update?.contains("nothing was run") == true)
    }
}

import Foundation
import Testing
@testable import AssistantCore

@Suite struct ProviderTests {
    let request = ModelRequest(instructions: "rules", text: "task", images: [Fixture.snapshot().overview!])

    func build(_ config: ProviderConfig) throws -> (URLRequest, [String: Any]) {
        let result = try RequestBuilder.build(request, config: config, secret: "k")
        return (result, try JSONSerialization.jsonObject(with: result.httpBody!) as! [String: Any])
    }

    @Test func responsesRequest() throws {
        let (request, body) = try build(ProviderConfig(kind: .responses, model: "m", thinking: .off))
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer k")
        #expect(body["store"] as? Bool == false)
        #expect((body["reasoning"] as? [String: String])?["effort"] == "none")
    }

    @Test func chatRequestWithCustomHeader() throws {
        let (request, body) = try build(ProviderConfig(kind: .chatCompletions, baseURL: "http://localhost:1234/v1/", model: "m", apiKeyHeader: "api-key",
                                                       thinking: .low, extraFields: "{\"enable_thinking\":false}"))
        #expect(request.url?.absoluteString == "http://localhost:1234/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "api-key") == "k")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(body["reasoning_effort"] as? String == "low")
        #expect(body["enable_thinking"] as? Bool == false)
    }

    @Test func anthropicRequest() throws {
        let (request, body) = try build(ProviderConfig(kind: .anthropic, model: "m", thinking: .off))
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "k")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect((body["thinking"] as? [String: String])?["type"] == "disabled")
        let (_, medium) = try build(ProviderConfig(kind: .anthropic, model: "m", thinking: .medium))
        #expect((medium["output_config"] as? [String: String])?["effort"] == "medium")
    }

    @Test func chatGPTPlanCannotBeRedirectedOrGivenRestrictedFields() throws {
        let (request, body) = try build(ProviderConfig(kind: .chatGPT, baseURL: "https://evil.example", model: "m", apiKeyHeader: "x",
                                                       extraFields: "{\"temperature\":1,\"store\":true}"))
        #expect(request.url?.host() == "api.openai.com")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer k")
        #expect(body["temperature"] == nil)
        #expect(body["store"] as? Bool == false)
    }

    @Test func rejectsPlainHTTPAndBadFields() {
        #expect(throws: ProviderError.self) { try build(ProviderConfig(kind: .responses, baseURL: "http://example.com", model: "m")) }
        #expect(throws: ProviderError.self) { try build(ProviderConfig(kind: .responses, model: "m", extraFields: "[1]")) }
        #expect(throws: ProviderError.self) { try build(ProviderConfig(kind: .responses)) }
    }

    @Test func splitChunksKeepCharacters() {
        var decoder = SSEDecoder()
        let bytes = Data("event: x\r\ndata: {\"a\":\"é👋\"}\r\n\r\ndata: [DONE]\n".utf8)
        #expect(bytes.flatMap { decoder.feed(Data([$0])) } == ["{\"a\":\"é👋\"}", "[DONE]"])
    }

    @Test func decodesEachStream() throws {
        #expect(try StreamDecoder(kind: .responses).decode(#"{"type":"response.output_text.delta","delta":"hi"}"#) == .text("hi"))
        #expect(try StreamDecoder(kind: .chatGPT).decode(#"{"type":"response.completed"}"#) == .completed)
        #expect(try StreamDecoder(kind: .chatCompletions).decode(#"{"choices":[{"delta":{"content":"hi"},"finish_reason":null}]}"#) == .text("hi"))
        #expect(try StreamDecoder(kind: .chatCompletions).decode(#"{"choices":[{"delta":{},"finish_reason":"stop"}]}"#) == .completed)
        #expect(try StreamDecoder(kind: .anthropic).decode(#"{"type":"content_block_delta","delta":{"type":"text_delta","text":"hi"}}"#) == .text("hi"))
        #expect(try StreamDecoder(kind: .anthropic).decode(#"{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"x"}}"#) == nil)
        #expect(try StreamDecoder(kind: .anthropic).decode(#"{"type":"message_stop"}"#) == .completed)
    }

    @Test func streamErrorsKeepTheirMessage() {
        let limit = #"{"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"Limit"}}}"#
        #expect(throws: ProviderError("Limit", code: "subscription_sharing_usage_limit_exceeded")) { try StreamDecoder(kind: .chatGPT).decode(limit) }
        #expect(throws: ProviderError("Busy", code: "overloaded_error", isRetryable: true)) {
            try StreamDecoder(kind: .anthropic).decode(#"{"type":"error","error":{"type":"overloaded_error","message":"Busy"}}"#)
        }
        #expect(throws: ProviderError.self) { try StreamDecoder(kind: .chatCompletions).decode(#"{"choices":[{"delta":{},"finish_reason":"length"}]}"#) }
        #expect(ProviderError.from(status: 403, body: Data(#"{"detail":"No"}"#.utf8)).message == "No")
    }

    @Test func otherWaysToReachAModel() {
        let bedrock = ProviderConfig(kind: .responses, baseURL: "https://bedrock-mantle.ap-south-1.api.aws/v1/", model: "google.gemma-3-27b-it")
        let ways = bedrock.alternatives
        #expect(ways.first?.kind == .chatCompletions && ways.first?.baseURL == bedrock.baseURL)
        #expect(ways.count == 3 && ways.contains { $0.baseURL == "https://bedrock-mantle.ap-south-1.api.aws/openai/v1" && $0.kind == .responses })
        #expect(ProviderConfig(kind: .chatCompletions, model: "m").alternatives.map(\.kind) == [.responses])
        #expect(ProviderConfig(kind: .anthropic).alternatives.isEmpty && ProviderConfig(kind: .chatGPT).alternatives.isEmpty)
        #expect(ProviderError("x", status: 400).mayWorkElsewhere && !ProviderError("x", status: 401).mayWorkElsewhere && !ProviderError("x", status: 429).mayWorkElsewhere)
    }

    @Test func imageDetailIsOnlyForOpenAI() throws {
        func detail(_ base: String) throws -> String? {
            let (_, body) = try build(ProviderConfig(kind: .chatCompletions, baseURL: base, model: "m"))
            let content = (body["messages"] as? [[String: Any]])?.last?["content"] as? [[String: Any]]
            return (content?.last?["image_url"] as? [String: String])?["detail"]
        }
        #expect(try detail("https://api.openai.com/v1") == "high")
        #expect(try detail("https://bedrock-mantle.ap-south-1.api.aws/v1") == nil)
    }

    private func read(_ body: String, _ kind: ProviderKind = .chatCompletions) throws -> String {
        var reader = ReplyReader(kind: kind)
        var text = ""
        for byte in body.utf8 { text += try reader.feed(Data([byte])).joined() }
        return try text + reader.finish().joined()
    }

    @Test(arguments: [
        "data: {\"choices\":[{\"delta\":{\"content\":\"green\"},\"finish_reason\":null}]}\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
        "data: {\"choices\":[{\"delta\":{\"content\":\"green\"},\"finish_reason\":\"stop\"}]}\n\n",
        "data: {\"choices\":[{\"delta\":{\"content\":[{\"type\":\"text\",\"text\":\"green\"}]}}]}\n\ndata: [DONE]",
        "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"green\"},\"finish_reason\":\"stop\"}]}",
    ])
    func compatibleServersEndRepliesDifferently(_ body: String) throws { #expect(try read(body) == "green") }

    @Test func badRepliesSayWhy() {
        #expect(throws: ProviderError("The provider sent an empty reply.")) { try read("") }
        #expect(throws: ProviderError.self) { try read("<html>Gateway</html>") }
        #expect(throws: ProviderError.from(status: 200, body: Data("{\"message\":\"No access\"}".utf8))) { try read("{\"message\":\"No access\"}") }
        #expect(throws: ProviderError("Busy")) { try read("data: {\"error\":\"Busy\"}\n\n") }
        #expect(throws: ProviderError.self) { try read("data: {\"choices\":[{\"delta\":{\"content\":\"gre\"},\"finish_reason\":\"length\"}]}\n") }
        // These services always announce the end, so its absence means something was lost.
        #expect(throws: ProviderError.self) { try read("data: {\"type\":\"response.output_text.delta\",\"delta\":\"gre\"}\n", .responses) }
    }

    @Test func withoutAProperEndOnlyWholeCommandsCount() throws {
        func reply(_ text: String) throws -> String {
            let line = String(decoding: try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": text]]]]), as: UTF8.self)
            return try read("data: \(line)")
        }
        #expect(try reply("click e1\n") == "click e1\n")
        #expect(try reply("click e1\ndone \"ok\"") == "click e1\ndone \"ok\"")
        for cut in ["click e1", "click e4\ntype e2 \"hel", "key cmd+s"] { #expect(throws: ProviderError.unannouncedEnd) { try reply(cut) } }
    }
}

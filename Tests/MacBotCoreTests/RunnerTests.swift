import CoreGraphics
import Foundation
import Testing
@testable import MacBotCore

private actor FakeDesktop: Desktop {
    var performed: [Command] = []
    var released = 0
    var current = Fixture.snapshot()
    var failing: Command?
    var onPerform: (@Sendable () async -> Void)?

    func set(snapshot: Snapshot) { current = snapshot }
    func set(failing command: Command) { failing = command }
    func set(onPerform action: @escaping @Sendable () async -> Void) { onPerform = action }

    func snapshot(closeUp: CGRect?) -> Snapshot { current }
    func refresh(_ snapshot: Snapshot, for command: Command) -> Snapshot { current }
    func perform(_ command: Command, in snapshot: Snapshot) async throws {
        if command == failing { throw CommandError("moved") }
        performed.append(command)
        await onPerform?()
    }
    func holds(_ kind: ExpectKind, _ text: String) -> Bool { text == "yes" }
    func releaseAll() { released += 1 }
}

/// Each inner list is one reply. "WAIT" pauses until `gate` opens, "CUT" breaks the connection.
private final class FakeModel: ModelClient, @unchecked Sendable {
    let lock = NSLock()
    var replies: [[String]]
    var requests: [ModelRequest] = []
    let gate = Gate()

    init(_ replies: [[String]]) { self.replies = replies }

    func stream(_ request: ModelRequest) -> AsyncThrowingStream<String, any Error> {
        let reply = lock.withLock {
            requests.append(request)
            return replies.isEmpty ? ["done \"out of replies\"\n"] : replies.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                for chunk in reply {
                    if chunk == "WAIT" { await self.gate.wait(); continue }
                    if chunk == "CUT" { continuation.finish(throwing: ProviderError("cut", isRetryable: true)); return }
                    continuation.yield(chunk)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private actor Gate {
    var isOpen = false
    func open() { isOpen = true }
    func wait() async { while !isOpen, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) } }
}

@Suite(.timeLimit(.minutes(1))) struct RunnerTests {
    private func runner(_ desktop: FakeDesktop, _ model: FakeModel, allow: Bool = true) -> TaskRunner {
        TaskRunner(desktop: desktop, model: model, prompt: PromptBuilder(), rules: RiskRules(),
                   hooks: RunnerHooks(event: { _ in }, confirm: { _ in allow }, ask: { _ in "blue" }), expectTimeout: .milliseconds(50))
    }

    @Test func actsBeforeTheReplyEndsAndKeepsOrder() async {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\n", "WAIT", "type e2 \"x\"\ndone \"ok\"\n"]])
        await desktop.set(onPerform: { await model.gate.open() })
        #expect(await runner(desktop, model).run("t") == .done("ok"))
        #expect(await desktop.performed == [.click(.click, .element("e1")), .type("x", into: "e2")])
        #expect(await desktop.released == 1)
    }

    @Test func deniedStepNeverRuns() async {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\nclick e3\nclick e2\n"], ["done \"stopped\"\n"]])
        #expect(await runner(desktop, model, allow: false).run("t") == .done("stopped"))
        #expect(await desktop.performed == [.click(.click, .element("e1"))])
        #expect(model.requests[1].text.contains("the user said no"))
    }

    @Test func riskyStepWaitsForTheFullReply() async {
        let desktop = FakeDesktop(), model = FakeModel([["click e3\n", "CUT"], ["done \"end\"\n"]])
        #expect(await runner(desktop, model).run("t") == .done("end"))
        #expect(await desktop.performed.isEmpty)
    }

    @Test func failureSkipsTheRest() async {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\nclick e2\n"], ["done \"end\"\n"]])
        await desktop.set(failing: .click(.click, .element("e1")))
        #expect(await runner(desktop, model).run("t") == .done("end"))
        #expect(await desktop.performed.isEmpty)
        #expect(model.requests[1].text.contains("FAILED: moved"))
    }

    @Test func cutOffLineNeverRuns() async {
        let desktop = FakeDesktop(), model = FakeModel([["type e2 \"a\"\nclick e1", "CUT"], ["done \"end\"\n"]])
        #expect(await runner(desktop, model).run("t") == .done("end"))
        #expect(await desktop.performed == [.type("a", into: "e2")])
    }

    @Test func unmetExpectationReplans() async {
        let desktop = FakeDesktop(), model = FakeModel([["expect text \"yes\"\nexpect window \"no\"\nclick e1\n"], ["done \"end\"\n"]])
        #expect(await runner(desktop, model).run("t") == .done("end"))
        #expect(await desktop.performed.isEmpty)
    }

    @Test func steeringReplansWithTheMessage() async {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\n", "click e2\n"], ["done \"end\"\n"]])
        let runner = runner(desktop, model)
        await desktop.set(onPerform: { await runner.steer("use the other one") })
        #expect(await runner.run("t") == .done("end"))
        #expect(await desktop.performed.count == 1)
        #expect(model.requests[1].text.contains("USER SAYS -> use the other one"))
    }

    @Test func pausingStopsActionsAndReadsTheScreenAgain() async throws {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\nclick e2\n"], ["done \"end\"\n"]])
        let runner = runner(desktop, model)
        await desktop.set(onPerform: { await runner.pause("user") })
        let run = Task { await runner.run("t") }
        try await Task.sleep(for: .milliseconds(150))
        #expect(await desktop.performed.count == 1)
        await runner.resume("user")
        #expect(await run.value == .done("end"))
        #expect(await desktop.performed.count == 1)
    }

    @Test func stopReleasesEverything() async throws {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\n", "WAIT", "click e2\n"]])
        let runner = runner(desktop, model)
        let run = Task { await runner.run("t") }
        try await Task.sleep(for: .milliseconds(50))
        run.cancel()
        #expect(await run.value == .stopped)
        #expect(await desktop.released == 1)
        #expect(await desktop.performed.count == 1)
    }

    @Test func surpriseAppIsNotTypedInto() async {
        let desktop = FakeDesktop(), model = FakeModel([["type \"a\"\ntype \"b\"\n"], ["done \"end\"\n"]])
        await desktop.set(onPerform: {
            var other = Fixture.snapshot()
            other.bundleID = "com.example.other"
            await desktop.set(snapshot: other)
        })
        #expect(await runner(desktop, model).run("t") == .done("end"))
        #expect(await desktop.performed.count == 1)
    }

    @Test func givesUpWhenNothingWorks() async {
        let desktop = FakeDesktop(), model = FakeModel(Array(repeating: ["I will help you!\n"], count: 6))
        guard case .failed = await runner(desktop, model).run("t") else { Issue.record("expected failure"); return }
        #expect(model.requests.count == 4)
    }

    @Test func answersReachTheModel() async {
        let desktop = FakeDesktop(), model = FakeModel([["ask \"Which colour?\"\n"], ["done \"end\"\n"]])
        #expect(await runner(desktop, model).run("t") == .done("end"))
        #expect(model.requests[1].text.contains("USER SAYS: blue"))
    }

    @Test func steeringInterruptsAModelThatIsStillThinking() async throws {
        let desktop = FakeDesktop(), model = FakeModel([["WAIT", "click e1\n"], ["done \"end\"\n"]])
        let runner = runner(desktop, model)
        let run = Task { await runner.run("t") }
        try await Task.sleep(for: .milliseconds(40))
        await runner.steer("something else")
        #expect(await run.value == .done("end"))
        #expect(await desktop.performed.isEmpty)
        #expect(model.requests.count == 2)
    }

    @Test func holdingWaitsButKeepsThePlan() async throws {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\nclick e2\ndone \"end\"\n"]])
        let runner = runner(desktop, model)
        await desktop.set(onPerform: { await runner.hold("speaking") })
        let run = Task { await runner.run("t") }
        try await Task.sleep(for: .milliseconds(80))
        #expect(await desktop.performed.count == 1)
        await desktop.set(onPerform: {})
        await runner.release("speaking")
        #expect(await run.value == .done("end"))
        #expect(await desktop.performed.count == 2)
        #expect(model.requests.count == 1)
    }
}

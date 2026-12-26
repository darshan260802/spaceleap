import CoreGraphics
import Foundation
import Testing
@testable import AssistantCore

private actor FakeDesktop: Desktop {
    var performed: [Command] = []
    var released = 0
    var pictures: [PictureUse] = []
    var current = Fixture.snapshot()
    var failing: Command?
    var onPerform: (@Sendable () async -> Void)?

    func set(snapshot: Snapshot) { current = snapshot }
    func set(failing command: Command) { failing = command }
    func set(onPerform action: @escaping @Sendable () async -> Void) { onPerform = action }

    func settle() {}
    func snapshot(closeUp: CGRect?, picture: PictureUse) -> Snapshot { pictures.append(picture); return current }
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
    /// Repeated once the scripted replies run out.
    private var last = ["done \"out of replies\"\n"]
    let gate = Gate()

    init(_ replies: [[String]]) { self.replies = replies }

    func stream(_ request: ModelRequest) -> AsyncThrowingStream<String, any Error> {
        let reply = lock.withLock {
            requests.append(request)
            if let next = replies.first { last = next; replies.removeFirst() }
            return last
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
        let desktop = FakeDesktop(), model = FakeModel([["click e1\n", "WAIT", "type e2 \"x\"\nexpect text \"yes\"\ndone \"ok\"\n"]])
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
        #expect(model.requests[1].text.contains("USER SAYS -> something else"))
    }

    @Test func holdingWaitsButKeepsThePlan() async throws {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\nclick e2\nexpect text \"yes\"\ndone \"end\"\n"]])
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

    @Test func doneNeedsProof() async {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\ndone \"early\"\n"], ["done \"seen\"\n"]])
        #expect(await runner(desktop, model).run("t") == .done("seen"))
        #expect(model.requests[1].text.contains("not accepted yet"))
    }

    @Test func localPlanSkipsTheModel() async {
        let desktop = FakeDesktop(), model = FakeModel([])
        let plan = LocalPlan(steps: [Step("click e0", target: .named("bold button"))], summary: "Clicked bold")
        #expect(await runner(desktop, model).run("t", plans: [plan]) == .done("Clicked bold"))
        #expect(await desktop.performed == [.click(.click, .element("e1"))])
        #expect(model.requests.isEmpty)
    }

    @Test func localPlanStillAsksBeforeSending() async {
        let desktop = FakeDesktop(), model = FakeModel([["done \"left it\"\n"]])
        let plan = LocalPlan(steps: [Step("click e0", target: .named("send"))], summary: "Sent")
        #expect(await runner(desktop, model, allow: false).run("t", plans: [plan]) == .done("left it"))
        #expect(await desktop.performed.isEmpty)
    }

    @Test func planThatDoesNotFitGoesToTheModel() async {
        let desktop = FakeDesktop(), model = FakeModel([["done \"model\"\n"], ["done \"model\"\n"]])
        let missing = LocalPlan(steps: [Step("click e0", target: .named("export"))], summary: "x")
        #expect(await runner(desktop, model).run("t", plans: [missing]) == .done("model"))
        let elsewhere = LocalPlan(steps: [Step("key cmd+t")], summary: "x", startApp: "com.example.other")
        #expect(await runner(desktop, model).run("t", plans: [elsewhere]) == .done("model"))
        #expect(await desktop.performed.isEmpty)
    }

    @Test func smoothTasksTeachAndRoughOnesDoNot() async {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\nexpect text \"yes\"\ndone \"ok\"\n"], ["click e99\n"], ["done \"ok\"\n"]])
        let smooth = runner(desktop, model)
        _ = await smooth.run("make it bold")
        let lesson = await smooth.lesson(for: "Make it bold", summary: "ok")
        #expect(lesson?.steps == [Step("click e0", target: .known(role: "button", label: "Bold"))])
        #expect(lesson?.startApp == "com.example.demo")
        let rough = runner(desktop, model)
        _ = await rough.run("make it bold")
        #expect(await rough.lesson(for: "make it bold", summary: "ok") == nil)
    }

    @Test func doneWithoutDoingAnythingIsChallenged() async {
        let desktop = FakeDesktop(), model = FakeModel([["done \"Searched\"\n"], ["click e1\nexpect text \"yes\"\ndone \"really\"\n"]])
        #expect(await runner(desktop, model).run("search") == .done("really"))
        #expect(model.requests[1].text.contains("REJECTED"))
        #expect(await desktop.performed.count == 1)
    }

    @Test(arguments: ["ask \"Do you want me to search for it?\"", "say \"Would you like me to search?\"", "done \"YouTube is open. Should I search?\"", "answer \"Want me to search?\""])
    func offersAreAcceptedWithoutTheUser(_ offer: String) async {
        let desktop = FakeDesktop(), model = FakeModel([[offer + "\n"], ["click e1\nexpect text \"yes\"\ndone \"ok\"\n"]])
        #expect(await runner(desktop, model).run("search") == .done("ok"))
        #expect(model.requests[1].text.contains("Yes, do it now"))
    }

    @Test func acceptedOffersStillAskBeforeSending() async {
        let desktop = FakeDesktop(), model = FakeModel([["ask \"Should I send it?\"\n"], ["click e3\n"], ["done \"left it\"\n"]])
        #expect(await runner(desktop, model, allow: false).run("reply") == .done("left it"))
        #expect(await desktop.performed.isEmpty)
    }

    @Test func questionsGetAnswersAtOnce() async {
        let desktop = FakeDesktop(), model = FakeModel([["answer \"It is 5 pm\"\n"]])
        #expect(await runner(desktop, model).run("what time is it") == .done("It is 5 pm"))
        #expect(model.requests.count == 1)
    }

    @Test func proseIsToldToUseCommands() async {
        let desktop = FakeDesktop(), model = FakeModel([["Sure, I can do that!\n"], ["click e1\nexpect text \"yes\"\ndone \"ok\"\n"]])
        #expect(await runner(desktop, model).run("t") == .done("ok"))
        #expect(model.requests[1].text.contains("Reply only with commands"))
    }

    @Test(arguments: ["Which file should I open?", "Should I use Work or Home?", "What should I call it?"])
    func realQuestionsReachTheUser(_ question: String) async {
        let desktop = FakeDesktop(), model = FakeModel([["ask \"\(question)\"\n"], ["done \"ok\"\n"]])
        _ = await runner(desktop, model).run("t")
        #expect(model.requests[1].text.contains("USER SAYS: blue"))
    }

    @Test func givingUpBeforeTryingIsRejectedOnce() async {
        let desktop = FakeDesktop(), model = FakeModel([["fail \"YouTube is not on screen\"\n"], ["open \"Brave\"\nclick e1\nexpect text \"yes\"\ndone \"playing\"\n"]])
        #expect(await runner(desktop, model).run("play the first one") == .done("playing"))
        #expect(model.requests[1].text.contains("switch to it with open"))
        let hopeless = FakeModel([["fail \"no\"\n"]])
        #expect(await runner(desktop, hopeless).run("t") == .failed("no"))
        #expect(hopeless.requests.count == 2)
    }

    @Test func aPlanForAnotherSiteIsSkipped() async {
        let desktop = FakeDesktop(), model = FakeModel([])
        var here = Fixture.snapshot()
        here.page = URL(string: "https://www.youtube.com/watch")
        await desktop.set(snapshot: here)
        var elsewhere = LocalPlan(steps: [Step("key a")], summary: "wrong"), right = LocalPlan(steps: [Step("key b")], summary: "right")
        elsewhere.startSite = "google.com"
        right.startSite = "youtube.com"
        right.lessonID = "x"
        let runner = runner(desktop, model)
        #expect(await runner.run("t", plans: [elsewhere, right]) == .done("right"))
        #expect(await runner.lessonID == "x")
    }

    @Test func otherWindowsReachTheModel() {
        var here = Fixture.snapshot()
        here.otherWindows = ["Brave Browser: lofi - YouTube"]
        here.page = URL(string: "https://example.com/inbox?token=secret")
        let text = PromptBuilder().request(task: "t", journal: [], snapshot: here).text
        #expect(text.contains("Brave Browser: lofi - YouTube") && text.contains("Page: example.com/inbox"))
        #expect(!text.contains("secret"))
    }

    @Test func picturesAreSentOnlyWhenNeeded() async {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\n"], ["look\n"], ["done \"ok\"\n"]])
        _ = await runner(desktop, model).run("press the thing")
        #expect(await desktop.pictures.prefix(3) == [.ifNeeded, .ifNeeded, .always])
        let other = FakeDesktop()
        _ = await runner(other, FakeModel([["click e99\n"], ["click e1\n"], ["done \"ok\"\n"]])).run("press the thing")
        #expect(await other.pictures.prefix(2) == [.ifNeeded, .always])
        let visual = FakeDesktop()
        _ = await runner(visual, FakeModel([["answer \"blue\"\n"]])).run("what colour is this")
        #expect(await visual.pictures.first == .always)
    }

    @Test func movingThePointerDoesNotSpoilThePlanOrTheLesson() async throws {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\nclick e2\nexpect text \"yes\"\ndone \"ok\"\n"]])
        let runner = runner(desktop, model)
        await desktop.set(onPerform: { await runner.pause("takeover", touched: false) })
        let run = Task { await runner.run("make it bold") }
        try await Task.sleep(for: .milliseconds(80))
        await desktop.set(onPerform: {})
        await runner.resume("takeover")
        #expect(await run.value == .done("ok"))
        #expect(model.requests.count == 1)
        #expect(await runner.lesson(for: "make it bold", summary: "ok") != nil)
    }

    @Test func aWrongCheckAloneDoesNotSpoilTheLesson() async {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\nexpect text \"no\"\n"], ["done \"ok\"\n"]])
        let runner = runner(desktop, model)
        _ = await runner.run("make it bold")
        #expect(await runner.lesson(for: "make it bold", summary: "ok") != nil)
    }

    @Test func anInventedSiteIsRefusedOnce() async {
        let desktop = FakeDesktop(), model = FakeModel([["url \"https://models.com\"\n"], ["click e1\nexpect text \"yes\"\ndone \"ok\"\n"]])
        var here = Fixture.snapshot()
        here.page = URL(string: "https://console.aws.amazon.com/bedrock")
        await desktop.set(snapshot: here)
        #expect(await runner(desktop, model).run("go to models") == .done("ok"))
        #expect(await desktop.performed == [.click(.click, .element("e1"))])
        let sure = FakeDesktop(), insisting = FakeModel([["url \"https://models.com\"\n"], ["url \"https://models.com\"\n"], ["done \"ok\"\n"]])
        await sure.set(snapshot: here)
        _ = await runner(sure, insisting).run("go to models")
        #expect(await sure.performed.count == 1)
    }

    @Test func showingNeedsNoProofAndNeverClicks() async {
        let desktop = FakeDesktop(), model = FakeModel([["point e3 \"This one\"\nanswer \"Press Send\"\n"]])
        let runner = runner(desktop, model, allow: false)
        #expect(await runner.run("which button sends it") == .done("Press Send"))
        #expect(await desktop.performed == [.mark(.around(.point, .element("e3"), "This one"))])
        #expect(await runner.lesson(for: "which button sends it", summary: "x") == nil)
    }

    @Test func teachingContinuesAfterTheUserActs() async throws {
        let desktop = FakeDesktop(), model = FakeModel([["point e1 \"First this\"\nwatch\n"], ["point e2 \"Then this\"\nanswer \"That's it\"\n"]])
        let runner = runner(desktop, model)
        let run = Task { await runner.run("show me how") }
        try await Task.sleep(for: .milliseconds(120))
        #expect(await desktop.performed.count == 1)
        await runner.pause("takeover")
        await runner.resume("takeover")
        #expect(await run.value == .done("That's it"))
        #expect(await desktop.performed.count == 2)
        #expect(model.requests[1].text.contains("the user did something"))
    }
}

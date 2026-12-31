import CoreGraphics
import Foundation
import Testing
@testable import AssistantCore

private actor FakeDesktop: Desktop {
    var performed: [Command] = []
    var released = 0
    var pictures: [PictureUse] = []
    var wides: [Bool] = []
    var closeUps: [CGRect?] = []
    var current = Fixture.snapshot()
    var failing: Command?
    /// Found in close-ups only.
    var spots: [ScreenElement] = []
    func set(spots: [ScreenElement]) { self.spots = spots }
    var onPerform: (@Sendable () async -> Void)?

    func set(snapshot: Snapshot) { current = snapshot }
    func set(failing command: Command) { failing = command }
    func set(onPerform action: @escaping @Sendable () async -> Void) { onPerform = action }

    func settle() {}
    func snapshot(closeUp: CGRect?, picture: PictureUse, wide: Bool) -> Snapshot {
        pictures.append(picture)
        wides.append(wide)
        closeUps.append(closeUp)
        var now = current
        if picture == .none { now.overview = nil }
        if closeUp != nil { now.elements += spots }
        if let closeUp { now.details = [ScreenImage(jpeg: .init([1]), pixelSize: CGSize(width: closeUp.width * 2, height: closeUp.height * 2), region: closeUp)] }
        return now
    }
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

/// Waits for something to have happened, however busy the Mac is, and then a moment for anything that shouldn't.
private func until(_ isTrue: @Sendable () async -> Bool) async throws {
    for _ in 0..<5000 {
        if await isTrue() { break }
        try await Task.sleep(for: .milliseconds(2))
    }
    try await Task.sleep(for: .milliseconds(60))
}

@Suite(.timeLimit(.minutes(1))) struct RunnerTests {
    private func runner(_ desktop: FakeDesktop, _ model: FakeModel, allow: Bool = true) -> TaskRunner {
        TaskRunner(desktop: desktop, model: model, prompt: PromptBuilder(), rules: RiskRules(),
                   hooks: RunnerHooks(event: { _ in }, confirm: { _ in allow }, ask: { _ in "blue" }), drawer: { DrawingProgram.evaluate($0) }, expectTimeout: .milliseconds(50))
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

    /// What the model says while it works, also in answer to the user, is passed on to be read aloud before the task ends.
    @Test func updatesDuringATaskArePassedOn() async {
        actor Heard { var notes: [String] = []; func add(_ event: RunnerEvent) { if case .note(let text) = event { notes.append(text) } } }
        let heard = Heard(), desktop = FakeDesktop()
        let model = FakeModel([["say \"Looking for flights\"\nclick e1\n", "WAIT"], ["say \"Sure, Friday instead\"\nclick e2\nexpect text \"yes\"\ndone \"end\"\n"]])
        let runner = TaskRunner(desktop: desktop, model: model, prompt: PromptBuilder(isSpoken: true), rules: RiskRules(),
                                hooks: RunnerHooks(event: { await heard.add($0) }, confirm: { _ in true }, ask: { _ in nil }), drawer: { DrawingProgram.evaluate($0) }, expectTimeout: .milliseconds(50))
        await desktop.set(onPerform: { if await runner.guidance.isEmpty { await runner.steer("make it Friday") } })
        #expect(await runner.run("book a flight") == .done("end"))
        #expect(await heard.notes == ["Looking for flights", "Sure, Friday instead"])
    }

    /// Every turn is a new question to the model. It didn't see that it had already answered the user, so it answered again, turn after turn.
    @Test func whatWasToldIsNotToldAgainInLaterTurns() async {
        actor Heard { var notes: [String] = []; func add(_ event: RunnerEvent) { if case .note(let text) = event { notes.append(text) } } }
        let heard = Heard(), desktop = FakeDesktop()
        let model = FakeModel([["click e1\n", "WAIT"], ["say \"Sure, I'll look for Friday instead!\"\nclick e2\n"], ["say \"Sure, I'll look for Friday instead.\"\nclick e1\n"],
                               ["say \"Sure! I'll look for Friday instead\"\nclick e2\n"], ["say \"Found one at nine.\"\nexpect text \"yes\"\ndone \"end\"\n"]])
        let runner = TaskRunner(desktop: desktop, model: model, prompt: PromptBuilder(isSpoken: true), rules: RiskRules(),
                                hooks: RunnerHooks(event: { await heard.add($0) }, confirm: { _ in true }, ask: { _ in nil }), drawer: { DrawingProgram.evaluate($0) }, expectTimeout: .milliseconds(50))
        await desktop.set(onPerform: { if await runner.guidance.isEmpty { await runner.steer("make it Friday") } })
        #expect(await runner.run("book a flight") == .done("end"))
        #expect(await heard.notes == ["Sure, I'll look for Friday instead!", "Found one at nine."])
        // The cause: the model has to see it.
        #expect(!model.requests[1].text.contains("YOU SAID ALOUD") && model.requests[2].text.contains("YOU SAID ALOUD -> Sure, I'll look for Friday instead!"))
    }

    /// The click works every time and what it should lead to never comes. That counted as progress, so it went on for sixty turns.
    @Test func theSameFailingStepsDoNotGoOnForEver() async {
        let desktop = FakeDesktop(), model = FakeModel([["say \"Opening it now.\"\nclick e1\nexpect text \"no\"\ndone \"end\"\n"]])
        guard case .failed(let words) = await runner(desktop, model).run("t") else { Issue.record("It should have given up"); return }
        #expect(model.requests.count == 3 && words.contains("same"))
        // It is told once, and may still find another way.
        #expect(!model.requests[1].text.contains("GOING IN CIRCLES") && model.requests[2].text.contains("GOING IN CIRCLES"))
    }

    /// Four clicks while the model was answering ended a task, as if it had found no way.
    @Test func theUsersClicksAreNotAFailure() async {
        actor Count { var left = 5; func next() -> Bool { left -= 1; return left >= 0 } }
        let count = Count(), desktop = FakeDesktop(), model = FakeModel([["say \"On it.\"\nclick e1\nexpect text \"yes\"\ndone \"end\"\n"]]), box = Box()
        let runner = TaskRunner(desktop: desktop, model: model, prompt: PromptBuilder(), rules: RiskRules(),
                                hooks: RunnerHooks(event: { event in
                                    guard case .thinking = event, await count.next() else { return }
                                    await box.runner?.pause("click"); await box.runner?.resume("click")
                                }, confirm: { _ in true }, ask: { _ in nil }), drawer: { DrawingProgram.evaluate($0) }, expectTimeout: .milliseconds(50))
        await box.set(runner)
        #expect(await runner.run("t") == .done("end"))
        #expect(model.requests.count == 6)
    }

    private actor Box { var runner: TaskRunner?; func set(_ new: TaskRunner) { runner = new } }

    @Test func anotherWayAfterTheWarningIsFine() async {
        let same = ["click e1\nexpect text \"no\"\n"]
        let desktop = FakeDesktop(), model = FakeModel([same, same, ["click e2\nexpect text \"yes\"\ndone \"end\"\n"]])
        #expect(await runner(desktop, model).run("t") == .done("end"))
    }

    /// Asked to say it again, it may.
    @Test func afterTheUserSpeaksTheSameMayBeSaidAgain() async {
        actor Heard { var notes = 0; func add(_ event: RunnerEvent) { if case .note = event { notes += 1 } } }
        let heard = Heard(), desktop = FakeDesktop(), model = FakeModel([["say \"It is nine.\"\nclick e1\n", "WAIT"], ["say \"It is nine.\"\nexpect text \"yes\"\ndone \"end\"\n"]])
        let runner = TaskRunner(desktop: desktop, model: model, prompt: PromptBuilder(isSpoken: true), rules: RiskRules(),
                                hooks: RunnerHooks(event: { await heard.add($0) }, confirm: { _ in true }, ask: { _ in nil }), drawer: { DrawingProgram.evaluate($0) }, expectTimeout: .milliseconds(50))
        await desktop.set(onPerform: { if await runner.guidance.isEmpty { await runner.steer("say that again") } })
        #expect(await runner.run("what time is it") == .done("end"))
        #expect(await heard.notes == 2)
    }

    @Test func pausingStopsActionsAndReadsTheScreenAgain() async throws {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\nclick e2\n"], ["done \"end\"\n"]])
        let runner = runner(desktop, model)
        await desktop.set(onPerform: { await runner.pause("user") })
        let run = Task { await runner.run("t") }
        try await until { await desktop.performed.count >= 1 }
        #expect(await desktop.performed.count == 1)
        await runner.resume("user")
        #expect(await run.value == .done("end"))
        #expect(await desktop.performed.count == 1)
    }

    @Test func stopReleasesEverything() async throws {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\n", "WAIT", "click e2\n"]])
        let runner = runner(desktop, model)
        let run = Task { await runner.run("t") }
        try await until { await desktop.performed.count >= 1 }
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
        try await until { !model.requests.isEmpty }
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
        try await until { await desktop.performed.count >= 1 }
        #expect(await desktop.performed.count == 1)
        await desktop.set(onPerform: {})
        await runner.release("speaking")
        #expect(await run.value == .done("end"))
        #expect(await desktop.performed.count == 2)
        #expect(model.requests.count == 1)
    }

    @Test func thinkingStartsWhileActingWaits() async throws {
        let desktop = FakeDesktop(), model = FakeModel([["click e1\nexpect text \"yes\"\ndone \"end\"\n"]])
        let runner = runner(desktop, model)
        await runner.hold("pause")
        let run = Task { await runner.run("t") }
        try await until { model.lock.withLock { model.requests.count } == 1 }
        #expect(await desktop.performed.isEmpty)
        await runner.release("pause")
        #expect(await run.value == .done("end"))
        #expect(await desktop.performed.count == 1)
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

    @Test func leavesPeopleTalkingAlone() async {
        func run(_ replies: [[String]], isHeard: Bool) async -> (Outcome, FakeModel) {
            let model = FakeModel(replies)
            let runner = TaskRunner(desktop: FakeDesktop(), model: model, prompt: PromptBuilder(isHeard: isHeard), rules: RiskRules(),
                                    hooks: RunnerHooks(event: { _ in }, confirm: { _ in true }, ask: { _ in nil }), drawer: { _ in throw CommandError("no") })
            return (await runner.run("the blue one looks nice"), model)
        }
        let overheard = await run([["ignore\n"]], isHeard: true)
        #expect(overheard.0 == .overheard && overheard.1.requests[0].text.contains("TASK (heard by the microphone)"))
        // Typed, or said with the key held: it was asked, so it can't be waved away.
        let asked = await run([["ignore\n"], ["answer \"yes\"\n"]], isHeard: false)
        #expect(asked.0 == .done("yes") && asked.1.requests[1].text.contains("REJECTED"))
        // Not once it has begun.
        #expect(await run([["click e1\n", "ignore\n"], ["answer \"yes\"\n"]], isHeard: true).0 == .done("yes"))
    }

    @Test func changesItsOwnSettingsAndAsksBeforeLooseningOne() async {
        actor Done { var all: [OwnAction] = []; var asked = 0; func add(_ a: OwnAction) { all.append(a) }; func ask() -> Bool { asked += 1; return false } }
        let done = Done(), model = FakeModel([["set opening push-to-talk\n", "set approve-by-voice on\n"], ["done \"ok\"\n"]])
        let own = OwnSettings(settings: [.init("opening", "Opening", "listen", ["listen", "push-to-talk"]), .init("approve-by-voice", "Approve steps by voice", "off", ["on", "off"], guarded: ["on"])])
        var hooks = RunnerHooks(event: { _ in }, confirm: { _ in await done.ask() }, ask: { _ in nil })
        hooks.own = { await done.add($0); return nil }
        let desktop = FakeDesktop()
        let runner = TaskRunner(desktop: desktop, model: model, prompt: PromptBuilder(own: own), rules: RiskRules(), hooks: hooks, drawer: { _ in throw CommandError("no") })
        #expect(await runner.run("only listen when I hold the key, and let me approve things by talking") == .done("ok"))
        #expect(await done.all == [.set("opening", "push-to-talk")])
        #expect(await done.asked == 1)
        #expect(await desktop.performed.isEmpty)
    }

    private actor Kept {
        var actions: [MemoryAction] = [], details: [PersonalDetail] = [], questions: [String] = []
        func add(_ action: MemoryAction) { actions.append(action) }
        func ask(_ question: String, _ new: [PersonalDetail], _ answer: Bool) -> Bool {
            questions.append(question)
            if answer { details += new }
            return answer
        }
    }

    private func remembering(_ model: FakeModel, _ kept: Kept, on desktop: FakeDesktop = FakeDesktop(), saves: Bool = true) -> TaskRunner {
        var hooks = RunnerHooks(event: { _ in }, confirm: { _ in true }, ask: { _ in "Asha, asha@example.com" })
        hooks.memory = { await kept.add($0); return nil }
        hooks.save = { await kept.ask($0, $1, saves) }
        hooks.recall = { await kept.details }
        return TaskRunner(desktop: desktop, model: model, prompt: PromptBuilder(notes: Notes()), rules: RiskRules(), hooks: hooks, drawer: { _ in throw CommandError("no") }, expectTimeout: .milliseconds(50))
    }

    /// The first task that needs personal details asks for them, then whether to keep them. The next one looks them up.
    @Test func asksBeforeKeepingPersonalDetailsAndUsesThemLater() async {
        let kept = Kept(), first = FakeModel([["ask \"What is your name and email?\"\n"], ["click e1\n", "save \"name\" \"Asha\" \"email\" \"asha@example.com\"\nexpect text \"yes\"\ndone \"Booked\"\n"]])
        #expect(await remembering(first, kept).run("book a flight") == .done("Booked"))
        #expect(await kept.questions == ["Should I save your name and email for next time?"])
        #expect(await kept.details.map(\.value) == ["Asha", "asha@example.com"])

        let second = FakeModel([["recall\n"], ["click e1\nexpect text \"yes\"\ndone \"Booked\"\n"]])
        #expect(await remembering(second, kept).run("book another flight") == .done("Booked"))
        #expect(second.requests[1].text.contains("recall -> name: Asha; email: asha@example.com"))
    }

    @Test func aNoIsKeptToForTheWholeTask() async {
        let kept = Kept(), model = FakeModel([["click e1\nsave \"email\" \"a@b.com\"\nsave \"email\" \"a@b.com\"\nexpect text \"yes\"\ndone \"ok\"\n"]])
        #expect(await remembering(model, kept, saves: false).run("sign me up") == .done("ok"))
        #expect(await kept.questions.count == 1)
        #expect(await kept.details.isEmpty)
    }

    /// Being corrected used to be the reason for not learning a task.
    @Test func whatTheUserTeachesIsKept() async {
        let kept = Kept(), desktop = FakeDesktop()
        let model = FakeModel([["click e1\n", "WAIT"], ["click e1\nexpect text \"yes\"\nlearn \"export the report\" \"open File; choose Export\"\ndone \"ok\"\n"]])
        let runner = remembering(model, kept, on: desktop)
        await desktop.set(onPerform: { if await runner.guidance.isEmpty { await runner.steer("click on Export instead") } })
        #expect(await runner.run("export the report") == .done("ok"))
        #expect(await kept.actions == [.learn("export the report", steps: ["open File", " choose Export"])])
        #expect(await runner.hasLearned)
        #expect(await runner.guidance == ["click on Export instead"])
    }

    /// Simple requests never touch the memory. The others get what fits, and can look for more.
    @Test func theMemoryIsOnlyReadWhenTheModelIsNeeded() async {
        actor Asked { var tasks: [String] = []; func add(_ task: String) { tasks.append(task) } }
        let asked = Asked(), model = FakeModel([["recall \"seats\"\n"], ["click e1\nexpect text \"yes\"\ndone \"ok\"\n"]])
        var hooks = RunnerHooks(event: { _ in }, confirm: { _ in true }, ask: { _ in nil })
        hooks.notes = { await asked.add($0); return Notes(facts: ["Likes tea"]) }
        hooks.search = { _ in Notes(facts: ["Prefers window seats"]) }
        func make() -> TaskRunner { TaskRunner(desktop: FakeDesktop(), model: model, prompt: PromptBuilder(notes: Notes()), rules: RiskRules(), hooks: hooks, drawer: { _ in throw CommandError("no") }, expectTimeout: .milliseconds(50)) }
        _ = await make().run("scroll down", plans: [LocalPlan(steps: [Step("scroll down 12")], summary: "ok")])
        #expect(await asked.tasks.isEmpty && model.requests.isEmpty)
        #expect(await make().run("book it") == .done("ok"))
        #expect(await asked.tasks == ["book it"])
        #expect(model.requests[0].text.contains("- Likes tea") && model.requests[1].text.contains("- Prefers window seats"))
    }

    /// Remembering is all that was asked, but noting something must not pass for doing a task.
    @Test func rememberingIsEnoughOnlyWhenItWasAsked() async {
        let kept = Kept(), asked = FakeModel([["remember \"Likes tea\"\ndone \"Got it\"\n"]])
        #expect(await remembering(asked, kept).run("remember that I like tea") == .done("Got it"))
        #expect(asked.requests.count == 1)
        let other = FakeModel([["remember \"Likes tea\"\ndone \"Opened\"\n"], ["click e1\nexpect text \"yes\"\ndone \"ok\"\n"]])
        #expect(await remembering(other, kept).run("open my tea list") == .done("ok"))
    }

    /// It opened YouTube, then lectured about copyright instead of pressing play.
    @Test func aFirstRefusalIsLookedAtAgain() async {
        let refusal = "I can’t play that copyrighted song from YouTube, but you can provide an authorized audio file for playback."
        for word in ["fail", "answer", "done"] {
            let desktop = FakeDesktop(), model = FakeModel([["click e1\n", "\(word) \"\(refusal)\"\n"], ["click e2\nexpect text \"yes\"\ndone \"Playing\"\n"]])
            #expect(await runner(desktop, model).run("play the song on youtube") == .done("Playing"))
            #expect(model.requests[1].text.contains("think again"))
        }
        // It may still say no.
        let firm = FakeModel([["fail \"I can't do that\"\n"], ["fail \"I can't do that\"\n"]])
        #expect(await runner(FakeDesktop(), firm).run("play the song") == .failed("I can't do that"))
        #expect(firm.requests.count == 2)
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
        try await until { await desktop.performed.count >= 1 }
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
        try await until { await desktop.performed.count >= 1 }
        #expect(await desktop.performed.count == 1)
        await runner.pause("takeover")
        await runner.resume("takeover")
        #expect(await run.value == .done("That's it"))
        #expect(await desktop.performed.count == 2)
        #expect(model.requests[1].text.contains("the user did something"))
    }

    /// A page with a system message on top, as in the user's first screenshot.
    private func screen(_ more: [ScreenElement]) -> Snapshot {
        var snapshot = Fixture.snapshot()
        snapshot.elements = [ScreenElement(id: "e1", role: "text", label: "The first release of Spaceleap", frame: CGRect(x: 45, y: 213, width: 760, height: 35)),
                             ScreenElement(id: "e2", role: "menu", label: "RSCode", frame: CGRect(x: 40, y: 0, width: 80, height: 28))] + more
        return snapshot
    }

    @Test func aWrongChoiceIsPutRightByName() async {
        let desktop = FakeDesktop(), model = FakeModel([["circle e1 \"OK button here\"\nanswer \"Press OK\"\n"]])
        await desktop.set(snapshot: screen([ScreenElement(id: "e7", role: "button", label: "OK", frame: CGRect(x: 551, y: 224, width: 226, height: 28))]))
        #expect(await runner(desktop, model).run("circle the button I should press") == .done("Press OK"))
        #expect(await desktop.performed == [.mark(.around(.circle, .element("e7"), "OK button here"))])
        #expect(await desktop.wides.first == true)
        #expect(await desktop.pictures.first == .always)
        #expect(model.requests.count == 1)
    }

    @Test func aWrongChoiceWithNothingBetterIsSentBack() async {
        let desktop = FakeDesktop(), model = FakeModel([["circle e2 \"Human face here\"\n"], ["circle 300,40,600,180 \"Human face\"\n"], ["circle zoom 100,80,400,360 \"Human face\"\nanswer \"There\"\n"]])
        await desktop.set(snapshot: screen([]))
        #expect(await runner(desktop, model).run("where is the face") == .done("There"))
        #expect(model.requests[1].text.contains("NOT DRAWN: e2 is menu"))
        // It had a closer look before drawing, and only the last one was drawn.
        #expect(await desktop.closeUps[2]?.contains(CGRect(x: 300, y: 40, width: 300, height: 140)) == true)
        #expect(await desktop.performed == [.mark(.region(.circle, CGRect(x: 100, y: 80, width: 300, height: 280), "Human face", inCloseUp: true))])
    }

    @Test func aGuessNearSomethingKnownSnapsToIt() async {
        let desktop = FakeDesktop(), model = FakeModel([["circle 380,50,700,200 \"Human face\"\nanswer \"There\"\n"]])
        await desktop.set(snapshot: screen([ScreenElement(id: "e9", role: "picture", label: "human face", frame: CGRect(x: 436, y: 58, width: 165, height: 164), source: .text)]))
        #expect(await runner(desktop, model).run("circle the face") == .done("There"))
        #expect(await desktop.performed == [.mark(.around(.circle, .element("e9"), "Human face"))])
        #expect(model.requests.count == 1)
    }

    @Test func beingSureTwiceIsRespected() async {
        let desktop = FakeDesktop(), model = FakeModel([["point e2 \"Your editor\"\n"], ["point e2 \"Your editor\"\nanswer \"There\"\n"]])
        await desktop.set(snapshot: screen([]))
        #expect(await runner(desktop, model).run("where is my editor") == .done("There"))
        #expect(await desktop.performed.count == 1)
    }

    @Test func movesInAGameStayUp() async {
        let desktop = FakeDesktop(), model = FakeModel([["write g1.5 \"X\"\nwrite g1.1 \"O\"\nanswer \"Your turn\"\n"]])
        #expect(await runner(desktop, model).run("X in the center of the board") == .done("Your turn"))
        #expect(await desktop.performed == [.mark(.write(.cell("g1", 5), "X", size: nil), lasts: true), .mark(.write(.cell("g1", 1), "O", size: nil), lasts: true)])
    }

    @Test func aGameBeginsWithoutTheModel() async throws {
        let desktop = FakeDesktop(), model = FakeModel([])
        let plan = try #require(Instant.plan(for: "draw a tic tac toe board", app: { _ in nil }))
        #expect(await runner(desktop, model).run("draw a tic tac toe board", plans: [plan]) == .done("You’re X. Where do you want it?"))
        #expect(await desktop.performed == [.clearMarks, .mark(.grid(nil, columns: 3, rows: 3), lasts: true)])
        #expect(model.requests.isEmpty)
    }

    @Test func aPlanWithOnlyAnAnswerIsFine() async {
        let desktop = FakeDesktop(), model = FakeModel([])
        #expect(await runner(desktop, model).run("center", plans: [LocalPlan(steps: [], summary: "X is already there")]) == .done("X is already there"))
        #expect(await desktop.performed.isEmpty)
        #expect(model.requests.isEmpty)
    }

    private func drawn(_ desktop: FakeDesktop) async -> [Artwork] { await desktop.performed.compactMap { if case .mark(.picture(let picture), _) = $0 { picture } else { nil } } }

    /// The user asked for a piano, and Finder opened and an old YouTube result was reported.
    @Test func aPictureCannotTurnIntoSomethingElse() async throws {
        let desktop = FakeDesktop(), model = FakeModel([["open \"Finder\"\n", "done \"Opened YouTube in Brave\"\n"], ["canvas(1000, 600)\nrect(100, ", "100, 800, 400, 'white')"]])
        let runner = TaskRunner(desktop: desktop, model: model, prompt: PromptBuilder(), rules: RiskRules(), hooks: RunnerHooks(event: { _ in }, confirm: { _ in false }, ask: { _ in nil }), drawer: { DrawingProgram.evaluate($0) },
                                earlier: [JournalEntry("open youtube", "done: YouTube is open in Brave")])
        #expect(await runner.run("Draw a piano") == .done(Sketch.finished))
        #expect(await desktop.performed.count == 1)
        #expect(await drawn(desktop).first?.parts.count == 1)
        #expect(model.requests.allSatisfy { !$0.text.contains("YouTube") && $0.images.isEmpty })
    }

    @Test func aModelThatNeverDrawsIsReported() async {
        let desktop = FakeDesktop(), model = FakeModel([["done \"Opened YouTube\"\n"]])
        guard case .failed = await runner(desktop, model).run("draw a piano") else { Issue.record("claimed success"); return }
        #expect(await desktop.performed.isEmpty)
        #expect(model.requests.count == 3)
    }

    @Test func aBrokenProgramGoesBackWithTheReason() async {
        let desktop = FakeDesktop(), model = FakeModel([["canvas()\nrect(10, 10, wide, 20)"], ["```js\ncanvas()\nrect(100, 100, 800, 300)\n```"]])
        #expect(await runner(desktop, model).run("draw a box") == .done(Sketch.finished))
        #expect(model.requests[1].text.contains("line 2: ReferenceError") && model.requests[1].text.contains("rect(10, 10, wide, 20)"))
        #expect(await drawn(desktop).count == 1)
    }

    /// The user's line stopped two thirds of the way across. What can be measured is measured, and the better attempt is kept.
    @Test func aDrawingThatRunsOffTheScreenIsCorrectedOnce() async {
        let good = "line(screen.left + 50, screen.top + 50, screen.right - 50, screen.bottom - 50)"
        let desktop = FakeDesktop(), model = FakeModel([["line(0, 0, 3000, 800)"], [good], ["never asked"]])
        #expect(await runner(desktop, model).run("draw a diagonal line") == .done(Sketch.finished))
        #expect(model.requests.count == 2 && model.requests[1].text.contains("outside the screen, which is 1280 by 832"))
        #expect(await drawn(desktop).map { $0.parts[0].path.boundingBox } == [CGRect(x: 50, y: 50, width: 1180, height: 732)])
    }

    @Test func aDrawingCanBeChanged() async {
        let desktop = FakeDesktop(), model = FakeModel([["draw\n"], ["canvas()\ncircle(500, 300, 200, 'red')"]])
        var screen = Fixture.snapshot()
        screen.drawings = [Drawing(id: "s1", kind: "picture", rect: .zero, lasts: true, source: "circle(500, 300, 77)")]
        await desktop.set(snapshot: screen)
        let runner = TaskRunner(desktop: desktop, model: model, prompt: PromptBuilder(), rules: RiskRules(), hooks: RunnerHooks(event: { _ in }, confirm: { _ in false }, ask: { _ in nil }), drawer: { DrawingProgram.evaluate($0) },
                                earlier: [JournalEntry("draw a ball", "done: " + Sketch.finished)])
        #expect(await runner.run("make it red") == .done(Sketch.finished))
        #expect(model.requests.last?.text.contains("circle(500, 300, 77)") == true)
    }

    @Test func theModelDecidesWhatIsADrawing() async {
        // It sounds like one, but isn't.
        var desktop = FakeDesktop(), model = FakeModel([["other"], ["click e1\nexpect text \"yes\"\ndone \"ok\"\n"]])
        #expect(await runner(desktop, model).run("open my drawing in the editor") == .done("ok"))
        #expect(await desktop.performed == [.click(.click, .element("e1"))])
        // It doesn't sound like one, but is.
        desktop = FakeDesktop()
        model = FakeModel([["draw 100,100 820,620\n"], ["[e1, e3].forEach((b, i) => text(i + 1, b.left - 20, b.centerY))"]])
        #expect(await runner(desktop, model).run("number the buttons") == .done(Sketch.finished))
        #expect(await drawn(desktop).first?.parts.map(\.words) == ["1", "2"])
        #expect(!model.requests[1].instructions.contains("single word other"))
    }

    /// "Create a project in Photopea and draw a giraffe" was drawn over the screen, then pasted in as a picture. It belongs on the canvas, drawn with the app's brush.
    @Test func aDrawingForAnAppIsMadeWithItsOwnTools() async throws {
        let desktop = FakeDesktop()
        let model = FakeModel([["app"], ["click e1\ndraw\n"], ["done \"Ready to draw\"\n"], ["stroke 10,10 20,30 40,30\nshade 8 100,100 200,100 200,200\nstroke 5,5 9,9\n"], ["done \"There it is\"\n"]])
        var screen = Fixture.snapshot()
        screen.page = URL(string: "https://www.photopea.com/")
        await desktop.set(snapshot: screen)
        #expect(await runner(desktop, model).run("create a new project and draw a giraffe") == .done("There it is"))
        // It is told where the user is, or it couldn't know.
        #expect(model.requests[0].text.contains("www.photopea.com"))
        // A small model sent plain draw first, which would have covered the screen, and then called it done with nothing drawn.
        #expect(model.requests[2].text.contains("NOT DRAWN") && model.requests[3].text.contains("NOT FINISHED"))
        #expect(await desktop.performed.count == 4 && model.requests.count == 5)
        #expect(await drawn(desktop).isEmpty)
        // Hundreds of lines would fill the conversation. Their number is enough.
        #expect(model.requests[4].text.contains("lines drawn on the canvas -> 3") && !model.requests[4].text.contains("stroke 10,10"))
    }

    @Test func thinkingIsOnlyLimitedWhenTheUserWantsIt() async {
        func run(_ limit: Duration?) async -> Outcome {
            let model = FakeModel([["WAIT", "done \"never\"\n"]])
            let runner = TaskRunner(desktop: FakeDesktop(), model: model, prompt: PromptBuilder(), rules: RiskRules(), hooks: RunnerHooks(event: { _ in }, confirm: { _ in false }, ask: { _ in nil }), drawer: { DrawingProgram.evaluate($0) }, thinkingLimit: limit)
            let task = Task { await runner.run("t") }
            try? await Task.sleep(for: .milliseconds(400))
            task.cancel()
            return await task.value
        }
        if case .failed(let why) = await run(.milliseconds(60)) { #expect(why.contains("limit you set")) } else { Issue.record("not stopped") }
        #expect(await run(nil) == .stopped)
    }

    @Test func brushesFollowThePoints() throws {
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 60), CGPoint(x: 0, y: 60)]
        let line = Strokes.smooth(corners)
        #expect(line.first == corners[0] && line.last == corners[3] && corners.allSatisfy { corner in line.contains { hypot($0.x - corner.x, $0.y - corner.y) < 0.01 } })
        // One stroke covers a plain area, and never leaves it.
        let fill = Strokes.shade(corners, gap: 10)
        #expect(fill.count == 1 && fill[0].allSatisfy { CGRect(x: 0, y: 0, width: 100, height: 60).contains($0) })
        #expect(Set(fill[0].map(\.y)).count >= 6)
        // Two legs are not joined across the gap between them.
        let legs = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100), CGPoint(x: 80, y: 100), CGPoint(x: 80, y: 30), CGPoint(x: 20, y: 30), CGPoint(x: 20, y: 100), CGPoint(x: 0, y: 100)]
        #expect(Strokes.shade(legs, gap: 6).allSatisfy { $0.allSatisfy { $0.y < 31 || $0.x <= 20 || $0.x >= 80 } })
    }

    /// Right after a drawing, "where's my battery icon" went to the drawing tool, and the level was read off a picture.
    @Test func aQuestionAfterADrawingIsNotADrawing() async throws {
        let desktop = FakeDesktop(), model = FakeModel([["answer \"It is at 100%\"\n"]])
        var screen = Fixture.snapshot()
        screen.facts = "Sunday 27 December 2026 at 7:25 AM. Battery 100%, charging"
        var icon = ScreenElement(id: "e9", role: "icon", label: "Battery", value: "100%", frame: CGRect(x: 1100, y: 4, width: 28, height: 24))
        icon.place = "menu bar"
        screen.elements += [icon, ScreenElement(id: "e10", role: "icon", label: "Clock", value: "Sun 27 Dec 7:25 AM", frame: CGRect(x: 1150, y: 4, width: 120, height: 24))]
        await desktop.set(snapshot: screen)
        let last = [JournalEntry("draw a line", "done: " + Sketch.finished)]
        func after() -> TaskRunner {
            TaskRunner(desktop: desktop, model: model, prompt: PromptBuilder(), rules: RiskRules(), hooks: RunnerHooks(event: { _ in }, confirm: { _ in false }, ask: { _ in nil }), drawer: { DrawingProgram.evaluate($0) }, earlier: last)
        }
        // Pointed at from its real name, without a model.
        let plan = try #require(Instant.plan(for: "where's my battery icon", app: { _ in nil }))
        #expect(await after().run("where's my battery icon", plans: [plan]) == .done("Here it is"))
        #expect(await desktop.performed == [.mark(.around(.point, .element("e9"), "This one"))])
        #expect(model.requests.isEmpty)
        #expect(await after().run("what's the percentage left") == .done("It is at 100%"))
        #expect(model.requests.count == 1 && model.requests[0].text.contains("Battery 100%, charging") && model.requests[0].text.contains("e9 icon \"Battery\" = \"100%\""))
    }

    /// "Where is my battery" once told instead of showing, then circled the icons next to it and started over.
    @Test func aRoughGuessBecomesAChoiceByNumber() async {
        let desktop = FakeDesktop(), model = FakeModel([["answer \"It is at 100%\"\n"], ["circle 900,10,960,60 \"Battery\"\n"], ["circle e31 \"Battery\"\n"]])
        await desktop.set(spots: [ScreenElement(id: "e30", role: ScreenElement.markRole, label: "", frame: CGRect(x: 930, y: 4, width: 24, height: 20)), ScreenElement(id: "e31", role: ScreenElement.markRole, label: "", frame: CGRect(x: 980, y: 4, width: 28, height: 20))])
        #expect(await runner(desktop, model).run("where is my battery") == .done("Here it is"))
        #expect(await desktop.performed == [.mark(.around(.circle, .element("e31"), "Battery"))])
        #expect(model.requests.count == 3 && model.requests[1].text.contains("the user wants to see it") && model.requests[2].text.contains("Choose by id"))
        // The close-up reaches the real thing, although the guess was beside it.
        #expect(await desktop.closeUps.last??.contains(CGRect(x: 980, y: 4, width: 28, height: 20)) == true)
    }

    @Test func aPositionAfterTheNumbersTakesTheNearestThing() async {
        let desktop = FakeDesktop(), model = FakeModel([["circle 900,10,960,60 \"Battery\"\n"], ["circle 978,2,1004,28 \"Battery\"\n"]])
        await desktop.set(spots: [ScreenElement(id: "e31", role: ScreenElement.markRole, label: "", frame: CGRect(x: 980, y: 4, width: 28, height: 20))])
        #expect(await runner(desktop, model).run("where is my battery") == .done("Here it is"))
        #expect(await desktop.performed == [.mark(.around(.circle, .element("e31"), "Battery"))])
    }

    /// "Open GitHub" was written down as "Open get up".
    @Test func aMisheardNameIsPutRightUnlessItIsOnTheScreen() async throws {
        let heard = "Open get up.", meant = try #require(SoundAlike.corrected(heard, names: SoundAlike.sites))
        let literal = try #require(Instant.plan(for: heard, app: { _ in nil }))
        var desktop = FakeDesktop(), model = FakeModel([])
        #expect(await runner(desktop, model).run(heard, plans: [literal], corrected: (meant, Web.plans(for: meant))) == .done("GitHub is open"))
        #expect(await desktop.performed == [.url("https://github.com/", browser: nil, newTab: false)] && model.requests.isEmpty)
        // A button that really says so comes first.
        desktop = FakeDesktop()
        var screen = Fixture.snapshot()
        screen.elements.append(ScreenElement(id: "e9", role: "button", label: "Get up", frame: CGRect(x: 10, y: 10, width: 50, height: 20)))
        await desktop.set(snapshot: screen)
        #expect(await runner(desktop, model).run(heard, plans: [literal], corrected: (meant, Web.plans(for: meant))) == .done("Opened get up"))
        // Without a known address the model gets the right name.
        desktop = FakeDesktop()
        model = FakeModel([["url \"https://vercel.com\"\ndone \"Vercel is open\"\n"]])
        #expect(await runner(desktop, model).run("open for sale", plans: [], corrected: ("open Vercel", [])) != .stopped)
        #expect(model.requests[0].text.contains("TASK\nopen Vercel"))
    }

    /// The Skydive way: positions go straight from the model to the screen.
    @Test func positionsCanComeFromTheModel() async throws {
        let desktop = FakeDesktop(), model = FakeModel([["line 0,0,5000,10\n"], ["Sure:\ncircle 640, 416,50 red width 6\n", "arrow 10,10,100,100\nlabel 600,300 white size 20 : \"Here: it is\"\nplatter 1,1,9,9\n"]])
        let runner = TaskRunner(desktop: desktop, model: model, prompt: PromptBuilder(), rules: RiskRules(), hooks: RunnerHooks(event: { _ in }, confirm: { _ in false }, ask: { _ in nil }), drawer: { DrawingProgram.evaluate($0) }, drawsByPosition: true)
        let plan = try #require(Instant.plan(for: "where is bold", app: { _ in nil }))
        #expect(await runner.run("where is bold", plans: [plan]) == .done(Sketch.finished))
        #expect(model.requests.count == 2 && model.requests.allSatisfy { !$0.images.isEmpty && !$0.text.contains("e1 button") } && model.requests[1].text.contains("outside the picture"))
        let picture = try #require(await drawn(desktop).first)
        #expect(picture.isOnScreen && picture.size == CGSize(width: 1280, height: 832) && picture.parts.map(\.tag) == ["circle", "line", "polyline", "text", "rect"])
        #expect(picture.parts[0].path.boundingBox == CGRect(x: 590, y: 366, width: 100, height: 100) && picture.parts[3].words == "Here: it is")
    }

    @Test func thePictureOfTheScreenIsOnlySentWhenAskedFor() async {
        let desktop = FakeDesktop(), model = FakeModel([["look"], ["rect(seen(640, 416, 740, 516))"]])
        #expect(await runner(desktop, model).run("draw a frame around the dog") == .done(Sketch.finished))
        #expect(await desktop.pictures == [.none, .always])
    }
}

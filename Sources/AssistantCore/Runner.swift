import CoreGraphics
import Foundation

public enum PictureUse: Sendable { case none, ifNeeded, always }

public protocol Desktop: Sendable {
    /// Waits until the last action's effect has finished appearing.
    func settle() async throws
    /// Reads the screen. `closeUp` adds a full-resolution crop of that area. A picture costs the model about half a second,
    /// so `.ifNeeded` leaves it out when the elements describe the window well.
    /// `wide` reads every visible window and what macOS can recognise in the picture, not just the app in front.
    func snapshot(closeUp: CGRect?, picture: PictureUse, wide: Bool) async throws -> Snapshot
    /// Same elements, but with the app, focus and anything under a coordinate target read again right now.
    func refresh(_ snapshot: Snapshot, for command: Command) async -> Snapshot
    /// Checks the target is still where it was, then acts. Throws `CommandError` when it is not.
    func perform(_ command: Command, in snapshot: Snapshot) async throws
    func holds(_ kind: ExpectKind, _ text: String) async -> Bool
    /// Lets go of every key and mouse button. Must work after cancellation.
    func releaseAll() async
}

public protocol ModelClient: Sendable {
    /// Text as it arrives. Ends normally only when the provider confirmed the reply is complete.
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<String, any Error>
    /// Gets ready for a request with these instructions, without sending anything the user said or has on the screen.
    func warmUp(for instructions: String)
}

extension ModelClient {
    public func warmUp(for instructions: String) {}
}

public enum RunnerEvent: Sendable, Equatable {
    case thinking
    case step(String)
    case note(String)
    case paused(Bool)
    /// A misheard name was put right, so this is what the request says now.
    case heard(String)
}

public struct RunnerHooks: Sendable {
    public var event: @Sendable (RunnerEvent) async -> Void
    public var confirm: @Sendable (String) async -> Bool
    public var ask: @Sendable (String) async -> String?
    /// Asks before Spaceleap loosens one of its own protections. That stays a question even when everything else is allowed.
    public var confirmOwn: @Sendable (String) async -> Bool
    /// Does something about Spaceleap itself. Returns what went wrong, or nil.
    public var own: @Sendable (OwnAction) async -> String? = { _ in "this can't be changed here" }
    /// Changes the memory. Returns what went wrong, or nil.
    public var memory: @Sendable (MemoryAction) async -> String? = { _ in "the memory is switched off" }
    /// Asks the user whether to keep personal details, and keeps them after a yes. Returns whether they said yes.
    public var save: @Sendable (_ question: String, [PersonalDetail]) async -> Bool = { _, _ in false }
    public var recall: @Sendable () async -> [PersonalDetail] = { [] }
    /// What the memory holds that fits a task. Only asked for when a task goes to the model.
    public var notes: @Sendable (_ task: String) async -> Notes = { _ in Notes() }
    /// Looks through the whole memory.
    public var search: @Sendable (_ words: String) async -> Notes = { _ in Notes() }

    public init(event: @escaping @Sendable (RunnerEvent) async -> Void, confirm: @escaping @Sendable (String) async -> Bool,
                ask: @escaping @Sendable (String) async -> String?) {
        self.event = event
        self.confirm = confirm
        confirmOwn = confirm
        self.ask = ask
    }
}

public enum Outcome: Sendable, Equatable {
    case done(String)
    case failed(String)
    case stopped
    /// The request was only people talking.
    case overheard
}

public actor TaskRunner {
    private enum Flow { case next, hold, replan, finish(Outcome) }

    private let desktop: any Desktop
    private let model: any ModelClient
    private var prompt: PromptBuilder
    private let rules: RiskRules
    private let hooks: RunnerHooks
    private let metrics: Metrics
    private let maxTurns: Int
    private let expectTimeout: Duration
    private let watchTimeout: Duration
    /// Runs a drawing program, away from everything else.
    /// The model writes positions itself, as Skydive's does. See PixelInk.
    private let drawsByPosition: Bool
    private let drawer: @Sendable (DrawingProgram.Input) async throws -> DrawingProgram.Output

    private var journal: [JournalEntry] = []
    /// How much of the journal the model has been sent in this task. Nil before the first request.
    private var told: Int?
    private var steering: [String] = []
    private var pauseReasons: Set<String> = []
    private var holds: Set<String> = []
    private var relay: AsyncThrowingStream<String, any Error>.Continuation?
    private let earlier: [JournalEntry]
    private var pauseCount = 0
    private var closeUp: CGRect?
    /// The page in front when the last local click was made.
    private var beforeClick: URL?
    // State of the current turn.
    private var snapshot = Snapshot(appName: "", bundleID: "")
    private var progressed = false
    private var appMayChange = false
    private var turnPauseCount = 0
    /// True when nothing has happened since the last local proof of the result.
    private var isProven = false
    private var lastTurnFailed = false
    private var actionCount = 0
    private var emptyDones = 0
    private var hasGivenUp = false
    /// The last thing done was drawing on the screen.
    private var endedWithMark = false
    private var hasOnlyTold = false
    /// The drawing tool said this drawing isn't one for the screen. Drawing there after all is questioned once.
    private var belongsElsewhere = false
    /// The user asked for a picture in an app and it isn't there yet. Finishing without it is questioned once.
    private var owesPicture = false
    /// Lines drawn on an app's canvas.
    private var strokes = 0
    /// How long the model may think before its first word. Nil for as long as it likes, which is what the user gets unless they choose otherwise.
    private let thinkingLimit: Duration?
    /// What is being worked on, with any misheard name put right.
    public private(set) var request = ""
    private var refusedGuess: String?
    /// The user wants to be shown something, or to have something drawn.
    private var isShowing = false
    private var makesLast = false
    private var doubted: Set<String> = []
    private var zooms = 0
    private var startSite: String?
    /// The learned task being repeated, so a correction can undo the lesson.
    public private(set) var lessonID: String?
    private var offers = 0
    // What was done, for learning. Emptied as soon as anything goes less than smoothly.
    private var trail: [TrailStep] = []
    /// What was done, in words. Unlike the trail it is kept when something goes wrong.
    private var taken: [String] = []
    /// Why this task can't be learned, in words for the user.
    public private(set) var trailIssue: String?
    private var hasUnmetCheck = false
    /// What the user said along the way, in order.
    public private(set) var guidance: [String] = []
    private var circles = LoopGuard()
    /// The steps carried out in this turn, without the numbers elements happen to have in it.
    private var acted: [String] = []
    private static let aloud = "YOU SAID ALOUD"
    /// What the user was told since they last said something.
    private var toldAloud: [String] = []
    /// The way this task was done has been kept already.
    public private(set) var hasLearned = false
    /// The remembered entries that fitted the task.
    public var used: Set<UUID> { prompt.notes?.shown ?? [] }
    private var hasNoted = false
    private var refusedSaving = false
    private var wantsPicture = false
    private var startApp = ""

    public init(desktop: any Desktop, model: any ModelClient, prompt: PromptBuilder, rules: RiskRules, hooks: RunnerHooks,
                drawer: @escaping @Sendable (DrawingProgram.Input) async throws -> DrawingProgram.Output, earlier: [JournalEntry] = [], metrics: Metrics = Metrics(), maxTurns: Int = 60, expectTimeout: Duration = .seconds(4), watchTimeout: Duration = .seconds(900), drawsByPosition: Bool = false, thinkingLimit: Duration? = nil) {
        self.thinkingLimit = thinkingLimit
        self.desktop = desktop
        self.model = model
        self.prompt = prompt
        self.rules = rules
        self.hooks = hooks
        self.drawer = drawer
        self.drawsByPosition = drawsByPosition
        self.earlier = earlier
        self.metrics = metrics
        self.maxTurns = maxTurns
        self.expectTimeout = expectTimeout
        self.watchTimeout = watchTimeout
    }

    // MARK: Control

    /// Takes effect at once: a reply still being written is dropped, since it was planned without this.
    public func steer(_ message: String) {
        steering.append(message)
        guidance.append(message)
        toldAloud = []
        trailIssue = "you changed it along the way"
        relay?.finish()
    }

    /// Waits before the next action without throwing the current plan away. Used while the user is speaking.
    public func hold(_ reason: String) { holds.insert(reason) }

    public func release(_ reason: String) { holds.remove(reason) }

    /// Moving the pointer only makes Spaceleap wait. Clicking or typing changes the screen, so the plan is made afresh.
    public func pause(_ reason: String, touched: Bool = true) {
        pauseReasons.insert(reason)
        guard touched else { return }
        pauseCount += 1
        trailIssue = "you helped with it"
    }

    public func resume(_ reason: String) { pauseReasons.remove(reason) }

    /// The first plan that suits the current app and site is tried. If any part of it doesn't fit, the model takes over from there.
    /// `corrected` is the same request with a name put right by its sound. It is used when nothing is called what was literally heard.
    public func run(_ task: String, plans: [LocalPlan] = [], corrected: (task: String, plans: [LocalPlan])? = nil) async -> Outcome {
        guard let corrected else { return await run(as: task, plans) }
        let literal = plans.filter { $0.steps.contains { $0.target != nil } }
        request = task
        do { if !literal.isEmpty, let result = try await follow(literal) { await desktop.releaseAll(); return result } }
        catch is CancellationError { await desktop.releaseAll(); return .stopped }
        catch {}
        if Task.isCancelled { return .stopped }
        await hooks.event(.heard(corrected.task))
        trailIssue = nil
        lessonID = nil
        return await run(as: corrected.task, corrected.plans)
    }

    private func run(as task: String, _ plans: [LocalPlan]) async -> Outcome {
        request = task
        isShowing = Showing.isAsked(task)
        makesLast = Showing.shouldLast(task)
        let plans = drawsByPosition ? plans.filter { !$0.steps.contains(where: \.isShowing) } : plans
        let outcome: Outcome
        let started = ContinuousClock.now
        do {
            if !plans.isEmpty, let result = try await follow(plans) {
                metrics.record(.local, since: started)
                outcome = result
            } else {
                if Sketch.isLikely(task) || (drawsByPosition && Showing.wantsPlace(task)), let drawn = try await sketch(task, mayDecline: true) { outcome = drawn } else {
                    trailIssue = steering.isEmpty ? nil : "you changed it along the way"
                    outcome = try await loop(task)
                }
                metrics.record(.task, since: started)
            }
        }
        catch is CancellationError { outcome = .stopped }
        catch { outcome = Task.isCancelled ? .stopped : .failed((error as? LocalizedError)?.errorDescription ?? "\(error)") }
        await desktop.releaseAll()
        return outcome
    }

    /// The last things that were done, for remembering them in later requests.
    public var steps: [String] { Array(taken.suffix(8)) }

    /// What this task taught, if it went smoothly from start to finish.
    public func lesson(for task: String, summary: String) async -> Lesson? {
        guard trailIssue == nil, !trail.isEmpty else { return nil }
        // The last step may have brought another app forward since the screen was read.
        let now = await desktop.refresh(snapshot, for: .wait(milliseconds: 1))
        let lesson = Lesson.make(from: task, trail: trail, startApp: startApp, startSite: startSite, endApp: now.bundleID, summary: summary)
        if lesson == nil { trailIssue = "its steps depended on what was on screen" }
        return lesson
    }

    // MARK: Local plans

    private func follow(_ plans: [LocalPlan]) async throws -> Outcome? {
        try await waitWhilePaused()
        let now = try await desktop.snapshot(closeUp: nil, picture: .none, wide: false)
        let suited = plans.first {
            ($0.startApp == nil || $0.startApp == now.bundleID) && ($0.startSite == nil || $0.startSite == now.site)
                && (!$0.opensPage || $0.needsNoPage == (now.page == nil))
        }
        guard let suited else { return nil }
        snapshot = now
        lessonID = suited.lessonID
        return try await follow(suited)
    }

    private func follow(_ plan: LocalPlan) async throws -> Outcome? {
        trailIssue = "it was already known"
        for (index, step) in plan.steps.enumerated() {
            try await waitWhilePaused()
            if index > 0 { try await desktop.settle() }
            guard let line = try await find(step, waits: index > 0) else { return nil }
            if index == 0 { turnPauseCount = pauseCount }
            beforeClick = snapshot.page
            appMayChange = index > 0
            guard case .next = try await run(line, replyEnded: true) else { return nil }
        }
        if plan.opensPage { return try await pageChanged() ? .done(plan.summary) : nil }
        if let app = plan.endApp {
            try await desktop.settle()
            snapshot = try await desktop.snapshot(closeUp: nil, picture: .none, wide: false)
            guard snapshot.bundleID == app else { return nil }
        }
        return steering.isEmpty ? .done(plan.summary) : nil
    }

    private func pageChanged() async throws -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(2500)
        repeat {
            let now = try await desktop.snapshot(closeUp: nil, picture: .none, wide: false)
            if let page = now.page, page != beforeClick {
                snapshot = now
                return true
            }
            try await Task.sleep(for: .milliseconds(80))
        } while ContinuousClock.now < deadline
        return false
    }

    private func picture(for task: String) -> PictureUse {
        var visual: Set<String> = ["picture", "photo", "image", "colour", "color", "icon", "looks", "red", "green", "blue", "yellow", "draw", "chart", "graph", "map", "describe"]
        // "Send this to Sam" is clear from the elements. "What is this" may be about something only a picture shows.
        if !Showing.isInstruction(task) { visual.formUnion(["look", "see", "what", "what's", "explain", "read", "this", "these"]) }
        let isVisual = !visual.isDisjoint(with: Instant.normal(task).split(separator: " ").map(String.init))
        return wantsPicture || lastTurnFailed || closeUp != nil || isVisual || isShowing ? .always : .ifNeeded
    }

    /// Reads the screen until the step's target is there. Later steps get a moment for their target to appear.
    private func find(_ step: Step, waits: Bool) async throws -> ParsedLine? {
        let deadline = ContinuousClock.now + (waits ? .milliseconds(1500) : .zero)
        repeat {
            let started = ContinuousClock.now
            snapshot = try await desktop.snapshot(closeUp: nil, picture: .none, wide: step.isShowing)
            metrics.record(.snapshot, since: started)
            if let line = step.resolved(in: snapshot) {
                var stream = CommandStream()
                return stream.feed(line + "\n").first
            }
            guard ContinuousClock.now < deadline else { return nil }
            try await Task.sleep(for: .milliseconds(80))
        } while true
    }

    // MARK: Pictures

    /// Draws what was asked for. Nil when the model says the request is about something else.
    private func sketch(_ task: String, mayDecline: Bool) async throws -> Outcome? {
        while !holds.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        trailIssue = "it was a drawing"
        var wishes = [task], hasLooked = drawsByPosition
        while true {
            wishes += steering
            steering = []
            // Most drawings aren't about the screen, so the picture is only taken when the model asks for it.
            snapshot = try await desktop.snapshot(closeUp: nil, picture: hasLooked ? .always : .none, wide: hasLooked)
            let brief = Sketch.Brief(wishes: wishes, snapshot: snapshot, space: prompt.coordinates, mayDecline: mayDecline)
            let result: Sketch.Result
            do { result = drawsByPosition ? try await PixelInk.make(brief, send: written) : try await Sketch.make(brief, send: written, run: drawer) }
            catch is Changed { continue }
            // Speech may still be adding to the request.
            while !holds.isEmpty, steering.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            try Task.checkCancellation()
            guard steering.isEmpty else { continue }
            switch result {
            case .other:
                steering = Array(wishes.dropFirst())
                return nil
            case .elsewhere:
                steering = Array(wishes.dropFirst())
                // It is work in an app, so the other windows don't matter.
                isShowing = false
                belongsElsewhere = true
                owesPicture = true
                return nil
            case .look: hasLooked = true
            case .picture(let picture, _):
                await hooks.event(.step("Drawing"))
                try await desktop.perform(.mark(.picture(picture), lasts: true), in: snapshot)
                return .done(Sketch.finished)
            case .nothing(let reason): return .failed("The model didn’t manage to draw it (\(reason)). Try again, or choose another model in Settings.")
            }
        }
    }

    /// The request changed while its reply was being written.
    private struct Changed: Error {}

    private func written(_ request: ModelRequest) async throws -> String {
        await hooks.event(.thinking)
        var text = ""
        for try await more in interruptible(model.stream(request)) {
            text += more
            if text.utf8.count > 60_000 { break }
        }
        try Task.checkCancellation()
        guard steering.isEmpty else { throw Changed() }
        return text
    }

    // MARK: Loop

    private func loop(_ task: String) async throws -> Outcome {
        var stuckTurns = 0, disturbed = 0, dropped = 0
        if prompt.notes != nil { prompt.notes = await hooks.notes(task) }
        for _ in 0..<maxTurns {
            // While the user may still be speaking the model can already think. Only acting waits.
            try await waitWhilePaused(minds: false)
            for message in steering { journal.append(JournalEntry("USER SAYS", message)) }
            // With something new to go by, the same steps may be right after all.
            if !steering.isEmpty { circles = LoopGuard() }
            steering = []

            let settleStart = ContinuousClock.now
            try await desktop.settle()
            metrics.record(.settle, since: settleStart)
            let readStart = ContinuousClock.now
            snapshot = try await desktop.snapshot(closeUp: closeUp, picture: picture(for: task), wide: isShowing)
            if startApp.isEmpty {
                startApp = snapshot.bundleID
                startSite = snapshot.site
            }
            metrics.record(.snapshot, since: readStart)
            closeUp = nil
            progressed = false
            appMayChange = false
            // A fresh look at the screen is what lets the model judge the result itself.
            isProven = true
            turnPauseCount = pauseCount
            acted = []
            let screen = fingerprint

            do {
                if case .finish(let outcome) = try await turn(task) { return outcome }
                dropped = 0
                // What was asked for is on the screen. Another turn would only draw it again, since models can't see drawings.
                if isShowing, endedWithMark, progressed, journal.last(where: { $0.action != Self.aloud })?.outcome == "ok", steering.isEmpty { return .done("Here it is") }
            } catch let error as ProviderError where error.isRetryable {
                dropped += 1
                guard dropped < 3 else { throw error }
                journal.append(JournalEntry("(connection)", "the reply was interrupted; check what already happened"))
                try await Task.sleep(for: .milliseconds(400 * dropped))
                continue
            }
            // A plan thrown away because the user clicked says nothing about whether it would have worked. Each costs a request, though, so not for ever.
            if progressed { (stuckTurns, disturbed) = (0, 0) } else if pauseCount == turnPauseCount { stuckTurns += 1 } else { disturbed += 1 }
            if disturbed == 12 { return .failed("You were busy on the screen, so I stopped. Ask me again when I can take over.") }
            lastTurnFailed = !progressed || journal.last?.outcome.hasPrefix("FAILED") == true
            // Words said aloud are written down as well, and say nothing about how the steps went.
            let last = journal.last { $0.action != Self.aloud }?.outcome ?? ""
            switch steering.isEmpty ? circles.turn(acted, screen: screen, hasFailed: last.hasPrefix("FAILED") || last.hasPrefix("not accepted")) : .goOn {
            case .goOn: break
            case .warn:
                wantsPicture = true
                journal.append(JournalEntry("GOING IN CIRCLES", "you have sent these steps before, and nothing came of them. Don't send them again. If the result is already on the screen, finish. Otherwise go about it in another way, or ask the user"))
            case .stop: return .failed("I kept trying the same thing and it didn’t work, so I stopped. Tell me how you’d do it, and I’ll try that.")
            }
            if stuckTurns == 4 { return .failed("I couldn't find a way to continue. Try giving me a little more detail.") }
        }
        return .failed("This took too many steps, so I stopped.")
    }

    private func turn(_ task: String) async throws -> Flow {
        let buildStart = ContinuousClock.now
        var request = prompt.request(task: task, earlier: earlier, journal: journal, snapshot: snapshot, told: told)
        told = journal.count
        request.needsCare = lastTurnFailed
        metrics.record(.request, since: buildStart)
        await hooks.event(.thinking)

        var lines = CommandStream()
        var held: [ParsedLine] = []
        let sent = ContinuousClock.now
        var isFirst = true

        for try await text in interruptible(model.stream(request)) {
            if isFirst { metrics.record(.firstText, since: sent); isFirst = false }
            try Task.checkCancellation()
            for line in lines.feed(text) {
                // Once one line waits for the full reply, everything after it waits too, to keep the order.
                guard held.isEmpty else { held.append(line); continue }
                switch try await run(line, replyEnded: false) {
                case .next: continue
                case .hold: held.append(line)
                case .replan: return .replan
                case .finish(let outcome): return .finish(outcome)
                }
            }
            if !steering.isEmpty { return .replan }
        }
        try Task.checkCancellation()
        if !steering.isEmpty { return .replan }
        metrics.record(.reply, since: sent)

        for line in held + lines.finish() {
            let flow = try await run(line, replyEnded: true)
            guard case .next = flow else { return flow }
        }
        return .next
    }

    private func run(_ line: ParsedLine, replyEnded: Bool) async throws -> Flow {
        let arrived = ContinuousClock.now
        try await waitWhilePaused()
        // The user did something in between, so the plan may no longer fit the screen.
        if pauseCount != turnPauseCount || !steering.isEmpty { return .replan }

        var command: Command
        switch line.result {
        case .success(let value): command = value
        case .failure(let error): return fail(line, error.description)
        }

        if belongsElsewhere, command.coversScreen {
            belongsElsewhere = false
            trailIssue = "it needed a second try"
            journal.append(JournalEntry(line.source, "NOT DRAWN: this would only lie on top of the screen, not in any document. If the user wants the picture in the app or site, get an empty canvas ready and draw there with its own brush, using stroke and shade. Send this again only if it really is meant for the screen"))
            return .replan
        }
        switch command {
        case .say(let text):
            if isOffer(text) { return acceptOffer(text) }
            guard !toldAloud.contains(where: { Said.isSame($0, text) }) else { return .next }
            toldAloud.append(text)
            // Every turn asks the model anew. Without this line it doesn't know that the user has been answered, and answers them again each time.
            journal.append(JournalEntry(Self.aloud, text))
            await hooks.event(.note(text))
            return .next
        case .answer(let text):
            // A question back to the user is an offer or an ask, not an answer.
            if isOffer(text) { return acceptOffer(text) }
            if isRefusal(text), Showing.isInstruction(request), !hasGivenUp { return doubt(line) }
            if actionCount == 0, !hasOnlyTold, Showing.wantsPlace(request) {
                hasOnlyTold = true
                wantsPicture = true
                journal.append(JournalEntry(line.source, "NOT SENT YET: the user wants to see it. If it is on the screen, mark it with point, circle or box and then answer. If it isn't, send the same answer again"))
                return .replan
            }
            return .finish(.done(text))
        case .ask(let question):
            if isOffer(question) { return acceptOffer(question) }
            let answer = await hooks.ask(question)
            try Task.checkCancellation()
            if let answer { guidance.append(answer) }
            journal.append(JournalEntry("You asked: \(question)", answer.map { "USER SAYS: \($0)" } ?? "no answer"))
            progressed = true
            return .replan
        case .done(let text):
            if isOffer(text) { return acceptOffer(text) }
            if isRefusal(text), !hasGivenUp { return doubt(line) }
            // Small models sometimes report success without having done anything. Once is worth a challenge;
            // a second time it may be right, for example when the thing was already done.
            if actionCount == 0, emptyDones == 0, !(hasNoted && Teaching.isAboutMemory(request)) {
                emptyDones += 1
                trailIssue = "it needed a second try"
                journal.append(JournalEntry(line.source, "REJECTED: you have not carried out any command yet. Do the task now, step by step. Only if the screen shows it is already done, reply done again"))
                return .replan
            }
            if owesPicture {
                owesPicture = false
                trailIssue = "it needed a second try"
                journal.append(JournalEntry(line.source, "NOT FINISHED: nothing has been drawn yet. Get an empty canvas ready in the app, choose its brush and a colour, and draw with stroke and shade. Only if there is no way to do that, say so with fail"))
                return .replan
            }
            guard isProven else {
                journal.append(JournalEntry("done", "not accepted yet: look at the screen now and confirm the result first"))
                return .replan
            }
            return .finish(.done(text))
        case .fail(let text):
            if actionCount == 0, !hasGivenUp {
                hasGivenUp = true
                trailIssue = "it needed a second try"
                journal.append(JournalEntry(line.source, "REJECTED: nothing has been tried yet. If what is needed is in another window or app, switch to it with open and carry on"))
                return .replan
            }
            if isRefusal(text), !hasGivenUp { return doubt(line) }
            return .finish(.failed(text))
        case .ignore:
            guard prompt.isHeard, actionCount == 0 else {
                journal.append(JournalEntry(line.source, "REJECTED: this was asked of you. Carry on with it"))
                return .replan
            }
            return .finish(.overheard)
        case .own(var action):
            if case .set(let name, let value) = action {
                let found: (setting: OwnSettings.Setting, value: String)
                do { found = try prompt.own.checked(name, value) } catch { return fail(line, (error as? CommandError)?.description ?? "\(error)") }
                action = .set(name, found.value)
                if found.setting.guarded.contains(found.value) {
                    guard replyEnded else { return .hold }
                    guard await hooks.confirmOwn("Set “\(found.setting.about)” to \(found.value)") else {
                        try Task.checkCancellation()
                        journal.append(JournalEntry(line.source, "the user said no; do not try this again"))
                        progressed = true
                        return .replan
                    }
                }
            }
            await hooks.event(.step(command.summary(in: snapshot)))
            if let problem = await hooks.own(action) { return fail(line, problem) }
            trailIssue = "it was about my own settings"
            journal.append(JournalEntry(line.source, "ok"))
            actionCount += 1
            isProven = true
            progressed = true
            return .next
        case .memory(let action):
            // A slip here is no reason to interrupt the task.
            let problem = await hooks.memory(action)
            journal.append(JournalEntry(line.source, problem.map { "not kept: \($0)" } ?? "ok"))
            if problem == nil, !hasNoted {
                hasNoted = true
                progressed = true
            }
            if problem == nil, case .learn = action { hasLearned = true }
            return .next
        case .save(let details):
            // The answer is about these details, so asking again in the same task would only nag.
            let isSaved = refusedSaving ? false : await hooks.save(PersonalDetail.question(details), details)
            try Task.checkCancellation()
            refusedSaving = !isSaved
            if isSaved { hasNoted = true }
            // The values are in the task already. Repeating them in what is kept of it helps nobody.
            journal.append(JournalEntry("save " + details.map(\.label).joined(separator: ", "), isSaved ? "the user said yes, saved" : "the user said no. Don't ask again, and carry on with the task"))
            progressed = true
            return .next
        case .recall(let words?):
            journal.append(JournalEntry(line.source, await hooks.search(words).found))
            progressed = true
            return .replan
        case .recall(nil):
            let details = await hooks.recall()
            journal.append(JournalEntry("recall", details.isEmpty ? "nothing is saved. Ask the user for what you need" : details.map { "\($0.label): \($0.value)" }.joined(separator: "; ")))
            progressed = true
            return .replan
        case .look(nil):
            wantsPicture = true
            journal.append(JournalEntry(line.source, "picture attached"))
            progressed = true
            return .replan
        case .look(let area?):
            guard let from = snapshot.screenPoint(fromModel: area.origin, space: prompt.coordinates),
                  let to = snapshot.screenPoint(fromModel: CGPoint(x: area.maxX, y: area.maxY), space: prompt.coordinates) else {
                return fail(line, "that area is outside the image")
            }
            closeUp = CGRect(x: from.x, y: from.y, width: to.x - from.x, height: to.y - from.y)
            journal.append(JournalEntry(line.source, "close-up attached"))
            progressed = true
            return .replan
        case .draw:
            guard let drawn = try await sketch(request, mayDecline: false) else { return .replan }
            return .finish(drawn)
        case .watch:
            await hooks.event(.step(command.summary(in: snapshot)))
            trailIssue = "you did part of it"
            progressed = true
            guard try await userActed() else { return .finish(.done("I’ll be here when you’re ready")) }
            journal.append(JournalEntry("watch", "the user did something. Check on the new screen whether it was the step you showed"))
            return .replan
        case .wait(let ms):
            try await Task.sleep(for: .milliseconds(ms))
            journal.append(JournalEntry(line.source, "ok"))
            return .next
        case .expect(let kind, let text):
            await hooks.event(.step(command.summary(in: snapshot)))
            guard try await waitFor(kind, text) else {
                // The steps may still have been right. Only doing more because of it shows they weren't.
                hasUnmetCheck = true
                journal.append(JournalEntry(line.source, "FAILED: did not happen. Later lines were skipped"))
                return .replan
            }
            journal.append(JournalEntry(line.source, "ok"))
            if kind != .gone { isProven = true }
            return .next
        default: break
        }

        if case .mark(let mark, let lasts) = command {
            switch try checked(mark, line) {
            case .draw(let better): command = .mark(better, lasts: lasts || makesLast)
            case .again: return .replan
            }
        }

        for id in command.elementIDs where snapshot.element(id) == nil { return fail(line, "\(id) is not on the current list") }
        let live = await desktop.refresh(snapshot, for: command)
        if live.bundleID != snapshot.bundleID, !appMayChange, !command.changesApp {
            return fail(line, "\(live.appName) came to the front unexpectedly")
        }
        snapshot = live

        if case .url(let address, _, _) = command, refusedGuess != address, Web.isGuess(address, for: request, on: snapshot.page) {
            refusedGuess = address
            return fail(line, "the user did not name that website. They most likely mean something on the page in front, so find it in the list, or in a menu, and click it. Send the same address again only if you are sure")
        }

        switch rules.assess(command, in: snapshot) {
        case .safe: break
        case .blocked(let reason): return fail(line, "not allowed: \(reason)")
        case .confirm(let reason):
            guard replyEnded else { return .hold }
            let allowed = await hooks.confirm(reason)
            try Task.checkCancellation()
            guard allowed else {
                journal.append(JournalEntry(line.source, "the user said no; do not try this again"))
                trailIssue = "it needed a second try"
                progressed = true
                return .replan
            }
            // Time passed while the question was open, so check that nothing moved underneath it.
            let after = await desktop.refresh(snapshot, for: command)
            guard after.bundleID == snapshot.bundleID, after.focused?.label == snapshot.focused?.label else {
                return fail(line, "the screen changed while waiting for permission")
            }
        }

        // A drawing is announced once it is there.
        let isMark = if case .mark = command { true } else { false }
        let isStroke = switch command { case .stroke, .shade: true; default: false }
        if isStroke { strokes += 1 }
        if !isMark { await hooks.event(.step(command.summary(in: snapshot) + (isStroke ? ", line \(strokes)" : ""))) }
        metrics.record(.dispatch, since: arrived)
        let started = ContinuousClock.now
        do {
            try await desktop.perform(command, in: snapshot)
        } catch let error as CommandError {
            return fail(line, error.description)
        }
        metrics.record(.action, since: started)
        if isMark { await hooks.event(.step(command.summary(in: snapshot))) }
        endedWithMark = isMark
        actionCount += 1
        acted.append(plain(line.source, command))
        record(command)
        // Opening an app checks for itself that the app came forward.
        // Drawings have no result to check.
        switch command {
        case .open, .mark, .clearMarks: isProven = true
        default: isProven = false
        }
        if isStroke { noteStroke() } else { journal.append(JournalEntry(line.source, "ok")) }
        progressed = true
        appMayChange = command.canSwitchApp
        return .next
    }

    // MARK: Helpers

    /// What the screen shows, for telling whether anything has changed.
    private var fingerprint: Int {
        var all = Hasher()
        all.combine(snapshot.bundleID)
        all.combine(snapshot.windowTitle)
        all.combine(snapshot.page)
        for element in snapshot.elements { all.combine(element.role); all.combine(element.label); all.combine(element.value) }
        return all.finalize()
    }

    /// A step by what it acts on. "e12" may be another number in the next turn.
    private func plain(_ source: String, _ command: Command) -> String {
        source.replacing(/\be\d+\b/, with: "") + command.elementIDs.compactMap { snapshot.element($0) }.map { " \($0.role) \($0.label)" }.joined()
    }

    /// Passes a reply through, but lets `steer` end it before the model says another word.
    private func interruptible(_ source: AsyncThrowingStream<String, any Error>) -> AsyncThrowingStream<String, any Error> {
        let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
        let watch = thinkingLimit.map { limit in
            Task {
                try await Task.sleep(for: limit)
                continuation.finish(throwing: ProviderError("The model was still thinking after \(limit.formatted(.units(allowed: [.minutes, .seconds], width: .wide))), the limit you set. Choose a longer one, or a lower Thinking level, under Settings, Model."))
            }
        }
        let forward = Task {
            do {
                for try await text in source {
                    watch?.cancel()
                    continuation.yield(text)
                }
                continuation.finish()
            } catch { continuation.finish(throwing: error) }
        }
        continuation.onTermination = { _ in
            watch?.cancel()
            forward.cancel()
        }
        relay = continuation
        if !steering.isEmpty { continuation.finish() }
        return stream
    }

    /// Asking leave to do what was just requested wastes the user's time. Steps that need approval ask on their own.
    private func isOffer(_ text: String) -> Bool {
        guard offers < 3 else { return false }
        let plain = text.lowercased().replacingOccurrences(of: "’", with: "'")
        let openings = ["do you want me to", "would you like me to", "want me to", "should i", "shall i", "may i", "can i", "do you want to proceed", "would you like to proceed",
                        "is it ok if i", "is it okay if i", "let me know if you"]
        // "Which file should I open?" and "Work or Home?" are real questions, so only plain yes-or-no offers count.
        return plain.split(whereSeparator: { ".!?\n".contains($0) }).contains { part in
            let sentence = part.trimmingCharacters(in: .whitespaces)
            return !sentence.contains(" or ") && openings.contains { sentence.hasPrefix($0) }
        }
    }

    /// "I can't play that copyrighted song", with the play button on the screen.
    private func isRefusal(_ text: String) -> Bool { Self.isRefusal(text) }

    static func isRefusal(_ text: String) -> Bool {
        // Replies that are read aloud may begin with a feeling: "Oh no, I can't open that."
        let plain = text.lowercased().replacingOccurrences(of: "’", with: "'").replacing(/^(?:(?:oh no|oh|aww?|ah|hmm+|ugh|well)\b[\s,.!…]*)+/, with: "")
        return ["i can't", "i cannot", "i can not", "i won't", "i'm unable", "i am unable", "i'm not able", "i'm sorry", "sorry,", "unable to"].contains { plain.hasPrefix($0) }
    }

    /// The first refusal is often a misunderstanding of what is being asked, so it is looked at once more. A second one stands.
    private func doubt(_ line: ParsedLine) -> Flow {
        hasGivenUp = true
        trailIssue = "it needed a second try"
        wantsPicture = true
        journal.append(JournalEntry(line.source, "NOT SENT YET: think again. You only press the buttons the user would press in their own apps. If the thing asked for can be done that way, look at the screen and carry on. If it really can't or shouldn't be done, say so again in one short sentence, without advice"))
        return .replan
    }

    private func acceptOffer(_ text: String) -> Flow {
        offers += 1
        trailIssue = "it needed a second try"
        journal.append(JournalEntry("You asked: \(text)", "USER SAYS: Yes, do it now. Don't ask again"))
        return .replan
    }

    /// A picture takes hundreds of lines. The model sees them on the screen, so only their number is kept.
    private func noteStroke() {
        trailIssue = "it was a drawing"
        owesPicture = false
        wantsPicture = true
        let name = "lines drawn on the canvas"
        // What was already sent can't be changed any more.
        if let last = journal.last, last.action == name, journal.count > (told ?? 0), let count = Int(last.outcome) { journal[journal.count - 1].outcome = "\(count + 1)" }
        else { journal.append(JournalEntry(name, "1")) }
    }

    private func record(_ command: Command) {
        if hasUnmetCheck { trailIssue = "it needed a second try" }
        var target: Step.Target?
        if let id = command.elementIDs.first, let element = snapshot.element(id), element.source == .accessibility, !element.label.isEmpty {
            target = .known(role: element.role, label: element.label)
        }
        trail.append(TrailStep(command: command, target: target))
        if case .url(let address, _, _) = command { taken.append("Opening \(address.prefix(100))") } else { taken.append(String(command.summary(in: snapshot).prefix(80))) }
    }

    private func fail(_ line: ParsedLine, _ reason: String) -> Flow {
        journal.append(JournalEntry(line.source, "FAILED: \(reason). Later lines were skipped"))
        trailIssue = "it needed a second try"
        return .replan
    }

    private func waitFor(_ kind: ExpectKind, _ text: String) async throws -> Bool {
        let deadline = ContinuousClock.now + expectTimeout
        repeat {
            if await desktop.holds(kind, text) { return true }
            try await Task.sleep(for: .milliseconds(60))
        } while ContinuousClock.now < deadline
        return false
    }

    private enum Checked { case draw(Mark), again }

    /// Looks twice before pointing at something. A drawing in the wrong place is worse than one that comes a second later.
    private func checked(_ mark: Mark, _ line: ParsedLine) throws -> Checked {
        if drawsByPosition { return .draw(mark) }
        switch mark {
        case .around(let shape, .element(let id), let label):
            guard let element = snapshot.element(id), Showing.contradicts(label, element), doubted.insert("\(id) \(label)").inserted else { return .draw(mark) }
            // The right thing may be on the list under its own name.
            if let better = Reflex.pick(Showing.core(label), from: snapshot.elements, isShowing: true) { return .draw(.around(shape, .element(better.id), label)) }
            wantsPicture = true
            progressed = true
            journal.append(JournalEntry(line.source, "NOT DRAWN: \(id) is \(element.role) \"\(element.label.prefix(60))\", which doesn't look like \"\(label)\". Find the right id, or use the edges of what you see in the picture, X,Y,X2,Y2. Send the same line again only if you are sure"))
            return .again

        case .region(let shape, let area, let label, let inCloseUp):
            func place(_ point: CGPoint) -> CGPoint? {
                inCloseUp ? snapshot.screenPoint(inCloseUp: point, space: prompt.coordinates) : snapshot.screenPoint(fromModel: point, space: prompt.coordinates)
            }
            guard let from = place(area.origin), let to = place(CGPoint(x: area.maxX, y: area.maxY)) else { return .draw(mark) }
            let real = CGRect(x: from.x, y: from.y, width: to.x - from.x, height: to.y - from.y)
            if let known = Showing.known(label, in: real, from: snapshot.elements) { return .draw(.around(shape, .element(known.id), label)) }
            // Numbers were offered and it still wrote a position, so take the thing nearest to it.
            if snapshot.elements.contains(where: { $0.role == ScreenElement.markRole }), let near = Spots.nearest(to: real, among: snapshot.elements) { return .draw(.around(shape, .element(near.id), label)) }
            // Nothing on the list confirms it, so have a closer look before drawing. Free drawings are nobody's to confirm.
            guard isShowing, !makesLast, !inCloseUp, zooms < 2, doubted.insert("zoom \(label)").inserted else { return .draw(mark) }
            zooms += 1
            wantsPicture = true
            progressed = true
            // Wide enough to hold the real thing even when the guess is off by a twelfth of the screen.
            let whole = snapshot.display.isEmpty ? snapshot.overview?.region ?? real : snapshot.display
            closeUp = real.insetBy(dx: -max(real.width * 0.9, whole.width * 0.085), dy: -max(real.height * 0.9, whole.height * 0.085)).intersection(whole)
            journal.append(JournalEntry(line.source, "NOT DRAWN YET: the second image is a close-up of that area. Everything in it has a pink frame and an id. Find \"\(label)\" there and reply \(shape.rawValue) with its id, such as \(shape.rawValue) e231 \"\(label)\". Only if it has no frame, use \(shape.rawValue) zoom X,Y,X2,Y2 \"\(label)\". If it isn't there at all, look elsewhere in the first image"))
            return .again
        default: return .draw(mark)
        }
    }

    /// True once the user has clicked or typed, or said something. Gives up after a while.
    private func userActed() async throws -> Bool {
        let before = pauseCount, deadline = ContinuousClock.now + watchTimeout
        while pauseCount == before, steering.isEmpty {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(60))
        }
        try await waitWhilePaused()
        return true
    }

    /// `minds` is whether holds count too, as they do before anything is done.
    private func waitWhilePaused(minds: Bool = true) async throws {
        try Task.checkCancellation()
        while minds, !holds.isEmpty { try await Task.sleep(for: .milliseconds(15)) }
        guard !pauseReasons.isEmpty else { return }
        await hooks.event(.paused(true))
        while !pauseReasons.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        await hooks.event(.paused(false))
    }
}

extension Command {
    var elementIDs: [String] {
        func ids(_ targets: Target?...) -> [String] {
            targets.compactMap { if case .element(let id)? = $0 { id } else { nil } }
        }
        return switch self {
        case .click(_, let target), .hover(let target): ids(target)
        case .drag(let from, let to): ids(from, to)
        case .scroll(_, _, let target): ids(target)
        case .type(_, let id): id.map { [$0] } ?? []
        case .fill(_, let id): [id]
        case .mark(.around(_, let target, _), _): ids(target)
        default: []
        }
    }

    /// Large drawings on top of the screen, as opposed to pointing something out.
    var coversScreen: Bool {
        switch self {
        case .draw, .mark(.grid, _): true
        default: false
        }
    }

    /// Commands whose whole purpose is to bring another app forward.
    var changesApp: Bool {
        switch self {
        case .open, .url: true
        default: false
        }
    }

    /// Commands after which a different front app is expected rather than a surprise.
    var canSwitchApp: Bool {
        switch self {
        case .open, .url, .click, .key, .drag: true
        default: false
        }
    }
}

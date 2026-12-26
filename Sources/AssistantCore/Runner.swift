import CoreGraphics
import Foundation

public enum PictureUse: Sendable { case none, ifNeeded, always }

public protocol Desktop: Sendable {
    /// Waits until the last action's effect has finished appearing.
    func settle() async throws
    /// Reads the screen. `closeUp` adds a full-resolution crop of that area. A picture costs the model about half a second,
    /// so `.ifNeeded` leaves it out when the elements describe the window well.
    func snapshot(closeUp: CGRect?, picture: PictureUse) async throws -> Snapshot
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
}

public enum RunnerEvent: Sendable, Equatable {
    case thinking
    case step(String)
    case note(String)
    case paused(Bool)
}

public struct RunnerHooks: Sendable {
    public var event: @Sendable (RunnerEvent) async -> Void
    public var confirm: @Sendable (String) async -> Bool
    public var ask: @Sendable (String) async -> String?

    public init(event: @escaping @Sendable (RunnerEvent) async -> Void, confirm: @escaping @Sendable (String) async -> Bool,
                ask: @escaping @Sendable (String) async -> String?) {
        self.event = event
        self.confirm = confirm
        self.ask = ask
    }
}

public enum Outcome: Sendable, Equatable {
    case done(String)
    case failed(String)
    case stopped
}

public actor TaskRunner {
    private enum Flow { case next, hold, replan, finish(Outcome) }

    private let desktop: any Desktop
    private let model: any ModelClient
    private let prompt: PromptBuilder
    private let rules: RiskRules
    private let hooks: RunnerHooks
    private let metrics: Metrics
    private let maxTurns: Int
    private let expectTimeout: Duration
    private let watchTimeout: Duration

    private var journal: [JournalEntry] = []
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
    private var request = ""
    private var refusedGuess: String?
    private var startSite: String?
    /// The learned task being repeated, so a correction can undo the lesson.
    public private(set) var lessonID: String?
    private var offers = 0
    // What was done, for learning. Emptied as soon as anything goes less than smoothly.
    private var trail: [TrailStep] = []
    /// Why this task can't be learned, in words for the user.
    public private(set) var trailIssue: String?
    private var hasUnmetCheck = false
    private var wantsPicture = false
    private var startApp = ""

    public init(desktop: any Desktop, model: any ModelClient, prompt: PromptBuilder, rules: RiskRules, hooks: RunnerHooks,
                earlier: [JournalEntry] = [], metrics: Metrics = Metrics(), maxTurns: Int = 60, expectTimeout: Duration = .seconds(4), watchTimeout: Duration = .seconds(90)) {
        self.desktop = desktop
        self.model = model
        self.prompt = prompt
        self.rules = rules
        self.hooks = hooks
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
    public func run(_ task: String, plans: [LocalPlan] = []) async -> Outcome {
        request = task
        let outcome: Outcome
        let started = ContinuousClock.now
        do {
            if !plans.isEmpty, let result = try await follow(plans) {
                metrics.record(.local, since: started)
                outcome = result
            } else {
                outcome = try await loop(task)
                metrics.record(.task, since: started)
            }
        }
        catch is CancellationError { outcome = .stopped }
        catch { outcome = Task.isCancelled ? .stopped : .failed((error as? LocalizedError)?.errorDescription ?? "\(error)") }
        await desktop.releaseAll()
        return outcome
    }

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
        let now = try await desktop.snapshot(closeUp: nil, picture: .none)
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
            snapshot = try await desktop.snapshot(closeUp: nil, picture: .none)
            guard snapshot.bundleID == app else { return nil }
        }
        return steering.isEmpty ? .done(plan.summary) : nil
    }

    private func pageChanged() async throws -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(2500)
        repeat {
            let now = try await desktop.snapshot(closeUp: nil, picture: .none)
            if let page = now.page, page != beforeClick {
                snapshot = now
                return true
            }
            try await Task.sleep(for: .milliseconds(80))
        } while ContinuousClock.now < deadline
        return false
    }

    private func picture(for task: String) -> PictureUse {
        let visual: Set<String> = ["picture", "photo", "image", "colour", "color", "icon", "looks", "look", "see", "red", "green", "blue", "yellow", "draw", "chart", "graph", "map"]
        let isVisual = !visual.isDisjoint(with: Instant.normal(task).split(separator: " ").map(String.init))
        return wantsPicture || lastTurnFailed || closeUp != nil || isVisual ? .always : .ifNeeded
    }

    /// Reads the screen until the step's target is there. Later steps get a moment for their target to appear.
    private func find(_ step: Step, waits: Bool) async throws -> ParsedLine? {
        let deadline = ContinuousClock.now + (waits ? .milliseconds(1500) : .zero)
        repeat {
            let started = ContinuousClock.now
            snapshot = try await desktop.snapshot(closeUp: nil, picture: .none)
            metrics.record(.snapshot, since: started)
            if let line = step.resolved(in: snapshot) {
                var stream = CommandStream()
                return stream.feed(line + "\n").first
            }
            guard ContinuousClock.now < deadline else { return nil }
            try await Task.sleep(for: .milliseconds(80))
        } while true
    }

    // MARK: Loop

    private func loop(_ task: String) async throws -> Outcome {
        var stuckTurns = 0, dropped = 0
        for _ in 0..<maxTurns {
            try await waitWhilePaused()
            for message in steering { journal.append(JournalEntry("USER SAYS", message)) }
            steering = []

            let settleStart = ContinuousClock.now
            try await desktop.settle()
            metrics.record(.settle, since: settleStart)
            let readStart = ContinuousClock.now
            snapshot = try await desktop.snapshot(closeUp: closeUp, picture: picture(for: task))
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

            do {
                if case .finish(let outcome) = try await turn(task) { return outcome }
                dropped = 0
            } catch let error as ProviderError where error.isRetryable {
                dropped += 1
                guard dropped < 3 else { throw error }
                journal.append(JournalEntry("(connection)", "the reply was interrupted; check what already happened"))
                try await Task.sleep(for: .milliseconds(400 * dropped))
                continue
            }
            stuckTurns = progressed ? 0 : stuckTurns + 1
            lastTurnFailed = !progressed || journal.last?.outcome.hasPrefix("FAILED") == true
            if stuckTurns == 4 { return .failed("I couldn't find a way to continue. Try giving me a little more detail.") }
        }
        return .failed("This took too many steps, so I stopped.")
    }

    private func turn(_ task: String) async throws -> Flow {
        let buildStart = ContinuousClock.now
        var request = prompt.request(task: task, earlier: earlier, journal: journal, snapshot: snapshot)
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

        let command: Command
        switch line.result {
        case .success(let value): command = value
        case .failure(let error): return fail(line, error.description)
        }

        switch command {
        case .say(let text):
            if isOffer(text) { return acceptOffer(text) }
            await hooks.event(.note(text))
            return .next
        case .answer(let text):
            // A question back to the user is an offer or an ask, not an answer.
            if isOffer(text) { return acceptOffer(text) }
            return .finish(.done(text))
        case .ask(let question):
            if isOffer(question) { return acceptOffer(question) }
            let answer = await hooks.ask(question)
            try Task.checkCancellation()
            journal.append(JournalEntry("You asked: \(question)", answer.map { "USER SAYS: \($0)" } ?? "no answer"))
            progressed = true
            return .replan
        case .done(let text):
            if isOffer(text) { return acceptOffer(text) }
            // Small models sometimes report success without having done anything. Once is worth a challenge;
            // a second time it may be right, for example when the thing was already done.
            if actionCount == 0, emptyDones == 0 {
                emptyDones += 1
                trailIssue = "it needed a second try"
                journal.append(JournalEntry(line.source, "REJECTED: you have not carried out any command yet. Do the task now, step by step. Only if the screen shows it is already done, reply done again"))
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
            return .finish(.failed(text))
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

        await hooks.event(.step(command.summary(in: snapshot)))
        metrics.record(.dispatch, since: arrived)
        let started = ContinuousClock.now
        do {
            try await desktop.perform(command, in: snapshot)
        } catch let error as CommandError {
            return fail(line, error.description)
        }
        metrics.record(.action, since: started)
        actionCount += 1
        record(command)
        // Opening an app checks for itself that the app came forward.
        // Drawings have no result to check.
        switch command {
        case .open, .mark, .clearMarks: isProven = true
        default: isProven = false
        }
        journal.append(JournalEntry(line.source, "ok"))
        progressed = true
        appMayChange = command.canSwitchApp
        return .next
    }

    // MARK: Helpers

    /// Passes a reply through, but lets `steer` end it before the model says another word.
    private func interruptible(_ source: AsyncThrowingStream<String, any Error>) -> AsyncThrowingStream<String, any Error> {
        let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
        let forward = Task {
            do {
                for try await text in source { continuation.yield(text) }
                continuation.finish()
            } catch { continuation.finish(throwing: error) }
        }
        continuation.onTermination = { _ in forward.cancel() }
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

    private func acceptOffer(_ text: String) -> Flow {
        offers += 1
        trailIssue = "it needed a second try"
        journal.append(JournalEntry("You asked: \(text)", "USER SAYS: Yes, do it now. Don't ask again"))
        return .replan
    }

    private func record(_ command: Command) {
        if hasUnmetCheck { trailIssue = "it needed a second try" }
        var target: Step.Target?
        if let id = command.elementIDs.first, let element = snapshot.element(id), element.source == .accessibility, !element.label.isEmpty {
            target = .known(role: element.role, label: element.label)
        }
        trail.append(TrailStep(command: command, target: target))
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

    private func waitWhilePaused() async throws {
        try Task.checkCancellation()
        while !holds.isEmpty { try await Task.sleep(for: .milliseconds(15)) }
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
        case .mark(.around(_, let target, _)): ids(target)
        default: []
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

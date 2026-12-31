import AppKit
import AssistantCore
import AVFoundation
import Observation
import os
import ServiceManagement

enum Phase: Equatable {
    case idle
    case working(String)
    case paused
    case confirming(String)
    case asking(String)
    case finished(String, succeeded: Bool)

    var isRunning: Bool {
        switch self {
        case .working, .paused, .confirming, .asking: true
        case .idle, .finished: false
        }
    }
}

enum TestState: Equatable {
    case idle, running
    case passed(ConnectionReport)
    case failed(String)
}

@MainActor @Observable final class AppModel {
    var settings = AppSettings.load() {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            if settings.shortcut != oldValue.shortcut { registerShortcut() }
            if settings.connection != oldValue.connection, settings.connection == .chatGPT, planEmail == nil { Task { await loadPlan() } }
            if settings.connection != oldValue.connection, settings.connection == .claudeCode { Task { await loadClaude() } }
            if oldValue.connection == .claudeCode, settings.connection != .claudeCode { Task { await ClaudeSessions.shared.forget() } }
            if settings.testKey != oldValue.testKey { testState = .idle }
            if settings.voice != oldValue.voice { voiceSettingsChanged(from: oldValue.voice) }
            if settings.stopsWith != oldValue.stopsWith {
                monitor?.setStopKey(settings.stopsWith)
                talkKey.waitsForThird = settings.stopNeedsThree
            }
        }
    }
    private(set) var phase = Phase.idle {
        didSet {
            guard phase != oldValue else { return }
            stayAwake()
            onPhaseChange()
        }
    }
    private(set) var planEmail: String?
    private(set) var planModels: [PlanModel] = []
    private(set) var planError: String?
    private(set) var isSigningIn = false
    /// Who is signed in to Claude Code. Nil while unknown or signed out.
    private(set) var claude: ClaudeCode.Account?
    private(set) var claudeError: String?
    private(set) var claudeModels = ClaudeCode.usual
    private(set) var isAskingClaude = false
    private(set) var testState = TestState.idle
    private(set) var shortcutIsTaken = false
    var draft = ""

    let permissions = Permissions()
    let metrics = Metrics()
    let voice = VoiceSession()
    let learned = LearnedTasks()
    let memory = MemoryStore()
    let learner = VoiceLearner()
    let wakeRecorder = WakeRecorder()
    let updater = Updater()
    static let downloads = URL(string: "https://github.com/darshan260802/spaceleap/releases/latest")!
    let speechModels = SpeechLibrary()
    private(set) var voiceProfile: VoiceProfile?
    /// A short hint shown when a spoken approval needs a click.
    private(set) var hint: String?
    /// Something to tell the user without getting in the way of the task, shown for a moment.
    private(set) var notice: String?
    /// The question on the bar is whether to keep personal details.
    private(set) var asksToSave = false
    /// Something heard that wasn't a request.
    private(set) var passing: String?
    /// Whether any part of the pill can be seen.
    var isOnScreen = false
    /// The user held the shield: nothing is asked until the bar closes.
    private(set) var allowsForNow = false
    var allowsEverything: Bool { settings.allowsEverything || allowsForNow }
    /// Goes up each time the user pokes the character.
    private(set) var pokes = 0
    /// Where Spaceleap points at the moment, with a top-left origin.
    @ObservationIgnored var ownPointer: () -> CGPoint? = { nil }
    var isTalking: Bool { speaker.isSpeaking && !speaker.isPaused }
    /// Goes up with every step taken, which makes the character leap.
    private(set) var leaps = 0
    /// True while the model is being waited for, as opposed to something being done.
    private(set) var isThinking = false
    /// When it began to think, for showing how long that has been.
    private(set) var thinkingSince = Date.now
    /// The request being worked on, kept on screen until it is finished.
    private(set) var spoken = SpokenRequest()

    @ObservationIgnored var onPhaseChange: () -> Void = {}
    @ObservationIgnored var showSettings: () -> Void = {}
    @ObservationIgnored var showSettingsPage: (SettingsPage) -> Void = { _ in }
    /// Starts the setup from its first step.
    @ObservationIgnored var showSetup: () -> Void = {}
    /// True clears everything, false leaves boards and other lasting drawings up.
    @ObservationIgnored var clearDrawings: (Bool) -> Void = { _ in }
    @ObservationIgnored var hasLastingDrawings: () -> Bool = { false }
    @ObservationIgnored var drawings: () -> [Drawing] = { [] }
    @ObservationIgnored var closeLauncher: () -> Void = {}
    @ObservationIgnored var closeWindows: () -> Void = {}
    /// Shows the bar without taking the keyboard. Returns whether it was hidden before.
    @ObservationIgnored var showLauncher: () -> Bool = { false }
    @ObservationIgnored private let auth = ChatGPTAuth()
    @ObservationIgnored private let desktop: LiveDesktop
    @ObservationIgnored private var monitor: InputMonitor?
    @ObservationIgnored private var runner: TaskRunner?
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var runID = 0
    @ObservationIgnored private let talkKey = TalkKey()
    @ObservationIgnored private let wake = WakeListener()
    private enum Talk: Equatable { case none, held, closing }
    /// What the talk key is doing. While it is held, everything heard is meant for Spaceleap.
    private var talk = Talk.none
    /// Whether the microphone was on, and the bar shown, before the key was held.
    @ObservationIgnored private var wasLive = false
    @ObservationIgnored private var openedByTalk = false
    @ObservationIgnored private var talkID = 0
    @ObservationIgnored private var waking: Task<Void, Never>?
    /// Something was asked for since the wake phrase.
    @ObservationIgnored private var hasWokenRequest = false
    /// The microphone is open only because something is or will be read aloud.
    @ObservationIgnored private var listensAlong = false
    @ObservationIgnored private var along: Task<Void, Never>?
    /// The recording of the request so far has other people in it, so it can't be read again as a whole.
    @ObservationIgnored private var isMixed = false
    /// Further parts of the request the model is being asked about.
    @ObservationIgnored private var pieces = SpokenPieces<(text: String, whole: String?)>()
    let speaker = Speaker()
    /// What was heard last and what became of it, so nobody has to guess why nothing happened. Only here in memory, and gone when the app closes.
    struct Heard: Identifiable { let id = UUID(), time = Date(), text: String; var result: String }
    private(set) var lastHeard: [Heard] = []

    private func note(_ text: String, _ result: String) {
        if let index = lastHeard.firstIndex(where: { $0.text == text }), lastHeard[index].time.timeIntervalSinceNow > -30 { lastHeard[index].result = result }
        else { lastHeard = Array(([Heard(text: text, result: result)] + lastHeard).prefix(12)) }
    }
    func forgetHeard() { lastHeard = [] }

    /// Goes up with every question whether a step may be taken.
    @ObservationIgnored private var askedCount = 0
    @ObservationIgnored private var aloud = Aloud()
    /// What is said over a reply being read, until it is known whether the user is cutting in.
    @ObservationIgnored private var interruption = Interruption()
    @ObservationIgnored private var overWords = ""
    @ObservationIgnored private var stopping = Stopping()
    /// The phrase being said began while a reply was read.
    @ObservationIgnored private var beganOver = false
    /// The user cut in, and the rest of that sentence is still to come. It is meant for Spaceleap.
    @ObservationIgnored private var hasCutIn = false
    /// Whether the reply is silent for the user, and what it waits for.
    @ObservationIgnored private var hold = ReplyHold()
    @ObservationIgnored private var holdCheck: Task<Void, Never>?
    /// When somebody last spoke close to the microphone.
    @ObservationIgnored private var closeAt = -Double.infinity
    /// A reply that came while the talk key was held, and what the bar showed with it.
    @ObservationIgnored private var held: (text: String, phase: Phase)?
    @ObservationIgnored private var earlier: [(entry: JournalEntry, time: Date)] = []
    @ObservationIgnored private var currentTask = ""
    /// What was done for the request that just ended.
    @ObservationIgnored private var lastSteps: [String] = []
    /// The words in names of apps and sites, in small letters.
    @ObservationIgnored private var knownNames: Set<String> = []
    /// False once a part of the request was typed.
    @ObservationIgnored private var isAllSpoken = false
    @ObservationIgnored private var pauseCheck: Task<Void, Never>?
    /// Asks whether what was heard was meant for Spaceleap.
    @ObservationIgnored private var meantCheck: Task<Void, Never>?
    @ObservationIgnored private var lastRefusal = ContinuousClock.now - .seconds(60)
    /// When the user has been quiet for long enough that they are probably done.
    @ObservationIgnored private var actsAt = ContinuousClock.now
    /// What the last pause sounded like, and when it began.
    @ObservationIgnored private var lastPause: (finished: Double?, since: ContinuousClock.Instant) = (nil, .now)
    /// The browser Spaceleap last worked in, for requests like "play the first one" made from another app.
    @ObservationIgnored private var lastBrowser: String?
    @ObservationIgnored private var launcherIsKey = false
    @ObservationIgnored private var silence: Task<Void, Never>?
    @ObservationIgnored private var takeover: Task<Void, Never>?
    @ObservationIgnored private var rest: Task<Void, Never>?
    @ObservationIgnored private var signIn: Task<Void, Never>?
    /// Models whose pointing was checked since the app opened.
    @ObservationIgnored private var measured: Set<String> = []
    @ObservationIgnored private var confirmation: CheckedContinuation<Bool, Never>?
    /// The question on the bar is about loosening one of its own protections.
    @ObservationIgnored private var asksAboutItself = false
    @ObservationIgnored private var question: CheckedContinuation<String?, Never>?
    /// Keeps the Mac awake while a task works.
    @ObservationIgnored private var awake: (any NSObjectProtocol)?
    @ObservationIgnored private var finishedAt = ContinuousClock.now
    /// Says when tasks begin and why they end, never what they were about.
    private static let log = Logger(subsystem: "app.spaceleap", category: "task")

    init(hooks: DesktopHooks) {
        desktop = LiveDesktop(hooks: hooks)
        voice.onBegan = { [weak self] in self?.speechBegan() }
        voice.onTurn = { [weak self] in self?.heard($0) }
        voice.onWords = { [weak self] in self?.hearing($0) }
        voice.onVoice = { [weak self] in self?.recognised($0) }
        speaker.onBegin = { [weak self] in self?.listenAlong() }
        voice.onClose = { [weak self] in self?.heardClose($0) }
        voice.onOther = { [weak self] in self?.otherSpeaks() }
        talkKey.onEvent = { [weak self] in self?.talked($0) }
        talkKey.onDouble = { [weak self] in self?.switchTalkMode() }
        talkKey.waitsForThird = settings.stopNeedsThree
        wake.onHeard = { [weak self] in self?.woken($0) ?? false }
        voice.continues = { [weak self] in
            guard let self else { return false }
            return phase.isRunning && spoken.isOpen && isAllSpoken
        }
        voice.mix = { [weak self] in
            let names = self?.knownNames ?? []
            return MixedSpeech.mix($0, $1) { names.contains($0) || EnglishWords.contains($0) }
        }
        speechModels.onReady = { [weak self] in
            if self?.isListening == true { self?.prepareSpeechModel() }
        }
    }

    func start() {
        registerShortcut()
        voiceProfile = VoiceProfile.load()
        memory.load()
        talkKey.watch(settings.voice.talkKey)
        waitForWakePhrase()
        updater.settings = { [weak self] in self?.settings.updates ?? UpdateSettings() }
        updater.activity = { [weak self] in
            guard let self else { return Activity() }
            return Activity(isWorking: phase.isRunning, isTalking: talk != .none || !voice.words.isEmpty || isTalking, hasDraft: !draft.isEmpty)
        }
        updater.start()
        Task {
            try? await Task.sleep(for: .seconds(2))
            prepareTalkKey()
        }
        KeyMap.shared.reload()
        Task.detached(priority: .background) {
            MenuBar.check()
            TextReader.warmUp()
        }
        if settings.connection == .chatGPT { Task { await loadPlan() } }
        if settings.connection == .claudeCode { Task { await loadClaude() } }
        // Earlier tasks already show which browser the user wants.
        if settings.browser.isEmpty, let named = learned.browser, let name = AppIndex.exactName(named) { settings.browser = name }
    }

    private func registerShortcut() { shortcutIsTaken = !HotKey.shared.register(settings.shortcut) }

    // MARK: Running a task

    /// Signed in where that is needed, and a model chosen.
    var hasModel: Bool {
        !(settings.connection == .chatGPT && planEmail == nil) && !(settings.connection == .claudeCode && claude == nil) && !settings.provider.model.isEmpty
    }

    /// Why a task can't start yet, in words the user can act on.
    var blocker: String? {
        if !permissions.allGranted { return "\(Brand.name) needs two permissions before it can help." }
        if settings.connection == .chatGPT, planEmail == nil { return "Connect a model to get started." }
        if settings.connection == .claudeCode, claude == nil { return isAskingClaude ? "Connecting to Claude Code…" : "Connect Claude Code in Settings to get started." }
        if settings.provider.model.isEmpty { return "Choose a model to get started." }
        return nil
    }

    func launcherOpened() {
        refreshPermissions()
        rest?.cancel()
        // A bar that opens for typing has the microphone off until the user talks.
        if settings.voice.opening == .types, !isListening { aloud.micOff() } else { aloud.micOn() }
        guard blocker == nil else { return }
        // Loading the voice takes a moment, and the microphone that used to start it may stay off.
        if settings.voice.speaksReplies { speaker.prepare(settings.voice.reply, locale: settings.voice.locale) }
        measurePointing()
        let client = client()
        Task { await desktop.prepare() }
        client.warmUp(for: prompt(isHeard: false).instructions)
        if settings.voice.opening != .types { client.warmUp(for: Addressed.instructions) }
    }

    func launcherClosed() {
        guard !phase.isRunning else { return }
        // With the pill gone there is nothing left to say "Clear" to.
        clearDrawings(true)
        // The reply may still be read, and can still be talked over.
        if speaker.isSpeaking, isListening {
            listensAlong = true
            closeAfterReply()
        } else { stopListening() }
        if case .finished = phase { phase = .idle }
        restSoon()
        waitForWakePhrase()
    }

    func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if deliver(text) { draft = "" }
    }

    /// Routes typed or spoken words to whatever needs them now.
    @discardableResult private func deliver(_ text: String, isSpoken: Bool = false, isCertain: Bool = true, whole: String? = nil) -> Bool {
        refreshPermissions()
        if case .asking = phase { answer(text); return true }
        if !phase.isRunning, let greeting = Greeting.reply(to: text) {
            leaps += 1
            phase = .finished(greeting, succeeded: true)
            reply(greeting)
            return true
        }
        guard phase.isRunning || blocker == nil else { return false }
        isAllSpoken = isSpoken && (isAllSpoken || !phase.isRunning)
        switch spoken.add(SpokenTidy.withoutEnding(text), whole: isAllSpoken ? whole.map(SpokenTidy.withoutEnding) : nil, isRunning: phase.isRunning) {
        case .start(let request):
            if phase.isRunning { abandonRun() } else { speaker.newRequest() }
            begin(request, isCertain: isCertain)
        case .steer(let change):
            let runner = runner
            forgetReplay()
            Task { await runner?.steer(change) }
        }
        return true
    }

    /// Drops a run that hasn't done anything yet, because the user is still adding to the request.
    private func abandonRun() {
        run?.cancel()
        meantCheck?.cancel()
        settleQuestions()
        takeover?.cancel()
        runner = nil
        run = nil
        runID += 1
    }

    /// `isCertain` is false when the words may have been people talking to each other. The model then decides.
    private func begin(_ task: String, isCertain: Bool) {
        guard watchInput() else {
            phase = .finished("\(Brand.name) couldn't watch for your Stop key, so it didn't start. Check Accessibility permission.", succeeded: false)
            return
        }
        rest?.cancel()
        clearDrawings(false)
        currentTask = task
        earlier.removeAll { $0.time < .now - 1800 }
        closeWindows()
        KeyMap.shared.reload()

        var blocked = Set(settings.blockedApps.map(\.id))
        blocked.insert(Bundle.main.bundleIdentifier ?? "app.spaceleap.Spaceleap")
        let hidden = blocked
        let config = settings.provider, coordinates = settings.coordinates
        runID += 1
        let id = runID
        var hooks = RunnerHooks(
            event: { [weak self] event in await self?.show(event, id) },
            confirm: { [weak self] reason in
                guard let self else { return false }
                if await allowsEverything { return true }
                return await confirm(reason, id)
            },
            ask: { [weak self] text in await self?.ask(text, id) }
        )
        hooks.confirmOwn = { [weak self] reason in await self?.confirm(reason, id) ?? false }
        hooks.own = { [weak self] action in await self?.perform(action) }
        hooks.memory = { [weak self] action in await self?.perform(action) }
        hooks.save = { [weak self] question, details in await self?.askToSave(details, question, id) ?? false }
        // These go straight to the keeper and never wait for the interface, nor the interface for them.
        let keeper = memory.keeper, recent = earlier.first?.time ?? .now
        hooks.recall = { await keeper.savedDetails() }
        hooks.notes = { await keeper.notes(for: $0, recent: recent) }
        hooks.search = { await keeper.search($0) }
        let runner = TaskRunner(desktop: desktop, model: client(), prompt: prompt(isHeard: !isCertain),
                                rules: RiskRules(blockedApps: blocked, coordinates: coordinates), hooks: hooks, drawer: DrawingProcess.run,
                                earlier: earlier.suffix(10).map(\.entry), metrics: metrics, drawsByPosition: settings.drawsByPosition, thinkingLimit: settings.thinkingLimit > 0 ? .seconds(settings.thinkingLimit * 60) : nil)
        self.runner = runner
        isThinking = true
        phase = .working(isListening ? "Listening" : "Looking at your screen")

        let plans = plans(for: task)
        Self.log.notice("Task \(id) began")
        // Only speech is misheard. What was typed is meant as it is.
        let meant = isListening ? SoundAlike.corrected(task, names: AppIndex.names() + SoundAlike.sites) : nil
        let corrected = meant.map { (task: $0, plans: self.plans(for: $0)) }
        let speed = settings.pointerSpeed, browser = settings.browser, ownPointer = settings.usesOwnPointer
        // Thinking starts now, but acting waits until the user has clearly finished. Letting go of the talk key says it at once.
        let waits = isAllSpoken && talk != .closing
        let isKnown = !plans.isEmpty && plans.allSatisfy { $0.isEasyToRedo || !$0.isOpenEnded }
        actsAt = lastPause.since + .seconds(settings.voice.pace.wait(after: task, finished: lastPause.finished, isKnown: isKnown))
        run = Task {
            if !pieces.isEmpty { await runner.hold("pieces") }
            if waits {
                await runner.hold("pause")
                confirmPause()
            }
            await desktop.configure(imageWidth: config.imageWidth, speed: speed, usesOwnPointer: ownPointer, hidden: hidden, browser: browser)
            await desktop.set(coordinates: coordinates)
            let outcome = await runner.run(task, plans: plans, corrected: corrected)
            if id == runID { lastSteps = await runner.steps }
            if case .done(let text) = outcome, id == runID, settings.learnsTasks {
                if let lesson = await runner.lesson(for: runner.request, summary: text) {
                    learned.add(lesson)
                    learned.note = nil
                } else if let issue = await runner.trailIssue, issue != "it was already known" { learned.note = "“\(task)” wasn't learned: \(issue)." }
            }
            guard id == runID else { return }
            finish(outcome, id)
            // The user has the result by now, so this holds up nothing.
            await keep(outcome, runner)
        }
    }

    /// Notes what was asked. A way the user taught is kept in their own words if the model didn't write it down.
    private func keep(_ outcome: Outcome, _ runner: TaskRunner) async {
        let request = await runner.request, used = await runner.used, taught = await runner.hasLearned ? nil : Teaching.steps(in: runner.guidance)
        // It may have been switched off, by the task itself.
        guard settings.remembers else { return }
        switch outcome {
        case .done:
            await memory.keeper.finished(request, worked: true, used: used)
            if let taught { _ = await perform(.learn(request, steps: taught)) }
        case .failed: await memory.keeper.finished(request, worked: false, used: used)
        case .stopped, .overheard: break
        }
    }

    private func perform(_ action: MemoryAction) async -> String? {
        guard settings.remembers else { return "the memory is switched off" }
        let problem = await memory.keeper.perform(action)
        // A quick way learned earlier must not get ahead of the one just taught.
        if problem == nil, case .learn(let task, _) = action { learned.plans(for: task).compactMap(\.lessonID).forEach(learned.forget) }
        return problem
    }

    /// Also what the model still has in its open conversation, and the requests of the last half hour.
    func forgetEverything() {
        Task { [keeper = memory.keeper] in await keeper.forgetEverything() }
        learned.forgetAll()
        earlier = []
        if settings.connection == .claudeCode, !phase.isRunning { Task { await ClaudeSessions.shared.forget() } }
    }

    /// What is remembered is filled in by the runner, once it knows that the model is needed.
    private func prompt(isHeard: Bool) -> PromptBuilder {
        PromptBuilder(customInstructions: settings.customInstructions, coordinates: settings.coordinates, isHeard: isHeard, isSpoken: settings.voice.speaksReplies, own: ownSettings,
                      notes: settings.remembers ? Notes() : nil)
    }

    /// What can be done for these words without asking the model.
    private func plans(for task: String) -> [LocalPlan] {
        // The user taught a way of their own for this. Only what was learned from doing it that way may be quicker.
        if settings.remembers, memory.hasWay(for: task) { return settings.learnsTasks ? learned.plans(for: task) : [] }
        var plans = [Noughts.plan(for: task, on: drawings())].compactMap { $0 } + Web.plans(for: task) + Ordinal.plan(for: task, returnTo: lastBrowser)
        if settings.learnsTasks { plans += learned.plans(for: task) }
        if let instant = Instant.plan(for: task, app: AppIndex.exactName) { plans.append(instant) }
        return plans
    }

    /// Held long enough on purpose. Whatever is being asked right now is allowed too.
    func allowForNow() {
        guard !allowsForNow else { return }
        allowsForNow = true
        leaps += 1
        if case .confirming = phase, !asksAboutItself { decide(true) } else if !phase.isRunning { letPass("I won’t ask until you close me", for: .milliseconds(2600)) }
    }

    func askAgain() {
        guard allowsForNow else { return }
        allowsForNow = false
        if !phase.isRunning { letPass("I’ll ask first again", for: .milliseconds(1800)) }
    }

    /// The bar is gone, and what was allowed for as long as it was open goes with it.
    func barClosed() { allowsForNow = false }

    func poke() {
        pokes += 1
        guard phase == .idle, voice.words.isEmpty else { return }
        let words = ["Hi! Where to?", "That tickles!", "I’m all yours", "Again? Fine by me"]
        letPass(words[(pokes - 1) % words.count])
    }

    /// Everything ends at once: actions, listening and speaking.
    func stopAll() {
        // The way out for when something goes wrong, so from here on it asks again.
        allowsForNow = false
        stopListening()
        let wasRunning = phase.isRunning
        stop(.key)
        if !wasRunning { closeLauncher() }
    }

    enum StopCause: String { case button, key, voice }

    func stop(_ cause: StopCause = .button) {
        speaker.stop()
        forgetCutIn()
        clearDrawings(true)
        pauseCheck?.cancel()
        guard phase.isRunning else { return }
        pieces.clear()
        remember("stopped by the user")
        forgetReplay()
        run?.cancel()
        settleQuestions()
        // Let go of keys and buttons at once rather than after the current step unwinds.
        Task { await desktop.releaseAll() }
        cleanUp()
        Self.log.notice("Task \(self.runID) stopped by \(cause.rawValue, privacy: .public)")
        runID += 1
        finishedAt = .now
        defer { waitForSpeech() }
        guard cause != .voice else {
            // It may have been misheard, so this stays up until the user has seen it.
            phase = .finished("I heard “Stop”, so I stopped.", succeeded: false)
            return
        }
        let ended = Phase.finished("Stopped", succeeded: false), id = runID
        phase = ended
        Task {
            try? await Task.sleep(for: .milliseconds(1600))
            if id == runID, phase == ended { phase = .idle }
        }
    }

    /// The screen has to be on to be read, and macOS puts a Mac that nobody touches to sleep within minutes.
    /// While it waits for an answer the Mac may sleep as usual.
    private func stayAwake() {
        if case .working = phase {
            if awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Working on a task") }
        } else if let awake {
            ProcessInfo.processInfo.endActivity(awake)
            self.awake = nil
        }
    }

    private func finish(_ outcome: Outcome, _ id: Int) {
        guard id == runID else { return }
        pieces.clear()
        cleanUp()
        finishedAt = .now
        let word = switch outcome { case .done: "done"; case .failed: "failed"; case .stopped: "cut off"; case .overheard: "not meant for it" }
        Self.log.notice("Task \(id) ended: \(word, privacy: .public)")
        settleWoken(isOver: true)
        switch outcome {
        case .done(let text):
            remember("done: \(text)")
            phase = .finished(text, succeeded: true)
            reply(text)
        case .failed(let text):
            remember("failed: \(text)")
            phase = .finished(text, succeeded: false)
            reply(text)
        case .stopped:
            // The user's own stop never gets here, so something else cut it off, and that must not go unnoticed.
            remember("cut off before it was finished")
            let words = "I was cut off before I finished. Ask me again and I’ll carry on."
            phase = .finished(words, succeeded: false)
            reply(words)
        case .overheard:
            let words = currentTask
            phase = .idle
            letPass(words)
        }
        restSoon()
        waitForSpeech()
    }

    private func cleanUp() {
        takeover?.cancel()
        meantCheck?.cancel()
        runner = nil
        run = nil
        stopWatchingIfIdle()
    }

    /// Stopping or correcting a repeated task means the lesson was wrong.
    private func forgetReplay() {
        guard let runner else { return }
        Task { if let id = await runner.lessonID { learned.forget(id) } }
    }

    private func remember(_ outcome: String) {
        // Naming the app lets a later "play the first one" find its way back.
        let front = NSWorkspace.shared.frontmostApplication
        let place = front?.localizedName.map { " [in \($0)]" } ?? ""
        if let front, let url = front.bundleURL, AppIndex.browsers().contains(url) { lastBrowser = url.deletingPathExtension().lastPathComponent }
        let steps = lastSteps.isEmpty ? "" : " [steps: \(lastSteps.joined(separator: "; "))]"
        lastSteps = []
        earlier.append((JournalEntry(currentTask, outcome + place + steps), .now))
        if earlier.count > 12 { earlier.removeFirst() }
    }

    // MARK: Watching for Stop and takeover

    private func watchInput() -> Bool {
        if monitor != nil { return true }
        let new = InputMonitor { [weak self] signal in
            Task { @MainActor in self?.handle(signal) }
        }
        guard new.start() else { return false }
        new.setStopKey(settings.stopsWith)
        new.setIgnoresKeyboard(launcherIsKey)
        new.setIgnoresMovement(settings.usesOwnPointer)
        monitor = new
        return true
    }

    private func stopWatchingIfIdle() {
        guard runner == nil, !voice.state.isActive else { return }
        monitor?.stop()
        monitor = nil
    }

    // MARK: Voice

    var isListening: Bool { voice.state.isActive }

    func startListening() { startListening(with: nil) }

    /// With `open`, the microphone that heard the wake phrase stays on. Somebody who starts it wants to talk, so a reply being read ends,
    /// unless it only changes how it listens.
    private func startListening(with open: Handover?, endsReply: Bool = true) {
        guard !isListening else {
            // It was only open for a reply. From now on the user wants it.
            guard endsReply, listensAlong else { return }
            (listensAlong, hint) = (false, nil)
            along?.cancel()
            aloud.micOn()
            speaker.stop()
            return waitForSpeech()
        }
        aloud.micOn()
        if endsReply { speaker.stop() }
        wake.stop()
        if endsReply { hint = nil }
        let names = [Brand.name] + (open == nil ? [] : [settings.voice.wakePhrase]) + AppIndex.names()
        knownNames = Set((names + SoundAlike.sites).flatMap { $0.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) })
        speechModels.refresh()
        prepareSpeechModel()
        if settings.voice.speaksReplies { speaker.prepare(settings.voice.reply, locale: settings.voice.locale) }
        var setup = setup(names, forKey: talk == .held)
        if open != nil { setup.wakePhrases = settings.voice.wakePhrases }
        voice.start(setup, with: open)
        _ = watchInput()
        waitForSpeech()
    }

    /// Whoever holds the key is the user, so with it no voice is turned away.
    private func setup(_ names: [String], forKey: Bool) -> VoiceSession.Setup {
        VoiceSession.Setup(locale: settings.voice.locale, vocabulary: Array(names.prefix(151)), names: settings.voice.wakePhrases, profile: settings.voice.onlyMe && !forKey ? voiceProfile : nil, strictness: settings.voice.strictness,
                           usesModel: settings.voice.usesModel, second: settings.voice.namesLocale, isPlain: forKey)
    }

    /// Gets ready for the first press of the talk key.
    private func prepareTalkKey() {
        guard settings.voice.talkKey != .off, blocker == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        voice.prepare(setup([Brand.name] + AppIndex.names(), forKey: true))
    }

    /// Loads the downloaded model if it is chosen and there. Apple's recogniser listens until it is ready.
    private func prepareSpeechModel() {
        guard settings.voice.usesModel, let file = speechModels.file(for: settings.voice.recogniser) else { return }
        let names = Array(([Brand.name] + AppIndex.names() + SoundAlike.sites).prefix(250))
        Task { await Transcriber.shared.prepare(file, names: names) }
    }

    /// The user switched the microphone off by hand, which silences replies unless they chose otherwise. Everything else that closes it doesn't.
    func mute() {
        aloud.micOff()
        if !settings.voice.speaksWhenOff { speaker.stop() }
        stopListening()
    }

    func stopListening() {
        silence?.cancel()
        along?.cancel()
        listensAlong = false
        forgetCutIn()
        voice.stop()
        Task { await Transcriber.shared.rest() }
        let runner = runner
        pauseCheck?.cancel()
        Task {
            await runner?.release("speaking")
            await runner?.release("pause")
        }
        stopWatchingIfIdle()
        waitForWakePhrase()
    }

    // MARK: Holding a key to talk

    private func voiceSettingsChanged(from old: VoiceSettings) {
        let now = settings.voice
        if now.talkKey != old.talkKey { talkKey.watch(now.talkKey) }
        if (now.wakes, now.wakePhrases, now.onlyMe, now.language, now.strictness) != (old.wakes, old.wakePhrases, old.onlyMe, old.language, old.strictness) {
            wake.stop()
            waitForWakePhrase()
        }
        // Whose voice counts is settled when listening starts.
        if isListening, talk == .none, now.onlyMe != old.onlyMe || now.language != old.language || now.recogniser != old.recogniser || now.strictness != old.strictness {
            stopListening()
            startListening(with: nil, endsReply: false)
        }
        if (now.talkKey, now.language, now.recogniser, now.namesLanguage) != (old.talkKey, old.language, old.recogniser, old.namesLanguage) { prepareTalkKey() }
        // From now on the key opens the microphone.
        if isListening, talk == .none, now.opening == .waitsForKey, old.opening != .waitsForKey { stopListening() }
    }

    /// Also starts what was waiting for a permission.
    func refreshPermissions() {
        let before = (permissions.accessibility, permissions.allGranted, permissions.microphone)
        permissions.refresh()
        if permissions.accessibility != before.0 { talkKey.watch(settings.voice.talkKey) }
        if (permissions.allGranted, permissions.microphone) != (before.1, before.2) {
            prepareTalkKey()
            waitForWakePhrase()
        }
    }

    private var isRecordingVoice: Bool {
        if case .reading = learner.state { return true }
        if case .listening = wakeRecorder.state { return true }
        return false
    }

    /// What the bar says while the microphone waits for the key.
    var talkHint: String? { settings.voice.opening == .waitsForKey ? "Hold \(settings.voice.talkKey.title) to talk" : nil }
    var isTalkKeyHeld: Bool { talk == .held }

    /// Live voice or holding the key, whatever is going on. A task under way isn't touched.
    private func switchTalkMode() {
        guard settings.voice.switchesByKey, talk == .none, !isRecordingVoice, blocker == nil else { return }
        let isLive = settings.voice.opening != .listens
        // Changing the setting closes the microphone when it has to.
        settings.voice.opening = isLive ? .listens : .waitsForKey
        let wasHidden = showLauncher()
        if isLive { startListening() }
        let words = isLive ? "Live. Just talk." : "Hold \(settings.voice.talkKey.title) to talk"
        guard phase == .idle else { return announce(words) }
        letPass(words)
        guard wasHidden, !isLive else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(1700))
            if talk == .none, phase == .idle, !isListening, draft.isEmpty { closeLauncher() }
        }
    }

    private func announce(_ text: String) {
        notice = text
        Task {
            try? await Task.sleep(for: .seconds(3))
            if notice == text { notice = nil }
        }
    }

    private func talked(_ event: TalkKeyGate.Event) {
        switch event {
        // Counted by the key itself.
        case .tapped: break
        case .began:
            guard talk == .none, !isRecordingVoice else { return }
            wasLive = isListening
            openedByTalk = showLauncher()
            guard blocker == nil else { return }
            talk = .held
            held = nil
            talkID += 1
            aloud.micOn()
            speaker.stop()
            forgetCutIn()
            pauseCheck?.cancel()
            silence?.cancel()
            let runner = runner
            Task { await runner?.hold("speaking") }
            if !wasLive { startListening() }
        case .cancelled:
            guard talk == .held else { return }
            endTalk()
        case .ended:
            guard talk == .held else { return }
            talk = .closing
            let id = talkID, closes = !wasLive
            Task {
                // Most people let go a moment before the last word is out.
                try? await Task.sleep(for: .milliseconds(220))
                guard id == talkID, talk == .closing else { return }
                let isComing = await voice.flush(closes: closes)
                guard id == talkID, talk == .closing else { return }
                if isComing { try? await Task.sleep(for: .seconds(8)) }
                // Otherwise the words have ended it already.
                if id == talkID, talk == .closing { endTalk() }
            }
        }
    }

    private func endTalk() {
        talk = .none
        talkID += 1
        defer { readHeld() }
        if wasLive {
            let runner = runner
            Task {
                await runner?.release("speaking")
                await runner?.release("pause")
            }
            waitForSpeech()
        } else {
            // What went wrong stays up to be read.
            if case .failed = voice.state { return }
            stopListening()
        }
        guard openedByTalk, phase == .idle else { return }
        // Nothing to do, so the bar goes again. Words that asked for nothing are shown for a moment first.
        let id = talkID
        Task {
            if passing != nil { try? await Task.sleep(for: .milliseconds(1700)) }
            if id == talkID, talk == .none, phase == .idle, !isListening, draft.isEmpty { closeLauncher() }
        }
    }

    // MARK: Wake phrase

    /// Listens for the phrase whenever nothing else uses the microphone.
    private func waitForWakePhrase() {
        waking?.cancel()
        guard settings.voice.wakes else { return wake.stop() }
        waking = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, !isListening, !isRecordingVoice, talk == .none, blocker == nil else { return }
            wake.start(phrases: settings.voice.wakePhrases, locale: settings.voice.locale)
        }
    }

    /// "Jarvis, open YouTube" in one breath, or with a pause in it. Everything since the phrase is listened to again from its beginning,
    /// so it makes no difference how long the bar takes to appear.
    private func woken(_ open: Handover) -> Bool {
        _ = showLauncher()
        guard blocker == nil, !isListening, !isRecordingVoice, talk == .none else { return false }
        hasWokenRequest = false
        startListening(with: open)
        // By the time the sentence ends, the screen and the connection are ready.
        if !phase.isRunning { Task { await desktop.prepare() } }
        return true
    }

    /// Once the request is under way, listening goes on the way the user chose, or ends.
    private func settleWoken(isOver: Bool = false) {
        guard voice.isWoken, hasWokenRequest, talk == .none, isOver || !(phase.isRunning && spoken.isOpen) else { return }
        let goesOn = settings.voice.opening == .listens
        guard goesOn || settings.voice.speaksReplies else { return stopListening() }
        // The same session goes on, so nothing said in between is lost.
        voice.settle()
        listensAlong = !goesOn
        if !speaker.isSpeaking { Task { await voice.cancelEcho() } }
        if listensAlong { closeAfterReply() }
    }

    /// Whoever is being read to can always say something, however the request came in. Opens the microphone for that long, or gives the open one echo
    /// cancellation. Nil when there is nothing to wait for before the reply begins.
    private func listenAlong() -> Task<Void, Never>? {
        let isLive = settings.voice.opening == .listens
        let ears = isListening ? Ears.open(isClean: voice.isClean) : settings.voice.wakes ? .wakePhrase : .closed
        let mayListen = Ears.mayListen(isMuted: aloud.isMicOff, wakes: settings.voice.wakes, isLive: isLive) && !isRecordingVoice && blocker == nil
            && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let change = ears.change(mayListen: mayListen, isKeyHeld: talk != .none)
        Self.log.notice("A reply begins. Listening: \(String(describing: ears), privacy: .public), to do: \(String(describing: change), privacy: .public), may listen: \(mayListen), knows the voice: \(self.knowsVoice)")
        switch change {
        case .none: return nil
        case .open:
            startListening(with: nil, endsReply: false)
            listensAlong = !isLive
            if listensAlong { closeAfterReply() }
        case .cancelEcho: break
        }
        return Task {
            await voice.cancelEcho()
            Self.log.notice("Listening to the user during the reply: \(self.isListening), without its echo: \(self.voice.isClean)")
        }
    }

    /// Hands the microphone back to the wake phrase once the task and the reply are over and nobody is speaking.
    private func closeAfterReply() {
        along?.cancel()
        along = Task {
            var quiet = 0
            while quiet < 8 {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, listensAlong, isListening else { return }
                quiet = speaker.isSpeaking || phase.isRunning || talk != .none || !voice.words.isEmpty || now - closeAt < 1.5 ? 0 : quiet + 1
            }
            listensAlong = false
            stopListening()
        }
    }

    func recordWakePhrase() {
        stopListening()
        wake.stop()
        wakeRecorder.start(locale: settings.voice.locale) { [weak self] phrase, heard in
            guard let self else { return }
            var voice = settings.voice
            voice.wakePhrase = phrase
            voice.wakeHeard = heard
            voice.wakes = true
            settings.voice = voice
            waitForWakePhrase()
        }
    }

    func cancelWakeRecording() {
        wakeRecorder.cancel()
        waitForWakePhrase()
    }

    /// Closes the microphone when nobody has spoken for a while and nothing is running.
    private func waitForSpeech() {
        silence?.cancel()
        guard isListening else { return }
        silence = Task {
            // Only the phrase and then nothing: it was said by mistake, or not meant for Spaceleap.
            let isOnlyCalled = voice.isWoken && !hasWokenRequest
            // During a game the user is thinking about the next move, not finished.
            try? await Task.sleep(for: .seconds(isOnlyCalled ? 10 : hasLastingDrawings() ? 180 : 45))
            // Somebody listening to a long reply may still want to say something.
            while speaker.isSpeaking, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
            if !Task.isCancelled, isOnlyCalled, phase.isRunning, talk == .none { return stopListening() }
            guard !Task.isCancelled, !phase.isRunning, draft.isEmpty, talk == .none else { return }
            // Nobody has touched the Mac since the task ended, so the result hasn't been seen. Only the microphone goes.
            if case .finished = phase, !isUserBack { stopListening() } else { closeLauncher() }
        }
    }

    /// Whether the keyboard or the pointer was used after the last task ended.
    private var isUserBack: Bool {
        guard let any = CGEventType(rawValue: ~0) else { return true }
        // Its own last events may come in a moment after the end.
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any) < finishedAt.duration(to: .now) / .seconds(1) - 2
    }

    private func speechBegan() {
        waitForSpeech()
        if speaker.isSpeaking { beganOver = true }
        guard !speaker.isSpeaking else { return }
        // Once it is working, somebody talking is no reason to stop. `hearing` looks at what is said.
        if phase.isRunning, !spoken.isOpen, talk == .none { return }
        pauseCheck?.cancel()
        let runner = runner
        Task {
            await runner?.hold("speaking")
            // Noise that produces no words must not keep Spaceleap waiting.
            try? await Task.sleep(for: .milliseconds(1500))
            guard voice.words.isEmpty else { return }
            await runner?.release("speaking")
            await runner?.release("pause")
        }
        // By the time the sentence ends, the screen and the connection are ready.
        if !phase.isRunning, blocker == nil { Task { await desktop.prepare() } }
    }

    /// Words as they come in. Work pauses only for those that sound like a correction, not for people talking nearby.
    private func hearing(_ text: String) {
        if speaker.isSpeaking, talk == .none {
            overWords = text
            considerPausing()
            return considerCuttingIn()
        }
        guard phase.isRunning, !spoken.isOpen, talk == .none, !speaker.isSpeaking, isStop(text) || Addressed.judge(text, isWorking: true) == .yes else { return }
        let runner = runner
        Task { await runner?.hold("speaking") }
    }

    private func isStop(_ text: String) -> Bool { VoiceIntent.isStop(text, names: settings.voice.wakePhrases) }

    /// Others may talk for as long as they like. The user's request goes on without waiting for them.
    private func otherSpeaks() {
        guard talk == .none else { return }
        interruption.forgetVoice()
        let runner = runner
        Task { await runner?.release("speaking") }
        confirmPause()
    }

    // MARK: Talking over a reply

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// The first moments of somebody close to the microphone. With a learned voice it is known by now that it is the user.
    private func heardClose(_ isUser: Bool) {
        guard speaker.isSpeaking, talk == .none, !speaker.isPreviewing else { return }
        guard isUser else {
            interruption.forgetVoice()
            return take(hold.wasNothing(at: now))
        }
        closeAt = now
        if knowsVoice { interruption.confirm() }
        considerPausing()
        considerCuttingIn()
    }

    /// The reply goes silent for the user before anybody knows what they want. Without a learned voice it takes a word that isn't the reply's own.
    private func considerPausing() {
        guard now - closeAt < 1, knowsVoice || Echo.addsWords(overWords, to: speaker.saying) else { return }
        // It ended or was stopped in the meantime, and this is another one.
        if !speaker.isPaused { hold = ReplyHold() }
        take(hold.heardUser(at: now))
    }

    private func take(_ step: ReplyHold.Step) {
        let runner = runner
        switch step {
        case .none: break
        case .pause:
            speaker.pause()
            Self.log.notice("Paused a reply for the user")
            if phase.isRunning { Task { await runner?.hold("speaking") } }
            holdCheck?.cancel()
            holdCheck = Task {
                while speaker.isPaused {
                    try? await Task.sleep(for: .milliseconds(250))
                    if Task.isCancelled { return }
                    take(hold.passed(at: now))
                }
            }
        case .resume:
            holdCheck?.cancel()
            guard speaker.isPaused else { return }
            speaker.resume()
            Self.log.notice("Went on with a reply")
            Task { await runner?.release("speaking") }
        case .drop:
            holdCheck?.cancel()
            hold = ReplyHold()
            speaker.stop()
            held = nil
            Self.log.notice("Cut in on a reply")
        }
    }

    private func recognised(_ verdict: SpeakerCheck.Verdict) {
        guard speaker.isSpeaking, talk == .none else { return }
        interruption.hear(verdict)
        considerCuttingIn()
    }

    private var situation: VoiceIntent.Situation {
        switch phase {
        // After a question, even a bare "yes" is an answer.
        case .finished(let result, _) where result.contains("?"): .asking
        case .idle, .finished: .idle
        case .working, .paused: .working
        case .confirming: .confirming
        case .asking: .asking
        }
    }

    private func isCuttingIn(_ words: String, whole: SpeakerCheck.Verdict? = nil) -> Interruption.Answer {
        var step = ""
        if case .confirming(let reason) = phase { step = reason }
        return interruption.judge(isStop(words) ? "stop" : words, over: speaker.saying, whole: whole, knowsVoice: knowsVoice, in: situation, step: step, care: settings.voice.care, isKnown: !plans(for: words).isEmpty, isEnglish: isEnglish(words))
    }

    /// Looks at the words while they are being said, so the reply ends as soon as it is clear that the user is talking to it.
    private func considerCuttingIn() {
        // Anything less clear waits for the whole sentence. The reply is silent meanwhile, and half a sentence is easily misjudged.
        if isCuttingIn(overWords) == .yes { cutIn() }
    }

    /// The reply ends here, with whatever waited behind it. The sentence itself is still being said.
    private func cutIn() {
        speaker.stop()
        held = nil
        hasCutIn = true
        endCheck()
        Self.log.notice("Cut in on a reply")
        guard phase.isRunning else { return }
        let runner = runner
        Task { await runner?.hold("speaking") }
    }

    /// Nothing said so far counts any more.
    private func forgetCutIn() {
        endCheck()
        interruption.clear()
        hasCutIn = false
    }

    private func endCheck() {
        overWords = ""
        interruption.forgetVoice()
    }

    /// A sentence that ended while a reply was read. True when it has been dealt with.
    private func isSaidOver(_ words: SpokenWords) -> Bool {
        let now = now, answer = isCuttingIn(words.text, whole: words.verdict)
        // Too short to be known from its first moments, but close, and the whole of it is the user's voice.
        if words.isClose, knowsVoice, answer != .no, words.verdict == .user || words.verdict == .sure { closeAt = now; considerPausing() }
        endCheck()
        switch answer {
        case .yes:
            let all = whole(words, at: now)
            take(.drop)
            heard(all, isDirect: true)
        case .no:
            // Too short to tell the voice by, such as "wait". It is the beginning if the user goes on.
            if words.verdict == .unclear, !words.isDoubtful, Addressed.judge(words.text, isWorking: phase.isRunning, isEnglish: isEnglish(words.text)) != .no {
                _ = interruption.keep(words.text, at: now)
                hold.expectsMore(at: now)
            } else { take(hold.wasNothing(at: now)) }
        case .ask:
            let id = interruption.keep(words.text, at: now)
            hold.asked()
            Task {
                let isMeant = await isMeant(words.text, task: spoken.text, aloud: speaker.saying) ?? false
                // Said along with words that counted, or the talk key was pressed.
                guard interruption.holds(id) else { return }
                guard isMeant else {
                    interruption.drop(id)
                    return take(hold.answered(isMeant: false, at: self.now))
                }
                hold = ReplyHold()
                take(.drop)
                var all = words
                all.text = interruption.take(at: now)
                if all.text != words.text { all.whole = nil }
                heard(all, isDirect: true)
            }
        }
        return true
    }

    /// With what was said over the reply just before, so nothing is missing from the beginning.
    private func whole(_ words: SpokenWords, at now: Double) -> SpokenWords {
        var all = words
        all.text = interruption.take(with: knowsVoice ? words.text : Echo.without(speaker.saying, in: words.text), at: now)
        if all.text != words.text { all.whole = nil }
        return all
    }

    /// `isDirect` when the words can only have been meant for Spaceleap.
    private func heard(_ words: SpokenWords, isDirect: Bool = false) {
        var words = words
        let hasCutIn = hasCutIn && !words.text.isEmpty, beganOver = beganOver
        if !isDirect {
            (self.beganOver, self.hasCutIn) = (false, false)
            if hasCutIn { words = whole(words, at: ProcessInfo.processInfo.systemUptime) }
        }
        // After the wake phrase, too, it is clear who is being spoken to.
        let isDirect = isDirect || hasCutIn || talk != .none || voice.isWoken
        if !isDirect, !speaker.isSpeaking, !words.text.isEmpty,
           !Ears.counts(forReplyOnly: listensAlong, beganOverReply: beganOver, isAnswer: situation == .asking || situation == .confirming,
                        isCalled: isStop(words.text) || WakePhrase.rest(of: words.text, after: settings.voice.wakePhrases) != nil) {
            note(words.text, "Only listening for the reply")
            let runner = runner
            Task { await runner?.release("speaking") }
            return
        }
        // Whatever these words lead to, the wait counts from here. Anyone who says "umm" is still thinking.
        if words.isHesitation { actsAt = max(actsAt, .now + .seconds(1.5)) }
        else if !words.text.isEmpty { lastPause = (words.finished, words.quietSince) }
        let text = words.text, verdict = words.verdict
        if verdict == .stranger {
            // Says so once, quietly, so the user knows why nothing happened if it got them wrong.
            // In a busy room it would be said all the time, so not more than now and then.
            if !phase.isRunning, lastRefusal.duration(to: .now) > .seconds(30) {
                lastRefusal = .now
                letPass(voiceProfile?.sample(for: Microphone.device.id) == nil ? "I don’t know your voice on this microphone yet" : "I heard someone else")
            }
            if !text.isEmpty { note(text, "Another voice") }
        } else { waitForSpeech() }
        if !text.isEmpty { metrics.record(.voice, since: words.quietSince) }
        let runner = runner
        defer {
            Task { await runner?.release("speaking") }
            if talk == .none { confirmPause() }
            // The key was let go and these were the last words.
            if talk == .closing { endTalk() }
        }
        // Comes before everything else. Who may stop it is decided by `Stopping`.
        let isObeyed = isStop(text) && talk == .none && (phase.isRunning || speaker.isSpeaking)
        if isObeyed {
            let isEcho = speaker.isSpeaking && Echo.saysStop(speaker.saying)
            guard !knowsVoice || hasCutIn || stopping.counts(text, verdict: verdict, isDoubtful: words.isDoubtful, isEcho: isEcho, at: ProcessInfo.processInfo.systemUptime) else {
                Self.log.notice("Asked again after a stop in another voice")
                endCheck()
                take(hold.wasNothing(at: now))
                // A shout can sound like somebody else. Nothing more is done until the user has had time to say it again.
                if phase.isRunning {
                    let runner = runner
                    Task {
                        await runner?.hold("stop")
                        try? await Task.sleep(for: .seconds(5))
                        await runner?.release("stop")
                    }
                }
                return announce("\(phase.isRunning ? "Waiting. " : "")Was that you? Say “Stop” again, or press \(settings.stopsWith.title)")
            }
            endCheck()
            speaker.stop()
            held = nil
            // It may have been somebody else, and then the bar mustn't vanish. The reply ends, and that is all.
            if !phase.isRunning, knowsVoice, !hasCutIn, words.isDoubtful || verdict == .unclear || verdict == .stranger { return }
        }
        // With nothing to stop it would close the bar, and somebody else mustn't do that.
        if !isObeyed, verdict == .stranger, knowsVoice, talk == .none, isStop(text) { return }
        if talk != .none { speaker.stop() }
        else if isObeyed {}
        else if !text.isEmpty {
            if speaker.isSpeaking { if isSaidOver(words) { return } }
            // The reply ended first, and these are its own last words.
            else if beganOver, !hasCutIn, !knowsVoice, Echo.isEcho(text, of: speaker.saying) { return }
        } else {
            // Noise, or somebody else.
            endCheck()
            take(hold.wasNothing(at: now))
        }
        // It may have been the user. Said on its own it stays up for a moment instead of vanishing, and nothing is done.
        if words.isDoubtful, !spoken.isOpen, !hasCutIn, !isObeyed {
            if !phase.isRunning { letPass("Was that you? “\(text)”", for: .milliseconds(3500)) }
            return
        }
        let situation = situation
        var step = ""
        if case .confirming(let reason) = phase { step = reason }
        let intent = VoiceIntent.read(isObeyed && !VoiceIntent.isStop(text) ? "stop" : text, in: situation, step: step)
        if voice.isWoken, intent != .ignore {
            hasWokenRequest = true
            // The request has been said, and nothing is being read yet: the moment to take the echo out, long before the reply.
            if !speaker.isSpeaking { Task { await voice.cancelEcho() } }
            // Not before these words have been dealt with.
            Task { settleWoken() }
        }

        switch intent {
        case .ignore:
            if !phase.isRunning, !text.isEmpty { letPass(text) }
            if situation == .confirming, !text.isEmpty, settings.voice.approvesByVoice { hint = "Yes or no?" }
        case .stop: if phase.isRunning { stop(.voice) } else { closeLauncher() }
        case .allow:
            if !settings.voice.approvesByVoice { hint = "Click Allow to continue" }
            // With "Only listen to me", other voices never get this far. "Yes" is too short to know a voice by, and the user wants it to count.
            else if verdict == .stranger { hint = "Was that you? Say it again" }
            else { decide(true) }
        case .deny: decide(false)
        case .say(let request):
            if case .confirming = phase {
                settle(request, step: step, isDirect: isDirect, isStranger: verdict == .stranger)
            } else { consider(request, words, isDirect: isDirect) }
        }
    }

    /// An answer to "may I?" that is neither a plain yes nor a plain no. The model tells what it means, and only for the step that is still waiting.
    private func settle(_ words: String, step: String, isDirect: Bool, isStranger: Bool) {
        let id = runID, asked = askedCount, runner = runner, mayAllow = settings.voice.approvesByVoice, isCorrection = isDirect || Addressed.judge(words, isWorking: true, isEnglish: isEnglish(words)) == .yes
        hint = "One moment"
        Task {
            var reply = "", answer = Consent.other
            let question = Consent.question(words, step: step, task: currentTask), client = client()
            let text = await withTaskGroup(of: String?.self) { group in
                group.addTask {
                    var said = ""
                    do { for try await part in client.stream(question) { said += part } } catch { return nil }
                    return said
                }
                group.addTask { try? await Task.sleep(for: .seconds(6)); return nil }
                defer { group.cancelAll() }
                return await group.next() ?? nil
            }
            reply = text ?? ""
            answer = Consent.read(reply)
            Self.log.notice("Answer to a question: \(answer.rawValue, privacy: .public)")
            // It may have been clicked in the meantime, and the next question needs an answer of its own.
            guard id == runID, asked == askedCount, confirmation != nil else { return }
            switch answer {
            case .allow where mayAllow && !isStranger: decide(true)
            case .allow: hint = mayAllow ? "Was that you? Say it again" : "Click Allow to continue"
            case .deny: decide(false)
            case .change:
                await runner?.steer(words)
                decide(false)
            case .other:
                // Without an answer from the model, a clear instruction still takes the place of the step.
                guard text == nil, isCorrection else { hint = mayAllow ? "Yes or no?" : "Click Allow to continue"; return }
                await runner?.steer(words)
                decide(false)
            }
        }
    }

    /// Passes on what was meant for Spaceleap and leaves out people talking to each other.
    private func consider(_ request: String, _ words: SpokenWords, isDirect: Bool) {
        let isWorking = phase.isRunning && !spoken.isOpen
        if !spoken.isOpen { isMixed = false }
        var isAnswer = false
        if case .asking = phase { isAnswer = true }
        let isOpen = phase.isRunning && spoken.isOpen
        var verdict = isDirect ? .yes : Addressed.judge(request, isWorking: isWorking, care: settings.voice.care, isKnown: !plans(for: request).isEmpty, isEnglish: isEnglish(request), names: settings.voice.wakePhrases)
        // "He wants it before lunch" sounds like talk, but in the middle of the user's own request it may well belong to it.
        if isOpen, verdict == .no, knowsVoice, words.verdict == .sure || words.verdict == .user { verdict = .unsure }
        if verdict == .yes { note(request, "Taken as a request") }
        func pass(certain: Bool) { deliver(request, isSpoken: true, isCertain: certain, whole: isMixed ? nil : words.whole) }
        switch verdict {
        case .no where !isAnswer || request.split(separator: " ").count > 3:
            // The recording of an unfinished request now has these words in it.
            isMixed = true
            note(request, "Sounded like talk between people")
            if !phase.isRunning { letPass(request) }
        case .unsure where isAnswer: pass(certain: false)
        case .unsure where isOpen:
            let id = add(request, words)
            // The rest of an unfinished sentence is more likely than not.
            Task { settle(id, isMeant: await isMeant(request, task: spoken.text) ?? true) }
        // Not ahead of what was said before it.
        case .yes where isOpen && !pieces.isEmpty: settle(add(request, words), isMeant: true)
        case .unsure where isWorking:
            // The work goes on while the model decides. Only words meant for it may change the task.
            let id = runID
            Task {
                // A correction can be said again.
                let isMeant = await isMeant(request, task: spoken.text) ?? false
                if id == runID, phase.isRunning {
                    if isMeant { deliver(request, isSpoken: true, isCertain: false) } else { isMixed = true }
                }
            }
        case .unsure:
            // Reading the screen and thinking start now, and acting waits for the answer.
            pass(certain: false)
            let id = runID, runner = runner
            guard phase.isRunning else { return }
            meantCheck = Task {
                await runner?.hold("meant")
                let isMeant = await isMeant(request, task: "") ?? true
                guard !Task.isCancelled, id == runID else { return }
                if isMeant { await runner?.release("meant") } else { withdraw(request) }
            }
        default: pass(certain: verdict == .yes)
        }
    }

    private func isEnglish(_ words: String) -> Bool { MixedSpeech.isEnglish(words) { EnglishWords.contains($0) } }

    /// Whether other voices are told apart from the user's.
    private var knowsVoice: Bool { settings.voice.onlyMe && voiceProfile != nil }

    /// Nothing is done until it is known whether these words belong to the request.
    private func add(_ request: String, _ words: SpokenWords) -> Int {
        let runner = runner
        Task { await runner?.hold("pieces") }
        return pieces.add((request, words.whole))
    }

    private func settle(_ id: Int, isMeant: Bool) {
        for (piece, isMeant) in pieces.settle(id, isMeant: isMeant) where phase.isRunning {
            if isMeant { deliver(piece.text, isSpoken: true, isCertain: false, whole: isMixed ? nil : piece.whole) } else { isMixed = true }
        }
        guard pieces.isEmpty else { return }
        let runner = runner
        Task { await runner?.release("pieces") }
    }

    /// Whether the model thinks the words were meant for Spaceleap. Nil when it gave no answer in time.
    private func isMeant(_ words: String, task: String, aloud: String = "") async -> Bool? {
        let client = client(), least = settings.voice.care.least
        let question = Addressed.question(words, task: task, recent: earlier.suffix(4).map { "\($0.entry.action) -> \($0.entry.outcome.prefix(80))" },
                                          app: NSWorkspace.shared.frontmostApplication?.localizedName ?? "", aloud: aloud, name: settings.voice.wakes ? settings.voice.wakePhrase : "")
        return await withTaskGroup(of: Int?.self) { group in
            group.addTask {
                var reply = ""
                do { for try await text in client.stream(question) { reply += text } } catch { return nil }
                return Addressed.score(reply)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(6))
                return nil
            }
            defer { group.cancelAll() }
            let score = await group.next() ?? nil
            // The number only, never the words.
            Self.log.notice("Meant for it: \(score ?? -1) of 100, needs \(least)")
            await note(words, score.map { $0 >= least ? "Taken as a request (\($0) of 100)" : "Didn’t seem meant for me (\($0) of 100, needs \(least))" } ?? "The model gave no answer")
            return score.map { $0 >= least }
        }
    }

    /// Drops a request that turned out to be talk between people. Nothing had been done for it yet.
    private func withdraw(_ words: String) {
        Self.log.notice("Task \(self.runID) taken back: not meant for it")
        abandonRun()
        pieces.clear()
        takeover?.cancel()
        spoken = SpokenRequest()
        phase = .idle
        letPass(words)
        stopWatchingIfIdle()
        restSoon()
        waitForSpeech()
    }

    /// Words that ask for nothing stay up for a moment, so it is clear they were heard.
    private func letPass(_ text: String, for time: Duration = .milliseconds(1600)) {
        passing = text
        Task {
            try? await Task.sleep(for: time)
            if passing == text { passing = nil }
        }
    }

    /// The first pause is only a guess that the user has finished. Another half second of quiet settles it.
    private func confirmPause() {
        pauseCheck?.cancel()
        // While the key is held there is more to come, however long the pause.
        guard talk != .held else { return }
        pauseCheck = Task {
            try? await Task.sleep(until: actsAt)
            guard !Task.isCancelled else { return }
            await runner?.release("pause")
        }
    }

    func learnVoice() {
        stopListening()
        wake.stop()
        learner.start { [weak self] profile in
            self?.voiceProfile = profile
            self?.settings.voice.onlyMe = true
            self?.waitForWakePhrase()
        }
    }

    func forgetVoice(on device: String) {
        guard let profile = voiceProfile else { return }
        let rest = VoiceProfile(samples: profile.samples.filter { $0.device != device })
        guard !rest.samples.isEmpty else { return forgetVoice() }
        try? rest.save()
        voiceProfile = rest
    }

    func forgetVoice() {
        settings.voice.onlyMe = false
        voiceProfile = nil
        try? VoiceProfile.forget()
    }

    /// Reads a drawing's label aloud when replies are spoken.
    func speak(_ label: String) { if !label.isEmpty { reply(label) } }

    private func reply(_ text: String, as kind: SpokenQueue.Kind = .reply) {
        switch aloud.answer(isWanted: settings.voice.speaksReplies, evenWhenOff: settings.voice.speaksWhenOff, isKeyHeld: talk == .held) {
        case .now:
            speaker.say(text, settings.voice.reply, locale: settings.voice.locale, as: kind)
        case .afterKey: held = (text, phase)
        case .never: break
        }
    }

    /// Reads what came while the user was talking, unless their words have moved things on.
    private func readHeld() {
        guard let last = held else { return }
        held = nil
        if last.phase == phase { reply(last.text) }
    }

    private func restSoon() {
        rest?.cancel()
        rest = Task {
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            await desktop.rest()
            try? await Task.sleep(for: .seconds(600))
            guard !Task.isCancelled else { return }
            await desktop.withdrawFromBrowsers()
        }
    }

    // MARK: Taking over and steering

    private func handle(_ signal: InputMonitor.Signal) {
        switch signal {
        case .stop: stopAll()
        case .userActive(let touched):
            // While Spaceleap waits for an answer there is nothing to pause.
            if case .confirming = phase { return }
            if case .asking = phase { return }
            guard let runner else { return }
            takeover?.cancel()
            takeover = Task {
                await runner.pause("takeover", touched: touched)
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { return }
                await runner.resume("takeover")
            }
        }
    }

    /// Called as the launcher gains or loses the keyboard.
    func launcherHasKeyboard(_ value: Bool) {
        launcherIsKey = value
        monitor?.setIgnoresKeyboard(value)
        guard let runner else { return }
        if case .asking = phase { return }
        Task { value ? await runner.pause("typing") : await runner.resume("typing") }
    }

    private func show(_ event: RunnerEvent, _ id: Int) {
        guard id == runID, phase.isRunning else { return }
        switch event {
        case .thinking:
            isThinking = true
            thinkingSince = .now
            phase = .working("Thinking")
        case .step(let text):
            isThinking = false
            spoken.acted()
            settleWoken()
            // A drawing is hundreds of steps of the same kind. One leap is enough for them.
            if case .working(let before) = phase, before.hasPrefix("Drawing"), text.hasPrefix("Drawing") {} else { leaps += 1 }
            phase = .working(text)
        case .note(let text):
            phase = .working(text)
            reply(text, as: .update)
        case .heard(let text):
            spoken.correct(to: text)
            currentTask = text
        case .paused(let value): phase = value ? .paused : .working("Looking at your screen")
        }
    }

    private func confirm(_ reason: String, _ id: Int) async -> Bool {
        guard id == runID else { return false }
        return await withCheckedContinuation {
            confirmation = $0
            askedCount += 1
            asksAboutItself = reason.hasPrefix("Set “")
            hint = settings.voice.approvesByVoice ? isAnswerable() : nil
            phase = .confirming(reason)
            reply("\(reason)?")
        }
    }

    /// Makes sure an answer can be heard. A task started by holding a key or by typing leaves the microphone off.
    private func isAnswerable() -> String {
        switch settings.voice.opening {
        case .waitsForKey where !isListening: return "Hold \(settings.voice.talkKey.title) and say yes or no"
        // Switched off by the user's own hand, so it stays off.
        case .listens where !isListening && aloud.isMicOff: return "Click Allow to continue"
        case .listens where !isListening && talk == .none: startListening()
        default: break
        }
        return "Or say yes or no"
    }

    func decide(_ allowed: Bool) {
        guard let waiting = confirmation else { return }
        confirmation = nil
        phase = .working(allowed ? "Continuing" : "Finding another way")
        waiting.resume(returning: allowed)
    }

    private func ask(_ text: String, _ id: Int) async -> String? {
        guard id == runID else { return nil }
        return await withCheckedContinuation {
            question = $0
            _ = isAnswerable()
            phase = .asking(text)
            reply(text)
        }
    }

    /// Keeps personal details only after a clear yes, said, typed or clicked.
    private func askToSave(_ details: [PersonalDetail], _ question: String, _ id: Int) async -> Bool {
        guard settings.remembers else { return false }
        asksToSave = true
        let answer = await ask(question, id)
        asksToSave = false
        guard let answer, id == runID else { return false }
        if PersonalDetail.isYes(answer) {
            do { try await memory.keeper.save(details); return true } catch { announce("I couldn’t save that"); return false }
        }
        // "Use my work email instead" is no answer to this, but it matters for the task.
        if answer.split(separator: " ").count > 3 { await runner?.steer(answer) }
        return false
    }

    func decideSaving(_ allowed: Bool) { answer(allowed ? "Yes" : "No") }

    private func answer(_ text: String) {
        guard let waiting = question else { return }
        question = nil
        phase = .working("Continuing")
        waiting.resume(returning: text)
    }

    private func settleQuestions() {
        confirmation?.resume(returning: false)
        confirmation = nil
        question?.resume(returning: nil)
        question = nil
    }

    // MARK: Model connection

    private func secret(for connection: Connection) -> @Sendable () async throws -> String {
        if connection == .chatGPT { return { [auth] in try await auth.accessToken() } }
        let key = Secrets.string(connection.secretName)
        return { key }
    }

    private func client() -> any ModelClient { maker(quick: quickLevel)(settings.provider) }

    /// Makes clients for the chosen connection, for tests and comparisons that try several settings.
    private func maker(quick: Thinking? = nil) -> ModelMaker {
        let secret = secret(for: settings.connection)
        return { config in
            if config.kind == .claudeCode { return ClaudeCodeClient(config: config) }
            return HTTPModelClient(config: config, quick: quick, secret: secret)
        }
    }

    func savedKey() -> String { !settings.connection.usesKey ? "" : Secrets.string(settings.connection.secretName) }

    func save(key: String, for connection: Connection) {
        guard connection.usesKey else { return }
        do { try Secrets.write(Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8), connection.secretName) }
        catch { testState = .failed(error.localizedDescription) }
    }

    func test() {
        let config = settings.provider, key = settings.testKey, make = maker()
        testState = .running
        Task {
            do {
                let (working, report) = try await ConnectionTester.find(config, make)
                guard settings.testKey == key else { return }
                settings.provider.kind = working.kind
                settings.provider.baseURL = working.baseURL
                settings.testedThinking[settings.testKey] = report.thinking
                if !report.thinking.contains(settings.provider.thinking) { settings.provider.thinking = .automatic }
                testState = .passed(report)
                if report.seesImages { measurePointing(again: true) }
            } catch {
                guard settings.testKey == key else { return }
                testState = .failed(error.localizedDescription)
            }
        }
    }

    /// Finds out once per model whether it counts places in pixels, on a grid or in fractions. Three small requests, without anything from the screen.
    private func measurePointing(again: Bool = false) {
        let key = settings.testKey
        guard again || (settings.pointing[key] == nil && !measured.contains(key)) else { return }
        measured.insert(key)
        let config = settings.provider, make = maker(quick: quickLevel)
        Task {
            guard let result = await ConnectionTester.pointing(config, make), settings.testKey == key else { return }
            settings.pointing[key] = .init(space: result.space, isExact: result.isExact)
        }
    }

    /// Only a level this model has accepted in a test is used on its own initiative.
    private var quickLevel: Thinking? { settings.testedThinking[settings.testKey].flatMap { $0.contains(.low) ? .low : nil } }

    func leaveBrowsers() async { await desktop.withdrawFromBrowsers() }

    // MARK: Comparing drawings

    @ObservationIgnored var showDrawings: () -> Void = {}
    let drawingComparison = DrawingComparison()

    func compareDrawings() {
        drawingComparison.start(name: settings.provider.model, client: client())
    }

    // MARK: Comparing speeds

    private(set) var speedResults: [SpeedResult] = []
    private(set) var isComparing = false
    private(set) var speedError: String?

    /// Times the chosen model with a real picture of the screen, so choices rest on this account and connection.
    func compareSpeeds() {
        guard !isComparing else { return }
        isComparing = true
        speedError = nil
        speedResults = []
        var config = settings.provider
        config.coordinates = settings.coordinates
        let make = maker()
        let levels = thinkingChoices.filter { [.off, .low].contains($0) }
        Task {
            do {
                let screen = try await desktop.snapshot(closeUp: nil, picture: .always, wide: false)
                try await SpeedComparison.run(config, levels: levels.isEmpty ? [config.thinking] : levels, screen: screen, make) { results in
                    await MainActor.run { self.speedResults = results }
                }
            } catch { speedError = (error as? CommandError)?.description ?? error.localizedDescription }
            isComparing = false
            restSoon()
        }
    }

    /// Until a test shows what a model accepts, every level can be tried. ChatGPT's own app uses the same ones.
    var thinkingChoices: [Thinking] {
        if settings.connection == .claudeCode {
            // Claude Code says so itself, which is surer than a test.
            let canSkip = claudeModels.first { $0.id == settings.claudeCode.model }?.canSkipThinking ?? false
            return Thinking.allCases.filter { $0 != .off || canSkip }
        }
        return settings.testedThinking[settings.testKey] ?? Thinking.allCases
    }

    // MARK: ChatGPT plan

    func signInToPlan(newAccount: Bool = false) {
        guard !isSigningIn else { return }
        isSigningIn = true
        planError = nil
        signIn = Task {
            do {
                _ = try await auth.signIn(newAccount: newAccount)
                await loadPlan()
            } catch is CancellationError {
            } catch { planError = error.localizedDescription }
            isSigningIn = false
        }
    }

    func cancelSignIn() { signIn?.cancel() }

    func signOutOfPlan() {
        Task {
            let revoked = await auth.signOut()
            planEmail = nil
            planModels = []
            planError = revoked ? nil : "Signed out on this Mac. OpenAI couldn't be reached, so also disconnect \(Brand.name) in ChatGPT Settings."
        }
    }

    func loadPlan() async {
        planEmail = await auth.email
        guard planEmail != nil else { return }
        do {
            planModels = try await auth.models()
            planError = nil
            if !planModels.contains(where: { $0.id == settings.chatGPT.model }) { settings.chatGPT.model = planModels.first?.id ?? "" }
        } catch {
            planEmail = await auth.email
            planError = error.localizedDescription
        }
    }

    // MARK: Claude Code

    func loadClaude() async {
        guard !isAskingClaude else { return }
        isAskingClaude = true
        defer { isAskingClaude = false }
        do {
            claude = ClaudeProgram.file == nil ? nil : try await ClaudeProgram.account()
            claudeError = nil
            if claude != nil {
                let found = await ClaudeProgram.models()
                if !found.isEmpty { claudeModels = found }
                settleThinking()
            }
        } catch {
            claude = nil
            claudeError = error.localizedDescription
        }
    }

    /// A level the chosen model doesn't have would be shown as nothing at all.
    func settleThinking() {
        guard settings.connection == .claudeCode, !thinkingChoices.contains(settings.provider.thinking) else { return }
        settings.provider.thinking = .automatic
    }

    func signInToClaude() {
        guard !isSigningIn else { return }
        isSigningIn = true
        claudeError = nil
        signIn = Task {
            do {
                try await ClaudeProgram.signIn()
                await loadClaude()
                if claude == nil, claudeError == nil { claudeError = "Sign-in didn't finish. You can also run “claude auth login” in Terminal." }
            } catch is CancellationError {
            } catch { claudeError = error.localizedDescription }
            isSigningIn = false
        }
    }

    // MARK: Launch at login

    var launchesAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set { try? newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
    }
}

import AppKit
import AssistantCore
import Observation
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
            if settings.testKey != oldValue.testKey { testState = .idle }
        }
    }
    private(set) var phase = Phase.idle { didSet { if phase != oldValue { onPhaseChange() } } }
    private(set) var planEmail: String?
    private(set) var planModels: [PlanModel] = []
    private(set) var planError: String?
    private(set) var isSigningIn = false
    private(set) var testState = TestState.idle
    private(set) var shortcutIsTaken = false
    var draft = ""

    let permissions = Permissions()
    let metrics = Metrics()
    let voice = VoiceSession()
    let learned = LearnedTasks()
    let learner = VoiceLearner()
    let speechModels = SpeechLibrary()
    private(set) var voiceProfile: VoiceProfile?
    /// A short hint shown when a spoken approval needs a click.
    private(set) var hint: String?
    /// Something heard that wasn't a request.
    private(set) var passing: String?
    /// Whether any part of the pill can be seen.
    var isOnScreen = false
    /// Goes up with every step taken, which makes the character leap.
    private(set) var leaps = 0
    /// True while the model is being waited for, as opposed to something being done.
    private(set) var isThinking = false
    /// The request being worked on, kept on screen until it is finished.
    private(set) var spoken = SpokenRequest()

    @ObservationIgnored var onPhaseChange: () -> Void = {}
    @ObservationIgnored var showSettings: () -> Void = {}
    /// True clears everything, false leaves boards and other lasting drawings up.
    @ObservationIgnored var clearDrawings: (Bool) -> Void = { _ in }
    @ObservationIgnored var hasLastingDrawings: () -> Bool = { false }
    @ObservationIgnored var drawings: () -> [Drawing] = { [] }
    @ObservationIgnored var closeLauncher: () -> Void = {}
    @ObservationIgnored var closeWindows: () -> Void = {}
    @ObservationIgnored private let auth = ChatGPTAuth()
    @ObservationIgnored private let desktop: LiveDesktop
    @ObservationIgnored private var monitor: InputMonitor?
    @ObservationIgnored private var runner: TaskRunner?
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var runID = 0
    @ObservationIgnored private let speaker = Speaker()
    @ObservationIgnored private var earlier: [(entry: JournalEntry, time: Date)] = []
    @ObservationIgnored private var currentTask = ""
    /// The words in names of apps and sites, in small letters.
    @ObservationIgnored private var knownNames: Set<String> = []
    /// False once a part of the request was typed.
    @ObservationIgnored private var isAllSpoken = false
    @ObservationIgnored private var pauseCheck: Task<Void, Never>?
    @ObservationIgnored private var pauseLength = Duration.milliseconds(550)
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
    @ObservationIgnored private var question: CheckedContinuation<String?, Never>?

    init(hooks: DesktopHooks) {
        desktop = LiveDesktop(hooks: hooks)
        voice.onBegan = { [weak self] in self?.speechBegan() }
        voice.onTurn = { [weak self] in self?.heard($0) }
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
        KeyMap.shared.reload()
        Task.detached(priority: .background) {
            MenuBar.check()
            TextReader.warmUp()
        }
        if settings.connection == .chatGPT { Task { await loadPlan() } }
        // Earlier tasks already show which browser the user wants.
        if settings.browser.isEmpty, let named = learned.browser, let name = AppIndex.exactName(named) { settings.browser = name }
    }

    private func registerShortcut() { shortcutIsTaken = !HotKey.shared.register(settings.shortcut) }

    // MARK: Running a task

    /// Why a task can't start yet, in words the user can act on.
    var blocker: String? {
        if !permissions.allGranted { return "\(Brand.name) needs two permissions before it can help." }
        if settings.connection == .chatGPT, planEmail == nil { return "Connect a model to get started." }
        if settings.provider.model.isEmpty { return "Choose a model to get started." }
        return nil
    }

    func launcherOpened() {
        permissions.refresh()
        rest?.cancel()
        guard blocker == nil else { return }
        measurePointing()
        let client = client()
        Task { await desktop.prepare() }
        client.warmUp()
    }

    func launcherClosed() {
        guard !phase.isRunning else { return }
        // With the pill gone there is nothing left to say "Clear" to.
        clearDrawings(true)
        stopListening()
        if case .finished = phase { phase = .idle }
        restSoon()
    }

    func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if deliver(text) { draft = "" }
    }

    /// Routes typed or spoken words to whatever needs them now.
    @discardableResult private func deliver(_ text: String, isSpoken: Bool = false, whole: String? = nil) -> Bool {
        permissions.refresh()
        if case .asking = phase { answer(text); return true }
        if !phase.isRunning, let greeting = Greeting.reply(to: text) {
            leaps += 1
            phase = .finished(greeting, succeeded: true)
            reply(greeting)
            return true
        }
        guard phase.isRunning || blocker == nil else { return false }
        isAllSpoken = isSpoken && (isAllSpoken || !phase.isRunning)
        switch spoken.add(text, whole: isAllSpoken ? whole : nil, isRunning: phase.isRunning) {
        case .start(let request):
            if phase.isRunning { abandonRun() }
            begin(request)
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
        settleQuestions()
        takeover?.cancel()
        runner = nil
        run = nil
        runID += 1
    }

    private func begin(_ task: String) {
        guard watchInput() else {
            phase = .finished("\(Brand.name) couldn't watch for your Stop key, so it didn't start. Check Accessibility permission.", succeeded: false)
            return
        }
        rest?.cancel()
        clearDrawings(false)
        currentTask = task
        earlier.removeAll { $0.time < .now - 600 }
        closeWindows()
        KeyMap.shared.reload()

        var blocked = Set(settings.blockedApps.map(\.id))
        blocked.insert(Bundle.main.bundleIdentifier ?? "app.spaceleap.Spaceleap")
        let hidden = blocked
        let config = settings.provider, coordinates = settings.coordinates
        runID += 1
        let id = runID
        let hooks = RunnerHooks(
            event: { [weak self] event in await self?.show(event, id) },
            confirm: { [weak self] reason in await self?.confirm(reason, id) ?? false },
            ask: { [weak self] text in await self?.ask(text, id) }
        )
        let runner = TaskRunner(desktop: desktop, model: client(), prompt: PromptBuilder(customInstructions: settings.customInstructions, coordinates: coordinates),
                                rules: RiskRules(blockedApps: blocked, coordinates: coordinates), hooks: hooks, drawer: DrawingProcess.run,
                                earlier: earlier.suffix(6).map(\.entry), metrics: metrics, drawsByPosition: settings.drawsByPosition)
        self.runner = runner
        isThinking = true
        phase = .working(isListening ? "Listening" : "Looking at your screen")

        let plans = plans(for: task)
        // Only speech is misheard. What was typed is meant as it is.
        let meant = isListening ? SoundAlike.corrected(task, names: AppIndex.names() + SoundAlike.sites) : nil
        let corrected = meant.map { (task: $0, plans: self.plans(for: $0)) }
        let speed = settings.pointerSpeed, browser = settings.browser
        // Thinking starts now, but acting waits until the user has clearly finished. A plain instruction needs no such wait.
        let waits = isListening && (plans.isEmpty || plans.contains(where: \.isOpenEnded))
        pauseLength = !plans.isEmpty && plans.allSatisfy { $0.isEasyToRedo || !$0.isOpenEnded } ? .milliseconds(250) : .milliseconds(550)
        run = Task {
            if waits {
                await runner.hold("pause")
                confirmPause()
            }
            await desktop.configure(imageWidth: config.imageWidth, speed: speed, hidden: hidden, browser: browser)
            await desktop.set(coordinates: coordinates)
            let outcome = await runner.run(task, plans: plans, corrected: corrected)
            if case .done(let text) = outcome, id == runID, settings.learnsTasks {
                if let lesson = await runner.lesson(for: runner.request, summary: text) {
                    learned.add(lesson)
                    learned.note = nil
                } else if let issue = await runner.trailIssue, issue != "it was already known" { learned.note = "“\(task)” wasn't learned: \(issue)." }
            }
            finish(outcome, id)
        }
    }

    /// What can be done for these words without asking the model.
    private func plans(for task: String) -> [LocalPlan] {
        var plans = [Noughts.plan(for: task, on: drawings())].compactMap { $0 } + Web.plans(for: task) + Ordinal.plan(for: task, returnTo: lastBrowser)
        if settings.learnsTasks { plans += learned.plans(for: task) }
        if let instant = Instant.plan(for: task, app: AppIndex.exactName) { plans.append(instant) }
        return plans
    }

    /// Everything ends at once: actions, listening and speaking.
    func stopAll() {
        stopListening()
        let wasRunning = phase.isRunning
        stop()
        if !wasRunning { closeLauncher() }
    }

    func stop() {
        speaker.stop()
        clearDrawings(true)
        pauseCheck?.cancel()
        guard phase.isRunning else { return }
        remember("stopped by the user")
        forgetReplay()
        run?.cancel()
        settleQuestions()
        // Let go of keys and buttons at once rather than after the current step unwinds.
        Task { await desktop.releaseAll() }
        cleanUp()
        phase = .idle
        runID += 1
    }

    private func finish(_ outcome: Outcome, _ id: Int) {
        guard id == runID else { return }
        cleanUp()
        switch outcome {
        case .done(let text):
            remember("done: \(text)")
            phase = .finished(text, succeeded: true)
            reply(text)
        case .failed(let text):
            remember("failed: \(text)")
            phase = .finished(text, succeeded: false)
            reply(text)
        case .stopped: phase = .idle
        }
        restSoon()
        waitForSpeech()
    }

    private func cleanUp() {
        takeover?.cancel()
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
        earlier.append((JournalEntry(currentTask, outcome + place), .now))
        if earlier.count > 12 { earlier.removeFirst() }
    }

    // MARK: Watching for Stop and takeover

    private func watchInput() -> Bool {
        if monitor != nil { return true }
        let new = InputMonitor { [weak self] signal in
            Task { @MainActor in self?.handle(signal) }
        }
        guard new.start() else { return false }
        new.setIgnoresKeyboard(launcherIsKey)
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

    func startListening() {
        guard !isListening else { return }
        speaker.stop()
        hint = nil
        let names = [Brand.name] + AppIndex.names()
        knownNames = Set((names + SoundAlike.sites).flatMap { $0.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) })
        speechModels.refresh()
        prepareSpeechModel()
        voice.start(locale: settings.voice.locale, vocabulary: Array(names.prefix(151)), profile: settings.voice.onlyMe ? voiceProfile : nil,
                    usesModel: settings.voice.usesModel, second: settings.voice.namesLocale)
        _ = watchInput()
        waitForSpeech()
    }

    /// Loads the downloaded model if it is chosen and there. Apple's recogniser listens until it is ready.
    private func prepareSpeechModel() {
        guard settings.voice.usesModel, let file = speechModels.file(for: settings.voice.recogniser) else { return }
        let names = Array(([Brand.name] + AppIndex.names() + SoundAlike.sites).prefix(250))
        Task { await Transcriber.shared.prepare(file, names: names) }
    }

    func stopListening() {
        silence?.cancel()
        voice.stop()
        Task { await Transcriber.shared.rest() }
        let runner = runner
        pauseCheck?.cancel()
        Task {
            await runner?.release("speaking")
            await runner?.release("pause")
        }
        stopWatchingIfIdle()
    }

    /// Closes the microphone when nobody has spoken for a while and nothing is running.
    private func waitForSpeech() {
        silence?.cancel()
        guard isListening else { return }
        silence = Task {
            // During a game the user is thinking about the next move, not finished.
            try? await Task.sleep(for: .seconds(hasLastingDrawings() ? 180 : 45))
            guard !Task.isCancelled, !phase.isRunning, draft.isEmpty else { return }
            closeLauncher()
        }
    }

    private func speechBegan() {
        waitForSpeech()
        pauseCheck?.cancel()
        guard !speaker.isSpeaking else { return }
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

    private func heard(_ words: SpokenWords) {
        let text = words.text, verdict = words.verdict
        if verdict == .stranger {
            // Says so once, quietly, so the user knows why nothing happened if it got them wrong.
            if !phase.isRunning { letPass("That wasn’t your voice") }
        } else { waitForSpeech() }
        if !text.isEmpty { metrics.record(.voice, since: words.quietSince) }
        let runner = runner
        defer {
            Task { await runner?.release("speaking") }
            confirmPause()
        }
        let situation: VoiceIntent.Situation = switch phase {
        // After a question, even a bare "yes" is an answer.
        case .finished(let result, _) where result.contains("?"): .asking
        case .idle, .finished: .idle
        case .working, .paused: .working
        case .confirming: .confirming
        case .asking: .asking
        }
        let intent = VoiceIntent.read(text, in: situation)
        // Spaceleap's own voice may leak into the microphone, so only Stop counts while it talks.
        if speaker.isSpeaking, intent != .stop { return }

        switch intent {
        case .ignore: if !phase.isRunning, !text.isEmpty { letPass(text) }
        case .stop: if phase.isRunning { stop() } else { closeLauncher() }
        case .allow:
            if !settings.voice.approvesByVoice { hint = "Click Allow to continue" }
            // One short word isn't enough to be sure of a voice when something is about to be sent or deleted.
            else if verdict != .sure { hint = "Say “Yes, go ahead” so I’m sure it’s you" }
            else { decide(true) }
        case .deny: decide(false)
        case .say(let request):
            if case .confirming = phase {
                Task {
                    await runner?.steer(request)
                    decide(false)
                }
            } else { deliver(request, isSpoken: true, whole: words.whole) }
        }
    }

    /// Words that ask for nothing stay up for a moment, so it is clear they were heard.
    private func letPass(_ text: String) {
        passing = text
        Task {
            try? await Task.sleep(for: .milliseconds(1600))
            if passing == text { passing = nil }
        }
    }

    /// The first pause is only a guess that the user has finished. Another half second of quiet settles it.
    private func confirmPause() {
        pauseCheck?.cancel()
        pauseCheck = Task {
            try? await Task.sleep(for: pauseLength)
            guard !Task.isCancelled else { return }
            await runner?.release("pause")
        }
    }

    func learnVoice() {
        stopListening()
        learner.start { [weak self] profile in
            self?.voiceProfile = profile
            self?.settings.voice.onlyMe = true
        }
    }

    func forgetVoice() {
        settings.voice.onlyMe = false
        voiceProfile = nil
        try? VoiceProfile.forget()
    }

    /// Reads a drawing's label aloud when replies are spoken.
    func speak(_ label: String) { if !label.isEmpty { reply(label) } }

    private func reply(_ text: String) {
        if settings.voice.speaksReplies, isListening { speaker.say(text, locale: settings.voice.locale) }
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
            phase = .working("Thinking")
        case .step(let text):
            isThinking = false
            spoken.acted()
            leaps += 1
            phase = .working(text)
        case .note(let text): phase = .working(text)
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
            hint = nil
            phase = .confirming(reason)
            reply("\(reason)?")
        }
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
            phase = .asking(text)
            reply(text)
        }
    }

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

    private func client() -> HTTPModelClient {
        HTTPModelClient(config: settings.provider, quick: quickLevel, secret: secret(for: settings.connection))
    }

    func savedKey() -> String { settings.connection == .chatGPT ? "" : Secrets.string(settings.connection.secretName) }

    func save(key: String, for connection: Connection) {
        guard connection != .chatGPT else { return }
        do { try Secrets.write(Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8), connection.secretName) }
        catch { testState = .failed(error.localizedDescription) }
    }

    func test() {
        let config = settings.provider, key = settings.testKey, secret = secret(for: settings.connection)
        testState = .running
        Task {
            do {
                let (working, report) = try await ConnectionTester.find(config, secret: secret)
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
        let config = settings.provider, secret = secret(for: settings.connection), quick = quickLevel
        Task {
            guard let result = await ConnectionTester.pointing(config, quick: quick, secret: secret), settings.testKey == key else { return }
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
        drawingComparison.start(settings.provider, name: settings.provider.model, quick: quickLevel, secret: secret(for: settings.connection))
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
        let secret = secret(for: settings.connection)
        let levels = thinkingChoices.filter { [.off, .low].contains($0) }
        Task {
            do {
                let screen = try await desktop.snapshot(closeUp: nil, picture: .always, wide: false)
                try await SpeedComparison.run(config, levels: levels.isEmpty ? [config.thinking] : levels, screen: screen, secret: secret) { results in
                    await MainActor.run { self.speedResults = results }
                }
            } catch { speedError = (error as? CommandError)?.description ?? error.localizedDescription }
            isComparing = false
            restSoon()
        }
    }

    /// Until a test shows what a model accepts, every level can be tried. ChatGPT's own app uses the same ones.
    var thinkingChoices: [Thinking] {
        settings.testedThinking[settings.testKey] ?? Thinking.allCases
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

    // MARK: Launch at login

    var launchesAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set { try? newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
    }
}

import AppKit
import MacBotCore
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

    @ObservationIgnored var onPhaseChange: () -> Void = {}
    @ObservationIgnored var showSettings: () -> Void = {}
    @ObservationIgnored var closeWindows: () -> Void = {}
    @ObservationIgnored private let auth = ChatGPTAuth()
    @ObservationIgnored private let desktop: LiveDesktop
    @ObservationIgnored private var monitor: InputMonitor?
    @ObservationIgnored private var runner: TaskRunner?
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var runID = 0
    @ObservationIgnored private var takeover: Task<Void, Never>?
    @ObservationIgnored private var rest: Task<Void, Never>?
    @ObservationIgnored private var signIn: Task<Void, Never>?
    @ObservationIgnored private var confirmation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var question: CheckedContinuation<String?, Never>?

    init(hooks: DesktopHooks) { desktop = LiveDesktop(hooks: hooks) }

    func start() {
        registerShortcut()
        KeyMap.shared.reload()
        Task.detached(priority: .background) { TextReader.warmUp() }
        Task { await loadPlan() }
    }

    private func registerShortcut() { shortcutIsTaken = !HotKey.shared.register(settings.shortcut) }

    // MARK: Running a task

    /// Why a task can't start yet, in words the user can act on.
    var blocker: String? {
        if !permissions.allGranted { return "MacBot needs two permissions before it can help." }
        if settings.connection == .chatGPT, planEmail == nil { return "Connect a model to get started." }
        if settings.provider.model.isEmpty { return "Choose a model to get started." }
        return nil
    }

    func launcherOpened() {
        permissions.refresh()
        rest?.cancel()
        guard blocker == nil else { return }
        let client = client()
        Task { await desktop.prepare() }
        client.warmUp()
    }

    func launcherClosed() {
        guard !phase.isRunning else { return }
        if case .finished = phase { phase = .idle }
        restSoon()
    }

    func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        permissions.refresh()
        if case .asking = phase {
            draft = ""
            answer(text)
        } else if phase.isRunning {
            draft = ""
            let runner = runner
            Task { await runner?.steer(text) }
        } else if blocker == nil {
            draft = ""
            begin(text)
        }
    }

    private func begin(_ task: String) {
        let monitor = InputMonitor { [weak self] signal in
            Task { @MainActor in self?.handle(signal) }
        }
        guard monitor.start() else {
            phase = .finished("MacBot couldn't watch for your Stop key, so it didn't start. Check Accessibility permission.", succeeded: false)
            return
        }
        self.monitor?.stop()
        self.monitor = monitor
        rest?.cancel()
        closeWindows()
        KeyMap.shared.reload()

        var blocked = Set(settings.blockedApps.map(\.id))
        blocked.insert(Bundle.main.bundleIdentifier ?? "app.macbot.MacBot")
        let config = settings.provider
        runID += 1
        let id = runID
        let hooks = RunnerHooks(
            event: { [weak self] event in await self?.show(event, id) },
            confirm: { [weak self] reason in await self?.confirm(reason, id) ?? false },
            ask: { [weak self] text in await self?.ask(text, id) }
        )
        let runner = TaskRunner(desktop: desktop, model: client(), prompt: PromptBuilder(customInstructions: settings.customInstructions, coordinates: config.coordinates),
                                rules: RiskRules(blockedApps: blocked, coordinates: config.coordinates), hooks: hooks, metrics: metrics)
        self.runner = runner
        phase = .working("Looking at your screen")

        let speed = settings.pointerSpeed
        run = Task {
            await desktop.configure(imageWidth: config.imageWidth, speed: speed)
            await desktop.set(coordinates: config.coordinates)
            finish(await runner.run(task), id)
        }
    }

    func stop() {
        guard phase.isRunning else { return }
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
        case .done(let text): phase = .finished(text, succeeded: true)
        case .failed(let text): phase = .finished(text, succeeded: false)
        case .stopped: phase = .idle
        }
        restSoon()
    }

    private func cleanUp() {
        monitor?.stop()
        monitor = nil
        takeover?.cancel()
        runner = nil
        run = nil
    }

    private func restSoon() {
        rest?.cancel()
        rest = Task {
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            await desktop.rest()
        }
    }

    // MARK: Taking over and steering

    private func handle(_ signal: InputMonitor.Signal) {
        switch signal {
        case .stop: stop()
        case .userActive:
            // While MacBot waits for an answer there is nothing to pause.
            if case .confirming = phase { return }
            if case .asking = phase { return }
            guard let runner else { return }
            takeover?.cancel()
            takeover = Task {
                await runner.pause("takeover")
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { return }
                await runner.resume("takeover")
            }
        }
    }

    /// Called as the launcher gains or loses the keyboard.
    func launcherHasKeyboard(_ value: Bool) {
        monitor?.setIgnoresKeyboard(value)
        guard let runner else { return }
        if case .asking = phase { return }
        Task { value ? await runner.pause("typing") : await runner.resume("typing") }
    }

    private func show(_ event: RunnerEvent, _ id: Int) {
        guard id == runID, phase.isRunning else { return }
        switch event {
        case .thinking: phase = .working("Thinking")
        case .step(let text), .note(let text): phase = .working(text)
        case .paused(let value): phase = value ? .paused : .working("Looking at your screen")
        }
    }

    private func confirm(_ reason: String, _ id: Int) async -> Bool {
        guard id == runID else { return false }
        return await withCheckedContinuation {
            confirmation = $0
            phase = .confirming(reason)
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
        let key = Keychain.string(connection.keychainAccount)
        return { key }
    }

    private func client() -> HTTPModelClient { HTTPModelClient(config: settings.provider, secret: secret(for: settings.connection)) }

    func savedKey() -> String { settings.connection == .chatGPT ? "" : Keychain.string(settings.connection.keychainAccount) }

    func save(key: String, for connection: Connection) {
        guard connection != .chatGPT else { return }
        do { try Keychain.write(Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8), connection.keychainAccount) }
        catch { testState = .failed(error.localizedDescription) }
    }

    func test() {
        let config = settings.provider, key = settings.testKey, secret = secret(for: settings.connection)
        testState = .running
        Task {
            do {
                let report = try await ConnectionTester.run(config, secret: secret)
                guard settings.testKey == key else { return }
                settings.testedThinking[key] = report.thinking
                if !report.thinking.contains(settings.provider.thinking) { settings.provider.thinking = .automatic }
                testState = .passed(report)
            } catch {
                guard settings.testKey == key else { return }
                testState = .failed(error.localizedDescription)
            }
        }
    }

    /// ChatGPT plan thinking levels are undocumented, so they appear only after a test accepts them.
    var thinkingChoices: [Thinking] {
        settings.testedThinking[settings.testKey] ?? (settings.connection == .chatGPT ? [.automatic] : Thinking.allCases)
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
            planError = revoked ? nil : "Signed out on this Mac. OpenAI couldn't be reached, so also disconnect MacBot in ChatGPT Settings."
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

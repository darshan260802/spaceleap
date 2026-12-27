import AssistantCore
import SwiftUI
import UniformTypeIdentifiers

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General", voice = "Voice", model = "Model", control = "Control", privacy = "Privacy"
    var id: String { rawValue }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .voice: "waveform"
        case .model: "sparkle"
        case .control: "cursorarrow"
        case .privacy: "hand.raised"
        }
    }
}

struct SettingsView: View {
    @Bindable var model: AppModel
    @LocalState private var page: SettingsPage

    init(model: AppModel, page: SettingsPage = .general) {
        self.model = model
        _page = LocalState(initialValue: page)
    }

    var body: some View {
        NavigationSplitView {
            List(SettingsPage.allCases, selection: Binding(get: { page }, set: { page = $0 ?? page })) { item in
                Label(item.rawValue, systemImage: item.icon).font(.ui(14)).tag(item)
            }
            .safeAreaInset(edge: .top) {
                HStack(spacing: 6) {
                    Face(size: 34)
                    Text(Brand.name).font(.ui(15.5, .semibold)).lineLimit(1).fixedSize()
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.bottom, 6)
            }
            .navigationSplitViewColumnWidth(190)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Form {
                switch page {
                case .general: GeneralPage(model: model)
                case .voice: VoicePage(model: model)
                case .model: ModelPage(model: model)
                case .control: ControlPage(model: model)
                case .privacy: PrivacyPage(model: model)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(page.rawValue)
        }
        .font(.ui(13.5))
        .tint(Theme.accent)
        .frame(width: 720, height: 540)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.permissions.refresh() }
    }
}

private struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.ui(12)).foregroundStyle(.secondary) }
}

// MARK: General

private struct GeneralPage: View {
    @Bindable var model: AppModel
    @LocalState private var launchesAtLogin = false
    @LocalState private var browsers: [String] = []

    var body: some View {
        Section {
            Picker("Open \(Brand.name)", selection: $model.settings.shortcut) {
                ForEach(Shortcut.allCases) { Text($0.title).tag($0) }
            }
            if model.shortcutIsTaken { Text("Another app is using this shortcut. Choose a different one.").font(.ui(12)).foregroundStyle(Theme.warning) }
            Picker("Browser", selection: $model.settings.browser) {
                Text("This Mac's default").tag("")
                ForEach(browsers, id: \.self) { Text($0).tag($0) }
            }
            Toggle("Open at login", isOn: $launchesAtLogin).tint(Theme.track)
                .onChange(of: launchesAtLogin) { _, value in
                    model.launchesAtLogin = value
                    launchesAtLogin = model.launchesAtLogin
                }
        }
        .onAppear {
            launchesAtLogin = model.launchesAtLogin
            browsers = Set(AppIndex.browsers().map { $0.deletingPathExtension().lastPathComponent }).sorted()
        }

        Section {
            TextField("Custom instructions", text: $model.settings.customInstructions, prompt: Text("For example: open links in Safari, keep replies short"), axis: .vertical)
                .labelsHidden().lineLimit(4...8)
        } header: { Text("Custom instructions").font(.ui(13, .semibold)) }

        Section { PermissionRows(permissions: model.permissions) } header: { Text("Permissions").font(.ui(13, .semibold)) }

        Section {
            Toggle("Remember how tasks were done", isOn: $model.settings.learnsTasks).tint(Theme.track)
            if let note = model.learned.note { Note(note) }
            if !model.learned.lessons.isEmpty {
                DisclosureGroup("\(model.learned.lessons.count) learned") {
                    ForEach(model.learned.lessons.reversed()) { lesson in
                        LabeledContent(lesson.title) {
                            Button("Forget \(lesson.title)", systemImage: "minus.circle") { model.learned.forget(lesson.id) }
                                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                    }
                    Button("Forget All") { model.learned.forgetAll() }
                }
            }
        } header: { Text("Learned tasks").font(.ui(13, .semibold)) } footer: {
            Note("Repeats a request that worked without waiting for the model. Your request and the steps are kept on this Mac. Text you didn't say isn't.")
        }

        Section { TimingRows(metrics: model.metrics) } header: { Text("Speed on this Mac").font(.ui(13, .semibold)) }
    }
}

struct PermissionRows: View {
    let permissions: Permissions

    var body: some View {
        row("Screen Recording", "Lets \(Brand.name) see what you're working on.", isOn: permissions.screen, action: permissions.requestScreen)
        row("Accessibility", "Lets \(Brand.name) find buttons, click and type.", isOn: permissions.accessibility, action: permissions.requestAccessibility)
    }

    private func row(_ title: String, _ detail: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        LabeledContent {
            if isOn { Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent).font(.ui(13)) }
            else { Button("Allow…", action: action) }
        } label: {
            Text(title)
            Note(detail)
        }
    }
}

extension Lesson {
    var title: String {
        let request = pattern.replacingOccurrences(of: "⟦x⟧", with: "…")
        return request.prefix(1).uppercased() + request.dropFirst() + (startSite.map { " (on \($0))" } ?? "")
    }
}

private struct TimingRows: View {
    let metrics: Metrics

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let rows = metrics.rows()
            if rows.isEmpty { Note("Timings appear here after \(Brand.name)'s first task. They stay on this Mac.") }
            else {
                Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 7) {
                    GridRow {
                        Text("Step").frame(maxWidth: .infinity, alignment: .leading).gridColumnAlignment(.leading)
                        Text("Typical")
                        Text("Slowest 5%")
                    }
                    .font(.ui(12)).foregroundStyle(.secondary)
                    ForEach(rows) { row in
                        GridRow {
                            Text(row.stage.rawValue)
                            Text("\(row.p50, specifier: "%.0f") ms").font(.code(12))
                            Text("\(row.p95, specifier: "%.0f") ms").font(.code(12))
                        }
                    }
                }
            }
        }
    }
}

// MARK: Voice

private struct RecognitionSection: View {
    @Bindable var model: AppModel
    let store: ModelStore

    var body: some View {
        Section {
            Picker("Understand speech with", selection: $model.settings.voice.recogniser) {
                Text("Apple").tag(VoiceSettings.Recogniser.apple)
                Text("Cohere Transcribe 2").tag(VoiceSettings.Recogniser.cohere)
            }
            // Stays visible while there is something to remove.
            if model.settings.voice.recogniser == .cohere || store.state != .missing { download }
        } header: { Text("Recognition").font(.ui(13, .semibold)) } footer: {
            if model.settings.voice.recogniser == .apple { Note("Works without a download. Cohere Transcribe 2 is better with names and accents.") }
            else if !model.settings.voice.usesCohere { Text("Cohere Transcribe 2 is used for English only. Your language is understood with Apple.").font(.ui(12)).foregroundStyle(Theme.warning) }
            else { Note("Runs on this Mac, and uses about \(store.size) of memory while listening. Until it is ready, Apple is used.") }
        }
    }

    private var download: some View {
        LabeledContent {
            HStack {
                switch store.state {
                case .missing: Button("Download") { store.download() }
                case .downloading: Button("Pause") { store.pause() }
                case .paused:
                    Button("Remove") { store.remove() }
                    Button("Resume") { store.download() }
                case .checking: ProgressView().controlSize(.small)
                case .ready: Button("Remove") { store.remove() }
                case .failed: Button("Try Again") { store.download() }
                }
            }
        } label: {
            Text("Speech model")
            switch store.state {
            case .missing: Note("\(store.size), chosen for this Mac's memory")
            case .downloading(let share):
                ProgressView(value: share).tint(Theme.accent).frame(maxWidth: 260)
                Note(progress(share)).monospacedDigit()
            case .paused(let share): Note("Paused at \(progress(share))").monospacedDigit()
            case .checking: Note("Checking the download")
            case .ready: Note("Ready, \(store.size)")
            case .failed(let problem): Text(problem).font(.ui(12)).foregroundStyle(Theme.warning)
            }
        }
    }

    private func progress(_ share: Double) -> String {
        "\(Int64(Double(store.model.bytes) * share).formatted(.byteCount(style: .file))) of \(store.size)"
    }
}

private struct VoicePage: View {
    @Bindable var model: AppModel
    @LocalState private var languages: [Locale] = []

    var body: some View {
        Section {
            Toggle("Listen as soon as \(Brand.name) opens", isOn: $model.settings.voice.startsListening).tint(Theme.track)
            Picker("Language", selection: $model.settings.voice.language) {
                Text("Same as this Mac").tag("")
                ForEach(languages, id: \.identifier) { Text(SpeechEngine.name(of: $0)).tag($0.identifier) }
            }
            Toggle("Speak replies", isOn: $model.settings.voice.speaksReplies).tint(Theme.track)
        } footer: { Note("Speech is turned into text on this Mac. The microphone turns off after 45 seconds of quiet when nothing is running.") }
        .task { languages = await SpeechEngine.languages() }

        RecognitionSection(model: model, store: model.speechModel)

        Section {
            switch model.learner.state {
            case .reading(let step, let progress, let again):
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Read this aloud").font(.ui(13.5, .semibold))
                        Spacer()
                        Text("\(step + 1) of \(VoiceLearner.sentences.count)").foregroundStyle(.secondary)
                    }
                    Text("“\(VoiceLearner.sentences[step])”").font(.ui(17)).fixedSize(horizontal: false, vertical: true)
                    ProgressView(value: progress).tint(Theme.accent)
                    HStack {
                        Note(progress >= 1 ? "Got it. Finish the sentence and pause." : again ? "Almost. Read it once more." : "Speak as you normally would.")
                        Spacer()
                        Button("Cancel") { model.learner.cancel() }
                    }
                }
                .padding(.vertical, 4)
            case .working:
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Learning your voice") }
            default:
                if model.voiceProfile != nil { Toggle("Only listen to me", isOn: $model.settings.voice.onlyMe).tint(Theme.track) }
                LabeledContent {
                    HStack {
                        if model.voiceProfile != nil { Button("Forget") { model.forgetVoice() } }
                        Button(model.voiceProfile == nil ? "Learn My Voice…" : "Learn Again…") { model.learnVoice() }
                    }
                } label: {
                    Text("Your voice")
                    if case .failed(let problem) = model.learner.state { Text(problem).font(.ui(12)).foregroundStyle(Theme.warning) }
                    else { Note(model.voiceProfile == nil ? "Read three sentences, about 20 seconds." : "Learned \(model.voiceProfile!.created.formatted(date: .abbreviated, time: .omitted))") }
                }
            }
        } header: { Text("Who to listen to").font(.ui(13, .semibold)) } footer: {
            Note("Ignores other people, videos and music. “Stop” still works for anyone. In a noisy room, also turn on Voice Isolation: click the microphone in the menu bar while \(Brand.name) listens.")
        }
        .onDisappear { if case .reading = model.learner.state { model.learner.cancel() } }

        Section {
            Toggle("Approve steps by voice", isOn: $model.settings.voice.approvesByVoice).tint(Theme.track)
        } footer: { Note("Lets you say “Allow” or “Go ahead” when \(Brand.name) asks before sending, buying or deleting. Anyone your Mac can hear could say it too. Saying “No” always works.") }

        Section {
            LabeledContent("Stop the task") { Text("“Stop” or “Cancel”") }
            LabeledContent("Change course") { Text("Just say it while \(Brand.name) works") }
        } header: { Text("While \(Brand.name) works").font(.ui(13, .semibold)) }
    }
}

// MARK: Model

private struct ModelPage: View {
    @Bindable var model: AppModel
    @LocalState private var key = ""
    @LocalState private var showsAdvanced = false

    var body: some View {
        Section {
            Picker("Connect with", selection: $model.settings.connection) {
                ForEach(Connection.allCases) { Text($0.title).tag($0) }
            }
        }
        .onChange(of: model.settings.connection, initial: true) { old, new in
            if old != new { model.save(key: key, for: old) }
            key = model.savedKey()
        }
        .onDisappear { model.save(key: key, for: model.settings.connection) }

        if model.settings.connection == .chatGPT { PlanSection(model: model) } else { keySection }

        if model.settings.connection != .chatGPT || model.planEmail != nil {
            Section {
                Picker("Thinking", selection: $model.settings.provider.thinking) {
                    ForEach(model.thinkingChoices, id: \.self) { Text($0.title).tag($0) }
                }
                if model.settings.provider.offersFast {
                    Toggle(isOn: $model.settings.provider.isFast) {
                        Text("Fast")
                        Note("Quicker replies from OpenAI, up to twice as fast. Usually counts more toward your usage.")
                    }
                }
                testRow
            } footer: { Note("Instant answers without thinking first, like Instant in ChatGPT. Automatic uses Low when a test shows the model accepts it, and thinks longer after a mistake. Testing sends a few very short requests.") }

            Section {
                LabeledContent {
                    if model.isComparing { ProgressView().controlSize(.small) }
                    else { Button("Compare Speeds") { model.compareSpeeds() }.disabled(model.settings.provider.model.isEmpty) }
                } label: {
                    Text("Find the quickest setup")
                    Note("Times a few very short requests. They include a picture of your screen.")
                }
                if !model.speedResults.isEmpty {
                    Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 7) {
                        GridRow {
                            Text("Setup").frame(maxWidth: .infinity, alignment: .leading).gridColumnAlignment(.leading)
                            Text("First words")
                            Text("Full reply")
                        }
                        .font(.ui(12)).foregroundStyle(.secondary)
                        ForEach(model.speedResults) { result in
                            GridRow {
                                Text(result.id)
                                Text(SpeedResult.middle(result.firstText).map { "\($0) ms" } ?? "…").font(.code(12))
                                Text(SpeedResult.middle(result.fullReply).map { "\($0) ms" } ?? "…").font(.code(12))
                            }
                        }
                    }
                }
                if let error = model.speedError { Text(error).font(.ui(12)).foregroundStyle(Theme.warning) }
            }

            Section {
                LabeledContent {
                    Button("Compare Drawings…") { model.showDrawings() }.disabled(model.settings.provider.model.isEmpty)
                } label: {
                    Text("See how this model draws")
                    Note("Shows the earlier way of drawing next to the new one.")
                }
                Toggle(isOn: $model.settings.drawsByPosition) {
                    Text("Let the model choose positions")
                    Note("For models that are very good at positions. The model writes each one itself when it draws or shows you something. With other models, leave this off.")
                }
            }

            Section {
                DisclosureGroup("Advanced", isExpanded: $showsAdvanced) {
                    Picker("Screen image width", selection: $model.settings.provider.imageWidth) {
                        ForEach([1024, 1280, 1456], id: \.self) { Text("\($0) pixels").tag($0) }
                    }
                    Picker("Click coordinates", selection: $model.settings.coordinates) {
                        Text("Pixels").tag(CoordinateSpace.pixels)
                        Text("0 to 1000 grid").tag(CoordinateSpace.grid1000)
                        Text("Fractions").tag(CoordinateSpace.fraction)
                    }
                    if model.settings.connection != .chatGPT {
                        TextField("API key header name", text: $model.settings.provider.apiKeyHeader, prompt: Text("Default")).autocorrectionDisabled()
                        TextField("Extra request fields", text: $model.settings.provider.extraFields, prompt: Text(verbatim: "{\"key\": \"value\"}"))
                            .font(.code(12)).autocorrectionDisabled()
                    }
                }
            }
        }
    }

    private var keySection: some View {
        Section {
            if model.settings.connection == .openAI {
                Picker("API", selection: $model.settings.openAI.kind) {
                    Text("Responses").tag(ProviderKind.responses)
                    Text("Chat Completions").tag(ProviderKind.chatCompletions)
                }
            }
            TextField("Base URL", text: $model.settings.provider.baseURL).autocorrectionDisabled()
            TextField("Model", text: $model.settings.provider.model, prompt: Text("Model name")).autocorrectionDisabled()
            SecureField("API key", text: $key, prompt: Text("Sealed on this Mac"))
                .onSubmit { model.save(key: key, for: model.settings.connection) }
        }
    }

    @ViewBuilder private var testRow: some View {
        LabeledContent {
            Button("Test Connection") {
                model.save(key: key, for: model.settings.connection)
                model.test()
            }
            .disabled(model.testState == .running || model.settings.provider.model.isEmpty)
        } label: {
            switch model.testState {
            case .idle: Text("Connection")
            case .running: HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Testing") }
            case .passed(let report):
                Label(report.seesImages ? "Ready" : "Connected, but it can't see images", systemImage: report.seesImages ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(report.seesImages ? Theme.accent : Theme.warning)
                if let api = report.switchedTo { Note("Switched to \(api), which is what this model uses.") }
                Note(report.seesImages ? "First words in \(report.firstTextMilliseconds) ms" : "\(Brand.name) needs a model that reads images.")
                if let isExact = model.settings.pointing[model.settings.testKey]?.isExact {
                    Note(isExact ? "Points accurately" : "This model doesn’t point accurately, so circles and arrows may miss.")
                }
            case .failed(let message):
                Label("Didn't connect", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                Note(message)
            }
        }
    }
}

private struct PlanSection: View {
    @Bindable var model: AppModel

    var body: some View {
        Section {
            if let email = model.planEmail {
                LabeledContent {
                    Menu("Account") {
                        Button("Manage Usage…") { NSWorkspace.shared.open(URL(string: "https://chatgpt.com/settings/usage")!) }
                        Button("Use Another Account…") { model.signInToPlan(newAccount: true) }
                        Divider()
                        Button("Sign Out") { model.signOutOfPlan() }
                    }
                    .fixedSize()
                } label: {
                    Text("Using ChatGPT plan")
                    Note(email)
                }
                Picker("Model", selection: $model.settings.chatGPT.model) {
                    if model.planModels.isEmpty { Text(model.settings.chatGPT.model.isEmpty ? "None available" : model.settings.chatGPT.model).tag(model.settings.chatGPT.model) }
                    ForEach(model.planModels) { Text($0.name).tag($0.id) }
                }
            } else {
                LabeledContent {
                    if model.isSigningIn {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Button("Cancel") { model.cancelSignIn() }
                        }
                    } else {
                        Button("Continue with ChatGPT") { model.signInToPlan() }.buttonStyle(LauncherButton(isPrimary: true))
                    }
                } label: {
                    Text("Sign in")
                    Note(model.isSigningIn ? "Finish signing in using your browser." : "Uses the allowance in your Plus or Pro plan.")
                }
            }
            if let error = model.planError { Text(error).font(.ui(12)).foregroundStyle(Theme.warning) }
        }
    }
}

extension Thinking {
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .off: "Instant"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }
}

// MARK: Control

private struct ControlPage: View {
    @Bindable var model: AppModel
    @LocalState private var isChoosing = false

    var body: some View {
        Section {
            Picker("Pointer speed", selection: $model.settings.pointerSpeed) {
                Text("Instant").tag(PointerSpeed.instant)
                Text("Fast").tag(PointerSpeed.fast)
                Text("Relaxed").tag(PointerSpeed.relaxed)
            }
            LabeledContent("Stop \(Brand.name)") { Text("esc esc").font(.code(12)) }
        } footer: { Note("Move the mouse or type in another app to take over. \(Brand.name) carries on after you pause.") }

        Section {
            ForEach(model.settings.blockedApps) { app in
                LabeledContent(app.name) {
                    Button("Remove \(app.name)", systemImage: "minus.circle") { model.settings.blockedApps.removeAll { $0 == app } }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            Button("Add App…") { isChoosing = true }
        } header: { Text("Apps \(Brand.name) won't control").font(.ui(13, .semibold)) }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.applicationBundle]) { result in
            guard case .success(let url) = result, let id = Bundle(url: url)?.bundleIdentifier,
                  !model.settings.blockedApps.contains(where: { $0.id == id }) else { return }
            model.settings.blockedApps.append(BlockedApp(id: id, name: url.deletingPathExtension().lastPathComponent))
        }
    }
}

// MARK: Privacy

private struct PrivacyPage: View {
    @Bindable var model: AppModel

    private var destination: String {
        model.settings.connection == .chatGPT ? "OpenAI" : URL(string: model.settings.provider.baseURL)?.host() ?? "your chosen provider"
    }

    var body: some View {
        Section {
            point("eye", "What is sent", "While a task runs, pictures of your screen, readable text from the front app, the names of your other open windows and your request go to \(destination).")
            point("waveform", "Your voice", "Audio is turned into text on this Mac and never saved or sent. Only the resulting text goes to \(destination). If you let it learn your voice, it keeps a set of numbers describing the voice, sealed on this Mac, and no recording.")
            point("internaldrive", "What stays here", "Pictures are kept in memory only and never saved. API keys and sign-in are kept in a private file that only this Mac's security chip can open.")
            point("key", "Passwords", "\(Brand.name) never reads or types into password fields. Passwords shown as plain text on screen can still be seen.")
            point("checkmark.shield", "Asking first", "\(Brand.name) asks before it sends, buys, deletes, installs or shares. It recognises English button names for now, so watch closely in other languages.")
            point("chart.bar", "Analytics", "None.")
        }
    }

    private func point(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.accent).frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.ui(13.5, .semibold))
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }
}

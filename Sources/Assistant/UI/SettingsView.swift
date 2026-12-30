import AssistantCore
import SwiftUI
import UniformTypeIdentifiers

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General", voice = "Voice", memory = "Memory", model = "Model", control = "Control", privacy = "Privacy"
    var id: String { rawValue }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .voice: "waveform"
        case .memory: "brain"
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
                case .memory: MemoryPage(model: model)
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
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshPermissions() }
    }
}

struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.ui(12)).foregroundStyle(.secondary) }
}

// MARK: General

private struct GeneralPage: View {
    @Bindable var model: AppModel

    var body: some View {
        Section {
            ShortcutRows(model: model)
            BrowserRow(model: model)
            LoginRow(model: model)
        }

        InstructionsSection(model: model)

        if model.updater.isAvailable { UpdatesSection(model: model) }

        Section { PermissionRows(permissions: model.permissions) } header: { Text("Permissions").font(.ui(13, .semibold)) }

        Section {
            LabeledContent {
                Button("Start Setup…") { model.showSetup() }
            } label: {
                Text("Go through the setup again")
                Note("Explains every area, one step at a time. Your settings stay as they are until you change them.")
            }
        } header: { Text("Setup").font(.ui(13, .semibold)) }

        Section { TimingRows(metrics: model.metrics) } header: { Text("Speed on this Mac").font(.ui(13, .semibold)) }
    }
}

// The setup shows the same rows and sections as the pages here, so both always change the same settings.

struct ShortcutRows: View {
    @Bindable var model: AppModel

    var body: some View {
        Picker("Open \(Brand.name)", selection: $model.settings.shortcut) {
            ForEach(Shortcut.allCases) { Text($0.title).tag($0) }
        }
        if model.shortcutIsTaken { Text("Another app is using this shortcut. Choose a different one.").font(.ui(12)).foregroundStyle(Theme.warning) }
    }
}

struct BrowserRow: View {
    @Bindable var model: AppModel
    @LocalState private var browsers: [String] = []

    var body: some View {
        Picker("Browser", selection: $model.settings.browser) {
            Text("This Mac's default").tag("")
            ForEach(browsers, id: \.self) { Text($0).tag($0) }
        }
        .onAppear { browsers = Set(AppIndex.browsers().map { $0.deletingPathExtension().lastPathComponent }).sorted() }
    }
}

struct LoginRow: View {
    let model: AppModel
    @LocalState private var launchesAtLogin = false

    var body: some View {
        Toggle("Open at login", isOn: $launchesAtLogin).tint(Theme.track)
            .onChange(of: launchesAtLogin) { _, value in
                // Showing how it is set must not set it.
                guard value != model.launchesAtLogin else { return }
                model.launchesAtLogin = value
                launchesAtLogin = model.launchesAtLogin
            }
            .onAppear { launchesAtLogin = model.launchesAtLogin }
    }
}

struct InstructionsSection: View {
    @Bindable var model: AppModel

    var body: some View {
        Section {
            TextField("Custom instructions", text: $model.settings.customInstructions, prompt: Text("For example: open links in Safari, keep replies short"), axis: .vertical)
                .labelsHidden().lineLimit(4...8)
        } header: { Text("Custom instructions").font(.ui(13, .semibold)) }
    }
}

struct UpdatesSection: View {
    @Bindable var model: AppModel

    var body: some View {
        Section {
            Toggle("Look for new versions", isOn: $model.settings.updates.checks).tint(Theme.track)
            Toggle(isOn: $model.settings.updates.installs) {
                Text("Install them by itself")
                Note("Waits until nothing is running, then reopens.")
            }
            .tint(Theme.track).disabled(!model.settings.updates.checks)
            LabeledContent("Version \(Updater.current?.description ?? "")") { Button("Check Now") { model.updater.check(byHand: true) } }
        } header: { Text("Updates").font(.ui(13, .semibold)) } footer: { Note("Looks on GitHub when \(Brand.name) opens and once a day. Nothing about you is sent.") }
    }
}

struct PermissionRows: View {
    let permissions: Permissions
    var isOnlyMicrophone = false

    var body: some View {
        if !isOnlyMicrophone {
            row("Screen Recording", "Lets \(Brand.name) see what you're working on.", isOn: permissions.screen, action: permissions.requestScreen)
            row("Accessibility", "Lets \(Brand.name) find buttons, click and type.", isOn: permissions.accessibility, action: permissions.requestAccessibility)
        }
        row("Microphone", "Lets \(Brand.name) hear you. Not needed for typing.", isOn: permissions.microphone, action: permissions.requestMicrophone)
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

struct RecognitionSection: View {
    @Bindable var model: AppModel
    let languages: [Locale]

    private typealias Recogniser = VoiceSettings.Recogniser
    private var library: SpeechLibrary { model.speechModels }
    private var choice: Recogniser { model.settings.voice.recogniser }

    var body: some View {
        Section {
            Picker("Understand speech with", selection: $model.settings.voice.recogniser) {
                Text("Apple").tag(Recogniser.apple)
                Text(label("Cohere Transcribe 2", library.cohere)).tag(Recogniser.cohere)
                Text(label("Cohere 2 Nano", library.nano)).tag(Recogniser.nano)
                if !others.isEmpty {
                    Section("Found on this Mac") { ForEach(others, id: \.path) { Text($0.name).tag(Recogniser.found($0.path)) } }
                }
            }
            if let better {
                LabeledContent {
                    Button("Use It") { model.settings.voice.recogniser = better.choice }
                } label: {
                    Text("\(better.name) is already on this Mac")
                    Note("It makes far fewer mistakes than Apple with accents and names.")
                }
            }
            if let store = library.store(for: choice) { DownloadRow(store: store) }
            if case .found(let path) = choice { found(path) }
            Picker("Also understand", selection: $model.settings.voice.namesLanguage) {
                Text("No other language").tag("")
                ForEach(languages.filter { !SpeechModel.knows($0) && $0.identifier != "gu_IN" }, id: \.identifier) {
                    // macOS uses the same recogniser for both.
                    Text($0.identifier == "hi_IN" ? "Hindi and Gujarati" : SpeechEngine.name(of: $0)).tag($0.identifier)
                }
            }
            .disabled(!SpeechModel.knows(model.settings.voice.locale))
        } header: { Text("Recognition").font(.ui(13, .semibold)) } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if choice == .apple { Note("Apple works without a download. The others are better with names and accents.") }
                else if !model.settings.voice.usesModel { Text("This model is used for English only. Your language is understood with Apple.").font(.ui(12)).foregroundStyle(Theme.warning) }
                else { Note("Runs on this Mac. Until the model is ready, Apple is used.") }
                Note("With a second language you can mix it into English, for example “play Arz Kiya Hai on YouTube”. It is understood with Apple, on this Mac.")
            }
        }
        .task { await library.scan() }
    }

    /// A better model that needs no download, while Apple's is in use.
    private var better: (name: String, choice: Recogniser)? {
        guard choice == .apple, SpeechModel.knows(model.settings.voice.locale) else { return nil }
        if library.cohere.state == .ready { return ("Cohere Transcribe 2", .cohere) }
        return library.nano.state == .ready ? ("Cohere 2 Nano", .nano) : nil
    }

    /// The chosen file stays in the list even when it is gone, so it is clear what was chosen.
    private var others: [(name: String, path: String)] {
        var list = library.found.map { (name: $0.name, path: $0.file.path) }
        if case .found(let path) = choice, !list.contains(where: { $0.path == path }) {
            list.append((name: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, path: path))
        }
        return list
    }

    private func label(_ name: String, _ store: ModelStore) -> String { store.state == .ready ? name : "\(name) (\(store.size))" }

    @ViewBuilder private func found(_ path: String) -> some View {
        let file = URL(fileURLWithPath: path), size = SharedModels.size(of: file.resolvingSymlinksInPath())
        LabeledContent {
            if size > 0 { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
        } label: {
            Text("Speech model")
            if size > 0 { Note("Ready, \(size.formatted(.byteCount(style: .file))), downloaded by another app") }
            else { Text("This model is no longer on this Mac. Apple is used.").font(.ui(12)).foregroundStyle(Theme.warning) }
        }
    }
}

private struct DownloadRow: View {
    let store: ModelStore

    var body: some View {
        LabeledContent {
            HStack {
                switch store.state {
                case .missing: Button("Download") { store.download() }
                case .downloading: Button("Pause") { store.pause() }
                case .paused:
                    Button("Remove") { store.remove() }
                    Button("Resume") { store.download() }
                case .checking: ProgressView().controlSize(.small)
                case .ready:
                    if let file = store.shared { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
                    else { Button("Remove") { store.remove() } }
                case .failed: Button("Try Again") { store.download() }
                }
            }
        } label: {
            Text("Speech model")
            switch store.state {
            case .missing: Note("\(store.size) download")
            case .downloading(let share):
                ProgressView(value: share).tint(Theme.accent).frame(maxWidth: 260)
                Note(progress(share)).monospacedDigit()
            case .paused(let share): Note("Paused at \(progress(share))").monospacedDigit()
            case .checking: Note("Checking the download")
            case .ready: Note(store.shared == nil ? "Ready, \(store.size)" : "Ready, \(store.size), already on this Mac")
            case .failed(let problem): Text(problem).font(.ui(12)).foregroundStyle(Theme.warning)
            }
        }
    }

    private func progress(_ share: Double) -> String {
        "\(Int64(Double(store.model.bytes) * share).formatted(.byteCount(style: .file))) of \(store.size)"
    }
}

struct WakeSection: View {
    @Bindable var model: AppModel

    private var problem: String? { model.settings.voice.wakes ? WakePhrase.problem(with: model.settings.voice.wakePhrase) : nil }

    var body: some View {
        Section {
            if case .listening(let heard) = model.wakeRecorder.state {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Say your phrase, then pause").font(.ui(13.5, .semibold))
                        Spacer()
                        Text("\(min(heard.count + 1, WakeRecorder.needed)) of \(WakeRecorder.needed)").foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(heard.count), total: Double(WakeRecorder.needed)).tint(Theme.accent)
                    HStack {
                        Note(heard.last.map { "Heard “\($0)”" } ?? "For example, “Hey buddy”.")
                        Spacer()
                        Button("Cancel") { model.cancelWakeRecording() }
                    }
                }
                .padding(.vertical, 4)
            } else {
                Toggle("Open when I say a phrase", isOn: $model.settings.voice.wakes).tint(Theme.track)
                LabeledContent("Phrase") {
                    HStack {
                        TextField("Phrase", text: Binding(get: { model.settings.voice.wakePhrase }, set: {
                            // What was recorded belongs to the old phrase.
                            if $0 != model.settings.voice.wakePhrase { model.settings.voice.wakeHeard = [] }
                            model.settings.voice.wakePhrase = $0
                        }), prompt: Text("Hey buddy")).labelsHidden().frame(maxWidth: 180)
                        Button("Record…") { model.recordWakePhrase() }
                    }
                }
                if let problem { Text(problem).font(.ui(12)).foregroundStyle(Theme.warning) }
                if case .failed(let problem) = model.wakeRecorder.state { Text(problem).font(.ui(12)).foregroundStyle(Theme.warning) }
            }
        } header: { Text("Hands-free").font(.ui(13, .semibold)) } footer: {
            Note("You can go on in the same breath: “Hey buddy, open my calendar.” The Mac’s microphone stays on while \(Brand.name) waits, so macOS shows its orange dot. The phrase works for anyone; with “Only listen to me”, requests don’t. Nothing heard is kept or leaves this Mac.")
        }
        .onDisappear { if case .listening = model.wakeRecorder.state { model.cancelWakeRecording() } }
    }
}

private struct VoicePage: View {
    let model: AppModel
    @LocalState private var languages: [Locale] = []

    var body: some View {
        TalkSection(model: model, languages: languages).task { languages = await SpeechEngine.languages() }
        ReplySection(model: model)
        ReplyLanguagesSection(model: model)
        HeardSection(model: model)
        WakeSection(model: model)
        RecognitionSection(model: model, languages: languages)
        PeopleSection(model: model)
        CareSection(model: model)
        VoiceApprovalSection(model: model)

        Section {
            LabeledContent("Stop the task") { Text("“Stop”, “Cancel” or \(model.settings.stopsWith.title)") }
            LabeledContent("Change course") { Text("Just say it, or start with “\(Brand.name)”") }
        } header: { Text("While \(Brand.name) works").font(.ui(13, .semibold)) } footer: {
            Note("People talking to each other nearby don’t disturb the task.")
        }
    }
}

struct TalkSection: View {
    @Bindable var model: AppModel
    let languages: [Locale]

    private var talkNote: String {
        switch model.settings.voice.talkKey {
        case .off: "Talking starts from the bar."
        case .command: "Works in any app, even while \(Brand.name) is closed. Hold ⌘ by itself; shortcuts and ⌘-clicks work as usual. Pressing ⌘ twice may open Siri."
        default: "Works in any app, even while \(Brand.name) is closed. Hold it by itself, speak, and let go."
        }
    }

    var body: some View {
        Section {
            Picker("When \(Brand.name) opens", selection: $model.settings.voice.opening) {
                Text("Listen right away").tag(VoiceSettings.Opening.listens)
                Text("Keep the microphone off until I hold a key").tag(VoiceSettings.Opening.waitsForKey)
                Text("Let me type").tag(VoiceSettings.Opening.types)
            }
            Picker("Hold to talk", selection: $model.settings.voice.talkKey) {
                ForEach(TalkKeyChoice.allCases.filter { $0 != .off || model.settings.voice.opening != .waitsForKey }) { Text($0.title).tag($0) }
            }
            Note(talkNote)
            if model.settings.voice.talkKey != .off {
                Toggle(isOn: $model.settings.voice.switchesByKey) {
                    Text("Press twice to switch")
                    Note("Two quick presses of \(model.settings.voice.talkKey.title) change between live voice and holding the key. A task under way carries on.")
                }
                .tint(Theme.track)
            }
            Picker(selection: $model.settings.voice.pace) {
                Text("Quick").tag(Patience.quick)
                Text("Natural").tag(Patience.natural)
                Text("Patient").tag(Patience.patient)
            } label: {
                Text("Time to think")
                Note("\(Brand.name) hears from your words and your tone whether you have finished, and waits longer when you haven’t.")
            }
            Picker("Language", selection: $model.settings.voice.language) {
                Text("Same as this Mac").tag("")
                ForEach(languages, id: \.identifier) { Text(SpeechEngine.name(of: $0)).tag($0.identifier) }
            }
        } footer: { Note("Speech is turned into text on this Mac. The microphone turns off after 45 seconds of quiet when nothing is running.") }
    }
}

struct PeopleSection: View {
    @Bindable var model: AppModel
    @LocalState private var microphone = Microphone.device

    private var isKnown: Bool { model.voiceProfile?.sample(for: microphone.id) != nil }

    private var strictnessNote: String {
        switch model.settings.voice.strictness {
        case .relaxed: "Knows you with a cold or from across the room. Someone next to you gets through more easily."
        case .balanced: "Allows for your voice changing a little."
        case .strict: "Best with other people around. It may turn you away when you sit further back."
        }
    }

    var body: some View {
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
                if model.voiceProfile != nil {
                    Toggle("Only listen to me", isOn: $model.settings.voice.onlyMe).tint(Theme.track)
                    Picker(selection: $model.settings.voice.strictness) {
                        Text("Relaxed").tag(SpeakerCheck.Strictness.relaxed)
                        Text("Balanced").tag(SpeakerCheck.Strictness.balanced)
                        Text("Strict").tag(SpeakerCheck.Strictness.strict)
                    } label: {
                        Text("Voice match")
                        Note(strictnessNote)
                    }
                    .disabled(!model.settings.voice.onlyMe)
                }
                ForEach(model.voiceProfile?.samples ?? []) { sample in
                    LabeledContent {
                        Button("Forget \(sample.name)", systemImage: "minus.circle") { model.forgetVoice(on: sample.device) }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    } label: {
                        Text(sample.name)
                        Note((sample.device == microphone.id ? "In use now. " : "") + "Learned \(sample.created.formatted(date: .abbreviated, time: .omitted))")
                    }
                }
                LabeledContent {
                    Button(model.voiceProfile == nil ? "Learn My Voice…" : isKnown ? "Record Again…" : "Add This Microphone…") { model.learnVoice() }
                } label: {
                    Text(model.voiceProfile == nil ? "Your voice" : isKnown ? "Improve this one" : "\(microphone.name) is new")
                    if case .failed(let problem) = model.learner.state { Text(problem).font(.ui(12)).foregroundStyle(Theme.warning) }
                    else { Note(isKnown || model.voiceProfile == nil ? "Read three sentences, about 20 seconds, with \(microphone.name)." : "Your voice sounds different on each microphone. Read three sentences with this one, so I know you on it too.") }
                }
            }
        } header: { Text("Who to listen to").font(.ui(13, .semibold)) } footer: {
            Note("Add each microphone you use, such as your headphones and your Mac. Ignores other people, videos and music, also when they say “Stop”. A quick “Stop” of yours can be too short to know your voice by; pressing \(model.settings.stopsWith.title) always works. In a noisy room, also turn on Voice Isolation: click the microphone in the menu bar while \(Brand.name) listens.")
        }
        .onDisappear { if case .reading = model.learner.state { model.learner.cancel() } }
        .task {
            // Headphones may be plugged in while this page is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                let now = Microphone.device
                if now != microphone { microphone = now }
            }
        }
    }
}

struct CareSection: View {
    @Bindable var model: AppModel

    private var careNote: String {
        switch model.settings.voice.care {
        case .relaxed: "Acts on anything that sounds like a request. Best when you are alone."
        case .balanced: "Checks when it isn’t clear. A remark to a friend may still get through now and then."
        case .strict: "Best in company or on a call. You may need to say “\(Brand.name)” first more often."
        }
    }

    var body: some View {
        Section {
            Picker(selection: $model.settings.voice.care) {
                Text("Relaxed").tag(Addressed.Care.relaxed)
                Text("Balanced").tag(Addressed.Care.balanced)
                Text("Strict").tag(Addressed.Care.strict)
            } label: {
                Text("Meant for \(Brand.name)")
                Note(careNote)
            }
        } header: { Text("Talking to others").font(.ui(13, .semibold)) } footer: {
            Note("Tells your requests from talk with friends or on a call. When it isn’t clear from the words, your AI model is asked, with your last requests and the name of the app in front. Saying “\(Brand.name)” or holding the talk key always counts.")
        }
    }
}

/// Settings > Voice: the last things that were heard, and why something was left out.
struct HeardSection: View {
    let model: AppModel

    var body: some View {
        if !model.lastHeard.isEmpty {
            Section {
                ForEach(model.lastHeard) { heard in
                    LabeledContent { Text(heard.time, style: .time).foregroundStyle(.secondary).monospacedDigit() } label: {
                        Text(heard.text).lineLimit(2)
                        Note(heard.result)
                    }
                }
                Button("Clear") { model.forgetHeard() }
            } header: { Text("Last heard").font(.ui(13, .semibold)) } footer: { Note("Kept on this Mac until \(Brand.name) closes, and never saved. If the words are wrong, try another recogniser above.") }
        }
    }
}

struct VoiceApprovalSection: View {
    @Bindable var model: AppModel

    var body: some View {
        Section {
            Toggle("Approve steps by voice", isOn: $model.settings.voice.approvesByVoice).tint(Theme.track)
        } footer: { Note("Lets you answer when \(Brand.name) asks before sending, buying or deleting: “Yes”, “go ahead”, “that’s good”, in any language. Anyone your Mac can hear could say it too, and a short “yes” can’t be told apart by its voice. Saying no always works.") }
    }
}

// MARK: Model

struct ModelPage: View {
    @Bindable var model: AppModel
    @LocalState private var key = ""
    /// The key as it was read. Settings and the setup can both be open, and only the one it was changed in may save it.
    @LocalState private var readKey = ""
    @LocalState private var showsAdvanced = false

    var body: some View {
        Section {
            Picker("Connect with", selection: $model.settings.connection) {
                ForEach(Connection.allCases) { Text($0.title).tag($0) }
            }
        }
        .onChange(of: model.settings.connection, initial: true) { old, new in
            if old != new { saveKey(for: old) }
            key = model.savedKey()
            readKey = key
        }
        .onDisappear { saveKey(for: model.settings.connection) }

        switch model.settings.connection {
        case .chatGPT: PlanSection(model: model)
        case .claudeCode: ClaudeSection(model: model)
        case .openAI, .anthropic: keySection
        }

        if model.settings.connection.usesKey || (model.settings.connection == .chatGPT ? model.planEmail != nil : model.claude != nil) {
            Section {
                Picker("Thinking", selection: $model.settings.provider.thinking) {
                    ForEach(model.thinkingChoices, id: \.self) { Text($0.title).tag($0) }
                }
                Picker(selection: $model.settings.thinkingLimit) {
                    Text("Off").tag(0)
                    ForEach([1, 2, 5, 10], id: \.self) { Text($0 == 1 ? "1 minute" : "\($0) minutes").tag($0) }
                } label: {
                    Text("Time limit")
                    Note("Stops when the model has thought this long without a word. Off lets it think for as long as it needs.")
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
                    if model.settings.connection.usesKey {
                        TextField("API key header name", text: $model.settings.provider.apiKeyHeader, prompt: Text("Default")).autocorrectionDisabled()
                        TextField("Extra request fields", text: $model.settings.provider.extraFields, prompt: Text(verbatim: "{\"key\": \"value\"}"))
                            .font(.code(12)).autocorrectionDisabled()
                    }
                }
            }
        }
    }

    private func saveKey(for connection: Connection) {
        guard key != readKey else { return }
        model.save(key: key, for: connection)
        readKey = key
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
                .onSubmit { saveKey(for: model.settings.connection) }
        }
    }

    @ViewBuilder private var testRow: some View {
        LabeledContent {
            Button("Test Connection") {
                saveKey(for: model.settings.connection)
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

private struct ClaudeSection: View {
    @Bindable var model: AppModel
    @LocalState private var isInstalled = ClaudeProgram.file != nil

    var body: some View {
        Section {
            if let account = model.claude {
                LabeledContent {
                    Button("Check Again") { Task { await model.loadClaude() } }.disabled(model.isAskingClaude)
                } label: {
                    Text(account.plan.isEmpty ? "Using Claude Code" : "Using Claude Code, \(account.plan) plan")
                    Note(account.email)
                }
                Picker("Model", selection: $model.settings.claudeCode.model) {
                    let chosen = model.settings.claudeCode.model, all = model.claudeModels
                    ForEach(all.filter { !$0.isEarlier }) { Text($0.name).tag($0.id) }
                    if all.contains(where: \.isEarlier) {
                        Section("Earlier versions") { ForEach(all.filter(\.isEarlier)) { Text($0.name).tag($0.id) } }
                    }
                    // Still chosen, although Claude Code no longer lists it.
                    if !all.contains(where: { $0.id == chosen }) { Text(chosen).tag(chosen) }
                }
                .onChange(of: model.settings.claudeCode.model) { model.settleThinking() }
            } else if !isInstalled {
                LabeledContent {
                    Button("Install…") { NSWorkspace.shared.open(URL(string: "https://code.claude.com/docs/en/setup")!) }.buttonStyle(LauncherButton(isPrimary: true))
                } label: {
                    Text("Claude Code isn’t on this Mac")
                    Note("Opens Anthropic’s instructions. \(Brand.name) notices when it is installed.")
                }
            } else {
                LabeledContent {
                    if model.isSigningIn || model.isAskingClaude {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            if model.isSigningIn { Button("Cancel") { model.cancelSignIn() } }
                        }
                    } else {
                        Button("Sign In…") { model.signInToClaude() }.buttonStyle(LauncherButton(isPrimary: true))
                    }
                } label: {
                    Text("Sign in to Claude Code")
                    Note(model.isSigningIn ? "Finish signing in using your browser." : "Claude Code opens your browser. \(Brand.name) never sees your sign-in.")
                }
            }
            if let error = model.claudeError { Text(error).font(.ui(12)).foregroundStyle(Theme.warning) }
        } footer: {
            if model.claude == nil {
                Note("You need a Claude plan that includes Claude Code, such as Pro or Max. Install Claude Code from Anthropic, sign in with that plan, and choose a model here. \(Brand.name) uses your own copy and brings none itself.")
            } else { Note("Uses the limits of your Claude plan, the same ones as your own work in Claude Code. It remembers the conversation until it has been quiet for half an hour. The models come from your Claude Code. Those at the top move to newer versions by themselves. Some, such as Fable, may need paid usage credits.") }
        }
        .task {
            if model.claude == nil { await model.loadClaude() }
            // It may be installed while this page is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                let found = ClaudeProgram.file != nil
                if found, !isInstalled { await model.loadClaude() }
                isInstalled = found
            }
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
    let model: AppModel

    var body: some View {
        PointerSection(model: model)
        AskingSection(model: model)
        BlockedSection(model: model)
    }
}

struct PointerSection: View {
    @Bindable var model: AppModel

    var body: some View {
        Section {
            Picker("Pointer speed", selection: $model.settings.pointerSpeed) {
                Text("Instant").tag(PointerSpeed.instant)
                Text("Fast").tag(PointerSpeed.fast)
                Text("Relaxed").tag(PointerSpeed.relaxed)
            }
            Toggle(isOn: $model.settings.usesOwnPointer) {
                Text("Use its own pointer")
                Note("\(Brand.name) clicks and scrolls with an orange arrow and leaves yours free. It borrows yours only to drag, draw or hover, and puts it back.")
            }
            .tint(Theme.track)
            Picker("Stop key", selection: $model.settings.stopKey.key) {
                ForEach(StopKey.Key.allCases) { Text($0.title).tag($0) }
            }
            Picker(selection: Binding(get: { model.settings.stopsWith.presses }, set: { model.settings.stopKey.presses = $0 })) {
                Text("Twice").tag(2)
                Text("Three times").tag(3)
            } label: {
                Text("Press it")
                if model.settings.stopNeedsThree { Note("Twice already switches between live voice and holding the key.") }
            }
            .disabled(model.settings.stopNeedsThree)
        } footer: { Note("\(model.settings.usesOwnPointer ? "Click" : "Move the mouse") or type in another app to take over. \(Brand.name) carries on after you pause.") }
    }
}

struct AskingSection: View {
    @Bindable var model: AppModel

    var body: some View {
        Section {
            Toggle(isOn: $model.settings.allowsEverything) {
                Text("Allow everything without asking")
                Note(model.settings.allowsEverything ? "\(Brand.name) sends, buys, deletes and installs without asking you first. A mistake or a misleading page can’t be stopped in time." : "Leaves out the question before sending, buying, deleting, installing and sharing.")
            }
            .tint(Theme.warning)
        } header: { Text("Asking first").font(.ui(13, .semibold)) } footer: {
            Note("For a short while only: point at the bar and hold the shield for a second. It lasts until the bar closes or you press \(model.settings.stopsWith.title), and the moon turns gold meanwhile. Passwords, the apps below and \(Brand.name)’s own protections stay as they are.")
        }
    }
}

struct BlockedSection: View {
    @Bindable var model: AppModel
    @LocalState private var isChoosing = false

    var body: some View {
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

struct PrivacyPage: View {
    @Bindable var model: AppModel

    private var destination: String {
        model.settings.connection == .chatGPT ? "OpenAI" : model.settings.connection == .claudeCode ? "Anthropic, through Claude Code" : URL(string: model.settings.provider.baseURL)?.host() ?? "your chosen provider"
    }

    var body: some View {
        Section {
            point("eye", "What is sent", "While a task runs, pictures of your screen, readable text from the front app, the names of your other open windows and your request go to \(destination).")
            point("waveform", "Your voice", "Audio is turned into text on this Mac and never saved or sent. Only the resulting text goes to \(destination). If you let it learn your voice, it keeps a set of numbers describing the voice, sealed on this Mac, and no recording.")
            point("internaldrive", "What stays here", "Pictures are kept in memory only and never saved. API keys and sign-in are kept in a private file that only this Mac's security chip can open.")
            point("brain", "Memory", "What \(Brand.name) learns about you is kept in a private file on this Mac. What fits a task goes to \(destination) with it. Your name, email and the like are saved only after you say yes, sealed like your keys, and sent only when a task needs them.")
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

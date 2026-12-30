import AssistantCore
import SwiftUI

/// Goes through everything there is to set up, one step per screen, with the same sections and stored settings as the settings window.
struct SetupView: View {
    @Bindable var model: AppModel
    /// Closes the setup. True when the user reached the end, false when they skipped the rest.
    var end: (_ finished: Bool) -> Void

    private let steps: [SetupStep]
    @LocalState private var step: SetupStep
    @LocalState private var languages: [Locale] = []

    init(model: AppModel, end: @escaping (_ finished: Bool) -> Void) {
        self.model = model
        self.end = end
        steps = SetupStep.all(canUpdate: model.updater.isAvailable)
        _step = LocalState(initialValue: model.settings.setup.start(in: steps))
    }

    private var index: Int { steps.firstIndex(of: step) ?? 0 }
    /// The last screen sets nothing up, so it isn't counted.
    private var count: Int { steps.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            header
            Form { content }
                .formStyle(.grouped)
                // Every step starts at the top.
                .id(step)
            Divider()
            footer
        }
        .ignoresSafeArea(edges: .top)
        .font(.ui(13.5))
        .tint(Theme.accent)
        .frame(width: 720, height: 660)
        .task { languages = await SpeechEngine.languages() }
        .task {
            // macOS sends no notice when a permission is granted.
            while !Task.isCancelled {
                model.refreshPermissions()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func go(to step: SetupStep) {
        self.step = step
        model.settings.setup.reach(step)
    }

    // MARK: Around the step

    private var header: some View {
        HStack(spacing: 18) {
            Face(mood: mood, size: 96, leaps: index)
            VStack(alignment: .leading, spacing: 7) {
                Text(step.title).font(.ui(25, .semibold)).accessibilityAddTraits(.isHeader)
                Text(step.explanation).font(.ui(14)).foregroundStyle(.white.opacity(0.75)).lineSpacing(2.5).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 20).padding(.trailing, 34).padding(.top, 20)
        .frame(height: 168)
        .background { Sky() }
        .environment(\.colorScheme, .dark)
    }

    private var mood: Mood {
        switch step {
        case .talking, .hearing, .people, .handsFree: .listening
        case .done: model.hasModel && model.permissions.allGranted ? .happy : .idle
        default: .idle
        }
    }

    private var footer: some View {
        ZStack {
            if step != .done { progress }
            HStack(spacing: 8) {
                if step != .done { Button("Skip Setup") { end(false) }.buttonStyle(LauncherButton()).help("You can start it again in Settings > General") }
                Spacer()
                if index > 0 { Button("Back") { go(to: steps[index - 1]) }.buttonStyle(LauncherButton()) }
                if step == .done { Button("Start") { end(true) }.buttonStyle(LauncherButton(isPrimary: true)).keyboardShortcut(.defaultAction) }
                else { Button("Next") { go(to: steps[index + 1]) }.buttonStyle(LauncherButton(isPrimary: true)) }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    private var progress: some View {
        VStack(spacing: 7) {
            HStack(spacing: 4) {
                ForEach(0..<count, id: \.self) { Capsule().fill(.primary.opacity($0 <= index ? 0.85 : 0.14)).frame(width: 14, height: 4) }
            }
            .animation(.easeOut(duration: 0.2), value: index)
            Text("Step \(index + 1) of \(count)").font(.ui(12)).foregroundStyle(.secondary).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(index + 1) of \(count)")
    }

    // MARK: Steps

    @ViewBuilder private var content: some View {
        switch step {
        case .model: ModelPage(model: model)
        case .talking:
            microphone
            TalkSection(model: model, languages: languages)
        case .hearing: RecognitionSection(model: model, languages: languages)
        case .people:
            PeopleSection(model: model)
            CareSection(model: model)
            VoiceApprovalSection(model: model)
        case .handsFree:
            if !model.permissions.microphone { microphone }
            WakeSection(model: model)
        case .replies:
            ReplySection(model: model)
            ReplyLanguagesSection(model: model)
        case .memory: MemoryPage(model: model)
        case .permissions:
            Section { PermissionRows(permissions: model.permissions) } footer: {
                Note("If macOS wants to quit and reopen \(Brand.name), let it. The setup goes on right here. You can take a permission back at any time in System Settings > Privacy & Security.")
            }
        case .opening:
            Section {
                ShortcutRows(model: model)
                LoginRow(model: model)
            }
        case .habits:
            Section { BrowserRow(model: model) }
            InstructionsSection(model: model)
        case .control: PointerSection(model: model)
        case .safety:
            AskingSection(model: model)
            BlockedSection(model: model)
        case .updates: UpdatesSection(model: model)
        case .privacy: PrivacyPage(model: model)
        case .done: summary
        }
    }

    private var microphone: some View { Section { PermissionRows(permissions: model.permissions, isOnlyMicrophone: true) } }

    @ViewBuilder private var summary: some View {
        Section {
            state("AI model", model.hasModel ? model.settings.connection.title : "Needed before I can do anything.", isDone: model.hasModel, step: .model)
            state("Permissions", model.permissions.allGranted ? "I can see the screen, click and type." : "I need Screen Recording and Accessibility.", isDone: model.permissions.allGranted, step: .permissions)
        }
        Section {
            LabeledContent("Open me") { Text(model.settings.shortcut.title) }
            if model.settings.voice.talkKey != .off { LabeledContent("Hold to talk") { Text(model.settings.voice.talkKey.title) } }
            if model.settings.voice.wakes, WakePhrase.problem(with: model.settings.voice.wakePhrase) == nil { LabeledContent("Or say") { Text("“\(model.settings.voice.wakePhrase)”") } }
            LabeledContent("Stop me") { Text(model.settings.stopsWith.title) }
        } footer: { Note("Everything can be changed later in Settings, from the menu bar. To see these steps again, open Settings > General.") }
    }

    private func state(_ title: String, _ detail: String, isDone: Bool, step: SetupStep) -> some View {
        LabeledContent {
            if isDone { Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent).font(.ui(13)) }
            else { Button("Set Up…") { go(to: step) } }
        } label: {
            Text(title)
            Note(detail)
        }
    }
}

private extension SetupStep {
    var title: String {
        switch self {
        case .model: "Choose my AI model"
        case .talking: "Talk to me"
        case .hearing: "How I understand speech"
        case .people: "Whose voice I follow"
        case .handsFree: "Open me by voice"
        case .replies: "Hear my replies"
        case .memory: "What I remember"
        case .permissions: "Let me see and click"
        case .opening: "Open me from anywhere"
        case .habits: "How you like things done"
        case .control: "My pointer and the Stop key"
        case .safety: "When I ask first"
        case .updates: "Stay up to date"
        case .privacy: "What leaves your Mac"
        case .done: "Say it, and I leap"
        }
    }

    /// What it is and how it works, in a few plain words.
    var explanation: String {
        switch self {
        case .model: "I’m \(Brand.name). I work in your apps while you watch. The AI model does my thinking: it gets your request and what is on your screen, and decides each step. Use a plan you have, or an API key."
        case .talking: "Just speak. Your Mac turns it into text, and I start when you pause. Choose whether I listen as soon as I open, only while you hold a key, or let you type."
        case .hearing: "A speech model on this Mac turns your voice into words. Apple’s works right away. The others are a free download and better with names and accents."
        case .people: "I can learn how you sound and ignore everybody else. I also judge whether words were meant for me or for someone in the room."
        case .handsFree: "Say a phrase, such as “Hey buddy”, and I open and listen, without a key or a click. This is optional. The microphone stays on while I wait for the phrase."
        case .replies: "I can read my replies to you. Choose a voice and press Play to hear it. The speech is made on this Mac."
        case .memory: "I can learn what you like and how you want things done, so you don’t have to repeat it. It is kept on this Mac, and you can delete anything here."
        case .permissions: "macOS asks you before an app may see the screen, click or listen. I need the first two for every task, and the microphone only for talking."
        case .opening: "Press this shortcut in any app and my bar appears. Until then I wait in the menu bar, out of your way."
        case .habits: "Choose the browser I open pages in. Below it, tell me in your own words what I should always keep in mind. I read it with every request."
        case .control: "I point, click and type as you would, in the apps you already use. You can take over or stop me at any moment."
        case .safety: "Before I send, buy, delete, install or share something, I ask you. You can also name apps that I must never control."
        case .updates: "I can look for new versions and install them for you. Your settings and permissions stay."
        case .privacy: "This is what I send, what I keep and what I never touch. There is nothing to set here."
        case .done: "That’s everything. Open me and tell me what you need. You can stop or redirect me at any time."
        }
    }
}

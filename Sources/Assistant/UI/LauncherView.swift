import AssistantCore
import SwiftUI

/// One pill for every state: the face, what is happening, and a few round buttons. Typing opens a field in the same line.
struct LauncherView: View {
    @Bindable var model: AppModel
    var dismiss: () -> Void
    var takeKeyboard: () -> Void
    var giveBackKeyboard: () -> Void
    var resized: (CGSize) -> Void
    var move: (CGVector) -> Void
    var dropped: () -> Void
    var putBack: () -> Void
    @FocusState private var isFocused: Bool
    @LocalState private var isTyping: Bool
    @LocalState private var isUnderPointer = false
    @LocalState private var trace = VoiceTrace()
    @LocalState private var isFree = false
    @LocalState private var isOnFace = false
    @LocalState private var shake: CGFloat = 0

    init(model: AppModel, isTyping: Bool = false, dismiss: @escaping () -> Void, takeKeyboard: @escaping () -> Void, giveBackKeyboard: @escaping () -> Void,
         resized: @escaping (CGSize) -> Void, move: @escaping (CGVector) -> Void = { _ in }, dropped: @escaping () -> Void = {}, putBack: @escaping () -> Void = {}) {
        self.move = move
        self.dropped = dropped
        self.putBack = putBack
        self.model = model
        self.dismiss = dismiss
        self.takeKeyboard = takeKeyboard
        self.giveBackKeyboard = giveBackKeyboard
        self.resized = resized
        _isTyping = LocalState(initialValue: isTyping)
    }

    var body: some View {
        HStack(spacing: 12) {
            Face(mood: mood, level: level, size: 46, isPaused: !model.isOnScreen, leaps: model.leaps, pokes: model.pokes) { surroundings }
                .contentShape(.circle)
                .onHover { isOnFace = $0 }
                .onTapGesture { model.poke() }
            ZStack(alignment: .leading) {
                if isTyping { field.transition(.move(edge: .trailing).combined(with: .opacity)) }
                else { message.transition(.opacity) }
            }
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .clipped()
            buttons
        }
        .padding(.leading, 10).padding(.trailing, 13).padding(.vertical, 8)
        .frame(width: 520)
        .frame(minHeight: 62)
        .background { Sky(mood: mood, isPaused: !model.isOnScreen, voice: isListening ? trace : nil, isCalm: level < 0.05).opacity(0.86).clipShape(.rect(cornerRadius: 31)) }
        .glassEffect(.regular, in: .rect(cornerRadius: 31))
        .overlay { RoundedRectangle(cornerRadius: 31).strokeBorder(Theme.horizon, lineWidth: 1).allowsHitTesting(false) }
        .overlay { Starlight(isOn: isListening, isCalm: level < 0.05, radius: 31, voice: trace) { model.voice.hearsOther ? 0 : model.voice.loudness } }
        .overlay(alignment: .top) { MoveHandle(isShown: isUnderPointer, isFree: $isFree, move: move, drop: dropped, reset: putBack) }
        .scaleEffect(isFree ? 1.015 : 1)
        .offset(x: shake)
        .onHover { isUnderPointer = $0 }
        .onChange(of: isFree) { _, free in
            guard free else { return }
            // A short shake says that it is loose now.
            shake = -5
            withAnimation(.spring(duration: 0.45, bounce: 0.85)) { shake = 0 }
        }
        // The pill is a window into space, so it stays dark on a light desktop too.
        .environment(\.colorScheme, .dark)
        .padding(14)
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: \.size) { resized($0) }
        .onReceive(NotificationCenter.default.publisher(for: .focusLauncher)) { _ in startTyping() }
        .onChange(of: isFocused) { _, value in if !value, !hasDraft { stopTyping() } }
        .onChange(of: model.phase) { _, _ in if !isFocused, !hasDraft { stopTyping() } }
        .font(.ui(14))
        .tint(Theme.accent)
    }

    // MARK: Face

    private var surroundings: Surroundings {
        var around = Surroundings(isTalking: model.isTalking, isTouched: isOnFace, hearsOther: model.voice.hearsOther, isTrusted: model.allowsEverything)
        if case .working(let step) = model.phase, step.hasPrefix("Drawing in") { around.isDrawing = true }
        if let bar = LauncherPanel.shared?.frame, let main = NSScreen.screens.first {
            // Its own pointer while it works, the user's otherwise.
            let seen = model.phase.isRunning ? model.ownPointer() : nil, mouse = NSEvent.mouseLocation
            let place = seen.map { CGPoint(x: $0.x, y: main.frame.maxY - $0.y) } ?? mouse
            let way = CGVector(dx: place.x - (bar.minX + 47), dy: bar.midY - place.y), far = max(1, hypot(way.dx, way.dy)), pull = min(1, far / 160)
            around.target = CGVector(dx: way.dx / far * pull, dy: way.dy / far * pull)
        }
        return around
    }

    private var mood: Mood {
        if isTyping { return .typing }
        if !model.voice.words.isEmpty { return .listening }
        return switch model.phase {
        case .idle: isListening ? .listening : .idle
        case .working: model.isThinking ? .thinking : .working
        case .paused: .paused
        case .confirming, .asking: .asking
        case .finished(_, let succeeded): succeeded ? .happy : .sad
        }
    }

    // MARK: Message

    @ViewBuilder private var message: some View {
        let words = model.voice.words
        switch model.phase {
        case _ where !words.isEmpty && !isConfirming:
            // Words from before the last pause stay visible, so it is clear they were heard.
            line(Text("\(Text(earlierWords).foregroundStyle(Theme.faint))\(Text(words))"), limit: 3, cut: .head)
        case .idle where model.passing != nil: line(Text(model.passing ?? "").foregroundStyle(Theme.faint))
        case .idle: idle
        case .working("Thinking"):
            // Seconds that count up show that it is still at it.
            TimelineView(.periodic(from: model.thinkingSince, by: 1)) { now in
                let seconds = Int(now.date.timeIntervalSince(model.thinkingSince))
                line(Text(seconds < 5 ? "Thinking" : "Thinking, \(seconds / 60):\(String(format: "%02d", seconds % 60))").fontWeight(.medium).monospacedDigit(), note: note)
            }
        case .working(let step): line(Text(step).fontWeight(.medium), note: note)
        case .paused: line(Text("Your turn. I’ll wait.").fontWeight(.medium), note: note)
        case .confirming(let reason): line(Text("\(reason)?").fontWeight(.semibold), limit: 3, note: model.notice ?? model.hint)
        case .asking(let question): line(Text(question).fontWeight(.medium), limit: 4, note: model.notice)
        case .finished(let result, _): line(Text(result), limit: 8, note: model.notice).textSelection(.enabled)
        }
    }

    @ViewBuilder private var idle: some View {
        if let blocker = model.blocker { line(Text(blocker), limit: 2) }
        else {
            switch model.voice.state {
            case .failed(let problem): line(Text(problem).foregroundStyle(Theme.faint), limit: 3)
            case .downloading: line(Text("Getting your language ready…").foregroundStyle(Theme.faint))
            case .starting, .on: line(Text("Where to?").foregroundStyle(Theme.faint))
            case .off: line(Text(model.talkHint ?? "Ready to leap").foregroundStyle(Theme.faint))
            }
        }
    }

    private func line(_ text: Text, limit: Int = 2, cut: Text.TruncationMode = .tail, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            text.font(.ui(16)).lineLimit(limit).truncationMode(cut).fixedSize(horizontal: false, vertical: true)
            if let note, !note.isEmpty { Text(note).font(.ui(12)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.head) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentTransition(.opacity)
        .animation(.smooth(duration: 0.2), value: model.phase)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var note: String { model.notice ?? model.spoken.text }

    private var earlierWords: String {
        guard case .working = model.phase, !model.spoken.text.isEmpty else { return "" }
        return model.spoken.text + " "
    }

    // MARK: Typing

    private var field: some View {
        TextField(prompt, text: $model.draft, axis: .vertical)
            .textFieldStyle(.plain).font(.ui(16)).lineLimit(1...5)
            .focused($isFocused)
            .onSubmit(submit)
            .onExitCommand {
                model.draft = ""
                stopTyping()
                giveBackKeyboard()
            }
    }

    private var prompt: String {
        switch model.phase {
        case .idle: "Where to?"
        case .working, .paused, .confirming: "Add or change something"
        // The field takes the place of the question, so it has to say what is asked.
        case .asking(let question): question
        case .finished: "Where next?"
        }
    }

    private func startTyping() {
        takeKeyboard()
        withAnimation(.snappy(duration: 0.28)) { isTyping = true }
        // The field has to be on screen before it can take the cursor.
        DispatchQueue.main.async { isFocused = true }
    }

    private func stopTyping() {
        guard isTyping else { return }
        withAnimation(.snappy(duration: 0.24)) { isTyping = false }
    }

    private func submit() {
        guard hasDraft else { return }
        model.submit()
        guard !hasDraft else { return }
        stopTyping()
        // The app underneath needs the keyboard back before anything is typed into it.
        giveBackKeyboard()
    }

    // MARK: Buttons

    private var isListening: Bool { model.voice.state == .on }
    /// How loud the user is. Somebody else's voice moves nothing, which shows that it isn't listened to.
    private var level: Float { model.voice.hearsOther ? 0 : model.voice.level }
    private var hasDraft: Bool { !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var isConfirming: Bool { if case .confirming = model.phase { true } else { false } }

    private var buttons: some View {
        HStack(spacing: 7) {
            if model.phase == .idle, model.blocker != nil {
                Button("Set Up") { dismiss(); model.showSettings() }.buttonStyle(LauncherButton(isPrimary: true))
            } else if isTyping {
                Button("Send", systemImage: "arrow.up", action: submit).labelStyle(.iconOnly).buttonStyle(SendStyle()).disabled(!hasDraft)
            } else {
                if isConfirming {
                    Button("Don’t Allow") { model.decide(false) }.buttonStyle(LauncherButton())
                    Button("Allow") { model.decide(true) }.buttonStyle(LauncherButton(isPrimary: true))
                } else if model.asksToSave {
                    Button("Not Now") { model.decideSaving(false) }.buttonStyle(LauncherButton())
                    Button("Save") { model.decideSaving(true) }.buttonStyle(LauncherButton(isPrimary: true))
                } else {
                    round("Type instead", "keyboard", action: startTyping)
                }
                micButton
            }
            if isUnderPointer || isConfirming || model.allowsEverything {
                TrustButton(isOn: model.allowsEverything, isAlways: model.settings.allowsEverything, allow: model.allowForNow, ask: model.askAgain).transition(.opacity)
            }
            if model.phase.isRunning { round("Stop (press \(model.settings.stopsWith.title))","stop.fill", size: 11) { model.stop() } }
            else if case .finished = model.phase, !isTyping { round("Close", "xmark", size: 12, action: dismiss) }
        }
        .fixedSize()
        .animation(.easeOut(duration: 0.18), value: isUnderPointer)
    }

    private func round(_ title: String, _ icon: String, size: CGFloat = 14, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .medium)).frame(width: 32, height: 32)
                .background(.primary.opacity(0.1), in: .circle).contentShape(.circle)
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private var micButton: some View {
        Button { isListening ? model.stopListening() : model.startListening() } label: {
            Group {
                if model.voice.state.isActive, !isListening { ProgressView().controlSize(.small) }
                else { Image(systemName: isListening ? "mic.fill" : "mic.slash.fill").font(.system(size: 14)) }
            }
            .foregroundStyle(isListening ? .white : Theme.faint)
            .frame(width: 32, height: 32)
            // Only says whether the microphone is on. What it hears is shown by the character and the edge.
            .background(.primary.opacity(isListening ? 0.24 : 0.1), in: .circle)
            .animation(.easeOut(duration: 0.2), value: isListening)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(isListening ? "Stop listening" : "Start listening")
        .accessibilityLabel(isListening ? "Stop listening" : "Start listening")
    }
}

private struct SendStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(isEnabled ? AnyShapeStyle(Theme.onFill) : AnyShapeStyle(.secondary))
            .frame(width: 32, height: 32)
            .background(isEnabled ? AnyShapeStyle(Theme.fill) : AnyShapeStyle(.primary.opacity(0.1)), in: .circle)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(.circle)
    }
}

/// Held for a second, it allows everything until the bar closes. One click takes that back. A click alone never allows anything.
private struct TrustButton: View {
    static let hold = 1.2
    var isOn: Bool
    /// Set in Settings, so only changed there.
    var isAlways: Bool
    var allow: () -> Void
    var ask: () -> Void
    @LocalState private var isHeld = false
    /// The press that switched it on must not switch it off again when it ends.
    @LocalState private var hasJustAllowed = false

    var body: some View {
        Image(systemName: isOn ? "lock.open.fill" : "checkmark.shield").font(.system(size: 14, weight: .medium))
            .foregroundStyle(isOn ? Theme.warning : .white)
            .frame(width: 32, height: 32)
            .background(.primary.opacity(0.1), in: .circle)
            .overlay {
                Circle().trim(from: 0, to: isHeld || isOn ? 1 : 0).stroke(Theme.warning, style: .init(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(1)
            }
            .scaleEffect(isHeld ? 0.94 : 1)
            .contentShape(.circle)
            .onLongPressGesture(minimumDuration: Self.hold) {
                guard !isOn else { return }
                hasJustAllowed = true
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                allow()
            } onPressingChanged: { pressed in
                if pressed { hasJustAllowed = false }
                if isOn, !pressed, !isAlways { if hasJustAllowed { hasJustAllowed = false } else { ask() } }
                withAnimation(pressed && !isOn ? .linear(duration: Self.hold) : .easeOut(duration: 0.2)) { isHeld = pressed && !isOn }
            }
            .help(isAlways ? "Allows everything. Change this in Settings, Control." : isOn ? "Allows everything until the bar closes. Click to be asked again." : "Hold to allow everything until the bar closes")
            .accessibilityElement().accessibilityLabel("Allow everything until the bar closes").accessibilityValue(isOn ? "On" : "Off").accessibilityAddTraits(.isButton)
            .accessibilityAction { if isOn { if !isAlways { ask() } } else { allow() } }
    }
}

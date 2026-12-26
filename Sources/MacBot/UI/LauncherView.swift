import SwiftUI

struct LauncherView: View {
    @Bindable var model: AppModel
    var dismiss: () -> Void
    var resized: (CGSize) -> Void
    @FocusState private var isFocused: Bool
    @LocalState private var isTyping = false

    var body: some View {
        content
            .frame(width: width)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
            .padding(14)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: \.size) { resized($0) }
            .onReceive(NotificationCenter.default.publisher(for: .focusLauncher)) { _ in isFocused = true }
            .onChange(of: isFocused) { _, value in if !value { isTyping = false } }
            .font(.ui(14))
            .tint(Theme.accent)
    }

    private var width: CGFloat {
        switch model.phase {
        case .working, .paused: 460
        default: 600
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle: idle
        case .working(let step): status(step, isActive: true)
        case .paused: status(isFocused ? "Waiting while you type" : "Paused while you work", isActive: false)
        case .confirming(let reason): confirm(reason)
        case .asking(let question): ask(question)
        case .finished(let text, let succeeded): finished(text, succeeded: succeeded)
        }
    }

    // MARK: States

    @ViewBuilder private var idle: some View {
        if let blocker = model.blocker {
            HStack(spacing: 14) {
                Mark()
                Text(blocker).font(.ui(16)).frame(maxWidth: .infinity, alignment: .leading)
                Button("Set Up") { dismiss(); model.showSettings() }.buttonStyle(LauncherButton(isPrimary: true))
            }
            .padding(.leading, 18).padding(.trailing, 12).frame(minHeight: 60)
        } else {
            HStack(spacing: 14) {
                Mark()
                entry(isListening ? "Say what you need" : "What should I do?", size: 18)
                micButton
                if hasDraft { sendButton }
            }
            .padding(.leading, 18).padding(.trailing, 12).padding(.vertical, 10).frame(minHeight: 60)
        }
    }

    private func status(_ step: String, isActive: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Mark(size: 20, isActive: isActive)
                Text(step).font(.ui(15, .medium)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    .contentTransition(.opacity).animation(.smooth(duration: 0.2), value: step)
                    .accessibilityAddTraits(.updatesFrequently)
                stopButton
            }
            .padding(.leading, 16).padding(.trailing, 10).frame(minHeight: 52)
            Divider().opacity(0.5).padding(.horizontal, 16)
            HStack(spacing: 10) {
                entry(isListening ? "Say it to change course" : "Add or change something", size: 14)
                micButton
                if hasDraft { sendButton }
            }
            .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 8)
        }
    }

    private func confirm(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Mark(size: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(reason)?").font(.ui(17, .semibold)).fixedSize(horizontal: false, vertical: true)
                    Text(model.hint ?? "MacBot always asks before this kind of step.").foregroundStyle(model.hint == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.accent))
                }
            }
            HStack(spacing: 8) {
                stopButton
                micButton
                Spacer()
                Button("Don’t Allow") { model.decide(false) }.buttonStyle(LauncherButton())
                Button("Allow") { model.decide(true) }.buttonStyle(LauncherButton(isPrimary: true))
            }
        }
        .padding(18)
    }

    private func ask(_ question: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Mark(size: 20)
                Text(question).font(.ui(16, .medium)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                stopButton
            }
            HStack(spacing: 10) {
                entry(isListening ? "Say your answer" : "Your answer", size: 16)
                micButton
                if hasDraft { sendButton }
            }
        }
        .padding(.leading, 18).padding(.trailing, 12).padding(.vertical, 14)
    }

    private func finished(_ text: String, succeeded: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: succeeded ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 17)).foregroundStyle(succeeded ? AnyShapeStyle(.green) : AnyShapeStyle(.orange))
                    .accessibilityLabel(succeeded ? "Done" : "Not finished")
                Text(text).font(.ui(15)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(18)
            Divider().opacity(0.5).padding(.horizontal, 18)
            HStack(spacing: 10) {
                entry("What next?", size: 16)
                micButton
                if hasDraft { sendButton }
            }
            .padding(.leading, 18).padding(.trailing, 12).padding(.vertical, 10)
        }
    }

    // MARK: Pieces

    private var isListening: Bool { model.voice.state == .on }
    private var hasDraft: Bool { !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Shows live words while someone speaks, and otherwise a field to type in.
    @ViewBuilder private func entry(_ prompt: String, size: CGFloat) -> some View {
        if !transcript.isEmpty, !isTyping, model.draft.isEmpty {
            Text("\(Text(settledWords).foregroundStyle(.secondary))\(Text(model.voice.words))")
                .font(.ui(size)).lineLimit(4).truncationMode(.head)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture { isTyping = true; isFocused = true }
                .accessibilityHint("Click to type instead")
        } else {
            switch model.voice.state {
            case .failed(let message) where model.draft.isEmpty && !isFocused:
                Text(message).font(.ui(14)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).onTapGesture { isFocused = true }
            case .downloading: field("Getting your language ready…", size: size)
            default: field(prompt, size: size)
            }
        }
    }

    /// Words from before the last pause stay visible, so it is clear MacBot still has them.
    private var settledWords: String {
        guard case .working = model.phase, !model.spoken.text.isEmpty else { return "" }
        return model.spoken.text + (model.voice.words.isEmpty ? "" : " ")
    }

    private var transcript: String { settledWords + model.voice.words }

    private var micButton: some View {
        Button { isListening ? model.stopListening() : model.startListening() } label: {
            Group {
                if isListening { Waveform(level: model.voice.level) }
                else if model.voice.state.isActive { ProgressView().controlSize(.small) }
                else { Image(systemName: "mic.fill").font(.system(size: 14)) }
            }
            .frame(width: 32, height: 32)
            .background(.primary.opacity(0.1), in: .circle)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(isListening ? "Stop listening" : "Start listening")
        .accessibilityLabel(isListening ? "Stop listening" : "Start listening")
    }

    private func field(_ prompt: String, size: CGFloat) -> some View {
        TextField(prompt, text: $model.draft, axis: .vertical)
            .textFieldStyle(.plain).font(.ui(size)).lineLimit(1...5)
            .focused($isFocused)
            .onSubmit(submit)
            .frame(maxWidth: .infinity)
    }

    private var sendButton: some View {
        Button("Send", systemImage: "arrow.up", action: submit)
            .labelStyle(.iconOnly)
            .buttonStyle(SendStyle())
            .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var stopButton: some View {
        Button { model.stop() } label: {
            HStack(spacing: 6) {
                Image(systemName: "stop.fill").font(.system(size: 10))
                Text("Stop")
            }
        }
        .buttonStyle(LauncherButton()).help("Stop (press Esc twice)")
    }

    private func submit() {
        model.submit()
        // Hand typing back so the app underneath receives MacBot's keystrokes.
        if model.phase.isRunning { (NSApp.windows.first { $0 is LauncherPanel } as? LauncherPanel)?.giveBackKeyboard() }
    }
}

private struct SendStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(isEnabled ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
            .frame(width: 32, height: 32)
            .background(isEnabled ? AnyShapeStyle(Theme.fill) : AnyShapeStyle(.primary.opacity(0.1)), in: .circle)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(.circle)
    }
}

/// Shows that MacBot hears the user. Bars move with the real microphone level.
private struct Waveform: View {
    let level: Float
    private static let shape: [CGFloat] = [0.45, 0.8, 1, 0.7, 0.4]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Self.shape.indices, id: \.self) { index in
                Capsule().fill(Theme.accent).frame(width: 2.5, height: 4 + 14 * CGFloat(level) * Self.shape[index])
            }
        }
        .animation(.linear(duration: 0.08), value: level)
    }
}

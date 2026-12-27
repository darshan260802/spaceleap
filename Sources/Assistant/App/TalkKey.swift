import AppKit
import AssistantCore

/// The key held to talk. macOS uses none of these on their own, but both ⌘ keys are part of shortcuts and ⌘-clicks.
enum TalkKeyChoice: String, Codable, CaseIterable, Identifiable {
    case rightCommand, command, rightOption, off
    var id: String { rawValue }

    var title: String {
        switch self {
        case .rightCommand: "Right ⌘"
        case .command: "Either ⌘"
        case .rightOption: "Right ⌥"
        case .off: "Off"
        }
    }

    fileprivate var codes: Set<UInt16> {
        switch self {
        case .rightCommand: [54]
        case .command: [54, 55]
        case .rightOption: [61]
        case .off: []
        }
    }

    fileprivate var flag: NSEvent.ModifierFlags { self == .rightOption ? .option : .command }

    /// The left ⌘ is held for many things, so it takes longer to be sure.
    fileprivate var patience: Duration { self == .command ? .milliseconds(320) : .milliseconds(180) }
}

/// Notices a key being held by itself, in any app. As soon as another key or the mouse joins in, it was a shortcut.
@MainActor final class TalkKey {
    var onEvent: (TalkKeyGate.Event) -> Void = { _ in }
    private var choice = TalkKeyChoice.off
    private var gate = TalkKeyGate()
    private var monitors: [Any] = []
    private var others: [Any] = []
    private var waiting: Task<Void, Never>?

    /// Also call this once Accessibility has been allowed. Before that macOS passes nothing on.
    func watch(_ choice: TalkKeyChoice) {
        stop()
        self.choice = choice
        guard choice != .off else { return }
        monitors = add(.flagsChanged) { [weak self] in self?.changed($0) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        report(gate.interrupted())
        letGo()
        gate = TalkKeyGate()
    }

    private func add(_ kinds: NSEvent.EventTypeMask, _ action: @escaping @MainActor (NSEvent) -> Void) -> [Any] {
        [NSEvent.addGlobalMonitorForEvents(matching: kinds) { event in MainActor.assumeIsolated { action(event) } },
         NSEvent.addLocalMonitorForEvents(matching: kinds) { event in MainActor.assumeIsolated { action(event) }; return event }].compactMap { $0 }
    }

    private func isOurs(_ event: NSEvent) -> Bool { event.cgEvent?.getIntegerValueField(.eventSourceUserData) == InputDriver.marker }

    private func changed(_ event: NSEvent) {
        guard !isOurs(event) else { return }
        let held = event.modifierFlags.intersection([.command, .option, .control, .shift, .function])
        if choice.codes.contains(event.keyCode), held == choice.flag, others.isEmpty {
            gate.pressed()
            // Other keys are watched only while this one is down.
            others = add([.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
                guard let self, !isOurs(event) else { return }
                report(gate.interrupted())
            }
            waiting = Task { [weak self, patience = choice.patience] in
                try? await Task.sleep(for: patience)
                guard !Task.isCancelled, let self else { return }
                report(gate.held())
            }
        } else if !held.contains(choice.flag) {
            report(gate.released())
            letGo()
        } else if held != choice.flag { report(gate.interrupted()) }
    }

    private func letGo() {
        waiting?.cancel()
        others.forEach(NSEvent.removeMonitor)
        others = []
    }

    private func report(_ event: TalkKeyGate.Event?) { if let event { onEvent(event) } }
}

import AppKit
import SwiftUI

/// Floats above other apps without taking them out of focus.
@MainActor final class LauncherPanel: NSPanel, NSWindowDelegate {
    private let model: AppModel
    private var host: NSHostingView<LauncherView>!
    private var isAtTop = false
    private static let gap: CGFloat = 28

    init(model: AppModel) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: 600, height: 60), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = false
        animationBehavior = .none
        delegate = self
        host = NSHostingView(rootView: LauncherView(
            model: model, dismiss: { [weak self] in self?.dismiss() }, takeKeyboard: { [weak self] in self?.makeKeyAndOrderFront(nil) },
            giveBackKeyboard: { [weak self] in self?.giveBackKeyboard() }, resized: { [weak self] in self?.place(size: $0) }
        ))
        host.sizingOptions = []
        contentView = host
    }

    override var canBecomeKey: Bool { true }

    var ownsKeyboard: Bool { isVisible && isKeyWindow }

    func toggle() {
        guard isVisible else { return summon() }
        if model.settings.voice.startsListening {
            if model.phase.isRunning { model.isListening ? model.stopListening() : model.startListening() }
            else { model.isListening ? dismiss() : model.startListening() }
        } else if isKeyWindow { model.phase.isRunning ? giveBackKeyboard() : dismiss() }
        else { summon() }
    }

    func summon() {
        if !model.phase.isRunning { isAtTop = false }
        model.launcherOpened()
        place(size: host.fittingSize)
        if model.settings.voice.startsListening, model.blocker == nil {
            // The user's own app keeps the keyboard. Clicking the text field takes it when wanted.
            orderFrontRegardless()
            model.startListening()
        } else {
            makeKeyAndOrderFront(nil)
            NotificationCenter.default.post(name: .focusLauncher, object: nil)
        }
    }

    func dismiss() {
        guard !model.phase.isRunning else { return giveBackKeyboard() }
        orderOut(nil)
        model.launcherClosed()
    }

    /// Keeps the bar visible but returns typing to the app underneath.
    func giveBackKeyboard() {
        guard isKeyWindow else { return }
        makeFirstResponder(nil)
        orderOut(nil)
        orderFrontRegardless()
    }

    func phaseChanged() {
        switch model.phase {
        case .working where !isVisible: orderFrontRegardless()
        case .confirming, .finished: orderFrontRegardless()
        case .asking where model.isListening: orderFrontRegardless()
        case .asking:
            makeKeyAndOrderFront(nil)
            NotificationCenter.default.post(name: .focusLauncher, object: nil)
        case .idle: if !model.isListening { orderOut(nil) }
        default: break
        }
    }

    /// Where the pill is, with a top-left origin, or nil while it is hidden.
    var screenRect: CGRect? {
        guard isVisible, let main = NSScreen.screens.first else { return nil }
        return CGRect(x: frame.minX, y: main.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    /// `point` uses the top-left origin that events use.
    func makeRoom(for point: CGPoint) {
        guard isVisible, let main = NSScreen.screens.first else { return }
        let flipped = CGPoint(x: point.x, y: main.frame.maxY - point.y)
        guard frame.insetBy(dx: -12, dy: -12).contains(flipped) else { return }
        isAtTop.toggle()
        place(size: frame.size)
    }

    private func place(size: CGSize) {
        guard let area = (isVisible ? screen : nil)?.visibleFrame ?? screenWithPointer.map(\.visibleFrame), size.width > 1 else { return }
        let y = isAtTop ? area.maxY - size.height - Self.gap : area.minY + Self.gap
        setFrame(NSRect(x: (area.midX - size.width / 2).rounded(), y: y.rounded(), width: size.width.rounded(.up), height: size.height.rounded(.up)), display: true)
    }

    private var screenWithPointer: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { model.isOnScreen = occlusionState.contains(.visible) }

    func windowDidBecomeKey(_ notification: Notification) { model.launcherHasKeyboard(true) }

    func windowDidResignKey(_ notification: Notification) {
        model.launcherHasKeyboard(false)
        if case .idle = model.phase, isVisible, model.draft.isEmpty, !model.isListening { dismiss() }
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }
}

extension Notification.Name {
    static let focusLauncher = Notification.Name("app.spaceleap.focusLauncher")
}

import AppKit
import SwiftUI

/// Floats above other apps without taking them out of focus.
@MainActor final class LauncherPanel: NSPanel, NSWindowDelegate {
    private let model: AppModel
    private var host: NSHostingView<LauncherView>!
    /// The one bar there is, for finding out where its character sits.
    static weak var shared: LauncherPanel?
    /// Out of the way of something it covers.
    private var isAside = false
    private static let gap: CGFloat = 28

    init(model: AppModel) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: 600, height: 60), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        Self.shared = self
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
            giveBackKeyboard: { [weak self] in self?.giveBackKeyboard() }, resized: { [weak self] in self?.place(size: $0) },
            move: { [weak self] in self?.move(by: $0) }, dropped: { [weak self] in self?.dropped() }, putBack: { [weak self] in self?.putBack() }
        ))
        host.sizingOptions = []
        contentView = host
    }

    override var canBecomeKey: Bool { true }

    var ownsKeyboard: Bool { isVisible && isKeyWindow }

    func toggle() {
        guard isVisible else { return summon() }
        if model.settings.voice.opening == .waitsForKey { model.isListening ? model.stopListening() : model.phase.isRunning ? model.startListening() : dismiss() }
        else if model.settings.voice.startsListening {
            if model.phase.isRunning { model.isListening ? model.stopListening() : model.startListening() }
            else { model.isListening ? dismiss() : model.startListening() }
        } else if isKeyWindow { model.phase.isRunning ? giveBackKeyboard() : dismiss() }
        else { summon() }
    }

    func summon() {
        if !model.phase.isRunning { isAside = false }
        model.launcherOpened()
        place(size: host.fittingSize)
        if model.settings.voice.startsListening, model.blocker == nil {
            // The user's own app keeps the keyboard. Clicking the text field takes it when wanted.
            orderFrontRegardless()
            if !model.settings.voice.pushToTalk { model.startListening() }
        } else {
            makeKeyAndOrderFront(nil)
            NotificationCenter.default.post(name: .focusLauncher, object: nil)
        }
    }

    /// Shows the bar and leaves the microphone and the keyboard alone. Returns whether it was hidden.
    func showQuietly() -> Bool {
        guard !isVisible else { return false }
        if !model.phase.isRunning { isAside = false }
        model.launcherOpened()
        place(size: host.fittingSize)
        orderFrontRegardless()
        return true
    }

    func dismiss() {
        guard !model.phase.isRunning else { return giveBackKeyboard() }
        orderOut(nil)
        model.barClosed()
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
        // Yes or no has buttons, so the keyboard stays where it is.
        case .asking where model.isListening || model.asksToSave: orderFrontRegardless()
        case .asking:
            makeKeyAndOrderFront(nil)
            NotificationCenter.default.post(name: .focusLauncher, object: nil)
        case .idle:
            guard !model.isListening else { break }
            orderOut(nil)
            model.barClosed()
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
        isAside.toggle()
        place(size: frame.size)
    }

    private func place(size: CGSize) {
        guard let area = (isVisible ? screen : nil)?.visibleFrame ?? screenWithPointer.map(\.visibleFrame), size.width > 1 else { return }
        let low = area.minY + Self.gap, high = area.maxY - size.height - Self.gap
        var x = area.midX - size.width / 2, y = isAside ? high : low
        if let chosen = model.settings.barPlace {
            x = area.minX + chosen.x * area.width - size.width / 2
            // It grows toward the middle of the screen, so a long answer never pushes it over the edge.
            let middle = area.minY + chosen.y * area.height, isLow = chosen.y < 0.5
            y = isAside ? (isLow ? high : low) : isLow ? middle - Self.usualHeight / 2 : middle + Self.usualHeight / 2 - size.height
            x = min(max(x, area.minX), area.maxX - size.width)
            y = min(max(y, area.minY), area.maxY - size.height)
        }
        setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: size.width.rounded(.up), height: size.height.rounded(.up)), display: true)
    }

    // MARK: Moving

    /// The bar with one line in it, and the margin around it.
    private static let usualHeight: CGFloat = 90

    private func move(by step: CGVector) { setFrameOrigin(NSPoint(x: frame.minX + step.dx, y: frame.minY + step.dy)) }

    private func dropped() {
        // It may have been taken to another screen.
        let middle = NSPoint(x: frame.midX, y: frame.midY)
        guard let area = (NSScreen.screens.first { $0.frame.contains(middle) } ?? screen)?.visibleFrame else { return }
        let isLow = middle.y < area.midY, line = isLow ? frame.minY + Self.usualHeight / 2 : frame.maxY - Self.usualHeight / 2
        isAside = false
        model.settings.barPlace = CGPoint(x: min(1, max(0, (middle.x - area.minX) / area.width)), y: min(1, max(0, (line - area.minY) / area.height)))
        place(size: frame.size)
    }

    private func putBack() {
        isAside = false
        model.settings.barPlace = nil
        place(size: frame.size)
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

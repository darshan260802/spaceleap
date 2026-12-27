import AppKit
import SwiftUI

/// A handle that shows only under the pointer. Holding it frees the bar, so it is never moved by accident.
struct MoveHandle: View {
    static let hold = 3.0

    var isShown: Bool
    /// True from the moment the bar can be moved until it is let go.
    @Binding var isFree: Bool
    var move: (CGVector) -> Void
    var drop: () -> Void
    var reset: () -> Void
    @LocalState private var isHeld = false

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(isHeld || isFree ? 0.3 : 0.45))
            // Fills while it is held, so it is clear that something is about to happen.
            Capsule().fill(Theme.accent).frame(width: isHeld || isFree ? 38 : 0)
        }
        .frame(width: 38, height: 4)
        .frame(width: 84, height: 15)
        .overlay {
            Grip(delay: Self.hold, onHold: { held in withAnimation(held ? .linear(duration: Self.hold) : .easeOut(duration: 0.15)) { isHeld = held } },
                 onFree: {
                     isFree = true
                     NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                 }, onMove: move, onDrop: {
                     isFree = false
                     drop()
                 }, onReset: reset)
        }
        .opacity(isShown || isHeld || isFree ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: isShown)
        .help("Hold for \(Int(Self.hold)) seconds, then drag. Double-click to put the bar back.")
        .accessibilityHidden(true)
    }
}

/// Follows the mouse in screen coordinates, since the window moves along with it.
private struct Grip: NSViewRepresentable {
    var delay: Double
    var onHold: (Bool) -> Void
    var onFree: () -> Void
    var onMove: (CGVector) -> Void
    var onDrop: () -> Void
    var onReset: () -> Void

    func makeNSView(context: Context) -> GripView { GripView() }
    func updateNSView(_ view: GripView, context: Context) { view.grip = self }

    final class GripView: NSView {
        var grip: Grip?
        private var waiting: Task<Void, Never>?
        private var isFree = false
        private var last = NSPoint.zero

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) {
            guard event.clickCount < 2 else { grip?.onReset(); return }
            last = NSEvent.mouseLocation
            grip?.onHold(true)
            waiting = Task { [weak self] in
                try? await Task.sleep(for: .seconds(self?.grip?.delay ?? 0))
                guard !Task.isCancelled, let self else { return }
                isFree = true
                last = NSEvent.mouseLocation
                grip?.onFree()
                NSCursor.closedHand.set()
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard isFree else { return }
            let now = NSEvent.mouseLocation
            grip?.onMove(CGVector(dx: now.x - last.x, dy: now.y - last.y))
            last = now
        }

        override func mouseUp(with event: NSEvent) {
            waiting?.cancel()
            grip?.onHold(false)
            if isFree { grip?.onDrop() }
            isFree = false
            NSCursor.openHand.set()
        }
    }
}

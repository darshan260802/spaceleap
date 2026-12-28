import AppKit

/// Spaceleap's own pointer: a small orange arrow with a moon in tow. It shows where Spaceleap is working while the user keeps theirs.
@MainActor final class OwnCursor {
    private var panel: NSPanel?
    private let art = CursorArt()
    private var place: CGPoint?
    private var fading: Task<Void, Never>?
    private static let size = CGSize(width: 46, height: 46)

    /// Glides to a point, given with a top-left origin. Returns when it is there.
    func move(to end: CGPoint, duration: Double) async {
        fading?.cancel()
        let panel = panel ?? make()
        let start = panel.isVisible ? place ?? end : CGEvent(source: nil)?.location ?? end
        show(at: start)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        let way = CGVector(dx: end.x - start.x, dy: end.y - start.y), length = hypot(way.dx, way.dy)
        if duration > 0, length > 4 {
            // A slight bend, the way a hand moves. By the clock, so a busy moment makes it skip ahead instead of taking longer.
            let bend = min(46, length * 0.1), began = ContinuousClock.now
            while !Task.isCancelled {
                let t = min(1, (ContinuousClock.now - began) / .seconds(duration)), eased = 1 - pow(1 - t, 3), lift = sin(eased * .pi) * bend
                show(at: CGPoint(x: start.x + way.dx * eased + way.dy / length * lift, y: start.y + way.dy * eased - way.dx / length * lift))
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
        show(at: end)
        fadeSoon()
    }

    func press() { art.press() }

    /// Nil while it isn't shown.
    var spot: CGPoint? { panel?.isVisible == true ? place : nil }

    func hide() {
        fading?.cancel()
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 }) { [weak panel] in
            MainActor.assumeIsolated { if panel?.alphaValue == 0 { panel?.orderOut(nil) } }
        }
    }

    private func fadeSoon() {
        fading = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.hide() }
        }
    }

    private func show(at point: CGPoint) {
        place = point
        guard let panel, let main = NSScreen.screens.first else { return }
        // One point off the tip, so nothing that asks what is at the tip ever finds this window.
        panel.setFrameOrigin(NSPoint(x: point.x + 1, y: main.frame.maxY - point.y - 1 - Self.size.height))
    }

    private func make() -> NSPanel {
        let new = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        new.level = .screenSaver
        new.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        new.isOpaque = false
        new.backgroundColor = .clear
        new.hasShadow = false
        new.ignoresMouseEvents = true
        new.hidesOnDeactivate = false
        new.setAccessibilityElement(false)
        art.frame = NSRect(origin: .zero, size: Self.size)
        new.contentView = art
        panel = new
        return new
    }
}

/// Drawn once in layers. Core Animation moves the moon and the ripple, so it costs the app nothing while it is up.
private final class CursorArt: NSView {
    /// AppKit decides which way up a view's own layer is, so everything sits in one that is ours, with the tip at the top left.
    private let stage = CALayer()
    private let ripple = CAShapeLayer(), arrow = CAShapeLayer(), shine = CAGradientLayer(), moon = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)

        let shape = CGMutablePath()
        shape.addLines(between: [CGPoint(x: 1.5, y: 1.5), CGPoint(x: 23, y: 10.5), CGPoint(x: 13.4, y: 14), CGPoint(x: 9.6, y: 23.4)])
        shape.closeSubpath()
        arrow.path = shape
        arrow.lineJoin = .round
        arrow.lineWidth = 3
        arrow.strokeColor = CGColor(red: 0.09, green: 0.03, blue: 0.01, alpha: 1)
        arrow.fillColor = arrow.strokeColor
        arrow.shadowOpacity = 0.35
        arrow.shadowRadius = 2.5
        arrow.shadowOffset = CGSize(width: 0, height: 1.5)
        shine.frame = CGRect(x: 0, y: 0, width: 26, height: 26)
        shine.colors = [CGColor(red: 1, green: 0.8, blue: 0.7, alpha: 1), CGColor(red: 0.95, green: 0.33, blue: 0.12, alpha: 1)]
        shine.startPoint = .zero
        shine.endPoint = CGPoint(x: 0.8, y: 0.8)
        let mask = CAShapeLayer()
        mask.path = shape
        shine.mask = mask

        moon.path = CGPath(ellipseIn: CGRect(x: -3, y: -3, width: 6, height: 6), transform: nil)
        moon.fillColor = CGColor(gray: 0.95, alpha: 1)
        moon.strokeColor = CGColor(gray: 0.1, alpha: 0.6)
        moon.lineWidth = 0.75
        moon.position = CGPoint(x: 27, y: 27)
        ripple.path = CGPath(ellipseIn: CGRect(x: -9, y: -9, width: 18, height: 18), transform: nil)
        ripple.position = CGPoint(x: 4, y: 4)
        ripple.fillColor = nil
        ripple.strokeColor = CGColor(red: 0.98, green: 0.41, blue: 0.18, alpha: 1)
        ripple.lineWidth = 2
        ripple.opacity = 0
        stage.isGeometryFlipped = true
        stage.frame = CGRect(x: 0, y: 0, width: 46, height: 46)
        for part in [ripple, arrow, shine, moon] as [CALayer] { stage.addSublayer(part) }
        layer?.addSublayer(stage)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let orbit = CAKeyframeAnimation(keyPath: "position")
        orbit.path = CGPath(ellipseIn: CGRect(x: 19, y: 20, width: 17, height: 13), transform: nil)
        orbit.duration = 2.4
        orbit.calculationMode = .paced
        orbit.repeatCount = .infinity
        moon.add(orbit, forKey: "orbit")
    }

    func press() {
        let grow = CABasicAnimation(keyPath: "transform.scale"), fade = CABasicAnimation(keyPath: "opacity"), both = CAAnimationGroup()
        grow.fromValue = 0.25
        grow.toValue = 1.3
        fade.fromValue = 0.95
        fade.toValue = 0
        both.animations = [grow, fade]
        both.duration = 0.32
        both.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ripple.add(both, forKey: "press")
    }
}

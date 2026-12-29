import AppKit
import AssistantCore

/// Spaceleap's own pointer: a small orange arrow with a moon in tow. It shows where Spaceleap is working while the user keeps theirs.
@MainActor final class OwnCursor {
    private var panel: NSPanel?
    private let art = CursorArt()
    private var place: CGPoint?
    private var fading: Task<Void, Never>?
    private let trail = TrailSheet()
    /// Everything is allowed without asking, which turns the stars of the trail gold, like the moon.
    var isTrusted: () -> Bool { get { trail.isGold } set { trail.isGold = newValue } }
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
        trail.clear()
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
        if let panel { trail.follow(point, under: panel) }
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

/// Draws the trail on a clear sheet of its own, which is only there while there is something to see.
@MainActor private final class TrailSheet {
    var isGold: () -> Bool = { false }
    private var trail = Trail()
    private var panel: NSPanel?
    private var drawing: Task<Void, Never>?
    private let stage = CALayer(), ribbon = CAShapeLayer(), stars = CAShapeLayer()
    /// From the tip into the arrow, so the ribbon comes out from behind it.
    private static let inset = 7.0
    private static let white = CGColor(gray: 1, alpha: 1)
    /// The gold of the moon in Face.swift.
    private static let gold = CGColor(red: 1, green: 0.79, blue: 0.32, alpha: 1)

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func follow(_ tip: CGPoint, under pointer: NSPanel) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        trail.add(CGPoint(x: tip.x + Self.inset, y: tip.y + Self.inset), at: now)
        guard drawing == nil else { return }
        drawing = Task { [weak self, weak pointer] in
            while !Task.isCancelled, let self, let pointer, !trail.isGone(at: now) {
                draw(under: pointer)
                try? await Task.sleep(for: .milliseconds(12))
            }
            guard !Task.isCancelled else { return }
            self?.clear()
        }
    }

    func clear() {
        drawing?.cancel()
        drawing = nil
        trail.clear()
        panel?.orderOut(nil)
        (ribbon.path, ribbon.shadowPath, stars.path) = (nil, nil, nil)
    }

    private func draw(under pointer: NSPanel) {
        guard let main = NSScreen.screens.first, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: pointer.frame.minX, y: pointer.frame.maxY - 2)) }) ?? pointer.screen else { return }
        let panel = panel ?? make()
        if panel.frame != screen.frame { panel.setFrame(screen.frame, display: false) }
        let time = now, dots = CGMutablePath()
        // The paths have a top-left origin on the main screen, and so has the stage on this one.
        var shift = CGAffineTransform(translationX: -screen.frame.minX, y: screen.frame.maxY - main.frame.maxY)
        for star in trail.stars(at: time) {
            // They fade by getting smaller, so all of them fit in one shape.
            let radius = star.radius * star.opacity.squareRoot()
            dots.addEllipse(in: CGRect(x: star.center.x - radius, y: star.center.y - radius, width: radius * 2, height: radius * 2))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.frame = CGRect(origin: .zero, size: screen.frame.size)
        stage.opacity = Float(trail.opacity(at: time))
        // Only the blurred shape has an edge that can be seen. The narrow one inside it makes the middle fully black.
        ribbon.path = trail.outline(at: time, width: Trail.width * 0.45).copy(using: &shift)
        ribbon.shadowPath = trail.outline(at: time).copy(using: &shift)
        stars.path = dots.copy(using: &shift)
        stars.fillColor = isGold() ? Self.gold : Self.white
        CATransaction.commit()
        if !panel.isVisible { panel.order(.below, relativeTo: pointer.windowNumber) }
    }

    private func make() -> NSPanel {
        let new = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        new.level = .screenSaver
        new.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        new.isOpaque = false
        new.backgroundColor = .clear
        new.hasShadow = false
        new.ignoresMouseEvents = true
        new.hidesOnDeactivate = false
        new.setAccessibilityElement(false)
        let view = NSView()
        view.wantsLayer = true
        view.setAccessibilityElement(false)
        new.contentView = view
        stage.isGeometryFlipped = true
        ribbon.fillColor = CGColor(gray: 0, alpha: 0.9)
        ribbon.shadowColor = CGColor(gray: 0, alpha: 1)
        ribbon.shadowOpacity = 0.92
        ribbon.shadowRadius = 2.2
        ribbon.shadowOffset = .zero
        for part in [ribbon, stars] { stage.addSublayer(part) }
        view.layer?.addSublayer(stage)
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

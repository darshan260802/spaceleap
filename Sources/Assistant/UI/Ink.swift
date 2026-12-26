import AppKit
import AssistantCore
import SwiftUI

/// One drawing, placed in global points with a top-left origin.
struct InkRequest: Sendable {
    enum Shape: Sendable { case point, circle, box, line([CGPoint], isArrow: Bool) }
    var shape: Shape
    var rect: CGRect
    var label: String
    /// The control it belongs to, when known. The drawing then follows it.
    var node: AXNode?
    var processID: pid_t
}

/// Keeps drawings attached to what they point at, and takes them away once they have done their job.
@MainActor @Observable final class Ink {
    struct Item: Identifiable {
        let id = UUID()
        var request: InkRequest
        /// Chosen once and then moved along with the target, so labels don't jump about.
        var layout: MarkLayout
        let born = Date()
        var leaving: Date?
        var isHidden = false
    }

    private(set) var items: [Item] = []
    /// The pill, so labels don't land on it.
    @ObservationIgnored var obstacle: () -> CGRect? = { nil }
    @ObservationIgnored private var panels: [InkPanel] = []
    @ObservationIgnored private var tracking: Task<Void, Never>?

    func add(_ request: InkRequest) {
        if items.count >= 12 { items.removeFirst() }
        items.append(Item(request: request, layout: place(request)))
        showPanels()
        guard tracking == nil else { return }
        tracking = Task { [weak self] in
            while !Task.isCancelled, await self?.follow() == true { try? await Task.sleep(for: .milliseconds(90)) }
            self?.finish()
        }
    }

    private func place(_ request: InkRequest) -> MarkLayout {
        let others = (items.flatMap { [$0.request.rect, $0.layout.label] } + [obstacle()].compactMap { $0 }).map { $0.insetBy(dx: -8, dy: -8) }
        return InkArtist.layout(request, in: Self.area(around: request.rect), avoiding: others)
    }

    /// The screen a rectangle is on, in global points with a top-left origin.
    private static func area(around rect: CGRect) -> CGRect {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let all = NSScreen.screens.map { CGRect(x: $0.frame.minX, y: top - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
        return all.first { $0.contains(CGPoint(x: rect.midX, y: rect.midY)) } ?? all.first ?? rect
    }

    func clear() { for index in items.indices where items[index].leaving == nil { items[index].leaving = .now } }

    private func finish() {
        tracking = nil
        panels.forEach { $0.orderOut(nil) }
    }

    private func showPanels() {
        let screens = NSScreen.screens
        if panels.map(\.area) != screens.map(\.frame) {
            panels.forEach { $0.orderOut(nil) }
            panels = screens.map { InkPanel(ink: self, screen: $0) }
        }
        panels.forEach { $0.orderFrontRegardless() }
    }

    /// Returns false once nothing is left.
    private func follow() async -> Bool {
        let nodes = items.compactMap { item in item.request.node.map { (item.id, $0) } }
        let frames = await Task.detached { Dictionary(nodes.compactMap { id, node in AccessibilityReader.frame(of: node).map { (id, $0) } }, uniquingKeysWith: { first, _ in first }) }.value

        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, own = ProcessInfo.processInfo.processIdentifier
        let isPressed = NSEvent.pressedMouseButtons & 1 == 1
        let pointer = CGPoint(x: NSEvent.mouseLocation.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - NSEvent.mouseLocation.y)
        for index in items.indices {
            let request = items[index].request
            var isGone = Date.now.timeIntervalSince(items[index].born) > (request.node == nil ? 20 : 45)
            if request.node != nil {
                if let frame = frames[items[index].id] {
                    // Scrolled out of view, browsers report a sliver.
                    let isOut = frame.width < 4 || frame.height < 4
                    items[index].isHidden = isOut || (front != request.processID && front != own)
                    if !isOut, frame != request.rect {
                        items[index].request.rect = frame
                        items[index].layout = items[index].layout.moved(x: frame.midX - request.rect.midX, y: frame.midY - request.rect.midY)
                        if !Self.area(around: frame).contains(items[index].layout.label) { items[index].layout = place(items[index].request) }
                    }
                } else { isGone = true }
            } else { items[index].isHidden = front != request.processID && front != own }
            // Pressing what was pointed at is the answer to "this one".
            if isPressed, !items[index].isHidden, request.rect.insetBy(dx: -4, dy: -4).contains(pointer) { isGone = true }
            if isGone, items[index].leaving == nil { items[index].leaving = .now }
        }
        items.removeAll { $0.leaving.map { Date.now.timeIntervalSince($0) > 0.25 } ?? false }
        return !items.isEmpty
    }
}

/// A clear sheet over one screen. Clicks go straight through it, and other apps and assistive tools don't see it.
private final class InkPanel: NSPanel {
    let area: CGRect

    init(ink: Ink, screen: NSScreen) {
        area = screen.frame
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        let top = (NSScreen.screens.first?.frame.maxY ?? 0) - screen.frame.maxY
        contentView = NSHostingView(rootView: InkView(ink: ink, area: CGRect(x: screen.frame.minX, y: top, width: screen.frame.width, height: screen.frame.height)))
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? { nil }
    override func accessibilityChildren() -> [Any]? { nil }
}

struct InkView: View {
    let ink: Ink
    /// This screen in global points, top-left origin.
    let area: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(ink.items) { item in
                if !item.isHidden, item.request.rect.intersects(area) {
                    InkMark(item: item, area: area)
                }
            }
        }
        .frame(width: area.width, height: area.height)
        .accessibilityHidden(true)
    }
}

private struct InkMark: View {
    let item: Ink.Item
    let area: CGRect
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Only the part of the screen it needs is redrawn.
        let room = item.request.rect.union(item.layout.label).insetBy(dx: -60, dy: -60).intersection(area)
        TimelineView(.animation(minimumInterval: 1 / 60)) { context in
            Canvas { canvas, _ in
                canvas.translateBy(x: -room.minX, y: -room.minY)
                let age = reduceMotion ? 10 : context.date.timeIntervalSince(item.born)
                if let leaving = item.leaving { canvas.opacity = max(0, 1 - context.date.timeIntervalSince(leaving) / 0.22) }
                InkArtist.draw(item.request, item.layout, age: age, moves: !reduceMotion, in: canvas)
            }
        }
        .frame(width: room.width, height: room.height)
        .offset(x: room.minX - area.minX, y: room.minY - area.minY)
    }
}

enum InkArtist {
    private static let gold = Color(red: 1, green: 0.78, blue: 0.28), night = Color(white: 0.06)

    /// What is actually outlined, with room around the control.
    private static func outline(_ request: InkRequest) -> CGRect {
        switch request.shape {
        case .circle: request.rect.insetBy(dx: -11, dy: -9)
        case .box: request.rect.insetBy(dx: -6, dy: -6)
        case .line(let points, _): points.last.map { CGRect(x: $0.x - 10, y: $0.y - 10, width: 20, height: 20) } ?? request.rect
        case .point: request.rect
        }
    }

    static func layout(_ request: InkRequest, in area: CGRect, avoiding obstacles: [CGRect]) -> MarkLayout {
        var size = CGSize(width: 24, height: 24)
        if !request.label.isEmpty {
            let font = NSFont(name: "Figtree", size: 17) ?? .systemFont(ofSize: 17)
            let words = NSAttributedString(string: request.label, attributes: [.font: font]).boundingRect(with: CGSize(width: 250, height: 200), options: .usesLineFragmentOrigin)
            // The label is drawn in a heavier weight than is measured here.
            size = CGSize(width: ceil(words.width * 1.07) + 30, height: ceil(words.height) + 16)
        }
        let reach = if case .point = request.shape { MarkLayout.arrowReach } else { MarkLayout.besideReach }
        return MarkLayout.place(label: size, at: outline(request).intersection(area), in: area, reach: reach, avoiding: obstacles)
    }

    static func draw(_ request: InkRequest, _ layout: MarkLayout, age: Double, moves: Bool, in canvas: GraphicsContext) {
        let grown = 1 - pow(1 - min(1, age / 0.45), 3)
        switch request.shape {
        case .line(let points, let isArrow):
            var path = smooth(points)
            if isArrow, points.count == 2 { path = curve(from: points[0], to: points[1], bend: 0.12) }
            stroke(path, grown, canvas)
            if isArrow, grown > 0.9, let end = points.last { head(at: end, from: tail(of: path) ?? points[0], canvas) }
        case .circle: stroke(loop(outline(request)), grown, canvas)
        case .box:
            let target = outline(request), shape = Path(roundedRect: target, cornerRadius: min(12, target.height / 3), style: .continuous)
            canvas.fill(shape, with: .color(gold.opacity(0.13 * grown)))
            stroke(shape, grown, canvas)
        case .point:
            // A gentle nudge toward the target, so the eye finds it.
            let nudge = moves && age > 0.6 ? sin((age - 0.6) * 4.5) * 3.5 : 0
            let length = max(hypot(layout.end.x - layout.start.x, layout.end.y - layout.start.y), 1)
            var arrow = canvas
            arrow.translateBy(x: (layout.end.x - layout.start.x) / length * nudge, y: (layout.end.y - layout.start.y) / length * nudge)
            var path = Path()
            path.move(to: layout.start)
            path.addQuadCurve(to: layout.end, control: layout.bend)
            stroke(path, grown, arrow)
            if grown > 0.85 { head(at: layout.end, from: layout.bend, arrow) }
        }
        if !request.label.isEmpty { label(canvas.resolve(Text(request.label).font(.ui(17, .semibold)).foregroundStyle(.white)), layout.label, age, canvas) }
    }

    /// Gold with a dark edge, which stays visible on white pages and dark ones alike.
    private static func stroke(_ path: Path, _ grown: Double, _ canvas: GraphicsContext) {
        let part = path.trimmedPath(from: 0, to: grown)
        canvas.stroke(part, with: .color(night.opacity(0.7)), style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
        canvas.stroke(part, with: .color(gold), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
    }

    private static func head(at end: CGPoint, from: CGPoint, _ canvas: GraphicsContext) {
        let angle = atan2(end.y - from.y, end.x - from.x)
        var path = Path()
        path.move(to: CGPoint(x: end.x - 20 * cos(angle - 0.5), y: end.y - 20 * sin(angle - 0.5)))
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: end.x - 20 * cos(angle + 0.5), y: end.y - 20 * sin(angle + 0.5)))
        stroke(path, 1, canvas)
    }

    private static func label(_ text: GraphicsContext.ResolvedText, _ rect: CGRect, _ age: Double, _ canvas: GraphicsContext) {
        let shown = min(1, max(0, (age - 0.12) / 0.22))
        guard shown > 0 else { return }
        var canvas = canvas
        canvas.opacity *= shown
        canvas.translateBy(x: 0, y: (1 - shown) * 6)
        let shape = Path(roundedRect: rect, cornerRadius: min(16, rect.height / 2), style: .continuous)
        var shadow = canvas
        shadow.addFilter(.shadow(color: .black.opacity(0.4), radius: 8, y: 3))
        shadow.fill(shape, with: .color(night.opacity(0.94)))
        canvas.stroke(shape, with: .color(gold.opacity(0.75)), lineWidth: 1.2)
        let size = text.measure(in: CGSize(width: rect.width - 16, height: rect.height))
        canvas.draw(text, in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
    }

    /// Once round and a little further, as a hand would draw it.
    private static func loop(_ rect: CGRect) -> Path {
        var path = Path()
        for step in 0...72 {
            let turn = -2.2 + Double(step) / 72 * 2 * .pi * 1.09, drift = 1 + 0.035 * Double(step) / 72
            let point = CGPoint(x: rect.midX + cos(turn) * rect.width / 2 * drift, y: rect.midY + sin(turn) * rect.height / 2 * drift)
            step == 0 ? path.move(to: point) : path.addLine(to: point)
        }
        return path
    }

    private static func curve(from: CGPoint, to: CGPoint, bend: CGFloat) -> Path {
        var path = Path()
        path.move(to: from)
        path.addQuadCurve(to: to, control: CGPoint(x: (from.x + to.x) / 2 + (to.y - from.y) * bend, y: (from.y + to.y) / 2 - (to.x - from.x) * bend))
        return path
    }

    private static func smooth(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first, let last = points.last else { return path }
        path.move(to: first)
        for (point, next) in zip(points.dropFirst(), points.dropFirst(2)) {
            path.addQuadCurve(to: CGPoint(x: (point.x + next.x) / 2, y: (point.y + next.y) / 2), control: point)
        }
        path.addLine(to: last)
        return path
    }

    private static func tail(of path: Path) -> CGPoint? { path.trimmedPath(from: 0, to: 0.9).currentPoint }
}

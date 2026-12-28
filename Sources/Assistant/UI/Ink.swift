import AppKit
import AssistantCore
import SwiftUI

/// One drawing, placed in global points with a top-left origin.
struct InkRequest: Sendable {
    enum Shape: Sendable {
        case point, circle, box, line([CGPoint], isArrow: Bool), grid(columns: Int, rows: Int)
        /// `cell` is the square it is written in, such as "g1.5".
        case text(size: CGFloat, cell: String?)
        /// A whole drawing, on a card or straight on the screen.
        case sketch(Artwork)
    }
    var shape: Shape
    var rect: CGRect
    var label: String
    /// The control it belongs to, when known. The drawing then follows it.
    var node: AXNode?
    var processID: pid_t
    /// Stays until it is cleared, instead of fading after a while.
    var lasts = false
}

/// Keeps drawings attached to what they point at, and takes them away once they have done their job.
@MainActor @Observable final class Ink {
    struct Item: Identifiable {
        let id = UUID()
        /// "g1" or "d1", the name the model knows it by.
        var name: String
        var request: InkRequest
        /// Chosen once and then moved along with the target, so labels don't jump about.
        var layout: MarkLayout
        /// Where its control was when last looked at.
        var anchor: CGRect = .zero
        let born = Date()
        var leaving: Date?
        var isHidden = false
        /// Fully drawn, so it needn't be redrawn.
        var isSettled = false
    }

    private(set) var items: [Item] = []
    /// The pill, so labels don't land on it.
    @ObservationIgnored var obstacle: () -> CGRect? = { nil }
    /// While a task runs or waits for the user, nothing fades.
    @ObservationIgnored var isBusy: () -> Bool = { false }
    @ObservationIgnored private var aside: Task<Void, Never>?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var panels: [InkPanel] = []
    @ObservationIgnored private var tracking: Task<Void, Never>?

    func add(_ request: InkRequest) {
        // A new drawing takes the old one's place. Asked for an addition, the model draws both again.
        if case .sketch = request.shape {
            for index in items.indices where items[index].leaving == nil { if case .sketch = items[index].request.shape { items[index].leaving = .now } }
        }
        if items.count(where: { !$0.request.lasts }) >= 60, let oldest = items.firstIndex(where: { !$0.request.lasts }) { items.remove(at: oldest) }
        guard items.count < 200 else { return }
        items.append(Item(name: name(for: request), request: request, layout: place(request), anchor: request.node.flatMap(AccessibilityReader.frame) ?? request.rect))
        showPanels()
        guard tracking == nil else { return }
        tracking = Task { [weak self] in
            while !Task.isCancelled, await self?.follow() == true { try? await Task.sleep(for: .milliseconds(90)) }
            self?.finish()
        }
    }

    /// The lowest free number, so the first grid is always g1.
    private func name(for request: InkRequest) -> String {
        let letter = switch request.shape { case .grid: "g"; case .sketch: "s"; default: "d" }
        let used = Set(items.filter { $0.leaving == nil }.map(\.name))
        return (1...).lazy.map { "\(letter)\($0)" }.first { !used.contains($0) }!
    }

    var hasLasting: Bool { items.contains { $0.request.lasts && $0.leaving == nil } }

    /// What is up now, for the model, which can't see it.
    var drawings: [Drawing] {
        let shown = items.filter { $0.leaving == nil }
        return shown.compactMap { item in
            let request = item.request
            switch request.shape {
            case .text(_, let cell?) where cell.hasPrefix("g"): return nil
            case .grid(let columns, let rows):
                var cells: [Int: String] = [:]
                for other in shown {
                    if case .text(_, let cell?) = other.request.shape, let dot = cell.firstIndex(of: "."), cell[..<dot] == item.name, let number = Int(cell[cell.index(after: dot)...]) { cells[number] = other.request.label }
                }
                return Drawing(id: item.name, kind: "grid", rect: request.rect, columns: columns, rows: rows, cells: cells, lasts: true)
            case .sketch(let picture):
                return Drawing(id: item.name, kind: "picture", rect: request.rect, lasts: true, source: picture.source)
            default:
                let kind = switch request.shape { case .point: "arrow to"; case .circle: "circle"; case .box: "box"; case .text: "text"; case .line(_, let isArrow): isArrow ? "arrow" : "line"; case .grid: "grid"; case .sketch: "picture" }
                return Drawing(id: item.name, kind: kind, rect: request.rect, label: request.label, lasts: request.lasts)
            }
        }
    }

    /// Takes one drawing away, or empties a square. A grid goes with everything in it.
    func erase(_ name: String) -> Bool {
        var found = false
        for index in items.indices where items[index].leaving == nil {
            var isMatch = items[index].name == name
            if case .text(_, let cell?) = items[index].request.shape { isMatch = isMatch || cell == name || cell.hasPrefix(name + ".") }
            if isMatch { items[index].leaving = .now; found = true }
        }
        return found
    }

    func clear() { for index in items.indices where items[index].leaving == nil { items[index].leaving = .now } }

    /// For a new request: what was only pointing something out has done its job. Boards and the like stay.
    func clearPassing() { for index in items.indices where items[index].leaving == nil && !items[index].request.lasts { items[index].leaving = .now } }

    /// Lifts the sheet while something real is clicked or checked, then puts lasting drawings back.
    func stepAside() {
        clearPassing()
        guard hasLasting else { return }
        panels.forEach { $0.orderOut(nil) }
        aside?.cancel()
        aside = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self, self.hasLasting else { return }
            self.panels.forEach { $0.orderFrontRegardless() }
        }
    }

    private func place(_ request: InkRequest) -> MarkLayout {
        // A drawing over the whole screen would leave no room for anything else.
        let shown = items.filter { if case .sketch(let picture) = $0.request.shape { !picture.isOnScreen } else { true } }
        let others = (shown.flatMap { [$0.request.rect, $0.layout.label] } + [obstacle()].compactMap { $0 }).map { $0.insetBy(dx: -8, dy: -8) }
        return InkArtist.layout(request, in: Self.area(around: request.rect), avoiding: others)
    }

    /// The screen a rectangle is on, in global points with a top-left origin.
    private static func area(around rect: CGRect) -> CGRect {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let all = NSScreen.screens.map { CGRect(x: $0.frame.minX, y: top - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
        return all.first { $0.contains(CGPoint(x: rect.midX, y: rect.midY)) } ?? all.first ?? rect
    }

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

        // Looking up windows costs a little, and they don't come and go that fast.
        ticks += 1
        let layers = ticks % 3 == 1 && !nodes.isEmpty ? await Task.detached { Scene.layers() }.value : nil
        let isPressed = NSEvent.pressedMouseButtons & 1 == 1, isBusy = isBusy()
        let pointer = CGPoint(x: NSEvent.mouseLocation.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - NSEvent.mouseLocation.y)
        for index in items.indices {
            let request = items[index].request, age = Date.now.timeIntervalSince(items[index].born)
            if age > 1.2, !items[index].isSettled { items[index].isSettled = true }
            var isGone = !request.lasts && !isBusy && age > 25
            if request.node != nil {
                if let frame = frames[items[index].id] {
                    // Scrolled out of view, browsers report a sliver.
                    let isOut = frame.width < 4 || frame.height < 4
                    if isOut { items[index].isHidden = true }
                    else if let layers {
                        // Shown for as long as its own app is what can be seen there. The desktop has no window.
                        let top = Layers.top(at: CGPoint(x: request.rect.midX, y: request.rect.midY), in: layers)
                        items[index].isHidden = top != nil && top?.owner != request.processID
                    }
                    if !isOut, abs(frame.midX - items[index].anchor.midX) + abs(frame.midY - items[index].anchor.midY) > 0.5 {
                        let x = frame.midX - items[index].anchor.midX, y = frame.midY - items[index].anchor.midY
                        items[index].anchor = frame
                        items[index].request.rect = request.rect.offsetBy(dx: x, dy: y)
                        items[index].layout = items[index].layout.moved(x: x, y: y)
                        if !Self.area(around: frame).contains(items[index].layout.label) { items[index].layout = place(items[index].request) }
                    }
                } else { isGone = true }
            }
            // Pressing what was pointed at is the answer to "this one".
            if isPressed, !request.lasts, !items[index].isHidden, request.rect.insetBy(dx: -4, dy: -4).contains(pointer) { isGone = true }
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
        TimelineView(.animation(minimumInterval: 1 / 60, paused: isStill)) { context in
            Canvas { canvas, _ in
                canvas.translateBy(x: -room.minX, y: -room.minY)
                let age = reduceMotion || isStill ? 10 : context.date.timeIntervalSince(item.born)
                if let leaving = item.leaving { canvas.opacity = max(0, 1 - context.date.timeIntervalSince(leaving) / 0.22) }
                InkArtist.draw(item.request, item.layout, age: age, moves: !reduceMotion, in: canvas)
            }
        }
        .frame(width: room.width, height: room.height)
        .offset(x: room.minX - area.minX, y: room.minY - area.minY)
    }

    /// A finished board costs nothing. Only arrows keep moving.
    private var isStill: Bool {
        guard item.isSettled, item.leaving == nil else { return false }
        if case .point = item.request.shape { return item.request.lasts }
        return true
    }
}

enum InkArtist {
    private static let night = Color(white: 0.06)

    /// What is actually outlined, with room around the control.
    private static func outline(_ request: InkRequest) -> CGRect {
        switch request.shape {
        case .circle: request.rect.insetBy(dx: -11, dy: -9)
        case .box: request.rect.insetBy(dx: -6, dy: -6)
        case .line(let points, _): points.last.map { CGRect(x: $0.x - 10, y: $0.y - 10, width: 20, height: 20) } ?? request.rect
        case .point, .grid, .text, .sketch: request.rect
        }
    }

    static func layout(_ request: InkRequest, in area: CGRect, avoiding obstacles: [CGRect]) -> MarkLayout {
        var size = CGSize(width: 24, height: 24)
        if case .text = request.shape { return MarkLayout.place(label: size, at: request.rect, in: area) }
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
        case .grid(let columns, let rows):
            var path = Path()
            for column in 1..<max(columns, 1) where columns > 1 {
                let x = request.rect.minX + request.rect.width * CGFloat(column) / CGFloat(columns)
                path.move(to: CGPoint(x: x, y: request.rect.minY))
                path.addLine(to: CGPoint(x: x, y: request.rect.maxY))
            }
            for row in 1..<max(rows, 1) where rows > 1 {
                let y = request.rect.minY + request.rect.height * CGFloat(row) / CGFloat(rows)
                path.move(to: CGPoint(x: request.rect.minX, y: y))
                path.addLine(to: CGPoint(x: request.rect.maxX, y: y))
            }
            // A little shade behind it, so the board stands out from any page.
            canvas.fill(Path(roundedRect: request.rect.insetBy(dx: -14, dy: -14), cornerRadius: 22, style: .continuous), with: .color(night.opacity(0.72 * grown)))
            if columns > 3 || rows > 3 { path.addRect(request.rect) }
            stroke(path, grown, canvas)
        case .sketch(let picture): sketch(picture, in: request.rect, age: age, canvas)
        case .text(let size, let cell):
            write(request.label, size: size, in: request.rect, isCentred: cell != nil, grown, canvas)
        case .box:
            let target = outline(request), shape = Path(roundedRect: target, cornerRadius: min(12, target.height / 3), style: .continuous)
            canvas.fill(shape, with: .color(Theme.orange.opacity(0.13 * grown)))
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
        if case .text = request.shape { return }
        if !request.label.isEmpty { label(canvas.resolve(Text(request.label).font(.ui(17, .semibold)).foregroundStyle(.white)), layout.label, age, canvas) }
    }

    /// A drawing on its own dark card, so it looks the same over any page, or straight on the screen. Its shapes follow each other in quickly.
    /// `isBare` leaves out the card and the dark edges, for a picture that goes into a document.
    static func sketch(_ picture: Artwork, in rect: CGRect, age: Double, isBare: Bool = false, _ canvas: GraphicsContext) {
        var canvas = canvas
        if !picture.isOnScreen, !isBare {
            let grown = min(1, age / 0.25), card = Path(roundedRect: rect.insetBy(dx: -10, dy: -10), cornerRadius: 24, style: .continuous)
            canvas.fill(card, with: .color(night.opacity(0.93 * grown)))
            canvas.stroke(card, with: .color(.white.opacity(0.12 * grown)), lineWidth: 1)
            canvas.clip(to: card)
        }
        canvas.translateBy(x: rect.minX, y: rect.minY)
        canvas.scaleBy(x: rect.width / picture.size.width, y: rect.height / picture.size.height)
        func colour(_ paint: Paint) -> Color { Color(.sRGB, red: paint.red, green: paint.green, blue: paint.blue, opacity: paint.alpha) }
        for (index, part) in picture.parts.enumerated() {
            let shown = min(1, max(0, (age - 0.65 * Double(index) / Double(picture.parts.count)) / 0.4))
            guard shown > 0 else { break }
            let eased = 1 - pow(1 - shown, 3)
            if part.tag == "text" {
                var turned = canvas
                turned.opacity *= eased
                if picture.isOnScreen, !isBare { turned.addFilter(.shadow(color: night.opacity(0.9), radius: 3)) }
                turned.translateBy(x: part.position.x, y: part.position.y)
                turned.rotate(by: .radians(atan2(part.transform.b, abs(part.transform.a) < 1e-9 && abs(part.transform.b) < 1e-9 ? 1 : part.transform.a)))
                let words = turned.resolve(Text(part.words).font(.ui(part.fontSize, .semibold)).foregroundStyle(colour(part.fill ?? Paint(1, 1, 1))))
                let size = words.measure(in: CGSize(width: 4000, height: 4000)), lift = part.isCentredVertically ? size.height / 2 : words.firstBaseline(in: size)
                turned.draw(words, at: CGPoint(x: -size.width * part.anchor, y: -lift), anchor: .topLeading)
                continue
            }
            let path = Path(part.path)
            if let fill = part.fill { canvas.fill(path, with: .color(colour(fill).opacity(eased))) }
            guard let stroke = part.stroke, part.lineWidth > 0 else { continue }
            let line = eased < 1 ? path.trimmedPath(from: 0, to: eased) : path
            func style(_ width: CGFloat) -> StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }
            // Without a card behind it, a dark edge keeps a line visible on white pages.
            if picture.isOnScreen, !isBare, part.fill == nil { canvas.stroke(line, with: .color(night.opacity(0.6 * stroke.alpha)), style: style(part.lineWidth + 3)) }
            canvas.stroke(line, with: .color(colour(stroke)), style: style(part.lineWidth))
        }
    }

    /// The picture as a file, see-through where nothing was drawn, and large enough to look sharp in a document.
    @MainActor static func png(of picture: Artwork) -> Data? {
        let longest = max(picture.size.width, picture.size.height)
        guard longest > 0 else { return nil }
        let view = Canvas { canvas, size in sketch(picture, in: CGRect(origin: .zero, size: size), age: 99, isBare: true, canvas) }.frame(width: picture.size.width, height: picture.size.height)
        let renderer = ImageRenderer(content: view)
        renderer.isOpaque = false
        renderer.scale = 2000 / longest
        return renderer.cgImage.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    /// X and O are drawn as strokes, like on paper. Anything else is lettering.
    private static func write(_ text: String, size: CGFloat, in rect: CGRect, isCentred: Bool, _ grown: Double, _ canvas: GraphicsContext) {
        let side = min(rect.width, rect.height) * 0.3, centre = CGPoint(x: rect.midX, y: rect.midY)
        if isCentred, text.uppercased() == "X" {
            var path = Path()
            path.move(to: CGPoint(x: centre.x - side, y: centre.y - side))
            path.addLine(to: CGPoint(x: centre.x + side, y: centre.y + side))
            path.move(to: CGPoint(x: centre.x + side, y: centre.y - side))
            path.addLine(to: CGPoint(x: centre.x - side, y: centre.y + side))
            return stroke(path, grown, canvas, width: max(5, side * 0.16))
        }
        if isCentred, text.uppercased() == "O" {
            return stroke(Path(ellipseIn: CGRect(x: centre.x - side, y: centre.y - side, width: side * 2, height: side * 2)), grown, canvas, width: max(5, side * 0.16), colour: .white)
        }
        var canvas = canvas
        canvas.opacity *= grown
        let words = canvas.resolve(Text(text).font(.ui(size, .semibold)).foregroundStyle(Theme.orange))
        canvas.addFilter(.shadow(color: night.opacity(0.9), radius: 3))
        canvas.draw(words, at: isCentred ? centre : rect.origin, anchor: isCentred ? .center : .topLeading)
    }

    /// Orange with a dark edge, which stays visible on white pages and dark ones alike.
    private static func stroke(_ path: Path, _ grown: Double, _ canvas: GraphicsContext, width: CGFloat = 5, colour: Color = Theme.orange) {
        let part = path.trimmedPath(from: 0, to: grown)
        canvas.stroke(part, with: .color(night.opacity(0.7)), style: StrokeStyle(lineWidth: width + 4, lineCap: .round, lineJoin: .round))
        canvas.stroke(part, with: .color(colour), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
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
        canvas.stroke(shape, with: .color(Theme.orange.opacity(0.75)), lineWidth: 1.2)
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

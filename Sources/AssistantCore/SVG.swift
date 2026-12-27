import CoreGraphics
import Foundation

public struct Paint: Sendable, Equatable {
    public var red, green, blue, alpha: Double

    public init(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    var brightness: Double { 0.299 * red + 0.587 * green + 0.114 * blue }

    static let named: [String: Int] = [
        "black": 0x000000, "white": 0xFFFFFF, "red": 0xE5484D, "green": 0x46A758, "blue": 0x3E7BFA, "yellow": 0xFFD60A, "orange": 0xF76B15, "purple": 0x8E4EC6, "pink": 0xF27AB0,
        "brown": 0x8B5E3C, "gray": 0x8E8E93, "grey": 0x8E8E93, "gold": 0xFFC747, "silver": 0xC0C0C0, "cyan": 0x3DD6F5, "teal": 0x12A594, "navy": 0x1F3A8A, "maroon": 0x800000, "beige": 0xF5F5DC,
        "ivory": 0xFFFFF0, "tan": 0xD2B48C, "lime": 0x84CC16, "magenta": 0xE93D82, "violet": 0xA78BFA, "indigo": 0x5B5BD6, "coral": 0xFF7F50, "salmon": 0xFA8072, "crimson": 0xDC143C,
        "skyblue": 0x87CEEB, "lightblue": 0xADD8E6, "darkblue": 0x1E3A8A, "lightgreen": 0x90EE90, "darkgreen": 0x1E6B37, "lightgray": 0xD3D3D3, "lightgrey": 0xD3D3D3, "darkgray": 0x5A5A5F,
        "darkgrey": 0x5A5A5F, "saddlebrown": 0x8B4513, "sienna": 0xA0522D, "chocolate": 0xD2691E, "wheat": 0xF5DEB3, "khaki": 0xF0E68C, "olive": 0x808000, "turquoise": 0x40E0D0,
        "whitesmoke": 0xF5F5F5, "peachpuff": 0xFFDAB9, "darkred": 0x8B0000, "darkorange": 0xFF8C00, "steelblue": 0x4682B4, "slategray": 0x708090, "dimgray": 0x696969, "forestgreen": 0x228B22,
    ]

    /// Nil means nothing is painted.
    static func parse(_ text: String) -> Paint? {
        let text = text.trimmingCharacters(in: .whitespaces).lowercased()
        if text.isEmpty || text == "none" || text == "transparent" { return nil }
        func whole(_ value: Int) -> Paint { Paint(Double(value >> 16 & 255) / 255, Double(value >> 8 & 255) / 255, Double(value & 255) / 255) }
        if let value = named[text] { return whole(value) }
        if text.hasPrefix("#") {
            var hex = String(text.dropFirst())
            if hex.count == 3 || hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6 || hex.count == 8, let value = Int(hex, radix: 16) else { return Paint(1, 1, 1) }
            guard hex.count == 8 else { return whole(value) }
            var colour = whole(value >> 8)
            colour.alpha = Double(value & 255) / 255
            return colour
        }
        if text.hasPrefix("hsl") {
            let n = SVGNumbers.list(text)
            guard n.count >= 3 else { return Paint(1, 1, 1) }
            let light = Double(n[2]) / 100, reach = Double(n[1]) / 100 * min(light, 1 - light), hue = (Double(n[0]).truncatingRemainder(dividingBy: 360) + 360) / 30
            func level(_ offset: Double) -> Double { let k = (offset + hue).truncatingRemainder(dividingBy: 12); return light - reach * max(-1, min(k - 3, 9 - k, 1)) }
            return Paint(level(0), level(8), level(4), n.count > 3 ? Double(n[3]) : 1)
        }
        if text.hasPrefix("rgb") {
            let parts = text.drop { $0 != "(" }.split { "(), /".contains($0) }
            let numbers = parts.compactMap { $0.hasSuffix("%") ? Double($0.dropLast()).map { $0 * 2.55 } : Double($0) }
            guard numbers.count >= 3 else { return Paint(1, 1, 1) }
            return Paint(numbers[0] / 255, numbers[1] / 255, numbers[2] / 255, numbers.count > 3 ? numbers[3] : 1)
        }
        return Paint(1, 1, 1)
    }
}

/// One shape of a drawing, with everything it inherited already worked out.
public struct SketchPart: Sendable, Equatable {
    public var tag: String
    public var attributes: [String: String]
    public var words = ""
    public var transform = CGAffineTransform.identity

    public init(_ tag: String, _ attributes: [String: String], words: String = "", transform: CGAffineTransform = .identity) {
        self.tag = tag
        self.attributes = attributes
        self.words = words
        self.transform = transform
    }

    func number(_ name: String, _ standard: CGFloat = 0) -> CGFloat { attributes[name].flatMap { SVGNumbers.list($0).first } ?? standard }
    private var opacity: Double { Double(number("opacity", 1)) }

    public var fill: Paint? {
        if tag == "line" { return nil }
        let standard: Paint? = attributes["stroke"] != nil || tag == "polyline" ? nil : Paint(1, 1, 1)
        var colour = attributes["fill"].map(Paint.parse) ?? standard
        colour?.alpha *= opacity * Double(number("fill-opacity", 1))
        return colour
    }

    public var stroke: Paint? {
        let isOpen = tag == "line" || (tag == "polyline" && attributes["fill"].flatMap(Paint.parse) == nil)
        var colour = attributes["stroke"].map(Paint.parse) ?? (isOpen ? Paint(1, 1, 1) : nil)
        colour?.alpha *= opacity * Double(number("stroke-opacity", 1))
        return colour
    }

    /// Line width once the shape has been scaled by its own transform.
    public var lineWidth: CGFloat { number("stroke-width", 1) * sqrt(abs(transform.a * transform.d - transform.b * transform.c)) }
    public var fontSize: CGFloat { number("font-size", 24) * sqrt(abs(transform.a * transform.d - transform.b * transform.c)) }
    /// 0 when the text starts at its position, 0.5 when centred on it, 1 when it ends there.
    public var anchor: CGFloat { ["middle": 0.5, "end": 1][attributes["text-anchor"] ?? ""] ?? 0 }
    public var isCentredVertically: Bool { ["middle", "central"].contains(attributes["dominant-baseline"] ?? "") }
    public var position: CGPoint { CGPoint(x: number("x"), y: number("y")).applying(transform) }

    /// In the drawing's own units. Empty for text.
    public var path: CGPath {
        let path = CGMutablePath()
        switch tag {
        case "rect":
            let rect = CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
            guard rect.width > 0, rect.height > 0 else { break }
            let rx = min(number("rx", number("ry")), rect.width / 2), ry = min(number("ry", number("rx")), rect.height / 2)
            if rx > 0, ry > 0 { path.addRoundedRect(in: rect, cornerWidth: rx, cornerHeight: ry) } else { path.addRect(rect) }
        case "circle", "ellipse":
            let rx = tag == "circle" ? number("r") : number("rx"), ry = tag == "circle" ? rx : number("ry")
            if rx > 0, ry > 0 { path.addEllipse(in: CGRect(x: number("cx") - rx, y: number("cy") - ry, width: rx * 2, height: ry * 2)) }
        case "line":
            path.move(to: CGPoint(x: number("x1"), y: number("y1")))
            path.addLine(to: CGPoint(x: number("x2"), y: number("y2")))
        case "polyline", "polygon":
            let values = SVGNumbers.list(attributes["points"] ?? "")
            let points = stride(from: 0, to: values.count - 1, by: 2).map { CGPoint(x: values[$0], y: values[$0 + 1]) }
            guard points.count >= 2 else { break }
            path.addLines(between: points)
            if tag == "polygon" { path.closeSubpath() }
        case "path": SVGPath.add(attributes["d"] ?? "", to: path)
        default: break
        }
        var transform = transform
        return path.copy(using: &transform) ?? path
    }

    var isDrawable: Bool { tag == "text" ? !words.isEmpty : !path.isEmpty && (fill != nil || stroke != nil) }

    public static func source(of parts: [SketchPart]) -> String { parts.map(\.source).joined(separator: "\n") }

    /// Written out again, so a model can be shown the drawing it is asked to change.
    var source: String {
        var text = "<\(tag)" + attributes.sorted { $0.key < $1.key }.map { " \($0.key)=\"\($0.value)\"" }.joined()
        if !transform.isIdentity {
            text += " transform=\"matrix(" + [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty].map { String(format: "%g", $0) }.joined(separator: " ") + ")\""
        }
        return tag == "text" ? text + ">" + words.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") + "</text>" : text + "/>"
    }
}

/// Finds shapes in a reply while it is still being written. Anything around them is ignored.
struct SketchReader {
    static let canvas = CGSize(width: 1000, height: 600)
    private static let shapes: Set<String> = ["rect", "circle", "ellipse", "line", "polyline", "polygon", "path", "text"]
    private static let kept: Set<String> = [
        "x", "y", "width", "height", "rx", "ry", "r", "cx", "cy", "x1", "y1", "x2", "y2", "points", "d", "fill", "stroke", "stroke-width", "opacity", "fill-opacity", "stroke-opacity",
        "font-size", "text-anchor", "dominant-baseline",
    ]
    private static let inherited: Set<String> = ["fill", "stroke", "stroke-width", "fill-opacity", "stroke-opacity", "font-size", "text-anchor", "dominant-baseline", "opacity"]
    private static let unseen: Set<String> = ["defs", "clippath", "mask", "pattern", "symbol", "style", "title", "desc"]

    private(set) var isComplete = false
    private var buffer = ""
    private var groups: [(attributes: [String: String], transform: CGAffineTransform)] = []
    private var base = CGAffineTransform.identity
    private var unseenDepth = 0
    private var gradient: String?
    private var gradients: [String: String] = [:]

    mutating func feed(_ text: String) -> [SketchPart] {
        buffer += text
        var parts: [SketchPart] = []
        while let start = buffer.firstIndex(of: "<") {
            buffer.removeSubrange(..<start)
            if buffer.hasPrefix("<!--") {
                guard let end = buffer.range(of: "-->") else { break }
                buffer.removeSubrange(..<end.upperBound)
                continue
            }
            guard let end = buffer.firstIndex(of: ">") else { break }
            // Positions from before the cut no longer fit.
            let inside = buffer.dropFirst().prefix(upTo: end)
            let name = String(inside.prefix { $0.isLetter || $0 == "/" }).lowercased()
            let closesItself = inside.hasSuffix("/")
            var rest = buffer.index(after: end), words = ""
            if name == "text", !closesItself {
                guard let close = buffer.range(of: "</text>", range: rest..<buffer.endIndex) else { break }
                words = Self.plain(buffer[rest..<close.lowerBound])
                rest = close.upperBound
            }
            let attributes = Self.attributes(inside)
            buffer.removeSubrange(..<rest)
            if let part = take(name, attributes, words, closesItself) { parts.append(part) }
        }
        return parts
    }

    private mutating func take(_ name: String, _ attributes: [String: String], _ words: String, _ closesItself: Bool) -> SketchPart? {
        switch name {
        case "/svg": isComplete = true
        case "svg":
            let box = SVGNumbers.list(attributes["viewBox"] ?? attributes["viewbox"] ?? "")
            guard box.count == 4, box[2] > 0, box[3] > 0 else { break }
            let scale = min(Self.canvas.width / box[2], Self.canvas.height / box[3])
            base = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: (Self.canvas.width - box[2] * scale) / 2 - box[0] * scale, ty: (Self.canvas.height - box[3] * scale) / 2 - box[1] * scale)
        case "g" where !closesItself:
            var own = groups.last?.attributes ?? [:]
            for (key, value) in attributes where Self.inherited.contains(key) { own[key] = value }
            groups.append((own, SVGNumbers.transform(attributes["transform"] ?? "").concatenating(groups.last?.transform ?? base)))
        case "/g": _ = groups.popLast()
        case "lineargradient", "radialgradient": gradient = attributes["id"]
        case "/lineargradient", "/radialgradient": gradient = nil
        case "stop": if let gradient, gradients[gradient] == nil { gradients[gradient] = attributes["stop-color"] }
        case _ where Self.unseen.contains(name): if !closesItself { unseenDepth += 1 }
        case _ where name.hasPrefix("/") && Self.unseen.contains(String(name.dropFirst())): unseenDepth = max(0, unseenDepth - 1)
        case _ where Self.shapes.contains(name) && unseenDepth == 0:
            var own = (groups.last?.attributes ?? [:]).merging(attributes.filter { Self.kept.contains($0.key) }) { _, new in new }
            for key in ["fill", "stroke"] {
                // One plain colour stands in for a gradient.
                guard let value = own[key], value.hasPrefix("url(") else { continue }
                own[key] = gradients[value.trimmingCharacters(in: CharacterSet(charactersIn: "url(#)'\" "))] ?? "gray"
            }
            let part = SketchPart(name, own, words: words, transform: SVGNumbers.transform(attributes["transform"] ?? "").concatenating(groups.last?.transform ?? base))
            return part.isDrawable ? part : nil
        default: break
        }
        return nil
    }

    private static func attributes(_ text: Substring) -> [String: String] {
        var found: [String: String] = [:]
        for match in text.matches(of: /([A-Za-z][A-Za-z0-9:_-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')/) { found[String(match.1)] = String(match.2 ?? match.3 ?? "") }
        for rule in (found["style"] ?? "").split(separator: ";") {
            let pair = rule.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2 { found[pair[0]] = pair[1] }
        }
        return found
    }

    private static func plain(_ text: Substring) -> String {
        var text = text.replacing(/<[^>]*>/, with: "")
        for (code, letter) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"), ("&amp;", "&")] { text = text.replacing(code, with: letter) }
        return String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200))
    }
}

enum SVGNumbers {
    static func list(_ text: String) -> [CGFloat] {
        text.matches(of: /[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?/).compactMap { Double($0.output).map { CGFloat($0) } }.filter(\.isFinite)
    }

    static func transform(_ text: String) -> CGAffineTransform {
        var result = CGAffineTransform.identity
        for match in text.matches(of: /([a-zA-Z]+)\s*\(([^)]*)\)/) {
            let n = list(String(match.2))
            let step: CGAffineTransform? = switch (String(match.1), n.count) {
            case ("translate", 1...): CGAffineTransform(translationX: n[0], y: n.count > 1 ? n[1] : 0)
            case ("scale", 1...): CGAffineTransform(scaleX: n[0], y: n.count > 1 ? n[1] : n[0])
            case ("rotate", 3...): CGAffineTransform(translationX: n[1], y: n[2]).rotated(by: n[0] * .pi / 180).translatedBy(x: -n[1], y: -n[2])
            case ("rotate", 1...): CGAffineTransform(rotationAngle: n[0] * .pi / 180)
            case ("skewX", 1...): CGAffineTransform(a: 1, b: 0, c: tan(n[0] * .pi / 180), d: 1, tx: 0, ty: 0)
            case ("skewY", 1...): CGAffineTransform(a: 1, b: tan(n[0] * .pi / 180), c: 0, d: 1, tx: 0, ty: 0)
            case ("matrix", 6...): CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
            default: nil
            }
            if let step { result = step.concatenating(result) }
        }
        return result
    }
}

/// The `d` of a path. Stops at the first thing it can't read and keeps what came before, as browsers do.
enum SVGPath {
    static func add(_ text: String, to path: CGMutablePath) {
        let letters = Array(text.utf8)
        var index = 0

        func skip() { while index < letters.count, [0x20, 0x2C, 0x0A, 0x09, 0x0D].contains(letters[index]) { index += 1 } }
        func isDigit(_ at: Int) -> Bool { at < letters.count && (0x30...0x39).contains(letters[at]) }
        func number() -> CGFloat? {
            skip()
            let start = index
            if index < letters.count, letters[index] == 0x2D || letters[index] == 0x2B { index += 1 }
            while isDigit(index) { index += 1 }
            if index < letters.count, letters[index] == 0x2E { index += 1; while isDigit(index) { index += 1 } }
            if index > start, index < letters.count, letters[index] | 0x20 == 0x65 {
                let mark = index
                index += 1
                if index < letters.count, letters[index] == 0x2D || letters[index] == 0x2B { index += 1 }
                if isDigit(index) { while isDigit(index) { index += 1 } } else { index = mark }
            }
            guard let value = Double(String(decoding: letters[start..<index], as: UTF8.self)), value.isFinite else { index = start; return nil }
            return CGFloat(value)
        }
        /// Arc flags are single digits and may touch what follows.
        func flag() -> Bool? {
            skip()
            guard index < letters.count, letters[index] == 0x30 || letters[index] == 0x31 else { return nil }
            index += 1
            return letters[index - 1] == 0x31
        }

        var now = CGPoint.zero, start = CGPoint.zero, control: CGPoint?, previous: Character = " ", command: Character = " "
        while true {
            skip()
            guard index < letters.count else { return }
            let letter = Character(UnicodeScalar(letters[index]))
            if letter.isLetter { command = letter; index += 1 } else if command == " " || command.lowercased() == "z" { return }
            let isRelative = command.isLowercase, kind = Character(command.lowercased())
            func point() -> CGPoint? {
                guard let x = number(), let y = number() else { return nil }
                return isRelative ? CGPoint(x: now.x + x, y: now.y + y) : CGPoint(x: x, y: y)
            }
            guard kind == "m" || !path.isEmpty else { return }
            func mirrored(_ after: String) -> CGPoint { control.flatMap { after.contains(previous) ? CGPoint(x: 2 * now.x - $0.x, y: 2 * now.y - $0.y) : nil } ?? now }
            var next = now, handle: CGPoint?
            switch kind {
            case "m":
                guard let to = point() else { return }
                path.move(to: to)
                next = to
                start = to
                // Further pairs after a move are lines.
                command = isRelative ? "l" : "L"
            case "l":
                guard let to = point() else { return }
                path.addLine(to: to)
                next = to
            case "h":
                guard let x = number() else { return }
                next.x = isRelative ? now.x + x : x
                path.addLine(to: next)
            case "v":
                guard let y = number() else { return }
                next.y = isRelative ? now.y + y : y
                path.addLine(to: next)
            case "c":
                guard let one = point(), let two = point(), let to = point() else { return }
                path.addCurve(to: to, control1: one, control2: two)
                (next, handle) = (to, two)
            case "s":
                let one = mirrored("cs")
                guard let two = point(), let to = point() else { return }
                path.addCurve(to: to, control1: one, control2: two)
                (next, handle) = (to, two)
            case "q":
                guard let one = point(), let to = point() else { return }
                path.addQuadCurve(to: to, control: one)
                (next, handle) = (to, one)
            case "t":
                let one = mirrored("qt")
                guard let to = point() else { return }
                path.addQuadCurve(to: to, control: one)
                (next, handle) = (to, one)
            case "a":
                guard let rx = number(), let ry = number(), let turn = number(), let isLarge = flag(), let isClockwise = flag(), let to = point() else { return }
                arc(path, from: now, to: to, rx: abs(rx), ry: abs(ry), turn: turn * .pi / 180, isLarge: isLarge, isClockwise: isClockwise)
                next = to
            case "z":
                path.closeSubpath()
                next = start
            default: return
            }
            (now, control, previous) = (next, handle, kind)
        }
    }

    /// From SVG's end points to the centre and angles Core Graphics wants.
    private static func arc(_ path: CGMutablePath, from: CGPoint, to: CGPoint, rx: CGFloat, ry: CGFloat, turn: CGFloat, isLarge: Bool, isClockwise: Bool) {
        guard from != to else { return }
        guard rx > 0, ry > 0 else { return path.addLine(to: to) }
        let dx = (from.x - to.x) / 2, dy = (from.y - to.y) / 2
        let x = cos(turn) * dx + sin(turn) * dy, y = -sin(turn) * dx + cos(turn) * dy
        let reach = x * x / (rx * rx) + y * y / (ry * ry), grow = max(1, sqrt(reach)), a = rx * grow, b = ry * grow
        let below = a * a * y * y + b * b * x * x
        let factor = sqrt(max(0, (a * a * b * b - below) / below)) * (isLarge == isClockwise ? -1 : 1)
        let cx = factor * a * y / b, cy = -factor * b * x / a
        let first = atan2((y - cy) / b, (x - cx) / a), last = atan2((-y - cy) / b, (-x - cx) / a)
        let shape = CGAffineTransform(translationX: cos(turn) * cx - sin(turn) * cy + (from.x + to.x) / 2, y: sin(turn) * cx + cos(turn) * cy + (from.y + to.y) / 2).rotated(by: turn).scaledBy(x: a, y: b)
        // Core Graphics names the direction as seen with y pointing up.
        path.addArc(center: .zero, radius: 1, startAngle: first, endAngle: last, clockwise: !isClockwise, transform: shape)
    }
}

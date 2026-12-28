import CoreGraphics
import Foundation

/// An option for models that are very good at positions. Draws the way Skydive does: the model looks at the picture and writes every position itself, in
/// picture pixels, and the app only scales them to the screen. Nothing is looked up, snapped or checked against real things.
/// The commands follow the usage texts inside Skydive.
enum PixelInk {
    static func instructions(mayDecline: Bool) -> String {
        """
        You draw directly on the user's screen, over the picture you are given. Reply only with drawing commands, one per line, without commentary or code fences.
        \(mayDecline ? "\(Sketch.elsewhere)\nReply with the single word other if the request is not about drawing, or about showing where something is.\n" : "")
        Every position and size is in picture pixels, absolute, from the top left of the picture, and must be inside it. The app scales them to the real screen.
        line X1,Y1,X2,Y2 [COLOR] [width N]
        arrow X1,Y1,X2,Y2 [COLOR] [width N]             the head is at X2,Y2
        polyline X1,Y1 X2,Y2 ... [COLOR] [width N]      at least two different points
        arc CX,CY,R,START,END [COLOR] [width N]         angles in degrees, 0 to the right, clockwise
        circle CX,CY,R [fill COLOR] [stroke COLOR] [width N]
        oval X1,Y1,X2,Y2 [fill COLOR] [stroke COLOR] [width N]
        rect X1,Y1,X2,Y2 [fill COLOR] [stroke COLOR] [width N]        top left to bottom right
        platter X1,Y1,X2,Y2 [radius N]                  a dark plate to put a picture or words on, so they can be read over anything
        label X,Y [COLOR] [size N] : TEXT               X,Y is the top left of the words
        COLOR is a colour name or #RRGGBB.

        - To show where something is, find it in the picture and measure its edges. Put a circle, oval or rect closely around it, or an arrow whose head touches it, and a short label beside it that covers nothing important.
        - For a picture of something, put a platter down first and draw on it, from back to front. Work out sizes and spacing, so repeated parts are even.
        - With DRAWING NOW: if the request changes or adds to it, write all of its commands again with the change. Otherwise ignore it.
        - Requests are usually spoken. Allow for small recognition mistakes.
        """
    }

    static func request(_ brief: Sketch.Brief, _ trouble: String) -> ModelRequest {
        let size = size(brief)
        var lines = ["The picture is \(Int(size.width)) wide and \(Int(size.height)) high, and shows the whole screen. 100 picture pixels span \(Int((brief.snapshot.display.width / size.width * 100).rounded())) points. App in front: \(PromptBuilder.clean(brief.snapshot.appName, limit: 60))"] + brief.context
        if let now = brief.snapshot.drawings.last(where: { !$0.source.isEmpty }) { lines += ["", "DRAWING NOW (you can't see it in the picture)", now.source] }
        lines += ["", "REQUEST"] + brief.wishes
        if !trouble.isEmpty { lines += ["", trouble] }
        return ModelRequest(instructions: instructions(mayDecline: brief.mayDecline), text: lines.joined(separator: "\n"), images: [brief.snapshot.overview].compactMap { $0 }, needsCare: !trouble.isEmpty)
    }

    private static func size(_ brief: Sketch.Brief) -> CGSize { brief.snapshot.overview?.pixelSize ?? brief.snapshot.display.size }

    static func make(_ brief: Sketch.Brief, send: (ModelRequest) async throws -> String) async throws -> Sketch.Result {
        var trouble = "", last = "it sent no drawing"
        for _ in 0..<3 {
            let reply = try await send(request(brief, trouble))
            if brief.mayDecline {
                let word = reply.lowercased().trimmingCharacters(in: CharacterSet.letters.inverted)
                if word == "other" { return .other }
                if word == "app" { return .elsewhere }
            }
            let (parts, source, problems) = read(reply, in: size(brief))
            if !parts.isEmpty, problems.isEmpty || !trouble.isEmpty { return .picture(Artwork(parts: parts, size: size(brief), isOnScreen: true, source: source), issues: []) }
            last = problems.first ?? "it sent no drawing commands"
            trouble = "YOUR LAST REPLY\n\(reply.prefix(6000))\n\nPROBLEMS\n" + (problems.isEmpty ? ["- no drawing commands"] : problems.prefix(5).map { "- \($0)" }).joined(separator: "\n") + "\nSend all commands again, corrected."
        }
        return .nothing(last)
    }

    static func read(_ reply: String, in size: CGSize) -> (parts: [SketchPart], source: String, problems: [String]) {
        var parts: [SketchPart] = [], lines: [String] = [], problems: [String] = []
        for raw in reply.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let name = line.split(separator: " ").first.map({ $0.lowercased() }), names.contains(name) else { continue }
            if let new = shapes(name, line, size) { parts += new; lines.append(line) }
            else { problems.append("\"\(line.prefix(80))\" has missing numbers, or a position outside the picture, which is \(Int(size.width)) by \(Int(size.height))") }
        }
        return (parts, lines.joined(separator: "\n"), problems)
    }

    private static let names: Set<String> = ["line", "arrow", "polyline", "arc", "circle", "oval", "rect", "platter", "label"]

    private static func shapes(_ name: String, _ line: String, _ size: CGSize) -> [SketchPart]? {
        var head = line.dropFirst(name.count), words = ""
        if name == "label" {
            guard let colon = head.firstIndex(of: ":") else { return nil }
            words = head[head.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            head = head[..<colon]
        }
        var n: [CGFloat] = [], options: [String: String] = [:], colour: String?, key: String?
        for word in head.replacing(/\s*,\s*/, with: ",").split(separator: " ").map(String.init) {
            if let open = key { options[open] = word; key = nil }
            else if ["fill", "stroke", "width", "size", "radius", "tint", "style", "font", "id"].contains(word.lowercased()) { key = word.lowercased() }
            else if let first = word.first, first.isNumber || first == "-" || first == "." { n += word.split(separator: ",").compactMap { Double($0).map { CGFloat($0) } } }
            else if word != "emphasized" { colour = word }
        }
        func inside(_ x: CGFloat, _ y: CGFloat) -> Bool { x >= 0 && y >= 0 && x <= size.width && y <= size.height }
        func text(_ value: CGFloat) -> String { String(format: "%g", Double(value)) }
        let width = options["width"] ?? "4", stroke = options["stroke"] ?? colour
        var look = ["fill": options["fill"] ?? "none", "stroke-width": width]
        look["stroke"] = stroke ?? (options["fill"] == nil ? "orange" : nil)
        func part(_ tag: String, _ own: [String: String]) -> SketchPart { SketchPart(tag, look.merging(own) { _, new in new }) }

        switch name {
        case "line", "arrow":
            guard n.count >= 4, inside(n[0], n[1]), inside(n[2], n[3]), n[0] != n[2] || n[1] != n[3] else { return nil }
            var all = [part("line", ["x1": text(n[0]), "y1": text(n[1]), "x2": text(n[2]), "y2": text(n[3])])]
            if name == "arrow" {
                let angle = atan2(n[3] - n[1], n[2] - n[0]), reach = min(16, hypot(n[2] - n[0], n[3] - n[1]) * 0.6)
                let wings = [0.5, -0.5].map { "\(text(n[2] - reach * cos(angle + $0))),\(text(n[3] - reach * sin(angle + $0)))" }
                all.append(part("polyline", ["points": "\(wings[0]) \(text(n[2])),\(text(n[3])) \(wings[1])", "fill": "none"]))
            }
            return all
        case "polyline":
            let points = stride(from: 0, to: n.count - 1, by: 2).map { (n[$0], n[$0 + 1]) }
            guard points.count >= 2, points.allSatisfy({ inside($0.0, $0.1) }) else { return nil }
            return [part("polyline", ["points": points.map { "\(text($0.0)),\(text($0.1))" }.joined(separator: " ")])]
        case "arc":
            guard n.count >= 5, inside(n[0], n[1]), n[2] > 0 else { return nil }
            let from = n[3] * .pi / 180, to = n[4] * .pi / 180
            let points = (0...48).map { from + (to - from) * CGFloat($0) / 48 }.map { "\(text(n[0] + n[2] * cos($0))),\(text(n[1] + n[2] * sin($0)))" }
            return [part("polyline", ["points": points.joined(separator: " "), "fill": "none"])]
        case "circle":
            guard n.count >= 3, inside(n[0], n[1]), n[2] > 0 else { return nil }
            return [part("circle", ["cx": text(n[0]), "cy": text(n[1]), "r": text(n[2])])]
        case "oval", "rect", "platter":
            guard n.count >= 4, inside(n[0], n[1]), inside(n[2], n[3]), n[2] > n[0], n[3] > n[1] else { return nil }
            if name == "oval" { return [part("ellipse", ["cx": text((n[0] + n[2]) / 2), "cy": text((n[1] + n[3]) / 2), "rx": text((n[2] - n[0]) / 2), "ry": text((n[3] - n[1]) / 2)])] }
            let box = ["x": text(n[0]), "y": text(n[1]), "width": text(n[2] - n[0]), "height": text(n[3] - n[1]), "rx": options["radius"] ?? (name == "platter" ? "14" : "0")]
            return [name == "platter" ? SketchPart("rect", box.merging(["fill": "#101012", "fill-opacity": "0.94", "stroke": "#3A3A3E", "stroke-width": "1"]) { _, new in new }) : part("rect", box)]
        default:
            guard n.count >= 2, inside(n[0], n[1]), !words.isEmpty else { return nil }
            let height = min(200, max(8, options["size"].flatMap { Double($0) } ?? 18))
            return [SketchPart("text", ["x": text(n[0]), "y": text(n[1] + CGFloat(height) / 2), "font-size": "\(height)", "dominant-baseline": "middle", "fill": colour ?? options["fill"] ?? "orange"], words: String(words.prefix(200)))]
        }
    }
}

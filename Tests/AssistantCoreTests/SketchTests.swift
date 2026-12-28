import CoreGraphics
import Testing
@testable import AssistantCore

@Suite struct SketchTests {
    private func read(_ text: String, chunk: Int = 7) -> [SketchPart] {
        var reader = SketchReader(), parts: [SketchPart] = [], rest = Substring(text)
        while !rest.isEmpty { parts += reader.feed(String(rest.prefix(chunk))); rest = rest.dropFirst(chunk) }
        return parts
    }

    @Test func shapesAreReadWhileTheyArrive() throws {
        let parts = read("""
        Here you go: ```svg
        <svg viewBox="0 0 500 300"><!-- <rect width="9" height="9"/> --><defs><linearGradient id="g"><stop stop-color="#FF0000"/></linearGradient><rect width="5" height="5"/></defs>
        <g fill="#fff" transform="translate(10,0)"><rect x="0" y="10" width="20" height="30" rx="4"/><circle cx='50' cy='50' r='5' style="fill: none; stroke: blue"/></g>
        <rect width="10" height="10" fill="url(#g)"/><text x="5" y="20" font-size="12" fill="white">A &amp; <tspan>B</tspan></text></svg>```
        """)
        #expect(parts.map(\.tag) == ["rect", "circle", "rect", "text"])
        // Twice the size, because the canvas is twice the viewBox.
        #expect(parts[0].path.boundingBox == CGRect(x: 20, y: 20, width: 40, height: 60) && parts[0].fill == Paint(1, 1, 1))
        #expect(parts[1].fill == nil && parts[1].stroke != nil)
        #expect(parts[2].fill == Paint(1, 0, 0))
        #expect(parts[3].words == "A & B" && parts[3].fontSize == 24)
        // Sent back to the model and read again, it is the same drawing.
        let again = read("<svg viewBox=\"0 0 1000 600\">" + SketchPart.source(of: parts) + "</svg>")
        #expect(again.map(\.path.boundingBox) == parts.map(\.path.boundingBox) && again.map(\.fill) == parts.map(\.fill))
    }

    /// Blank space or prose before a shape once lost it, and could stop the app.
    @Test func nothingIsLostHoweverTheReplyIsBrokenUp() {
        let svg = "Sure, here is the drawing you asked for, with everything in it:\n\n<svg>\n\n        <g>\n   <line x1='1' y1='1' x2='9' y2='9'/>\n\n\n  <rect width='5' height='5'/> and then <text x='1' y='2'>Hi</text>\n <circle r='5'/></g></svg>"
        for chunk in [1, 3, 8, 40, 9999] { #expect(read(svg, chunk: chunk).map(\.tag) == ["line", "rect", "text", "circle"], "\(chunk)") }
        for broken in ["<text x='1' y='2'</text>", "<text", "<>", "< >", "<text></text", "<!-->", "<text/>", "</text><text>"] { _ = read(broken); _ = read("   \n  " + broken + broken, chunk: 999) }
    }

    @Test func pathsAreExact() {
        func box(_ d: String) -> CGRect { SketchPart("path", ["d": d, "fill": "red"]).path.boundingBoxOfPath }
        #expect(box("M10 10h20v30H10z") == CGRect(x: 10, y: 10, width: 20, height: 30))
        #expect(box("m10,10 20,0 0,30-20,0Z") == CGRect(x: 10, y: 10, width: 20, height: 30))
        for (d, want) in [("M0 50 A50 50 0 0 1 100 50", CGRect(x: 0, y: 0, width: 100, height: 50)), ("M0 50 A50 50 0 0 0 100 50", CGRect(x: 0, y: 50, width: 100, height: 50)),
                          ("M0 50a50 50 0 01100 0", CGRect(x: 0, y: 0, width: 100, height: 50)), ("M50 0 A50 50 0 1 1 0 50", CGRect(x: 0, y: 0, width: 100, height: 100))] {
            let got = box(d)
            #expect(abs(got.minX - want.minX) + abs(got.minY - want.minY) + abs(got.maxX - want.maxX) + abs(got.maxY - want.maxY) < 0.1, "\(d) gave \(got)")
        }
        // Nonsense never crashes, and what came before it stays.
        #expect(box("M0 0 L10 10 L banana") == CGRect(x: 0, y: 0, width: 10, height: 10))
        for text in ["", "L5 5", "M", "z", "M1e999 5", "M0 0 A 0 0 0 0 0 5 5 Q", "0 0 0"] { _ = box(text) }
    }

    private func run(_ code: String, elements: [String: CGRect] = [:], picture: CGSize? = nil) -> DrawingProgram.Output {
        DrawingProgram.evaluate(.init(code: code, screen: CGSize(width: 2560, height: 1440), elements: elements, picture: picture))
    }
    private func boxes(_ output: DrawingProgram.Output) -> [CGRect] { output.picture(on: CGSize(width: 2560, height: 1440), source: "").parts.map { $0.path.boundingBoxOfPath } }

    @Test func positionsAreWorkedOutFromTheRealScreen() {
        let line = run("line(screen.left + 200, screen.top + 200, screen.right - 200, screen.bottom - 200)")
        #expect(line.error == nil && line.canvas == nil && boxes(line) == [CGRect(x: 200, y: 200, width: 2160, height: 1040)])
        let thing = ["e4": CGRect(x: 100, y: 100, width: 50, height: 20), "e9": CGRect(x: 300, y: 100, width: 50, height: 20)]
        #expect(boxes(run("rect(e4)", elements: thing)) == [CGRect(x: 94, y: 94, width: 62, height: 32)])
        // Joined at their facing edges, not through their middles.
        #expect(boxes(run("line(e4, e9)", elements: thing)) == [CGRect(x: 156, y: 110, width: 138, height: 0)])
        // Half way across the model's picture is half way across the screen, however it counts.
        for (size, at) in [(CGSize(width: 1280, height: 720), "640, 360, 768, 432"), (CGSize(width: 1000, height: 1000), "500, 500, 600, 600"), (CGSize(width: 1, height: 1), "0.5, 0.5, 0.6, 0.6")] {
            let box = boxes(run("const s = seen(\(at)); rect(s.left, s.top, s.width, s.height)", picture: size))[0]
            #expect(abs(box.minX - 1280) < 0.1 && abs(box.minY - 720) < 0.1 && abs(box.width - 256) < 0.1, "\(box)")
        }
    }

    @Test func programsMayBeWrittenInManyWays() {
        for code in ["const text = 5, line = 3; canvas(); rect(10, 10, text * 100, line * 100)", "canvas(400, 400); circle('200', 200, 50, 'red')", "polygon([{x: 1, y: 2}, {x: 30, y: 4}, {x: 5, y: 60}], {color: '#fff'})",
                     "polyline([1, 2, 30, 4])", "at(50, 50, {rotate: 45}, () => rect(0, 0, 10, 10))", "path('M0 0 L10 10')", "curve([[0, 0], [10, 10], [20, 0], [0, 0]], {fill: 'hsl(120, 50%, 50%)'})", "arrow([10, 10], [100, 100], 'red')"] {
            #expect(run(code).error == nil && !boxes(run(code)).isEmpty, "\(code): \(run(code).error ?? "")")
        }
        let turned = boxes(run("at(100, 100, () => at(10, 0, () => rect(0, 0, 10, 20), {scale: 2}), {rotate: 90})"))[0]
        #expect(abs(turned.minX - 60) < 0.01 && abs(turned.minY - 110) < 0.01 && abs(turned.width - 40) < 0.01 && abs(turned.height - 20) < 0.01, "\(turned)")
        #expect(Paint.parse("hsl(0, 100%, 50%)") == Paint(1, 0, 0))
    }

    @Test func mistakesAreExplained() {
        // An error that can't be written as text once stopped the helper.
        #expect(run("throw Object.create(null)").error != nil)
        #expect(run("canvas()\n\ncircle(1, 2, undefined)").error?.contains("line 3") == false && run("circle(1, 2)").error?.contains("circle: radius is not a number") == true)
        for code in ["rect(1,", "polygon(5)", "seen(1, 1)", "fetch('https://example.com')", "require('fs')", "for (let i = 0; i < 9999; i++) circle(i, 1, 1)"] { #expect(run(code).error != nil, "\(code)") }
        #expect(run("let a = 1").picture(on: .zero, source: "").parts.isEmpty)
    }

    @Test func problemsAreMeasured() {
        func issues(_ code: String) -> [String] { Sketch.issues(in: run(code).picture(on: CGSize(width: 2560, height: 1440), source: code)) }
        for fine in ["canvas(); rect(100, 100, 800, 400)", "canvas(); circle(0, 0, 200); rect(0, 300, 1000, 300)", "rect(40, 40, 2480, 1360)", "canvas(); rect(50, 50, 900, 500); text('One', 200, 200); text('Two', 200, 260)"] { #expect(issues(fine).isEmpty, "\(fine) \(issues(fine))") }
        #expect(issues("line(0, 0, 2600, 100)").first?.contains("outside the screen") == true)
        #expect(issues("canvas(); rect(1200, 100, 800, 400)").first?.contains("outside the canvas") == true)
        #expect(issues("canvas(); rect(450, 280, 40, 40)").first?.contains("covers only") == true)
        #expect(issues("canvas(); rect(50, 50, 900, 500); text('Monday', 200, 200); text('Tuesday', 210, 205)").first?.contains("overlaps") == true)
        #expect(issues("canvas(); rect(50, 50, 900, 500, {stroke: 'white'}); text('Hidden', 500, 300, '#1F2937')").first?.contains("hardly be seen") == true)
        #expect(issues("canvas(); rect(50, 50, 900, 500, 'white'); text('Seen', 500, 300, '#1F2937')").isEmpty)
        #expect(issues("text('tiny', 200, 200, {size: 6})").first?.contains("too small") == true)
    }

    @Test func pointingIsMeasured() throws {
        func answer(_ size: CGSize, _ format: (CGFloat) -> String) -> String {
            Pointing.targets.map { t in [t.area.minX / Pointing.size.width * size.width, t.area.minY / Pointing.size.height * size.height, t.area.maxX / Pointing.size.width * size.width, t.area.maxY / Pointing.size.height * size.height].map(format).joined(separator: ",") }.joined(separator: "\n")
        }
        let whole: (CGFloat) -> String = { String(Int($0.rounded())) }
        #expect(try #require(Pointing.mistake(answer(Pointing.size, whole), .pixels)) < 0.001)
        #expect(try #require(Pointing.mistake(answer(CGSize(width: 1000, height: 1000), whole), .grid1000)) < 0.002)
        #expect(try #require(Pointing.mistake(answer(CGSize(width: 1, height: 1)) { String(format: "%.3f", $0) }, .fraction)) < 0.002)
        // Told to use pixels, but answering on a grid.
        #expect(try #require(Pointing.mistake(answer(CGSize(width: 1000, height: 1000), whole), .pixels)) > 0.05)
        #expect(Pointing.mistake("I can't see it", .pixels) == nil)
    }
}

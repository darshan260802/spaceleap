import CoreGraphics
import Testing
@testable import AssistantCore

@Suite struct CommandTests {
    @Test(arguments: [
        ("click e12", Command.click(.click, .element("e12"))),
        ("double 10,20 \"Song\"", .click(.double, .point(CGPoint(x: 10, y: 20), "Song"))),
        ("right e1", .click(.right, .element("e1"))),
        ("drag e1 to e2", .drag(from: .element("e1"), to: .element("e2"))),
        ("scroll down 8 e3", .scroll(.down, amount: 8, .element("e3"))),
        ("scroll up", .scroll(.up, amount: 5, nil)),
        ("type \"a \\\"b\\\" \\\\ \\n\\t\"", .type("a \"b\" \\ \n\t", into: nil)),
        ("type e4 \"hi\"", .type("hi", into: "e4")),
        ("fill e4 \"\"", .fill("", into: "e4")),
        ("key cmd+shift+s", .key(KeyCombo(key: "s", command: true, shift: true))),
        ("key cmd++", .key(KeyCombo(key: "+", command: true))),
        ("key enter", .key(KeyCombo(key: "return"))),
        ("look 1,2,30,40", .look(CGRect(x: 1, y: 2, width: 29, height: 38))),
        ("wait 90000", .wait(milliseconds: 5000)),
        ("expect gone \"Loading\"", .expect(.gone, "Loading")),
        ("done", .done("Done")),
        ("point e4 \"This one\"", .mark(.around(.point, .element("e4"), "This one"))),
        ("circle 10,20 \"logo\" \"Here\"", .mark(.around(.circle, .point(CGPoint(x: 10, y: 20), "logo"), "Here"))),
        ("box e2", .mark(.around(.box, .element("e2"), ""))),
        ("arrow 1,2 to 3,4 \"Drag\"", .mark(.line([CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)], isArrow: true, "Drag"))),
        ("draw 1,2 3,4 5,6", .draw),
        ("clear", .clearMarks), ("watch", .watch),
        ("circle 300,80,420,210 \"Face\"", .mark(.region(.circle, CGRect(x: 300, y: 80, width: 120, height: 130), "Face", inCloseUp: false))),
        ("box zoom 1,2,30,40 \"Logo\" keep", .mark(.region(.box, CGRect(x: 1, y: 2, width: 29, height: 38), "Logo", inCloseUp: true), lasts: true)),
        ("draw", .draw),
        ("stroke 1,2 3,4 5,6", .stroke([CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4), CGPoint(x: 5, y: 6)])),
        ("shade 12 0,0 9,0 9,9", .shade([CGPoint(x: 0, y: 0), CGPoint(x: 9, y: 0), CGPoint(x: 9, y: 9)], gap: 12)),
        ("grid 3x3", .mark(.grid(nil, columns: 3, rows: 3), lasts: true)),
        ("grid 10,20,310,220 4x2 keep", .mark(.grid(CGRect(x: 10, y: 20, width: 300, height: 200), columns: 4, rows: 2), lasts: true)),
        ("write g1.5 \"X\"", .mark(.write(.cell("g1", 5), "X", size: nil))), ("write 30,40 \"Hi\" 60 keep", .mark(.write(.at(CGPoint(x: 30, y: 40)), "Hi", size: 60), lasts: true)),
        ("erase g1.5", .mark(.erase("g1.5"))),
        ("url \"https://a.com\" \"Safari\" new", .url("https://a.com", browser: "Safari", newTab: true)),
        ("url \"https://a.com\" new", .url("https://a.com", browser: nil, newTab: true)),
    ])
    func parses(_ line: String, _ expected: Command) throws {
        #expect(try CommandParser.parse(line) == expected)
    }

    @Test(arguments: ["click", "click 10,20", "click 10,20 \"\"", "click foo", "type hello", "type \"open", "key cmd+banana", "look 5,5,1,1", "grid", "grid 3", "grid 0x3", "write \"X\"", "circle zoom e4", "circle 9,9,1,1", "arrow e1 to e2", "point \"x\"", "dance e1", "click e1 e2"])
    func rejects(_ line: String) {
        #expect(throws: CommandError.self) { try CommandParser.parse(line) }
    }

    @Test func chunksGiveTheSameCommands() {
        let text = "```\nclick e1\n\ntype \"héllo 👋\"\nkey cmd+s\n```\n"
        var whole = CommandStream(), pieces = CommandStream()
        let expected = whole.feed(text)
        let actual = text.flatMap { pieces.feed(String($0)) }
        #expect(expected.count == 3)
        #expect(actual == expected)
    }

    @Test func unfinishedLineWaitsForFinish() {
        var stream = CommandStream()
        #expect(stream.feed("click e1\nclick e2").count == 1)
        #expect(stream.finish().map(\.source) == ["click e2"])
        #expect(stream.finish().isEmpty)
    }
}

@Suite struct ScreenTests {
    @Test func imageFitsWithoutProviderResizing() {
        #expect(ImageSizer.fit(CGSize(width: 2560, height: 1664), maxWidth: 1280) == CGSize(width: 1280, height: 832))
        #expect(ImageSizer.fit(CGSize(width: 800, height: 600), maxWidth: 1280) == CGSize(width: 800, height: 600))
        for size in [CGSize(width: 1440, height: 2560), CGSize(width: 5120, height: 1440), CGSize(width: 3000, height: 3000)] {
            let fit = ImageSizer.fit(size, maxWidth: 1568)
            #expect(max(fit.width, fit.height) <= 1568)
            #expect((fit.width / 28).rounded(.up) * (fit.height / 28).rounded(.up) <= 1568)
        }
    }

    @Test func coordinatesMapBothWays() {
        let snapshot = Fixture.snapshot()
        #expect(snapshot.screenPoint(fromModel: CGPoint(x: 500, y: 500), space: .grid1000) == CGPoint(x: 640, y: 416))
        #expect(snapshot.screenPoint(fromModel: CGPoint(x: 640, y: 416), space: .pixels) == CGPoint(x: 640, y: 416))
        #expect(snapshot.screenPoint(fromModel: CGPoint(x: 1281, y: 5), space: .pixels) == nil)
        #expect(snapshot.modelPoint(fromScreen: CGPoint(x: 640, y: 416), space: .grid1000) == CGPoint(x: 500, y: 500))
    }

    @Test func addressBarsAreUnderstood() {
        #expect(Site.address(shown: "youtube.com/results?search_query=lofi").flatMap(Site.name) == "youtube.com")
        #expect(Site.address(shown: "https://www.example.co.in/a").flatMap(Site.name) == "example.co.in")
        #expect(Site.address(shown: "chrome://newtab/")?.absoluteString == "chrome://newtab/")
        for words in ["", "lofi songs", "cats", "3.5"] { #expect(Site.address(shown: words) == nil, "\(words)") }
    }

    @Test func passwordsNeverReachThePrompt() {
        var snapshot = Fixture.snapshot()
        snapshot.elements = [ScreenElement(id: "e1", role: "field", label: "Password", value: "hunter2", frame: .zero, isSecure: true)]
        #expect(!PromptBuilder().request(task: "t", journal: [], snapshot: snapshot).text.contains("hunter2"))
    }
}

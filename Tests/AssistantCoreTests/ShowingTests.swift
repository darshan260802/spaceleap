import CoreGraphics
import Testing
@testable import AssistantCore

@Suite struct ShowingTests {
    @Test func thingsWithoutNamesAreFoundByTheirOutline() {
        let width = 300, height = 120
        var grey = [UInt8](repeating: 40, count: width * height)
        func fill(_ box: CGRect, _ value: UInt8) { for y in Int(box.minY)..<Int(box.maxY) { for x in Int(box.minX)..<Int(box.maxX) { grey[y * width + x] = value } } }
        // Three icons in a row, one of them in two pieces, a hairline and a speck.
        let icons = [CGRect(x: 20, y: 6, width: 24, height: 12), CGRect(x: 70, y: 4, width: 18, height: 18), CGRect(x: 120, y: 5, width: 30, height: 14)]
        icons.forEach { fill($0, 230) }
        fill(CGRect(x: 77, y: 4, width: 2, height: 18), 40)
        fill(CGRect(x: 0, y: 40, width: 300, height: 1), 200)
        fill(CGRect(x: 200, y: 80, width: 3, height: 3), 255)
        let found = Spots.find(in: grey, width: width, height: height)
        #expect(found.count == 3)
        for (box, icon) in zip(found, icons) { #expect(abs(box.minX - icon.minX) <= 1 && abs(box.maxX - icon.maxX) <= 1 && abs(box.minY - icon.minY) <= 1 && abs(box.maxY - icon.maxY) <= 1, "\(box)") }
        #expect(Spots.find(in: [], width: 0, height: 0).isEmpty && Spots.find(in: grey, width: 5, height: 5).isEmpty)
    }

    @Test func fractionsAreUnderstoodWhateverWasAskedFor() {
        let shown = Fixture.snapshot()
        #expect(shown.screenPoint(fromModel: CGPoint(x: 0.5, y: 0.25), space: .pixels) == CGPoint(x: 640, y: 208))
        #expect(shown.screenPoint(fromModel: CGPoint(x: 640, y: 208), space: .pixels) == CGPoint(x: 640, y: 208))
        #expect(shown.screenPoint(fromModel: CGPoint(x: 640, y: 208), space: .fraction) == nil)
    }

    @Test func menuBarIconsGetNames() {
        func name(_ title: String = "", _ description: String = "", _ value: String = "", _ identifier: String = "", app: String = "Control Center", system: Bool = true) -> String {
            let found = StatusItems.name(title: title, description: description, value: value, identifier: identifier, app: app, isSystem: system)
            return found.label + "|" + found.value
        }
        #expect(name("", "Battery", "100%", "com.apple.menuextra.battery") == "Battery|100%")
        #expect(name("", "Wi‑Fi, connected, 3 bars") == "Wi‑Fi|connected, 3 bars")
        #expect(name("100%", "", "", "com.apple.menuextra.battery") == "Battery|100%")
        #expect(name("", "", "Sun 27 Dec", "com.apple.menuextra.clock") == "Clock|Sun 27 Dec")
        #expect(name("", "", "", "com.apple.TextInputMenuAgent") == "Text Input Menu|")
        // As read from the user's Mac: the same icon twice, and a second display.
        let read = [2290, 2290, 2328, 2328, 4038].map { ScreenElement(id: "", role: "icon", label: "Battery", frame: CGRect(x: $0, y: 0, width: 26, height: 30)) }
        #expect(StatusItems.unique(read) == [0, 2, 4])
        #expect(name("2", app: "Access", system: false) == "Access|2" && name("Access", app: "Access", system: false) == "Access|")
    }

    private func element(_ id: String, _ role: String, _ label: String, _ frame: CGRect = CGRect(x: 0, y: 0, width: 60, height: 24), place: String = "") -> ScreenElement {
        var element = ScreenElement(id: id, role: role, label: label, frame: frame)
        element.place = place
        return element
    }

    /// The three mistakes the user sent screenshots of.
    @Test(arguments: [("OK button here", "text", "The first release of Spaceleap: say what you need, and it does it in your Mac's apps"), ("Human face here", "menu", "RSCode"), ("Download icon", "icon", "awsinstance")])
    func aLabelThatDoesNotFitIsNoticed(_ label: String, _ role: String, _ name: String) { #expect(Showing.contradicts(label, element("e1", role, name))) }

    @Test(arguments: [("OK button here", "button", "OK"), ("This one", "text", "Anything"), ("Export", "button", "Export…"), ("Downloads folder", "icon", "Downloads"), ("Click here first", "link", "Pricing"),
                      ("Save your work", "button", "Save"), ("Settings", "button", "Setting"), ("Your calendar", "image", "Calendar, December")])
    func labelsThatFitPass(_ label: String, _ role: String, _ name: String) { #expect(!Showing.contradicts(label, element("e1", role, name)), "\(label) / \(name)") }

    @Test func whatMacOSRecognisedBeatsAGuess() {
        let face = element("e9", "picture", "human face", CGRect(x: 436, y: 58, width: 165, height: 164)), other = element("e2", "picture", "human face", CGRect(x: 1200, y: 700, width: 100, height: 100))
        #expect(Showing.known("Human face", in: CGRect(x: 380, y: 50, width: 330, height: 160), from: [other, face])?.id == "e9")
        #expect(Showing.known("Coffee cup", in: CGRect(x: 380, y: 50, width: 330, height: 160), from: [face]) == nil)
        #expect(Showing.known("Human face", in: CGRect(x: 0, y: 600, width: 100, height: 100), from: [face]) == nil)
    }

    @Test func requestsAreSorted() {
        for request in ["Which button do I press?", "Circle the human face", "draw a tic tac toe board", "show me how to export"] { #expect(Showing.isAsked(request), "\(request)") }
        for request in ["open notes", "scroll down", "reply yes to Priya"] { #expect(!Showing.isAsked(request), "\(request)") }
        #expect(Showing.shouldLast("let's play a game of tic tac toe") && Showing.shouldLast("draw a circle and keep it there"))
        #expect(!Showing.shouldLast("circle the save button"))
    }

    @Test func squaresAreNumberedLikeReading() throws {
        var board = Drawing(id: "g1", kind: "grid", rect: CGRect(x: 100, y: 100, width: 300, height: 300), columns: 3, rows: 3, cells: [5: "X", 1: "O"])
        #expect(board.cell(1) == CGRect(x: 100, y: 100, width: 100, height: 100) && board.cell(6) == CGRect(x: 300, y: 200, width: 100, height: 100))
        #expect(board.cell(0) == nil && board.cell(10) == nil)
        var screen = Fixture.snapshot()
        screen.drawings = [board]
        let text = PromptBuilder().request(task: "X in the corner", journal: [], snapshot: screen).text
        #expect(text.contains("g1 grid at 100,100,400,400, 3x3") && text.contains("   O 2 3\n   4 X 6\n   7 8 9"))
        board.columns = 0
        #expect(board.cell(1) == nil)
    }

    @Test func windowsInFrontHideWhatIsBehind() {
        let page = Layer(id: 1, owner: 10, name: "Brave", level: 0, frame: CGRect(x: 0, y: 0, width: 1000, height: 800)), alert = Layer(id: 2, owner: 20, name: "Alert", level: 8, frame: CGRect(x: 400, y: 100, width: 300, height: 200))
        let layers = [alert, page]
        #expect(Layers.covering(1, frame: page.frame, owner: 10, in: layers) == [alert])
        #expect(Layers.hides(CGRect(x: 500, y: 180, width: 40, height: 20), of: 1, in: layers) && !Layers.hides(CGRect(x: 50, y: 180, width: 40, height: 20), of: 1, in: layers))
        #expect(!Layers.hides(CGRect(x: 500, y: 180, width: 40, height: 20), of: 2, in: layers))
        #expect(Layers.hides(CGRect(x: 50, y: 180, width: 40, height: 20), of: nil, in: layers) && !Layers.hides(CGRect(x: 1200, y: 180, width: 40, height: 20), of: nil, in: layers))
        #expect(Layers.top(at: CGPoint(x: 500, y: 180), in: layers)?.owner == 20)
        #expect(!Layers.isWindow(Layer(id: 3, owner: 1, name: "Dock", level: 20, frame: page.frame)))
    }

    @Test func theSameThingListedTwiceIsNotATie() {
        let button = element("e1", "button", "OK", CGRect(x: 100, y: 100, width: 200, height: 30)), text = ScreenElement(id: "e2", role: "text", label: "OK", frame: CGRect(x: 190, y: 106, width: 20, height: 14), source: .text), far = element("e3", "button", "OK", CGRect(x: 600, y: 100, width: 60, height: 30))
        #expect(Reflex.pick("ok button", from: [text, button], isShowing: true)?.id == "e1")
        #expect(Reflex.pick("ok button", from: [text, button, far], isShowing: true) == nil)
        #expect(Reflex.pick("human face", from: [element("e5", "picture", "human face")], isShowing: true)?.id == "e5")
    }

    @Test func aGameNeedsNoModelToBegin() throws {
        for request in ["Draw a tic tac toe board", "let's play tic tac toe", "Draw tic-tac-toe."] {
            #expect(try #require(Instant.plan(for: request, app: { _ in nil }), "\(request)").steps.map(\.line) == ["clear", "grid 3x3"])
        }
        for request in ["Clear the board.", "clear", "remove the drawings"] { #expect(Instant.plan(for: request, app: { _ in nil })?.steps.map(\.line) == ["clear"], "\(request)") }
        #expect(Instant.plan(for: "search for how to win tic tac toe and open the first one", app: { _ in nil })?.steps.map(\.line) != ["clear", "grid 3x3"])
    }

    @Test(arguments: [("search how to cook rice", false), ("open the game", false), ("play which one is newest", false), ("find the save button", true), ("how do I export this", true),
                      ("open mail and show me where drafts are", true), ("draw a cat", true), ("send this to Sam", false)])
    func instructionsAreNotRequestsToBeShown(_ request: String, _ expected: Bool) { #expect(Showing.isAsked(request) == expected) }
}

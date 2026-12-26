import CoreGraphics
import Foundation
import Testing
@testable import AssistantCore

@Suite struct WebTests {
    @Test(arguments: [
        ("Search YouTube for lofi songs.", "https://www.youtube.com/results?search_query=lofi%20songs"),
        ("search for the lofi songs on YouTube", "https://www.youtube.com/results?search_query=lofi%20songs"),
        ("Google rock & roll", "https://www.google.com/search?q=rock%20%26%20roll"),
        ("open youtube", "https://www.youtube.com/"), ("Go to youtube.com", "https://www.youtube.com/"),
    ])
    func namedSites(_ request: String, _ address: String) throws {
        let plan = try #require(Web.plans(for: request).first)
        #expect(plan.steps.map(\.line) == ["url \"\(address)\""])
        #expect(plan.startSite == nil)
    }

    @Test func otherwiseTheSiteInFrontIsMeant() throws {
        let plans = Web.plans(for: "search for jazz")
        #expect(plans.allSatisfy { $0.startSite != nil })
        #expect(plans.first { $0.startSite == "youtube.com" }?.steps[0].line == "url \"https://www.youtube.com/results?search_query=jazz\"")
        #expect(plans.contains { $0.startSite == "amazon.in" })
    }

    @Test(arguments: ["search for lofi and play the first one", "open notes", "write about youtube", "search"])
    func theRestGoesOn(_ request: String) { #expect(Web.plans(for: request).isEmpty) }

    @Test(arguments: [("play the first one", 1), ("Play first.", 1), ("play 3rd", 3), ("open the second result", 2), ("click on the fifth video", 5)])
    func positions(_ request: String, _ expected: Int) { #expect(Ordinal.position(in: request) == expected) }

    @Test(arguments: ["play the first song by Adele", "first", "open the first tab", "play it"])
    func notPositions(_ request: String) { #expect(Ordinal.position(in: request) == nil) }

    /// Two rows of videos, with a menu heading, a short and a heading that isn't a link, listed out of order.
    private var results: [ScreenElement] {
        var list: [ScreenElement] = []
        func add(_ name: String, _ x: CGFloat, _ y: CGFloat, _ path: String?) {
            let frame = CGRect(x: x, y: y, width: 200, height: 40)
            list.append(ScreenElement(id: "h\(name)", role: "heading", label: name, frame: frame))
            guard let path else { return }
            var link = ScreenElement(id: name, role: "link", label: name, frame: frame)
            link.destination = URL(string: "https://www.youtube.com\(path)")
            list.append(link)
        }
        add("D", 300, 400, "/watch?v=4"); add("Explore", 0, 0, nil); add("Short", 0, 60, "/shorts/1"); add("A", 0, 100, "/watch?v=1")
        add("C", 0, 402, "/watch?v=3"); add("B", 300, 104, "/watch?v=2")
        return list
    }

    @Test func resultsAreCountedInReadingOrder() {
        #expect((1...4).map { Ordinal.pick($0, from: results)?.id } == ["A", "B", "C", "D"])
        #expect(Ordinal.pick(5, from: results) == nil)
        #expect(Ordinal.pick(1, from: Array(results.prefix(2))) == nil)
    }

    @Test func aReadablePageNeedsNoPicture() {
        var page = Snapshot(appName: "Brave", bundleID: "b")
        page.page = URL(string: "https://youtube.com")
        page.elements = (0..<30).map { ScreenElement(id: "e\($0)", role: "button", label: "B\($0)", frame: .zero) }
        #expect(!page.isWellDescribed)
        page.elements.append(ScreenElement(id: "x", role: "link", label: "Video", frame: .zero))
        #expect(page.isWellDescribed)
        page.elements += (0..<30).map { ScreenElement(id: "n\($0)", role: "button", label: "", frame: .zero) }
        #expect(!page.isWellDescribed)
    }
}

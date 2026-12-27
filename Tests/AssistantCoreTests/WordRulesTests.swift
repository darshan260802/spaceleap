import Foundation
import Testing
@testable import AssistantCore

@Suite struct WordRulesTests {
    private func line(_ request: String) -> String? {
        guard let plan = Instant.plan(for: request, app: { _ in nil }), plan.steps.allSatisfy({ $0.target == nil }) else { return nil }
        return plan.steps.first?.line
    }

    @Test(arguments: [("Give me a fresh tab, please.", "key cmd+t"), ("take me to the next tab over", "key ctrl+tab"), ("slide over one tab to the left", "key ctrl+shift+tab"),
                      ("head to the top of this page", "key cmd+up"), ("scroll right down to the bottom", "key cmd+down"), ("can you zoom in for me", "key cmd++"),
                      ("zoom further out", "key cmd+-"), ("keep scrolling down", "scroll down 12"), ("scroll up just a little more", "scroll up 5"), ("scroll all the way down", "key cmd+down")])
    func knowsOtherWordings(_ request: String, _ expected: String) throws {
        #expect(line(request) == expected)
        _ = try CommandParser.parse(expected)
        #expect(Instant.plan(for: request, app: { _ in nil })?.isOpenEnded == true)
    }

    @Test(arguments: ["move this tab to the right", "move the tab to the left", "take this to the top", "close the next tab", "open gmail in a new tab", "open a new tab and search for flights", "don't scroll down",
                      "scroll down to the comments", "zoom in on the map", "go to the top right", "what's at the top of the page", "scroll the sidebar down", "which tab was i on before", "start a zoom meeting"])
    func leavesTheRestToTheModel(_ request: String) { #expect(line(request) == nil) }

    /// The labelled requests the rules were chosen with. None may be taken for something it isn't.
    @Test func nothingInTheTestSetIsMisread() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../scripts/tiny-model-eval/requests.txt")
        let lines = ["newTab": ["key cmd+t"], "nextTab": ["key ctrl+tab"], "previousTab": ["key ctrl+shift+tab"], "scrollDown": ["scroll down 12", "scroll down 5"], "scrollUp": ["scroll up 12", "scroll up 5"],
                     "scrollTop": ["key cmd+up"], "scrollBottom": ["key cmd+down"], "zoomIn": ["key cmd++"], "zoomOut": ["key cmd+-"]]
        let ours = Set(lines.values.joined())
        var label = "", known = 0, asked = 0
        for row in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") where !row.hasPrefix("# ") {
            if row.hasPrefix("## ") { label = String(row.split(separator: " ").last!); continue }
            let found = line(String(row)).flatMap { ours.contains($0) ? $0 : nil }
            if label != "none" { asked += 1 }
            guard let found else { continue }
            #expect(lines[label]?.contains(found) == true, "\(row) was read as \(found)")
            known += 1
        }
        #expect(known * 2 > asked, "only \(known) of \(asked)")
    }
}

import CoreGraphics
import Testing
@testable import AssistantCore

@Suite struct NoughtsTests {
    private func board(_ cells: [Int: String] = [:]) -> [Drawing] { [Drawing(id: "g1", kind: "grid", rect: CGRect(x: 0, y: 0, width: 300, height: 300), columns: 3, rows: 3, cells: cells, lasts: true)] }

    @Test(arguments: [("Draw X on center", 5), ("X in the top left", 1), ("top right corner", 3), ("put it in the middle", 5), ("bottom middle", 8), ("left middle", 4), ("Square 7.", 7), ("number eight", 8), ("middle right", 6)])
    func squaresAreUnderstood(_ request: String, _ square: Int) throws {
        #expect(Noughts.square(in: Instant.normal(request).split(separator: " ").map(String.init)) == square)
        #expect(try #require(Noughts.plan(for: request, on: board())).steps.first?.line == "write g1.\(square) \"X\"")
    }

    @Test(arguments: ["open the left tab", "top", "scroll to the top right of the page", "what is in the middle", "3 or 4", "12"])
    func otherRequestsAreLeftAlone(_ request: String) { #expect(Noughts.plan(for: request, on: board()) == nil) }

    @Test func withoutABoardNothingIsPlayed() { #expect(Noughts.plan(for: "X in the center", on: []) == nil) }

    @Test func takenSquaresAreRefused() throws {
        let plan = try #require(Noughts.plan(for: "center", on: board([5: "O", 1: "X"])))
        #expect(plan.steps.isEmpty && plan.summary.contains("already"))
    }

    @Test func winsAndDrawsAreCalled() throws {
        #expect(try #require(Noughts.plan(for: "top right", on: board([1: "X", 2: "X", 5: "O", 9: "O"]))).summary.contains("You win"))
        let lost = try #require(Noughts.plan(for: "square 9", on: board([1: "O", 2: "O", 4: "X", 7: "X"])))
        #expect(lost.steps.last?.line == "write g1.3 \"O\"" && lost.summary.contains("I win"))
        #expect(Noughts.plan(for: "center", on: board([1: "X", 2: "X", 3: "X"])) == nil)
        #expect(try #require(Noughts.plan(for: "again", on: board([1: "X"]))).steps.map(\.line) == ["erase g1", "grid 3x3"])
    }

    /// Every game a person could play against it.
    @Test func itNeverLoses() {
        func play(_ cells: [Int: String]) -> Bool {
            for square in 1...9 where cells[square] == nil {
                var next = cells
                next[square] = "X"
                if Noughts.winner(next) == "X" { return false }
                guard next.count < 9, let reply = Noughts.best(next) else { continue }
                guard next[reply] == nil else { return false }
                next[reply] = "O"
                if Noughts.winner(next) == nil, !play(next) { return false }
            }
            return true
        }
        #expect(play([:]))
    }
}

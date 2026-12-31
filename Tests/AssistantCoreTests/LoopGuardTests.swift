import Testing
@testable import AssistantCore

@Suite struct LoopGuardTests {
    private func answers(_ turns: [(actions: [String], screen: Int, hasFailed: Bool)]) -> [LoopGuard.Answer] {
        var guardian = LoopGuard()
        return turns.map { guardian.turn($0.actions, screen: $0.screen, hasFailed: $0.hasFailed) }
    }

    /// Seen live: 25 requests in three and a half minutes, each with the same steps and the same check that failed.
    @Test func theSameStepsThatFailFromTheSameScreenEndTheTask() {
        #expect(answers(Array(repeating: (["click Play"], 1, true), count: 3)) == [.goOn, .warn, .stop])
    }

    @Test func goingBackAndForthIsALoopToo() {
        #expect(answers([(["a"], 1, true), (["b"], 2, true), (["a"], 1, true), (["b"], 2, true), (["a"], 1, true)]).last == .stop)
    }

    /// A clock or a video changes the screen all the time.
    @Test func aScreenThatMovesOnlyTakesLonger() {
        let found = answers((1...6).map { (["click Play"], $0, true) })
        #expect(found.last == .stop && !found.dropLast().contains(.stop) && found.contains(.warn))
    }

    /// Slightly different clicks that all lead nowhere.
    @Test func manyFailuresInARowOnOneScreenEndIt() {
        #expect(answers((1...5).map { (["click \($0),40"], 1, true) }) == [.goOn, .goOn, .goOn, .warn, .stop])
    }

    @Test func stepsThatWorkMayBeRepeated() {
        // "Next" ten times, on another page each time.
        #expect(!answers((1...20).map { (["click Next"], $0, false) }).contains { $0 != .goOn })
        // A key in a game, whose screen has no elements to compare.
        #expect(!answers(Array(repeating: (["key right"], 1, false), count: 5)).contains(.stop))
        // Looking for something further down.
        #expect(!answers((1...10).map { (["scroll down"], $0, true) }).contains(.stop))
    }

    @Test func aTurnWithoutStepsIsNotItsBusiness() { #expect(!answers(Array(repeating: ([], 1, false), count: 9)).contains { $0 != .goOn }) }
}

import Testing
@testable import AssistantCore

struct PiecesTests {
    /// The first answer used to restart the task, and the answer for the next piece was then thrown away as belonging to an old one.
    @Test func noPieceIsLostWhenAnotherIsSettledFirst() {
        var pieces = SpokenPieces<String>()
        let second = pieces.add("with Sam"), third = pieces.add("at five")
        #expect(pieces.settle(second, isMeant: true).map(\.piece) == ["with Sam"])
        #expect(!pieces.isEmpty)
        #expect(pieces.settle(third, isMeant: true).map(\.piece) == ["at five"])
        #expect(pieces.isEmpty)
    }

    @Test func theyComeOutInTheOrderTheyWereSaid() {
        var pieces = SpokenPieces<String>()
        let first = pieces.add("a"), second = pieces.add("b"), third = pieces.add("c")
        #expect(pieces.settle(third, isMeant: true).isEmpty)
        #expect(pieces.settle(first, isMeant: true).map(\.piece) == ["a"])
        let rest = pieces.settle(second, isMeant: false)
        #expect(rest.map(\.piece) == ["b", "c"] && rest.map(\.isMeant) == [false, true])
    }

    @Test func answersForAnEndedRequestChangeNothing() {
        var pieces = SpokenPieces<String>()
        let old = pieces.add("old")
        pieces.clear()
        let new = pieces.add("new")
        #expect(old != new && pieces.settle(old, isMeant: true).isEmpty && !pieces.isEmpty)
    }

    /// Its own voice can leak into the microphone, so without a learned voice nothing said over a reply counts.
    @Test func onlyTheUsersOwnVoiceCountsOverAReply() {
        #expect(SpeakerCheck.countsOverReply(.sure, knowsVoice: true))
        #expect(!SpeakerCheck.countsOverReply(.sure, knowsVoice: false))
        for verdict in [SpeakerCheck.Verdict.user, .unclear, .stranger] { #expect(!SpeakerCheck.countsOverReply(verdict, knowsVoice: true)) }
    }

    /// A step dropped because the user went on talking still has to be done.
    @Test func theModelIsToldWhatBecomesOfDroppedSteps() {
        #expect(PromptBuilder().instructions.contains("USER SAYS"))
    }
}

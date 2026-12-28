import Testing
@testable import AssistantCore

@Suite struct VoicePiecesTests {
    /// Frames of 512 samples at 16 kHz. Speech from each person, with a short breath between them.
    private func pieces(_ seconds: [Double], breath: Int = 5) -> (VoicePieces, [Range<Int>]) {
        var frames: [Int] = [], place = 10, parts: [Range<Int>] = []
        for length in seconds {
            let count = Int(length * 16_000) / 512, start = place * 512
            frames += (0..<count).map { (place + $0) * 512 }
            place += count
            parts.append(start..<(place * 512))
            place += breath
        }
        return (VoicePieces(spoken: frames, frame: 512, rate: 16_000), parts)
    }

    /// How alike each window is, in proportion to how much of it the user spoke.
    private func likeness(_ pieces: VoicePieces, user: Range<Int>, of total: Int) -> [Double] {
        pieces.windows.map { window in 0.3 + 0.5 * Double(window.clamped(to: user).count) / Double(window.count) }
    }

    @Test func keepsTheUserWhenAFriendGoesOn() throws {
        let (pieces, parts) = pieces([3, 4])
        let count = 3 * 16_000 / 512
        let kept = try #require(pieces.kept(likeness(pieces, user: 0..<count, of: 0), limit: 0.5))
        #expect(kept == [0..<parts[1].lowerBound])
    }

    @Test func keepsTheUserAfterAFriend() throws {
        let (pieces, parts) = pieces([4, 3])
        let first = 4 * 16_000 / 512
        let kept = try #require(pieces.kept(likeness(pieces, user: first..<(first + 200), of: 0), limit: 0.5))
        #expect(kept.count == 1 && kept[0].lowerBound == parts[1].lowerBound && kept[0].upperBound == parts[1].upperBound)
    }

    /// The cut comes so soon after the change that no window holds only the friend.
    @Test func aCutLeavesNothingOfTheFriend() throws {
        let (pieces, parts) = pieces([3, 1.2])
        let mine = likeness(pieces, user: 0..<(3 * 16_000 / 512), of: 0)
        #expect(pieces.kept(mine, limit: 0.45) == nil)
        #expect(pieces.kept(mine, limit: 0.45, endsWithOther: true) == [0..<parts[1].lowerBound])
    }

    @Test func oneVoiceIsLeftAlone() {
        let (pieces, _) = pieces([5])
        #expect(pieces.kept(pieces.windows.map { _ in 0.8 }, limit: 0.5) == nil)
        #expect(pieces.kept(pieces.windows.map { _ in 0.2 }, limit: 0.5) == [])
        // A moment that sounds a little less like the user is no reason to drop their words.
        #expect(pieces.kept(pieces.windows.indices.map { $0 == 2 ? 0.35 : 0.8 }, limit: 0.5) == nil)
    }

    @Test func aPhraseCanLeaveOneOutAndKeepTheRest() {
        var book = PhraseBook()
        book.update("Open YouTube", isFinal: true, phrase: 1)
        book.update("so he said", isFinal: false, phrase: 2)
        #expect(book.text(except: 2) == "Open YouTube")
        #expect(book.take(except: 2) == "Open YouTube" && book.text == "so he said")
    }
}

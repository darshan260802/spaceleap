import Testing
@testable import MacBotCore

@Suite struct VoiceTests {
    /// Feeds 20 ms frames and returns the time of each event.
    private func events(_ gate: inout VoiceGate, _ parts: [(level: Double, seconds: Double)]) -> [(VoiceGate.Event, Double)] {
        var time = 0.0, found: [(VoiceGate.Event, Double)] = []
        for part in parts {
            for _ in 0..<Int((part.seconds / 0.02).rounded()) {
                time += 0.02
                if let event = gate.hear(level: part.level, seconds: 0.02) { found.append((event, time)) }
            }
        }
        return found
    }

    @Test func opensQuicklyAndClosesAfterAPause() {
        var gate = VoiceGate()
        let found = events(&gate, [(0.001, 1), (0.05, 1), (0.001, 1)])
        #expect(found.map(\.0) == [.began, .ended])
        #expect(found[0].1 < 1.1)
        #expect(found[1].1 > 2.25 && found[1].1 < 2.35)
    }

    @Test func shortGapsAndClicksDoNotCount() {
        var gate = VoiceGate()
        #expect(events(&gate, [(0.05, 0.5), (0.001, 0.2), (0.05, 0.5)]).map(\.0) == [.began])
        var other = VoiceGate()
        #expect(events(&other, [(0.001, 0.5), (0.3, 0.04), (0.001, 0.5)]).isEmpty)
    }

    @Test func steadyNoiseStopsCountingAsSpeech() {
        var gate = VoiceGate()
        _ = events(&gate, [(0.012, 25)])
        #expect(events(&gate, [(0.012, 5)]).isEmpty)
        #expect(events(&gate, [(0.08, 0.5)]).map(\.0) == [.began])
    }

    @Test func turnKeepsSettledWordsAndReplacesLiveOnes() {
        var turn = SpokenTurn()
        turn.update("Open the", isFinal: false)
        turn.update("Open the Notes app.", isFinal: true)
        turn.update("and cre", isFinal: false)
        #expect(turn.text == "Open the Notes app. and cre")
        turn.update("And create a note called", isFinal: true)
        #expect(turn.patience > 1)
        turn.update("shopping.", isFinal: true)
        #expect(turn.patience == 0)
        #expect(turn.take() == "Open the Notes app. And create a note called shopping.")
        #expect(turn.text.isEmpty)
    }

    @Test func intentsDependOnTheSituation() {
        #expect(VoiceIntent.read("Stop.", in: .working) == .stop)
        #expect(VoiceIntent.read("Stop the music.", in: .working) == .say("Stop the music."))
        #expect(VoiceIntent.read("Yeah.", in: .idle) == .ignore)
        #expect(VoiceIntent.read("Yes.", in: .asking) == .say("Yes."))
        #expect(VoiceIntent.read("Yes.", in: .confirming) == .ignore)
        #expect(VoiceIntent.read("Go ahead.", in: .confirming) == .allow)
        #expect(VoiceIntent.read("Don’t allow!", in: .confirming) == .deny)
        #expect(VoiceIntent.read("Go ahead.", in: .idle) == .say("Go ahead."))
        #expect(VoiceIntent.read(" … ", in: .asking) == .ignore)
    }
}

import Testing
@testable import AssistantCore

@Suite struct SpeechTests {
    /// Feeds 32 ms frames and returns the time of each event.
    private func events(_ parts: [(probability: Double, seconds: Double)]) -> [(VoiceGate.Event, Double)] {
        var gate = SpeechGate(), time = 0.0, found: [(VoiceGate.Event, Double)] = []
        for part in parts {
            for _ in 0..<Int((part.seconds / 0.032).rounded()) {
                time += 0.032
                if let event = gate.hear(probability: part.probability, seconds: 0.032) { found.append((event, time)) }
            }
        }
        return found
    }

    @Test func opensOnSpeechAndClosesAfterAPause() {
        let found = events([(0.05, 1), (0.9, 1), (0.05, 1)])
        #expect(found.map(\.0) == [.began, .ended])
        #expect(found[0].1 < 1.1)
        #expect(found[1].1 > 2.25 && found[1].1 < 2.4)
    }

    @Test func dipsAndClicksDoNotCount() {
        #expect(events([(0.9, 0.5), (0.1, 0.2), (0.4, 0.5), (0.9, 0.3)]).map(\.0) == [.began])
        #expect(events([(0.1, 0.5), (0.9, 0.032), (0.1, 0.5)]).isEmpty)
    }

    @Test func aPhraseNeverOutgrowsTheRecogniser() {
        #expect(events([(0.9, 31)]).map(\.0) == [.began, .ended, .began])
    }

    @Test(arguments: [
        ("Umm, open, uh, open GitHub and, um, check my notifications.", "Open GitHub and check my notifications."),
        ("Hum, MM, play the, the third one.", "Play the third one."),
        ("Search YouTube for, low fee music.", "Search YouTube for low fee music."),
        ("Um.", ""), ("Mm-hmm. Hum.", ""),
        ("Open Notes, um.", "Open Notes."),
        ("Don't, don't delete the file.", "Don't delete the file."),
        ("Open. open GitHub.", "Open GitHub."),
        // Meant as said.
        ("Open Brave, no wait, open Safari.", "Open Brave, no wait, open Safari."),
        ("Dial twenty, twenty, one, one.", "Dial twenty, twenty, one, one."),
        ("Set it to 10 mm.", "Set it to 10 mm."),
        ("Hum a tune.", "Hum a tune."),
        ("Stop.", "Stop."), ("", ""),
    ])
    func onlyTheThinkingSoundsGo(_ said: String, _ expected: String) { #expect(SpokenTidy.tidy(said) == expected) }

    @Test func typingIsReadWordForWord() {
        #expect(SpokenTidy.wantsExactWords("Type I like um in the note"))
        #expect(SpokenTidy.wantsExactWords("Open Notes and type hello"))
        #expect(!SpokenTidy.wantsExactWords("What type of file is this"))
    }

    @Test func theModelFitsTheMac() {
        #expect(SpeechModel.fitting(memory: 17_179_869_184) == [.full, .small])
        #expect(SpeechModel.fitting(memory: 8 << 30) == [.small])
        #expect(SpeechModel.fitting(memory: 64 << 30).first == .full)
    }

    @Test func aRequestReadAgainReplacesItsPieces() {
        var request = SpokenRequest()
        _ = request.add("Open get.", isRunning: false)
        #expect(request.isOpen)
        #expect(request.add("Hub.", whole: "Open GitHub.", isRunning: true) == .start("Open GitHub."))
        request.acted()
        #expect(!request.isOpen)
        #expect(request.add("Not that.", whole: "Open GitHub. Not that.", isRunning: true) == .steer("Not that."))
    }
}

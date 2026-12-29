import Testing
@testable import AssistantCore

/// On 2026-12-29 the user shouted "stop" and it went on working. Missing a stop is far worse than stopping once too often.
@Suite struct StoppingTests {
    @Test func everyWayPeopleShoutItIsAStop() {
        for words in ["Stop.", "Stop, stop, stop!", "stop stop stop stop stop", "STOP!", "Stop it, stop it!", "Hey, stop!", "Bro, stop.", "I said stop!", "Wait, stop.", "No, stop!", "Stop now, please.", "Okay stop.", "Spaceleap, stop! Stop!", "Just stop.", "Stop bro", "Stop doing that", "Broke, stop it.", "Open Notes. Stop!"] {
            #expect(VoiceIntent.read(words, in: .working) == .stop, "\(words)")
            #expect(VoiceIntent.read(words, in: .idle) == .stop, "\(words)")
        }
    }

    @Test func requestsWithStopInThemAreNotAStop() {
        for words in ["Stop the music.", "Don't stop.", "Where is the bus stop?", "Never stop.", "Stop the timer and open Notes", "Find a stop near me", "no don't stop", "Please don't stop", "Next stop, please", "Play some music, then stop.", "Tell Maya I am late, stop by later"] {
            #expect(VoiceIntent.read(words, in: .working) != .stop, "\(words)")
        }
    }

    private func expect(_ wanted: Bool, _ got: Bool, _ what: String = "", at place: SourceLocation = #_sourceLocation) { #expect(got == wanted, "\(what)", sourceLocation: place) }

    private func counts(_ one: inout Stopping, _ text: String, _ verdict: SpeakerCheck.Verdict, isDoubtful: Bool = false, isEcho: Bool = false, at time: Double) -> Bool {
        one.counts(text, verdict: verdict, isDoubtful: isDoubtful, isEcho: isEcho, at: time)
    }

    /// "Only listen to me" is on. Everything the voice check can say about a word shorter than half a second, or shouted.
    @Test func theUsersOwnShortStopIsObeyedAtOnce() {
        for (verdict, isDoubtful) in [(SpeakerCheck.Verdict.sure, false), (.user, false), (.unclear, false), (.unclear, true), (.stranger, true)] {
            var one = Stopping()
            expect(true, counts(&one, "Stop.", verdict, isDoubtful: isDoubtful, at: 0), "\(verdict) \(isDoubtful)")
        }
    }

    @Test func aClearlyDifferentVoiceHasToInsist() {
        var one = Stopping()
        expect(false, counts(&one, "Stop.", .stranger, isDoubtful: false, at: 0))
        expect(true, counts(&one, "Stop!", .stranger, isDoubtful: false, at: 4))
        expect(false, counts(&one, "Stop.", .stranger, isDoubtful: false, at: 5))
        expect(false, counts(&one, "Stop.", .stranger, isDoubtful: false, at: 60))
        expect(true, counts(&one, "Stop, stop!", .stranger, isDoubtful: false, at: 200))
    }

    @Test func aReplyDoesntStopItself() {
        var one = Stopping()
        expect(false, counts(&one, "Stop.", .unclear, isDoubtful: false, isEcho: true, at: 0))
        expect(true, counts(&one, "Stop.", .user, isDoubtful: false, isEcho: true, at: 0))
        #expect(Echo.saysStop("Say “Stop” and I’ll end it.") && !Echo.saysStop("I found three flights."))
    }

    @Test func itAnswersToItsNameToo() {
        #expect(VoiceIntent.isStop("Friday stop", names: ["Friday"]) && !VoiceIntent.isStop("Friday stop") && VoiceIntent.isStop("Friday, stop!") && VoiceIntent.isStop("Hey buddy, stop", names: ["Hey buddy"]))
        #expect(VoiceIntent.isStop("Stop, don’t do that") && VoiceIntent.read("No, stop.", in: .confirming) == .deny)
    }

    @Test func aStopIsFoundInAnyPhrase() {
        var book = PhraseBook()
        book.update("Stop", isFinal: true, phrase: 1)
        book.update("Stop", isFinal: false, phrase: 2)
        #expect(book.text(before: 1).isEmpty && book.text(before: 2) == "Stop")
    }
}

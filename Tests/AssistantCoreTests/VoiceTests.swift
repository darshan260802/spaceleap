import Testing
@testable import AssistantCore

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
        #expect(turn.text == "Open the Notes app and cre")
        turn.update("And create a note called", isFinal: true)
        #expect(turn.patience > 1)
        turn.update("shopping.", isFinal: true)
        #expect(turn.patience == 0)
        #expect(turn.take() == "Open the Notes app and create a note called shopping.")
        #expect(turn.text.isEmpty)
    }

    @Test func intentsDependOnTheSituation() {
        #expect(VoiceIntent.read("Stop.", in: .working) == .stop)
        #expect(VoiceIntent.read("Stop the music.", in: .working) == .say("Stop the music."))
        #expect(VoiceIntent.read("Yeah.", in: .idle) == .ignore)
        #expect(VoiceIntent.read("Yes.", in: .asking) == .say("Yes."))
        #expect(VoiceIntent.read("Yes.", in: .confirming) == .allow && VoiceIntent.read("No.", in: .confirming) == .deny && VoiceIntent.read("Um.", in: .confirming) == .ignore)
        // Anything else is left to the model.
        #expect(VoiceIntent.read("That’s good.", in: .confirming) == .say("That’s good."))
        #expect(VoiceIntent.read("Go ahead.", in: .confirming) == .allow)
        #expect(VoiceIntent.read("Don’t allow!", in: .confirming) == .deny)
        #expect(VoiceIntent.read("Go ahead.", in: .idle) == .say("Go ahead."))
        #expect(VoiceIntent.read(" … ", in: .asking) == .ignore)
    }

    @Test func pausesDoNotLeaveStrayPunctuation() {
        #expect(SpokenTurn.join("Open YouTube", "And search for.") == "Open YouTube and search for.")
        #expect(SpokenTurn.join("Search for.", "Lofi music.") == "Search for Lofi music.")
        #expect(SpokenTurn.join("Send it to Rahul.", "Tell him yes.") == "Send it to Rahul. Tell him yes.")
    }

    @Test func wordsAfterAPauseJoinTheRequest() {
        var request = SpokenRequest()
        #expect(request.add("Open YouTube.", isRunning: false) == .start("Open YouTube."))
        #expect(request.add("And search for", isRunning: true) == .start("Open YouTube and search for"))
        #expect(request.add("lofi music.", isRunning: true) == .start("Open YouTube and search for lofi music."))
        request.acted()
        #expect(request.add("No, jazz.", isRunning: true) == .steer("No, jazz."))
        #expect(request.text == "Open YouTube and search for lofi music. No, jazz.")
        #expect(request.add("Close it.", isRunning: false) == .start("Close it."))
        #expect(!request.hasActed)
    }

    @Test(arguments: ["Hi.", "Hello!", "hey", "Hey, Space Leap.", "Hello Spaceleap", "Hi, how are you?", "Good morning.", "Thank you.", "Space leap"])
    func greetingsGetAReply(_ words: String) {
        #expect(Greeting.reply(to: words) != nil)
        #expect(VoiceIntent.read(words, in: .idle) == .say(words))
    }

    @Test func greetingsStayOutOfTheWay() {
        for words in ["Hi, open Notes", "say hello to Rahul", "Yeah.", "um", ""] { #expect(Greeting.reply(to: words) == nil, "\(words)") }
        #expect(VoiceIntent.read("Hello.", in: .working) == .ignore)
        #expect(VoiceIntent.read("Yeah.", in: .idle) == .ignore)
    }

    @Test(arguments: ["Allow.", "Go ahead", "Yes, go ahead.", "Okay, allow it", "Send it", "Yes, send the message", "Please send", "do it", "Sure, go ahead please", "Yes.", "yeah", "Okay.", "Yes, please.", "yes yes", "Sure.", "haan", "હા.", "हाँ।"])
    func givesPermission(_ words: String) { #expect(VoiceIntent.read(words, in: .confirming, step: "Press “Send”") == .allow) }

    @Test(arguments: ["yes but send it to Priya", "yesterday", "okay what is this", "Delete it", "Don't send it", "send it to Priya instead", "did you send it yesterday", "no, go ahead without me"])
    func isNotPermission(_ words: String) { #expect(VoiceIntent.read(words, in: .confirming, step: "Press “Send”") != .allow) }

    @Test(arguments: ["No.", "Nope", "don't do that", "નહીં", "नहीं।", "nah"])
    func refuses(_ words: String) { #expect(VoiceIntent.read(words, in: .confirming, step: "Press “Send”") == .deny) }

    @Test func onlyOneClearWordIsAnAnswer() {
        #expect(Consent.read("allow") == .allow && Consent.read("Deny.\n") == .deny && Consent.read(" change") == .change)
        for unclear in ["", "I would allow this", "allow deny", "yes", "42"] { #expect(Consent.read(unclear) == .other) }
        #expect(Consent.question("that's good", step: "Press “Send”", task: "mail Sam").text.contains("that's good") && Consent.instructions.contains("isn't allow"))
    }
}

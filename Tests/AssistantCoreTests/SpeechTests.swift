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

    /// Real readings of the same speech, by Cohere and by Apple's Hindi recogniser.
    @Test(arguments: [
        ("Play Ars Kia Hai on YouTube.", "play Arz kiya hai on YouTube", "Play Arz kiya Hai on YouTube."),
        ("Players Kiahe on YouTube.", "play Arj kiya hai on YouTube", "play Arj kiya hai on YouTube."),
        ("Search YouTube for Tumhiho.", "search YouTube for tum hi ho", "Search YouTube for tum hi ho."),
        ("Send a message to Dharmesh and Bhavika.", "send a message to Dharmesh and Bhavika", "Send a message to Dharmesh and Bhavika."),
        // Spoken in Hindi.
        ("Mary Sari Notification Dikhao", "meri saari notification dikhao", "meri saari notification dikhao"),
        ("YouTuber Ars Kya Hai Chalau", "YouTube par Arj kiya hai Chalao.", "YouTube par Arj kiya hai Chalao."),
        // Every word of the English reading is English, and none of it was said.
        ("Open the car and son then hey.", "aaj kaun sa din hai", "aaj kaun sa din hai"),
        // The English reading was right.
        ("Open Figma then go to Zerodha.", "open fig madhye and go to zero da.", "Open Figma then go to Zerodha."),
        ("Open GitHub and check my notifications.", "Open geet hub and check my notifications.", "Open GitHub and check my notifications."),
        ("Open Versal and check my mail.", "Open vessel and check my mail", "Open Versal and check my mail."),
        ("Open WAP and check my mail.", "OpenWop and check my mail.", "Open WAP and check my mail."),
        ("Play the third one.", "play the 3rd one", "Play the third one."),
        ("Stop.", "", "Stop."), ("", "kiya", ""),
    ])
    func otherLanguagesOnlyFillInWhatIsNotEnglish(_ english: String, _ other: String, _ expected: String) {
        let known: Set<String> = ["play", "search", "youtube", "for", "send", "a", "message", "to", "and", "open", "github", "check", "my", "notifications", "vessel", "mail", "the", "third", "one", "on", "players", "hi", "stop", "3rd", "mary", "sari", "notification", "par", "figma", "then", "go", "zerodha", "fig", "zero"]
        #expect(MixedSpeech.mix(english, other, isKnown: known.contains) == expected)
    }

    @Test func anotherLanguageIsNoticed() {
        let known: Set<String> = ["he", "din", "open", "and", "tell", "priya", "about", "it", "us"]
        #expect(!MixedSpeech.isEnglish("aaj kaun sa din he", isKnown: known.contains) && !MixedSpeech.isEnglish("us gaane ko chalao", isKnown: known.contains) && !MixedSpeech.isEnglish("આજે કયો વાર છે", isKnown: known.contains))
        #expect(MixedSpeech.isEnglish("Tell Priya about it.", isKnown: known.contains) && MixedSpeech.isEnglish("", isKnown: known.contains))
    }

    @Test func indiaGetsASecondLanguage() {
        #expect(SpeechModel.usualSecond(region: "IN", languages: ["en-IN"]) == "hi_IN")
        #expect(SpeechModel.usualSecond(region: "GB", languages: ["en-GB", "gu-IN"]) == "hi_IN")
        #expect(SpeechModel.usualSecond(region: "US", languages: ["en-US"]).isEmpty)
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

    /// From the user's own recording: the Hindi reading of "REA" replaced it.
    @Test func spelledOutNamesStay() {
        let known: Set<String> = ["check", "if", "we", "on", "how", "it", "is", "done", "play", "youtube"]
        #expect(MixedSpeech.mix("Check if we check REA on how it is done.", "check if we check aari a aari a on how it is done") { known.contains($0) } == "Check if we check REA on how it is done.")
        // Names in another language still come through.
        #expect(MixedSpeech.mix("Play Arzkia Hey on YouTube.", "play arz kiya hai on youtube") { known.contains($0) } == "Play arz kiya hai on YouTube.")
    }

    /// The user's own request was dropped because of its last word.
    @Test(arguments: [("Play Ye Tune Kya Kiya in YouTube and then stop.", "Play Ye Tune Kya Kiya in YouTube"), ("Open Notes, then stop there", "Open Notes"), ("Play it and stop", "Play it"),
                      ("Stop", "Stop"), ("Then stop", "Then stop"), ("Type hello and then stop", "Type hello and then stop"), ("Start the timer and then stop it", "Start the timer and then stop it"), ("Find the bus stop", "Find the bus stop")])
    func finishingIsNotStopping(_ said: String, _ expected: String) { #expect(SpokenTidy.withoutEnding(said) == expected) }

    @Test func endingsAfterAPauseChangeNothing() {
        #expect(VoiceIntent.read("And then stop.", in: .working) == .ignore && VoiceIntent.read("Stop.", in: .working) == .stop)
    }
}

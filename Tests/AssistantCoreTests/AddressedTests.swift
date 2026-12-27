import Testing
@testable import AssistantCore

@Suite struct AddressedTests {
    @Test(arguments: ["Open the second one.", "no, the other one", "Spaceleap, what are you doing?", "search for cheaper ones instead", "also send it to Priya", "Actually make it blue", "scroll down"])
    func meantForIt(_ words: String) { #expect(Addressed.judge(words, isWorking: true) == .yes) }

    @Test(arguments: ["he told me yesterday", "Did you have lunch?", "Bro, are you coming?", "I was thinking about it", "how are you", "we went there last week", "you should see this movie", ""])
    func peopleTalking(_ words: String) { #expect(Addressed.judge(words, isWorking: true) == .no) }

    @Test(arguments: ["the blue one looks nice", "send him the report", "what about Friday", "that is not right"])
    func couldBeEither(_ words: String) { #expect(Addressed.judge(words, isWorking: true) == .unsure) }

    @Test func instructionsAboutPeopleStillStart() { #expect(Addressed.judge("Email her the invoice", isWorking: false) == .yes) }

    @Test(arguments: [("Yes.", true), ("yes, it was", true), ("No", false), ("", false), ("not yes", false)])
    func readsTheAnswer(_ reply: String, _ expected: Bool) { #expect(Addressed.isYes(reply) == expected) }

    @Test(arguments: [("Hey buddy", ""), ("Hey, buddy.", ""), ("Hey body", ""), ("Heybuddy, open YouTube.", "open YouTube"), ("um hey buddy scroll down", "scroll down")])
    func hearsTheWakePhrase(_ heard: String, _ rest: String) { #expect(WakePhrase.rest(of: heard, after: ["Hey buddy"]) == rest) }

    @Test(arguments: ["a body was found", "everybody", "hey", "I said to him hey buddy", "hey there buddy", "hay bale", ""])
    func isNotWokenByOtherWords(_ heard: String) { #expect(WakePhrase.rest(of: heard, after: ["Hey buddy"]) == nil) }

    @Test func recordedVariantsCount() { #expect(WakePhrase.rest(of: "OK computer go", after: ["Oye computer", "Okay computer", "OK computer"]) == "go") }

    @Test func refusesPhrasesHeardAllDay() {
        #expect(WakePhrase.problem(with: "Hey buddy") == nil)
        for phrase in ["", "hey", "stop it", "please"] { #expect(WakePhrase.problem(with: phrase) != nil) }
    }

    @Test func holdingIsNotAShortcut() {
        var key = TalkKeyGate()
        key.pressed()
        #expect(key.held() == .began && key.released() == .ended)
        key.pressed()
        #expect(key.interrupted() == nil && key.held() == nil && key.released() == nil)
        key.pressed()
        #expect(key.held() == .began && key.interrupted() == .cancelled && key.released() == nil)
        key.pressed()
        #expect(key.released() == nil && key.held() == nil)
    }

    /// Other people at the same Mac score about 0.36 against the learned voice, its owner about 0.8.
    @Test func othersAtTheSameMacAreRefused() {
        for seconds in [0.8, 1.0, 1.5, 2.0, 3.0, 5.0] {
            #expect(SpeakerCheck.judge(likeness: 0.37, seconds: seconds) == .stranger)
            #expect(SpeakerCheck.judge(likeness: 0.72, seconds: seconds) == .sure)
        }
    }
}

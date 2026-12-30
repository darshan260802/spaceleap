import Testing
@testable import AssistantCore

@Suite struct AddressedTests {
    /// With the bar open, "Friday, start a recording" was judged like any other talk, and could be dropped.
    @Test func calledByItsNameItListens() {
        for care in Addressed.Care.allCases {
            for words in ["Friday start a audio recording", "Friday, open Notes", "Hey Friday, search for trains"] { #expect(Addressed.judge(words, isWorking: false, care: care, names: ["Friday"]) == .yes, "\(words)") }
            #expect(Addressed.judge("Friday he told me about lunch", isWorking: false, care: care, names: ["Friday"]) == .unsure)
        }
        #expect(Addressed.question("x", task: "", name: "Friday").text.hasPrefix("THE USER CALLS THE ASSISTANT\nFriday"))
        #expect(!Addressed.question("x", task: "").text.contains("CALLS"))
    }

    /// "he", "us" and "man" are Hindi words too when it is written in Latin letters. Requests were dropped because of them.
    @Test(arguments: ["aaj kaun sa din he", "us gaane ko chalao", "mera man he gaana sunne ka", "aaje kayo vaar chhe"]) func otherLanguagesAreNeverDroppedUnasked(_ text: String) {
        for care in Addressed.Care.allCases { for isWorking in [true, false] { #expect(Addressed.judge(text, isWorking: isWorking, care: care, isEnglish: false) == .unsure) } }
        #expect(Addressed.instructions.contains("Another language is never a sign"))
    }

    @Test(arguments: ["Open the second one.", "no, the other one", "Spaceleap, what are you doing?", "search for cheaper ones instead", "also send it to Priya", "Actually make it blue", "scroll down"])
    func meantForIt(_ words: String) { #expect(Addressed.judge(words, isWorking: true) == .yes) }

    @Test(arguments: ["he told me yesterday", "Did you have lunch?", "Bro, are you coming?", "I was thinking about it", "how are you", "we went there last week", "you should see this movie", ""])
    func peopleTalking(_ words: String) { #expect(Addressed.judge(words, isWorking: true) == .no) }

    @Test(arguments: ["the blue one looks nice", "send him the report", "what about Friday", "that is not right"])
    func couldBeEither(_ words: String) { #expect(Addressed.judge(words, isWorking: true) == .unsure) }

    @Test func instructionsAboutPeopleStillStart() { #expect(Addressed.judge("Email her the invoice", isWorking: false) == .yes) }

    /// "I will be calling you Friday, so update your wake phrase" was taken for talk about a phone call, and dropped.
    @Test func talkingToItAboutItselfIsNotDropped() {
        for care in Addressed.Care.allCases {
            for words in ["I will be calling you Friday so update your wake phrase", "I will, I will be calling you Friday, so update your wake phrase to Friday.", "I'll be calling you Friday from now on", "From now on your name is Friday"] {
                #expect(Addressed.judge(words, isWorking: false, care: care) == .yes && Addressed.judge(words, isWorking: true, care: care) == .yes)
            }
        }
        #expect(Addressed.judge("I will be calling you on Friday", isWorking: false, care: .balanced) == .unsure)
        // The model has the last word on these. The rules alone used to refuse them.
        for words in ["You're too slow today, think less", "That was wrong, you clicked the other one", "You should ask me before you send anything"] {
            #expect(Addressed.judge(words, isWorking: false, care: .balanced) == .unsure && Addressed.judge(words, isWorking: true, care: .balanced) == .unsure)
        }
        for words in ["he said you were late", "are you coming to lunch on Friday", "what did you do yesterday"] { #expect(Addressed.judge(words, isWorking: false, care: .balanced) == .no) }
        #expect(Addressed.instructions.contains("wake phrase"))
    }

    @Test(arguments: [("85", 85), (" 7.", 7), ("Score: 40", 40), ("0", 0), ("", nil), ("yes", nil), ("900", nil)] as [(String, Int?)])
    func readsTheScore(_ reply: String, _ expected: Int?) { #expect(Addressed.score(reply) == expected) }

    /// They start like requests, so only the model can tell. Known commands and the name don't need it.
    @Test func asksAboutRequestsToPeople() {
        for care in [Addressed.Care.balanced, .strict] {
            #expect(Addressed.judge("open the door please", isWorking: false, care: care) == .unsure)
            #expect(Addressed.judge("scroll down", isWorking: true, care: care, isKnown: true) == .yes)
            #expect(Addressed.judge("Spaceleap, open the door", isWorking: false, care: care) == .yes)
            #expect(Addressed.judge("he told me yesterday", isWorking: false, care: care) == .no)
        }
        #expect(Addressed.judge("open the door please", isWorking: false, care: .relaxed) == .yes)
    }

    @Test(arguments: [("Hey buddy", ""), ("Hey, buddy.", ""), ("Hey body", ""), ("Heybuddy, open YouTube.", "open YouTube"), ("um hey buddy scroll down", "scroll down")])
    func hearsTheWakePhrase(_ heard: String, _ rest: String) { #expect(WakePhrase.rest(of: heard, after: ["Hey buddy"]) == rest) }

    @Test(arguments: ["a body was found", "everybody", "hey", "I said to him hey buddy", "hey there buddy", "hay bale", ""])
    func isNotWokenByOtherWords(_ heard: String) { #expect(WakePhrase.rest(of: heard, after: ["Hey buddy"]) == nil) }

    @Test func recordedVariantsCount() { #expect(WakePhrase.rest(of: "OK computer go", after: ["Oye computer", "Okay computer", "OK computer"]) == "go") }

    /// One recogniser heard the phrase, another one writes the whole sentence.
    @Test(arguments: [("Jarvis, open YouTube.", "open YouTube"), ("Jarvis open YouTube", "open YouTube"), ("Travis open YouTube", "open YouTube"), ("Jervis, play lofi", "play lofi"), ("Jar vis open notes", "open notes"),
                      ("Jarvis", ""), ("Open YouTube", "Open YouTube"), ("search for cats", "search for cats"), ("", "")])
    func takesTheRequestAfterThePhrase(_ heard: String, _ request: String) { #expect(WakePhrase.request(in: heard, after: ["Jarvis"]) == request) }

    @Test func knowsThePhraseSaidAlone() {
        for heard in ["Jarve.", "Jarvis", "Jarvi"] { #expect(WakePhrase.isAlone(heard, ["Jarvis"])) }
        for heard in ["Jar", "service", "Harvest", "Jarvis open YouTube", "job is", ""] { #expect(!WakePhrase.isAlone(heard, ["Jarvis"])) }
        #expect(!WakePhrase.isAlone("hey body language", ["Hey buddy"]))
    }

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
        #expect(key.released() == .tapped && key.held() == nil)
    }

    /// Other people at the same Mac score about 0.36 against the learned voice, its owner about 0.8.
    @Test func othersAtTheSameMacAreRefused() {
        for seconds in [0.8, 1.0, 1.5, 2.0, 3.0, 5.0] {
            #expect(SpeakerCheck.judge(likeness: 0.37, seconds: seconds) == .stranger)
            #expect(SpeakerCheck.judge(likeness: 0.72, seconds: seconds) == .sure)
        }
    }
}

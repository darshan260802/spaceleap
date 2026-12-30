import Testing
@testable import AssistantCore

@Suite struct InterruptionTests {
    private let reply = "I found three flights to Lisbon. The cheapest flight leaves on Friday at 9:40, and it’s only $128. Want me to book it?"
    private let request = "search for a later one"

    private func after(_ verdicts: SpeakerCheck.Verdict...) -> Interruption {
        var one = Interruption()
        verdicts.forEach { one.hear($0) }
        return one
    }

    /// A long reply went on while the user talked: only a finished phrase with a perfect match counted.
    @Test func theUserIsHeardWhileStillTalking() {
        #expect(after(.sure).judge(request, over: reply, knowsVoice: true, care: .relaxed) == .yes)
        #expect(after(.user, .user).judge(request, over: reply, knowsVoice: true, care: .relaxed) == .yes)
        #expect(after(.unclear, .user, .unclear, .user).judge("stop", over: reply, knowsVoice: true) == .yes)
        // Once the phrase is over, an ordinary match of all of it is enough, as it is for any request.
        #expect(Interruption().judge(request, over: reply, whole: .user, knowsVoice: true, care: .relaxed) == .yes)
    }

    /// Colleagues, a market, a video: whatever they say.
    @Test func otherVoicesChangeNothing() {
        for words in [request, "open the door", "Spaceleap, open Notes"] {
            for one in [Interruption(), after(.stranger, .stranger), after(.unclear, .unclear), after(.user), after(.user, .stranger, .user)] {
                #expect(one.judge(words, over: reply, knowsVoice: true, care: .relaxed) == .no)
            }
            for whole in [SpeakerCheck.Verdict.stranger, .unclear] { #expect(Interruption().judge(words, over: reply, whole: whole, knowsVoice: true) == .no) }
        }
        // A short "stop" ends the reply unless the voice is clearly somebody else's: too little of it was heard to say that it isn't the user.
        for words in ["stop", "Stop, stop!", "Spaceleap, stop"] {
            #expect(Interruption().judge(words, over: reply, knowsVoice: true) == .yes && Interruption().judge(words, over: reply, whole: .unclear, knowsVoice: true) == .yes)
            #expect(after(.stranger).judge(words, over: reply, knowsVoice: true) == .no && Interruption().judge(words, over: reply, whole: .stranger, knowsVoice: true) == .no)
            #expect(Interruption().judge(words, over: "Say stop to end this.", knowsVoice: true) == .no)
        }
        // The user spoke, and then somebody else.
        var one = after(.sure)
        one.forgetVoice()
        #expect(one.judge(request, over: reply, knowsVoice: true, care: .relaxed) == .no)
    }

    @Test func theUserTalkingToSomebodyElseChangesNothing() {
        for words in ["he told me yesterday", "we went there for lunch", "", "um", "yeah"] { #expect(after(.sure).judge(words, over: reply, whole: .sure, knowsVoice: true) == .no) }
        // It could be either, so the model is asked, and is told what is being read.
        #expect(after(.sure).judge("could you close the door", over: reply, knowsVoice: true) == .ask)
        let question = Addressed.question("a later one", task: "", aloud: reply).text
        #expect(question.contains("THE ASSISTANT IS SAYING") && question.contains("three flights") && !Addressed.question("a later one", task: "").text.contains("IS SAYING"))
    }

    @Test func itsOwnVoiceChangesNothing() {
        for heard in ["The cheapest flight leaves on Friday at 9 40", "three flights to Lisbon the cheapest flight", "the cheapest fright leaves on Friday at 9 40", "Want me to book it"] {
            #expect(Interruption().judge(heard, over: reply, whole: .sure, knowsVoice: false, care: .relaxed) == .no)
            #expect(after(.stranger).judge(heard, over: reply, whole: .stranger, knowsVoice: true, care: .relaxed) == .no)
        }
        // Without a learned voice, words that aren't its own count when they are meant for it.
        #expect(Interruption().judge(request, over: reply, knowsVoice: false, care: .relaxed) == .yes && Interruption().judge("stop", over: reply, knowsVoice: false) == .yes)
        // The learned voice settles it, even with words from the reply.
        #expect(after(.sure).judge("book the cheapest flight", over: reply, knowsVoice: true, care: .relaxed) == .yes)
    }

    @Test func aQuestionMayBeAnsweredBeforeItsEnd() {
        for situation in [VoiceIntent.Situation.asking] {
            #expect(after(.sure).judge("the second one", over: reply, knowsVoice: true, in: situation) == .yes && after(.sure).judge("yes", over: reply, knowsVoice: true, in: situation) == .yes)
            #expect(after(.sure).judge("he told me that yesterday already", over: reply, knowsVoice: true, in: situation) == .no)
        }
    }

    /// Nothing is missing from the beginning, and nothing old or meant for others gets in.
    @Test func everythingSaidOverTheReplyIsKept() {
        var one = Interruption()
        _ = one.keep("Wait", at: 10)
        let aside = one.keep("close the door", at: 11)
        let first = one.keep("not that one", at: 12)
        one.drop(aside)
        #expect(one.holds(first) && !one.holds(aside))
        #expect(one.take(with: "search for a later one", at: 13) == "Wait not that one search for a later one")
        // An answer about words that were taken already must not send them twice.
        #expect(!one.holds(first) && one.take(at: 13).isEmpty)
        _ = one.keep("Wait", at: 20)
        #expect(one.take(with: "open Notes", at: 40) == "open Notes")
    }

    @Test func takesTheReplyOutOfWhatWasHeard() {
        #expect(Echo.without(reply, in: "The cheapest flight leaves on Friday no, search for trains") == "no, search for trains")
        #expect(Echo.without(reply, in: "search for the cheapest train") == "search for the cheapest train")
        // The recogniser may write another language down in Latin letters.
        #expect(Echo.isEcho("maine chrome khol diya", of: "मैंने क्रोम खोल दिया है।") && !Echo.isEcho("gaana band karo", of: "मैंने क्रोम खोल दिया है।"))
        #expect(Echo.without("", in: "open Notes") == "open Notes" && !Echo.isEcho("open Notes", of: "") && !Echo.isEcho("", of: reply))
    }
}

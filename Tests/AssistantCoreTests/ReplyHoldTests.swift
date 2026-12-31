import Foundation
import Testing
@testable import AssistantCore

/// A reply goes silent as soon as the user really speaks, and only then.
@Suite struct ForegroundTests {
    private static let frame = 0.032

    /// Loudness in decibels, as an amplitude.
    private func level(_ decibels: Double) -> Double { pow(10, decibels / 20) }

    /// Seconds of close speech once all of it was heard. `sounds` are loudness, whether it is speech, and seconds.
    private func voiced(_ sounds: [(Double, Bool, Double)], in place: inout Foreground) -> Double {
        var most = 0.0
        for (decibels, isSpeech, seconds) in sounds {
            for _ in 0..<Int(seconds / Self.frame) {
                _ = place.hear(level: level(decibels), isSpeech: isSpeech, seconds: Self.frame)
                most = max(most, place.voiced)
            }
        }
        return most
    }

    @Test func aWordCloseToTheMicrophoneCountsAtOnce() {
        var place = Foreground()
        #expect(voiced([(-60, false, 2), (-28, true, 0.4)], in: &place) > 0.3)
    }

    @Test func noiseThatIsNotSpeechNeverCounts() {
        var place = Foreground()
        #expect(voiced([(-60, false, 2), (-15, false, 1), (-60, false, 0.5), (-10, false, 0.1)], in: &place) == 0)
    }

    /// A click that is taken for speech is over before anybody's voice is looked at.
    @Test func aShortNoiseIsNotEnoughToLook() {
        var place = Foreground()
        #expect(voiced([(-60, false, 2), (-15, true, 0.1), (-60, false, 1), (-15, true, 0.13)], in: &place) < EarlyVoice.first)
    }

    /// The talk of a market is speech all the time. It is the background there, and only what rises above it counts.
    @Test func aCrowdIsTheBackground() {
        var place = Foreground()
        _ = voiced([(-60, false, 1), (-38, true, 12)], in: &place)
        #expect(voiced([(-38, true, 1), (-36, true, 1), (-39, true, 1), (-35, true, 1)], in: &place) < EarlyVoice.first)
        #expect(voiced([(-26, true, 0.5)], in: &place) > 0.4)
    }

    @Test func aFaintVoiceInASilentRoomDoesNotCount() {
        var place = Foreground()
        #expect(voiced([(-80, false, 2), (-58, true, 2)], in: &place) == 0)
    }

    /// Words follow each other closely. After a real gap somebody else may be speaking, so it starts again.
    @Test func aGapStartsAgain() {
        var place = Foreground()
        _ = voiced([(-60, false, 2), (-28, true, 0.5), (-60, false, 0.15)], in: &place)
        #expect(place.voiced > 0.4)
        _ = voiced([(-60, false, 0.4)], in: &place)
        #expect(place.voiced == 0)
    }
}

@Suite struct EarlyVoiceTests {
    private func answers(_ looks: [(margin: Double, seconds: Double)]) -> [EarlyVoice.Answer] {
        var one = EarlyVoice()
        return looks.map { one.look(likeness: 0.4 + $0.margin, limit: 0.4, seconds: $0.seconds) }
    }

    /// "Ruko" and "bas" are shorter than half a second.
    @Test func oneCloseMatchIsEnough() { #expect(answers([(0.15, 0.3)]) == [.user]) }

    @Test func aFairMatchHasToLast() {
        #expect(answers([(0.07, 0.5), (0.08, 0.6)]) == [.undecided, .user])
        #expect(answers([(0.07, 0.5), (0.01, 0.6), (0.07, 0.7)]) == [.undecided, .undecided, .undecided])
        // Too little was said for a fair match to mean anything.
        #expect(answers([(0.07, 0.26), (0.07, 0.36)]) == [.undecided, .undecided])
    }

    /// Nothing more is coming, so what there is has to do. It still has to be better than a stranger's usual likeness.
    @Test func aWordThatIsOverIsJudgedByWhatThereWas() {
        var one = EarlyVoice()
        #expect(one.look(likeness: 0.49, limit: 0.4, seconds: 0.3) == .undecided && one.ended(likeness: 0.49, limit: 0.4, seconds: 0.35) == .user)
        var other = EarlyVoice()
        #expect(other.ended(likeness: 0.45, limit: 0.4, seconds: 0.35) == .undecided)
        // Of a longer phrase enough was heard already, and it wasn't the user.
        var long = EarlyVoice()
        #expect(long.ended(likeness: 0.49, limit: 0.4, seconds: 0.9) == .undecided)
    }

    @Test func othersAreNotTheUser() { #expect(!answers([(0, 0.3), (0.05, 0.4), (-0.1, 0.5), (0.02, 0.6), (-0.2, 2)]).contains(.user)) }

    /// The first moments of a similar voice may pass. With more of it the mistake shows.
    @Test func moreOfTheVoiceCanTakeItBack() {
        #expect(answers([(0.15, 0.3), (0.0, 0.6), (-0.05, 1.3), (-0.12, 1.4), (0.2, 1.5)]) == [.user, .user, .user, .other, .other])
    }
}

@Suite struct ReplyHoldTests {
    @Test func theReplyIsPausedOnceAndDroppedWhenItWasMeant() {
        var hold = ReplyHold()
        #expect(hold.heardUser(at: 1) == .pause && hold.heardUser(at: 1.2) == .none)
        hold.asked()
        #expect(hold.answered(isMeant: true, at: 3) == .drop && !hold.isPaused)
    }

    @Test func itGoesOnWhenItWasMeantForSomebodyElse() {
        var hold = ReplyHold()
        _ = hold.heardUser(at: 1)
        hold.asked()
        #expect(hold.answered(isMeant: false, at: 3) == .resume && !hold.isPaused)
        // And the next word pauses it again.
        #expect(hold.heardUser(at: 4) == .pause)
    }

    @Test func itGoesOnWhenItWasNotTheUser() {
        var hold = ReplyHold()
        #expect(hold.wasNothing(at: 1) == .none)
        _ = hold.heardUser(at: 1)
        #expect(hold.wasNothing(at: 1.4) == .resume)
    }

    /// The user goes on talking while the model still thinks about the first sentence.
    @Test func itStaysSilentWhileTheUserTalksOrAnAnswerIsDue() {
        var hold = ReplyHold()
        _ = hold.heardUser(at: 1)
        hold.asked()
        #expect(hold.wasNothing(at: 2) == .none && hold.passed(at: 7) == .none)
        _ = hold.heardUser(at: 7.8)
        #expect(hold.answered(isMeant: false, at: 8) == .none && hold.isPaused)
        #expect(hold.passed(at: 9) == .none && hold.passed(at: 7.8 + ReplyHold.patience) == .resume)
    }

    @Test func twoQuestionsNeedTwoAnswers() {
        var hold = ReplyHold()
        _ = hold.heardUser(at: 1)
        hold.asked()
        hold.asked()
        #expect(hold.answered(isMeant: false, at: 5) == .none && hold.answered(isMeant: false, at: 6) == .resume)
    }

    /// Whatever goes wrong, a reply is never left hanging.
    @Test func itNeverStaysPausedForGood() {
        var hold = ReplyHold()
        _ = hold.heardUser(at: 1)
        #expect(hold.passed(at: 2) == .none && hold.passed(at: 1 + ReplyHold.patience) == .resume)
    }

    /// Not even when an answer never comes.
    @Test func aLostAnswerDoesNotKeepItSilent() {
        var hold = ReplyHold()
        _ = hold.heardUser(at: 1)
        hold.asked()
        #expect(hold.passed(at: 1 + ReplyHold.longest) == .resume)
    }

    /// "Wait" and then a moment to think.
    @Test func aBeginningGetsAMoment() {
        var hold = ReplyHold()
        _ = hold.heardUser(at: 1)
        hold.expectsMore(at: 1.5)
        #expect(hold.isPaused && hold.passed(at: 3) == .none && hold.passed(at: 1.5 + ReplyHold.patience) == .resume)
    }
}

@Suite struct ConfirmedVoiceTests {
    private let reply = "I found three flights to Lisbon. The cheapest flight leaves on Friday at 9:40."

    /// A word of a third of a second is too short for the check of the whole phrase, which then calls it unclear.
    @Test func aShortWordCountsOnceTheVoiceWasKnown() {
        var one = Interruption()
        #expect(one.judge("Ruko", over: reply, whole: .unclear, knowsVoice: true, isEnglish: false) == .no)
        one.confirm()
        #expect(one.judge("Ruko", over: reply, whole: .unclear, knowsVoice: true, isEnglish: false) == .ask)
        // With all of it heard, it was somebody else after all.
        #expect(one.judge("Ruko", over: reply, whole: .stranger, knowsVoice: true, isEnglish: false) == .no)
    }

    /// Without a learned voice, only words the reply doesn't have can be the user's.
    @Test func echoAndEmptyReadingsAreNotTheUser() {
        for heard in ["", "...", "flight", "The cheapest flight", "cheapest fright leaves Friday", "a"] { #expect(!Echo.addsWords(heard, to: reply), "\(heard)") }
        for heard in ["no", "wait", "search for a later one", "bas karo", "રોકો", "रुको"] { #expect(Echo.addsWords(heard, to: reply), "\(heard)") }
    }
}

/// The user heard the same reply several times.
@Suite struct SaidOnceTests {
    @Test func tellsARepetitionFromNews() {
        for (a, b) in [("Sure, Friday instead!", "sure friday instead"), ("Okay, I'll search for flights to Goa now.", "Okay, I'll search for flights to Goa"), ("हाँ, मैं खोल रहा हूँ।", "हाँ मैं खोल रहा हूँ")] { #expect(Said.isSame(a, b)) }
        for (a, b) in [("It's open", "It's closed"), ("Found 3 flights on Friday", "Found 5 flights on Friday"), ("The file was sent to Sam today", "The file was not sent to Sam today"), ("", "")] { #expect(!Said.isSame(a, b)) }
    }

    /// The model tells what it found, and ends the task with the same sentence.
    @Test func aReplyThatWasJustSaidAsAnUpdateIsNotSaidAgain() {
        var queue = SpokenQueue()
        #expect(queue.add("Calculator is open.", .update) == .now)
        #expect(queue.add("Calculator is open", .reply) == .never && queue.ended() == nil)
        // Also when the update was over by then.
        #expect(queue.add("Found it!", .update) == .now && queue.ended() == nil && queue.add("Found it!", .reply) == .never)
    }

    /// It still waits behind another update, and is then said once, as the reply.
    @Test func aWaitingUpdateBecomesTheReply() {
        var queue = SpokenQueue()
        #expect(queue.add("Looking", .update) == .now && queue.add("It is open.", .update) == .later && queue.add("It is open.", .reply) == .later)
        #expect(queue.add("Something else", .update) == .never && queue.ended() == "It is open." && queue.ended() == nil)
    }

    /// Two tasks may well end with the same words, and each has to be answered.
    @Test func theSameAnswerToAnotherRequestIsSaid() {
        var queue = SpokenQueue()
        #expect(queue.add("Done.", .reply) == .now && queue.ended() == nil && queue.add("Done.", .reply) == .now)
        #expect(queue.add("Opening it", .update) == .later && queue.ended() == "Opening it")
        queue.newRequest()
        #expect(queue.ended() == nil && queue.add("Opening it", .reply) == .now)
    }

    /// Talking over an update ends it. The model then plans again and tends to begin with the same sentence.
    @Test func anUpdateIsNotRepeatedAfterAnInterruption() {
        var queue = SpokenQueue()
        #expect(queue.add("Looking for flights", .update) == .now)
        queue.clear()
        #expect(queue.add("Looking for flights", .update) == .never)
        // The end of the task is worth hearing, since the update was cut off.
        #expect(queue.add("Looking for flights", .reply) == .now)
    }
}

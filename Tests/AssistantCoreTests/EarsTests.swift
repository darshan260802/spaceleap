import Testing
@testable import AssistantCore

/// Nothing could pause a reply after "Friday, ...": the session with the user's voice was closed just before the reply was read.
@Suite struct EarsTests {
    @Test func everyReplyHasSomebodyListening() {
        for ears in [Ears.closed, .wakePhrase] { #expect(ears.change(mayListen: true, isKeyHeld: false) == .open) }
        // The wake phrase hands over a microphone that hears the reply as loudly as the user.
        #expect(Ears.open(isClean: false).change(mayListen: true, isKeyHeld: false) == .cancelEcho)
        #expect(Ears.open(isClean: true).change(mayListen: true, isKeyHeld: false) == .none)
    }

    @Test func aMicrophoneTheUserWantsOffStaysOff() {
        for ears in [Ears.closed, .wakePhrase, .open(isClean: false)] {
            #expect(ears.change(mayListen: false, isKeyHeld: false) == .none && ears.change(mayListen: true, isKeyHeld: true) == .none)
        }
        #expect(!Ears.mayListen(isMuted: true, wakes: true, isLive: true) && !Ears.mayListen(isMuted: false, wakes: false, isLive: false))
        // With a wake phrase the microphone is on anyway, whatever the bar does when it opens.
        #expect(Ears.mayListen(isMuted: false, wakes: true, isLive: false) && Ears.mayListen(isMuted: false, wakes: false, isLive: true))
    }

    /// Opened for a reply and nothing else, it mustn't start or change tasks from talk in the room.
    @Test func wordsBesideTheReplyDoNotCount() {
        #expect(!Ears.counts(forReplyOnly: true, beganOverReply: false, isAnswer: false, isCalled: false))
        #expect(Ears.counts(forReplyOnly: true, beganOverReply: true, isAnswer: false, isCalled: false))
        #expect(Ears.counts(forReplyOnly: true, beganOverReply: false, isAnswer: true, isCalled: false) && Ears.counts(forReplyOnly: true, beganOverReply: false, isAnswer: false, isCalled: true))
        #expect(Ears.counts(forReplyOnly: false, beganOverReply: false, isAnswer: false, isCalled: false))
    }
}

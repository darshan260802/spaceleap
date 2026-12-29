import Testing
@testable import AssistantCore

@Suite struct AloudTests {
    /// Every combination of the two settings with what the microphone is doing.
    @Test func followsBothSettings() {
        var on = Aloud(), off = Aloud()
        on.micOn()
        off.micOff()
        // Speak replies on, the default for the other: silent only when the microphone was switched off.
        #expect(on.answer(isWanted: true, evenWhenOff: false, isKeyHeld: false) == .now)
        #expect(off.answer(isWanted: true, evenWhenOff: false, isKeyHeld: false) == .never)
        // Both on: always.
        #expect(on.answer(isWanted: true, evenWhenOff: true, isKeyHeld: false) == .now)
        #expect(off.answer(isWanted: true, evenWhenOff: true, isKeyHeld: false) == .now)
        // Speak replies off: never, whatever the other says.
        for aloud in [on, off] { for even in [false, true] { for held in [false, true] {
            #expect(aloud.answer(isWanted: false, evenWhenOff: even, isKeyHeld: held) == .never)
        } } }
    }

    /// With push to talk the microphone is off again before the reply comes. That was taken for muted, and nothing was said.
    @Test func speaksWithPushToTalk() {
        for even in [false, true] {
            var aloud = Aloud()
            // Pressing the key opens the microphone, and letting go of it says nothing about muting.
            aloud.micOn()
            #expect(aloud.answer(isWanted: true, evenWhenOff: even, isKeyHeld: true) == .afterKey)
            #expect(aloud.answer(isWanted: true, evenWhenOff: even, isKeyHeld: false) == .now)
        }
    }

    @Test func talkingAgainEndsTheMute() {
        var aloud = Aloud()
        aloud.micOff()
        #expect(aloud.isMicOff)
        aloud.micOn()
        #expect(aloud.answer(isWanted: true, evenWhenOff: false, isKeyHeld: false) == .now)
    }
}

@Suite struct SpokenQueueTests {
    /// The end of a task often comes while its last update is still being said.
    @Test func aReplyWaitsForTheUpdateBeforeIt() {
        var queue = SpokenQueue()
        #expect(queue.add("Looking for flights", .update) == .now)
        #expect(queue.add("Found it!", .reply) == .later)
        // Too late for an update now.
        #expect(queue.add("Checking the price", .update) == .never)
        #expect(queue.ended() == "Found it!" && queue.ended() == nil)
        #expect(queue.add("Next", .reply) == .now)
    }

    @Test func onlyTheNewestUpdateWaitsAndNoneIsRepeated() {
        var queue = SpokenQueue()
        #expect(queue.add("One", .update) == .now && queue.add("Two", .update) == .later && queue.add("Three", .update) == .later)
        #expect(queue.add("Three", .update) == .never)
        #expect(queue.ended() == "Three" && queue.ended() == nil && queue.add("Three", .update) == .never)
    }

    @Test func aNewReplyTakesThePlaceOfTheLast() {
        var queue = SpokenQueue()
        #expect(queue.add("Done", .reply) == .now && queue.add("Next step", .update) == .later && queue.add("Which one?", .reply) == .now)
        #expect(queue.ended() == nil)
    }

    /// Stop, the talk key and muting: nothing that waited may start talking afterwards.
    @Test func silenceIsForGood() {
        var queue = SpokenQueue()
        _ = queue.add("One", .update)
        _ = queue.add("Done", .reply)
        queue.clear()
        #expect(queue.ended() == nil && queue.add("One", .update) == .now)
    }
}

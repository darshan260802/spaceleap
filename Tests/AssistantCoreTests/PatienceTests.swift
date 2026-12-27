import Testing
@testable import AssistantCore

@Suite struct PatienceTests {
    private func wait(_ text: String, _ finished: Double?, known: Bool = false, _ pace: Patience = .natural) -> Double { pace.wait(after: text, finished: finished, isKnown: known) }

    @Test func waitsLongestWhenTheWordsAreCutOff() {
        for text in ["Open Notes and", "Send this to", "I want you to", "Search for", "Play", "Make a new", "Find the one which"] { #expect(wait(text, 0.99) == 3, "\(text)") }
    }

    @Test func aFinishedSentenceGoesOnSoon() {
        #expect(wait("Search YouTube for lofi songs.", 0.95) == 1.2)
        #expect(wait("Scroll down.", 0.95, known: true) == 0.45)
    }

    /// The user's own thinking pauses scored below 0.1 at 40 of 53 places, and lasted about a second and more.
    @Test func aThinkingToneGetsTime() {
        #expect(wait("I have observed that it is not waiting for me", 0.05) > 2.2)
        #expect(wait("Send the report", 0.3) > wait("Send the report", 0.45) && wait("Send the report", 0.45) > wait("Send the report", 0.6))
        #expect(wait("Scroll down", 0.05, known: true) < 1.1)
        // Without the model it takes a middle way.
        #expect((1.4...1.8).contains(wait("Send the report", nil)))
    }

    @Test func thePaceIsUpToTheUser() { #expect(wait("Send it", 0.2, .quick) < wait("Send it", 0.2) && wait("Send it", 0.2) < wait("Send it", 0.2, .patient)) }

    @Test func goingOnAfterwardsStillCounts() { #expect(Addressed.judge("and make it blue", isWorking: true) == .yes && Addressed.judge("and he said no", isWorking: true) == .unsure) }
}

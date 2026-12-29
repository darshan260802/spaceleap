import Testing
@testable import AssistantCore

struct UpdateTests {
    private let nothing = Activity()

    /// The bar with its result, a silent microphone or a forgotten draft once kept a finished update waiting for good.
    @Test func anOpenBarDoesNotHoldUpAnUpdateTheUserStarted() {
        #expect(UpdateWait.mayRestart(nothing, byHand: true, waited: .zero))
        #expect(UpdateWait.mayRestart(Activity(isTalking: true, hasDraft: true), byHand: true, waited: .zero))
    }

    @Test func aTaskGetsAMomentButNotForever() {
        let busy = Activity(isWorking: true)
        #expect(!UpdateWait.mayRestart(busy, byHand: true, waited: .zero))
        #expect(!UpdateWait.mayRestart(busy, byHand: true, waited: UpdateWait.grace - .seconds(1)))
        #expect(UpdateWait.mayRestart(busy, byHand: true, waited: UpdateWait.grace))
    }

    /// Nobody asked for this one, so it never cuts anything off. After a while the user is asked instead.
    @Test func anUpdateByItselfNeverInterrupts() {
        #expect(UpdateWait.mayRestart(nothing, byHand: false, waited: .zero))
        for busy in [Activity(isWorking: true), Activity(isTalking: true), Activity(hasDraft: true)] {
            #expect(!UpdateWait.mayRestart(busy, byHand: false, waited: .seconds(86_400)))
        }
        #expect(!UpdateWait.shouldAsk(byHand: false, waited: .zero) && UpdateWait.shouldAsk(byHand: false, waited: UpdateWait.patience))
        #expect(!UpdateWait.shouldAsk(byHand: true, waited: UpdateWait.patience))
    }
}

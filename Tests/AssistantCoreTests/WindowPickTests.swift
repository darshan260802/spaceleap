import CoreGraphics
import Testing
@testable import AssistantCore

struct WindowPickTests {
    private let point = CGPoint(x: 50, y: 50)
    private func window(_ id: Int, _ pid: Int32, layer: Int = 0, x: CGFloat = 0) -> ScreenWindow { ScreenWindow(id: id, processID: pid, layer: layer, frame: CGRect(x: x, y: 0, width: 100, height: 100)) }

    @Test func picksTheFrontmostWindowOfTheAppThatIsThere() {
        let menu = window(1, 7, layer: 101), page = window(2, 7)
        #expect(WindowPick.window(at: point, owner: 7, own: 1, in: [menu, page]) == menu)
    }

    @Test func looksThroughInvisibleWindowsOfOtherApps() {
        #expect(WindowPick.window(at: point, owner: 7, own: 1, in: [window(1, 9, layer: 1000), window(2, 7)])?.id == 2)
        #expect(WindowPick.window(at: point, owner: nil, own: 1, in: [window(1, 9, layer: 1000), window(2, 7)])?.id == 2)
    }

    /// The parts of a web page may say they belong to a helper without windows.
    @Test func anOwnerWithoutAWindowThereFallsBack() {
        #expect(WindowPick.window(at: point, owner: 8, own: 1, in: [window(2, 7)])?.id == 2)
    }

    @Test func neverPicksItselfOrAWindowElsewhere() {
        #expect(WindowPick.window(at: point, owner: 1, own: 1, in: [window(1, 1), window(2, 7, x: 200)]) == nil)
    }
}

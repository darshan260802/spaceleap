import CoreGraphics
import Testing
@testable import AssistantCore

struct TrailTests {
    private func moved() -> Trail {
        var trail = Trail()
        for step in 0...20 { trail.add(CGPoint(x: Double(step) * 10, y: 50), at: Double(step) * 0.008) }
        return trail
    }

    @Test func showsWhileMovingAndGoesAwayAfterwards() {
        let trail = moved()
        #expect(!trail.isGone(at: 0.17) && !trail.outline(at: 0.17).isEmpty && trail.stars(at: 0.17).count > 8)
        #expect(trail.isGone(at: 1) && trail.outline(at: 1).isEmpty && trail.stars(at: 1).isEmpty)
    }

    @Test func hasNoHoleBehindThePointer() {
        let outline = moved().outline(at: 0.17)
        for x in stride(from: 100.0, through: 204, by: 2) { #expect(outline.contains(CGPoint(x: x, y: 50))) }
        for y in [47.0, 53] { #expect(outline.contains(CGPoint(x: 197, y: y))) }
    }

    /// It once began as a point and widened like a cone.
    @Test func isEquallyWideFromEndToEnd() {
        let outline = moved().outline(at: 0.17), edge = Trail.width / 2 - 0.3
        for x in stride(from: 2.0, through: 198, by: 7) {
            for y in [50 - edge, 50 + edge] { #expect(outline.contains(CGPoint(x: x, y: y))) }
            for y in [50 - edge - 1, 50 + edge + 1] { #expect(!outline.contains(CGPoint(x: x, y: y))) }
        }
    }

    @Test func fadesOnceThePointerRests() {
        let trail = moved()
        #expect(trail.opacity(at: 0.17) == 1 && trail.opacity(at: 0.5) < 0.6 && trail.opacity(at: 0.7) == 0)
    }

    @Test func aRestingPointerLeavesNone() {
        var trail = Trail()
        for step in 0...20 { trail.add(CGPoint(x: 5, y: 5), at: Double(step) * 0.008) }
        #expect(trail.outline(at: 0.16).isEmpty && trail.stars(at: 0.16).isEmpty)
    }

    /// With the pointer speed on Instant it is there in one step.
    @Test func aJumpHasAWholeTrailToo() {
        var trail = Trail()
        trail.add(.zero, at: 0)
        trail.add(CGPoint(x: 300, y: 0), at: 0.01)
        #expect(trail.outline(at: 0.02).boundingBox.width > 280 && trail.stars(at: 0.02).count > 20)
    }

    @Test func starsStayInsideAndInPlace() {
        let trail = moved(), early = trail.stars(at: 0.17), later = trail.stars(at: 0.3)
        for star in early { #expect(abs(star.center.y - 50) + star.radius <= Trail.width / 2 + 0.01) }
        #expect(early.count == later.count && zip(early, later).allSatisfy { abs($0.center.x - $1.center.x) < 0.01 && $1.opacity < $0.opacity })
    }
}

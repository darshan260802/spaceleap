import CoreGraphics

/// The dark ribbon behind Spaceleap's own pointer, with small stars in it. It follows the way that was moved and is gone soon after.
public struct Trail: Sendable {
    public struct Star: Sendable, Equatable {
        public var center: CGPoint
        public var radius: Double
        public var opacity: Double
    }

    private struct Spot: Sendable { var point: CGPoint; var time: Double; var way: Double }

    /// Seconds until a part of it has faded.
    public static let life = 0.5
    /// Across, the same from one end to the other.
    public static let width = 12.0
    private static let step = 5.0, starGap = 11.0
    private var spots: [Spot] = []

    public init() {}

    /// `time` in seconds, never going back. A jump is filled in, so the ribbon is whole at every pointer speed.
    public mutating func add(_ point: CGPoint, at time: Double) {
        spots.removeAll { time - $0.time >= Self.life }
        guard let last = spots.last else { return spots.append(Spot(point: point, time: time, way: 0)) }
        let length = hypot(point.x - last.point.x, point.y - last.point.y)
        // Resting on the spot is not moving.
        guard length >= 1 else { return }
        let parts = max(1, Int((length / Self.step).rounded(.up)))
        for part in 1...parts {
            let t = Double(part) / Double(parts)
            spots.append(Spot(point: CGPoint(x: last.point.x + (point.x - last.point.x) * t, y: last.point.y + (point.y - last.point.y) * t), time: time, way: last.way + length * t))
        }
    }

    public mutating func clear() { spots = [] }

    public func isGone(at time: Double) -> Bool { !spots.contains { time - $0.time < Self.life } }

    /// Equally wide all along, with round ends. Empty while there is nothing to see.
    public func outline(at time: Double, width: Double = Self.width) -> CGPath {
        let alive = alive(at: time)
        guard alive.count > 1 else { return CGMutablePath() }
        let way = CGMutablePath()
        way.addLines(between: alive.map(\.point))
        return way.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
    }

    /// How visible the whole of it is. It fades once the pointer rests, while its old end is drawn in.
    public func opacity(at time: Double) -> Double { spots.last.map { min(1, Self.strength($0, time) * 1.6) } ?? 0 }

    /// They stay where they were left, inside the ribbon, and fade with it.
    public func stars(at time: Double) -> [Star] {
        let alive = alive(at: time)
        guard alive.count > 1 else { return [] }
        return (1..<alive.count).compactMap { index in
            let number = Int(alive[index].way / Self.starGap)
            guard number > Int(alive[index - 1].way / Self.starGap) else { return nil }
            let side = Self.side(alive, index), radius = 0.9 + 0.8 * Self.chance(number, 2)
            let off = (Self.chance(number, 1) * 2 - 1) * (Self.width / 2 - radius) * 0.6
            return Star(center: CGPoint(x: alive[index].point.x + side.dx * off, y: alive[index].point.y + side.dy * off), radius: radius, opacity: Self.strength(alive[index], time))
        }
    }

    private func alive(at time: Double) -> [Spot] { spots.filter { time - $0.time < Self.life } }

    private static func strength(_ spot: Spot, _ time: Double) -> Double { min(1, max(0, 1 - (time - spot.time) / life)) }

    private static func side(_ alive: [Spot], _ index: Int) -> CGVector {
        let from = alive[max(0, index - 1)].point, to = alive[min(alive.count - 1, index + 1)].point, length = max(0.001, hypot(to.x - from.x, to.y - from.y))
        return CGVector(dx: -(to.y - from.y) / length, dy: (to.x - from.x) / length)
    }

    /// The same for the same star every time, from 0 to 1.
    private static func chance(_ number: Int, _ salt: UInt64) -> Double {
        var x = UInt64(truncatingIfNeeded: number) &* 0x9E37_79B9_7F4A_7C15 &+ salt &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((x ^ (x >> 31)) >> 11) / Double(1 << 53)
    }
}

import CoreGraphics
import Foundation

/// Something drawn on the screen to show the user, never to act.
public enum Mark: Sendable, Equatable {
    public enum Shape: String, Sendable { case point, circle, box }

    case around(Shape, Target, String)
    /// A free line through points of the overview image. `isArrow` puts a head on its end.
    case line([CGPoint], isArrow: Bool, String)
    /// Something seen in the picture that has no id. `inCloseUp` means the numbers are positions in the close-up image.
    case region(Shape, CGRect, String, inCloseUp: Bool)
    /// Squares to write in, such as a game board. Without a place it goes in the middle of the screen.
    case grid(CGRect?, columns: Int, rows: Int)
    /// Text in a square of a grid, or at a point with a size.
    case write(Place, String, size: Int?)
    case erase(String)
    /// A whole drawing. It takes the place of the one that is up.
    case picture(Artwork)

    public enum Place: Sendable, Equatable { case cell(String, Int), at(CGPoint) }

    public var label: String {
        switch self {
        case .around(_, _, let label), .line(_, _, let label), .region(_, _, let label, _): label
        case .write(_, let text, _): text
        case .grid, .erase, .picture: ""
        }
    }
}

/// Where a label and its arrow go. All rectangles use the same top-left coordinates.
public struct MarkLayout: Sendable, Equatable {
    public var label: CGRect
    public var start: CGPoint
    public var end: CGPoint
    /// Pulls the arrow into a slight curve, like one drawn by hand.
    public var bend: CGPoint

    /// Room for an arrow, or just enough to sit beside something circled.
    public static let arrowReach: CGFloat = 74, besideReach: CGFloat = 14
    static let gap: CGFloat = 7

    /// Tries the places around the target and takes the one that covers the least.
    public static func place(label size: CGSize, at target: CGRect, in area: CGRect, reach: CGFloat = arrowReach, avoiding obstacles: [CGRect] = []) -> MarkLayout {
        let bounds = area.insetBy(dx: 12, dy: 12)
        // Beside something circled, straight below or above reads best.
        let isClose = reach < 40
        // Below first, since what belongs to a control is usually to its right or above it.
        let directions: [(CGFloat, CGFloat)] = isClose ? [(0, 1), (0, -1), (1, 0), (-1, 0), (0.6, 1), (-0.6, 1), (0.6, -1), (-0.6, -1)] : [(0.55, 1), (-0.55, 1), (0.55, -1), (-0.55, -1), (1, 0.25), (-1, 0.25), (0, 1), (0, -1)]
        func rect(_ way: (CGFloat, CGFloat)) -> CGRect {
            let x = target.midX + way.0 * (target.width / 2 + reach + size.width / 2 * abs(way.0))
            let y = target.midY + way.1 * (target.height / 2 + reach * 0.8 + size.height / 2)
            return CGRect(x: x - size.width / 2, y: y - size.height / 2, width: size.width, height: size.height)
        }
        func cost(_ rect: CGRect) -> CGFloat {
            func covered(_ other: CGRect) -> CGFloat { let part = rect.intersection(other); return part.isNull ? 0 : part.width * part.height }
            let outside = rect.width * rect.height - covered(bounds)
            return outside * 4 + covered(target.insetBy(dx: -10, dy: -10)) * 6 + obstacles.reduce(0) { $0 + covered($1) }
        }
        var best = rect(directions[0])
        var least = cost(best)
        for way in directions.dropFirst() {
            let next = rect(way), price = cost(next)
            if price < least - 1 { best = next; least = price }
        }
        best.origin.x = min(max(best.minX, bounds.minX), max(bounds.minX, bounds.maxX - best.width))
        best.origin.y = min(max(best.minY, bounds.minY), max(bounds.minY, bounds.maxY - best.height))

        let start = edge(of: best, toward: CGPoint(x: target.midX, y: target.midY), gap: 5)
        let end = edge(of: target, toward: start, gap: gap)
        let across = CGPoint(x: end.y - start.y, y: start.x - end.x)
        let side: CGFloat = best.midX < target.midX ? -0.18 : 0.18
        return MarkLayout(label: best, start: start, end: end,
                          bend: CGPoint(x: (start.x + end.x) / 2 + across.x * side, y: (start.y + end.y) / 2 + across.y * side))
    }

    public func moved(x: CGFloat, y: CGFloat) -> MarkLayout {
        MarkLayout(label: label.offsetBy(dx: x, dy: y), start: CGPoint(x: start.x + x, y: start.y + y), end: CGPoint(x: end.x + x, y: end.y + y), bend: CGPoint(x: bend.x + x, y: bend.y + y))
    }

    /// The point where a line from the middle of `rect` toward `point` leaves it, moved out by `gap`.
    static func edge(of rect: CGRect, toward point: CGPoint, gap: CGFloat) -> CGPoint {
        let dx = point.x - rect.midX, dy = point.y - rect.midY, length = max(hypot(dx, dy), 0.001)
        let scale = min(abs(dx) < 0.001 ? .infinity : rect.width / 2 / abs(dx), abs(dy) < 0.001 ? .infinity : rect.height / 2 / abs(dy))
        let limited = min(scale, 1)
        return CGPoint(x: rect.midX + dx * limited + dx / length * gap, y: rect.midY + dy * limited + dy / length * gap)
    }
}

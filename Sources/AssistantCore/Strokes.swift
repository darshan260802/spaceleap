import CoreGraphics
import Foundation

/// Turns the few points a model gives into the way a brush is moved on an app's own canvas.
public enum Strokes {
    /// A smooth line through all the points, in steps of about `step`.
    public static func smooth(_ points: [CGPoint], step: CGFloat = 4) -> [CGPoint] {
        guard points.count > 2 else { return line(points, step: step) }
        var path = [points[0]]
        for index in 0..<(points.count - 1) {
            let a = points[max(index - 1, 0)], b = points[index], c = points[index + 1], d = points[min(index + 2, points.count - 1)]
            let count = max(1, Int(hypot(c.x - b.x, c.y - b.y) / step))
            for part in 1...count {
                let t = CGFloat(part) / CGFloat(count), t2 = t * t, t3 = t2 * t
                func at(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (3 * b - a - 3 * c + d) * t3)
                }
                path.append(CGPoint(x: at(a.x, b.x, c.x, d.x), y: at(a.y, b.y, c.y, d.y)))
            }
        }
        return path
    }

    /// Straight from point to point. Corners stay corners.
    static func line(_ points: [CGPoint], step: CGFloat) -> [CGPoint] {
        guard var last = points.first else { return [] }
        var path = [last]
        for point in points.dropFirst() {
            let count = max(1, Int(hypot(point.x - last.x, point.y - last.y) / step))
            for part in 1...count { path.append(CGPoint(x: last.x + (point.x - last.x) * CGFloat(part) / CGFloat(count), y: last.y + (point.y - last.y) * CGFloat(part) / CGFloat(count))) }
            last = point
        }
        return path
    }

    /// Fills an area by moving to and fro across it, `gap` apart. An area with arms or holes in its rows takes several strokes.
    public static func shade(_ corners: [CGPoint], gap: CGFloat, step: CGFloat = 14) -> [[CGPoint]] {
        guard corners.count > 2, let top = corners.map(\.y).min(), let bottom = corners.map(\.y).max() else { return [] }
        // However fine the model wants it, a large area must not take minutes.
        let gap = max(gap, 2, (bottom - top) / 250)
        var strokes: [[CGPoint]] = [], open: [Int] = [], isBack = false, y = top + min(gap, bottom - top) / 2
        while y <= bottom {
            var crossings: [CGFloat] = []
            for (index, a) in corners.enumerated() {
                let b = corners[(index + 1) % corners.count]
                if (a.y <= y) != (b.y <= y) { crossings.append(a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x)) }
            }
            crossings.sort()
            let rows = stride(from: 0, to: crossings.count - 1, by: 2).map { index -> [CGPoint] in
                let inset = min(gap / 2, (crossings[index + 1] - crossings[index]) / 2)
                let ends = [CGPoint(x: crossings[index] + inset, y: y), CGPoint(x: crossings[index + 1] - inset, y: y)]
                return isBack ? ends.reversed() : ends
            }
            if rows.count == open.count, zip(rows, open).allSatisfy({ hypot($0[0].x - strokes[$1].last!.x, $0[0].y - strokes[$1].last!.y) < gap * 4 }) {
                for (row, index) in zip(rows, open) { strokes[index] += row }
            } else {
                open = rows.indices.map { strokes.count + $0 }
                strokes += rows
            }
            isBack.toggle()
            y += gap
        }
        return strokes.map { line($0, step: step) }
    }
}

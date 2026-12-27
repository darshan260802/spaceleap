import CoreGraphics
import Foundation

/// Finds out how a model names places in a picture. Models were trained to count pixels, a 0 to 1000 grid or fractions, and
/// are far better at their own way than at the others, whatever they are told.
public enum Pointing {
    public static let size = CGSize(width: 1280, height: 832)
    /// Spread out, because one spot can be right by luck.
    public static let targets: [(name: String, red: Double, green: Double, blue: Double, area: CGRect)] = [
        ("orange", 1, 0.5, 0, CGRect(x: 790, y: 520, width: 200, height: 120)),
        ("blue", 0.15, 0.4, 1, CGRect(x: 90, y: 610, width: 130, height: 90)),
        ("green", 0.1, 0.75, 0.3, CGRect(x: 1080, y: 70, width: 110, height: 80)),
        ("white", 1, 1, 1, CGRect(x: 330, y: 200, width: 60, height: 60)),
    ]

    public static func question(_ space: CoordinateSpace, image: ScreenImage) -> ModelRequest {
        ModelRequest(instructions: "Answer with \(targets.count) lines of four numbers separated by commas, and nothing else.",
                     text: "Find the \(targets.map(\.name).joined(separator: ", ")) rectangles, in that order. For each one give a line with its left, top, right and bottom edges as X,Y,X2,Y2, in \(space.words(for: size)).",
                     images: [image])
    }

    /// How far off a typical answer is, as a share of the picture. Nil when the reply isn't the numbers asked for.
    public static func mistake(_ reply: String, _ space: CoordinateSpace) -> Double? {
        let numbers = SVGNumbers.list(reply.replacingOccurrences(of: "-", with: " "))
        guard numbers.count == targets.count * 4 else { return nil }
        let extent = space.extent(of: size)
        let worst = targets.enumerated().map { index, target -> Double in
            let given = numbers[(index * 4)..<(index * 4 + 4)].map { $0 }, area = target.area
            return zip([area.minX / size.width, area.minY / size.height, area.maxX / size.width, area.maxY / size.height],
                       [given[0] / extent.width, given[1] / extent.height, given[2] / extent.width, given[3] / extent.height]).map { Double(abs($0 - $1)) }.max()!
        }
        return worst.reduce(0, +) / Double(worst.count)
    }
}

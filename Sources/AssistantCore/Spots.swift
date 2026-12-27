import CoreGraphics

/// Finds the separate things in a small picture, such as icons, so a model can pick one by number. Choosing is something every
/// model can do. Writing down where something is, to the pixel, is not.
public enum Spots {
    /// `grey` holds one byte per pixel, one pixel per point of the screen. The rectangles are in the same units, in reading order.
    public static func find(in grey: [UInt8], width: Int, height: Int, join: Int = 3) -> [CGRect] {
        guard width > 8, height > 8, grey.count == width * height else { return [] }
        // Where the picture changes quickly there is an outline.
        var marked = [Bool](repeating: false, count: width * height)
        for y in 0..<(height - 1) {
            for x in 0..<(width - 1) {
                let at = y * width + x, here = Int(grey[at])
                if max(abs(here - Int(grey[at + 1])), abs(here - Int(grey[at + width]))) > 26 { marked[at] = true }
            }
        }
        // Outlines within a few points of each other belong together.
        var seen = marked.map { !$0 }, found: [CGRect] = []
        for start in 0..<marked.count where !seen[start] {
            seen[start] = true
            var queue = [start], next = 0
            var left = start % width, right = left, top = start / width, bottom = top
            while next < queue.count {
                let x = queue[next] % width, y = queue[next] / width
                next += 1
                (left, right, top, bottom) = (min(left, x), max(right, x), min(top, y), max(bottom, y))
                for ny in max(0, y - join)...min(height - 1, y + join) {
                    for nx in max(0, x - join)...min(width - 1, x + join) where !seen[ny * width + nx] {
                        seen[ny * width + nx] = true
                        queue.append(ny * width + nx)
                    }
                }
            }
            let box = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
            let isLine = min(box.width, box.height) < 5, isSpeck = max(box.width, box.height) < 8
            let isEverything = box.width > CGFloat(width) * 0.8 && box.height > CGFloat(height) * 0.6
            if !isLine, !isSpeck, !isEverything { found.append(box) }
        }
        return found.sorted { abs($0.midY - $1.midY) > 12 ? $0.midY < $1.midY : $0.minX < $1.minX }
    }

    /// The listed thing a rough guess most likely meant, if they overlap and are of a similar size.
    static func nearest(to guess: CGRect, among elements: [ScreenElement]) -> ScreenElement? {
        func fit(_ element: ScreenElement) -> CGFloat {
            let both = element.frame.intersection(guess)
            guard !both.isNull, !element.frame.isEmpty else { return 0 }
            return both.width * both.height / (element.frame.width * element.frame.height + guess.width * guess.height - both.width * both.height)
        }
        return elements.map { ($0, fit($0)) }.filter { $0.1 > 0.12 }.max { $0.1 < $1.1 }?.0
    }
}

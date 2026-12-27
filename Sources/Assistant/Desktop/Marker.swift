import AppKit
import AssistantCore

/// Prepares a close-up in which everything that can be chosen has a frame and a number.
enum Marker {
    /// Listed elements keep their own ids. Things nobody listed are found in the picture and get the next free ones.
    static func mark(_ image: CGImage, region: CGRect, elements: [ScreenElement], next: Int) -> (image: ScreenImage, found: [ScreenElement])? {
        let known = elements.filter { region.contains($0.center) && $0.frame.width < region.width * 0.7 && $0.frame.height < region.height * 0.7 && $0.frame.width >= 6 && $0.frame.height >= 6 }
        var number = next
        let found = Spots.find(in: grey(image, Int(region.width), Int(region.height)), width: Int(region.width), height: Int(region.height))
            .map { $0.insetBy(dx: -2, dy: -2).offsetBy(dx: region.minX, dy: region.minY) }
            .filter { spot in
                !known.contains { $0.frame.insetBy(dx: -3, dy: -3).contains(CGPoint(x: spot.midX, y: spot.midY)) && $0.frame.width * $0.frame.height < spot.width * spot.height * 5 }
            }
            .prefix(40).map { spot -> ScreenElement in
                defer { number += 1 }
                return ScreenElement(id: "e\(number)", role: ScreenElement.markRole, label: "", frame: spot, source: .text)
            }

        // Enlarged, because small icons are hard for models to tell apart.
        let scale = min(1280 / region.width, 1000 / region.height, 3), size = CGSize(width: (region.width * scale).rounded(), height: (region.height * scale).rounded())
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        let old = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.current = old }
        var labels: [CGRect] = []
        for item in known.prefix(40) + found {
            let box = CGRect(x: (item.frame.minX - region.minX) * scale, y: size.height - (item.frame.maxY - region.minY) * scale, width: item.frame.width * scale, height: item.frame.height * scale)
            NSColor.systemPink.setStroke()
            let frame = NSBezierPath(rect: box)
            frame.lineWidth = 2
            frame.stroke()
            let words = NSAttributedString(string: item.id, attributes: [.font: NSFont.boldSystemFont(ofSize: 17), .foregroundColor: NSColor.white]), room = words.size()
            // Beside its frame, wherever no other number is.
            let spots = [CGPoint(x: box.midX - room.width / 2, y: box.minY - room.height - 2), CGPoint(x: box.midX - room.width / 2, y: box.maxY + 2),
                         CGPoint(x: box.midX - room.width / 2, y: box.minY - room.height * 2 - 4), CGPoint(x: box.maxX + 2, y: box.midY - room.height / 2)]
                .map { CGRect(x: min(max($0.x, 0), size.width - room.width - 6), y: min(max($0.y, 0), size.height - room.height), width: room.width + 6, height: room.height) }
            let place = spots.first { spot in !labels.contains { $0.intersects(spot) } && !spot.intersects(box.insetBy(dx: 2, dy: 2)) } ?? spots[0]
            labels.append(place)
            NSColor.systemPink.setFill()
            NSBezierPath(rect: place).fill()
            words.draw(at: CGPoint(x: place.minX + 3, y: place.minY))
        }
        guard let marked = context.makeImage(), let data = NSBitmapImageRep(cgImage: marked).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return nil }
        return (ScreenImage(jpeg: data, pixelSize: size, region: region), Array(found))
    }

    /// One byte per point, whatever the display's resolution.
    private static func grey(_ image: CGImage, _ width: Int, _ height: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: max(0, width * height))
        bytes.withUnsafeMutableBytes { memory in
            guard let context = CGContext(data: memory.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return bytes
    }
}

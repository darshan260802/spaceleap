import CoreGraphics
import Foundation
import ImageIO
import AssistantCore
import UniformTypeIdentifiers

struct ConnectionReport: Sendable, Equatable {
    var firstTextMilliseconds: Int
    var seesImages: Bool
    var thinking: [Thinking]
}

/// Checks streaming, image reading and which thinking levels a model accepts.
enum ConnectionTester {
    static func run(_ config: ProviderConfig, secret: @escaping @Sendable () async throws -> String) async throws -> ConnectionReport {
        var base = config
        base.thinking = .automatic
        let start = ContinuousClock.now
        var first: Duration?
        var reply = ""
        for try await text in HTTPModelClient(config: base, secret: secret).stream(question) {
            if first == nil { first = start.duration(to: .now) }
            reply += text
        }
        let accepted = await withTaskGroup(of: Thinking?.self) { group in
            for level in Thinking.allCases where level != .automatic {
                var probe = config
                probe.thinking = level
                let client = HTTPModelClient(config: probe, secret: secret)
                group.addTask {
                    do {
                        for try await _ in client.stream(question) {}
                        return level
                    } catch { return nil }
                }
            }
            var found: Set<Thinking> = [.automatic]
            for await level in group { if let level { found.insert(level) } }
            return found
        }
        let elapsed = first ?? .zero
        return ConnectionReport(firstTextMilliseconds: Int(elapsed / .milliseconds(1)), seesImages: reply.lowercased().contains("green"),
                                thinking: Thinking.allCases.filter(accepted.contains))
    }

    private static var question: ModelRequest {
        let size = CGSize(width: 128, height: 128)
        let context = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0, green: 0.65, blue: 0.2, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return ModelRequest(instructions: "Answer with one lowercase word and nothing else.", text: "What colour fills this image?",
                            images: [ScreenImage(jpeg: data as Data, pixelSize: size, region: CGRect(origin: .zero, size: size))])
    }
}

import CoreGraphics
import Foundation
import ImageIO
import AssistantCore
import UniformTypeIdentifiers

struct ConnectionReport: Sendable, Equatable {
    var firstTextMilliseconds: Int
    var seesImages: Bool
    var thinking: [Thinking]
    /// Set when a different API or path worked instead of the chosen one.
    var switchedTo: String?
}

/// Makes the client that suits a configuration.
typealias ModelMaker = @Sendable (ProviderConfig) -> any ModelClient

/// Checks streaming, image reading and which thinking levels a model accepts.
enum ConnectionTester {
    /// Tries the settings as they are, then the other ways to reach the same model. Returns the settings that worked.
    static func find(_ config: ProviderConfig, _ make: @escaping ModelMaker) async throws -> (config: ProviderConfig, report: ConnectionReport) {
        do { return (config, try await run(config, make)) }
        catch let first as ProviderError where first.mayWorkElsewhere {
            var telling: ProviderError?
            for other in config.alternatives {
                do {
                    var report = try await run(other, make)
                    report.switchedTo = other.kind == config.kind ? "a different address" : other.kind.title
                    return (other, report)
                } catch let error as ProviderError {
                    // A refusal for another reason, such as no access to the model, says more than "not supported".
                    if telling == nil, !error.mayWorkElsewhere { telling = error }
                }
            }
            throw telling ?? first
        }
    }

    static func run(_ config: ProviderConfig, _ make: @escaping ModelMaker) async throws -> ConnectionReport {
        var base = config
        base.thinking = .automatic
        let start = ContinuousClock.now
        var first: Duration?
        var reply = ""
        do {
            for try await text in make(base).stream(question) {
                if first == nil { first = start.duration(to: .now) }
                reply += text
            }
        } catch let error as ProviderError where error == .unannouncedEnd {
            // Nothing is acted on here, so a one-word reply without a formal end is fine.
        }
        // Claude Code sorts out the levels itself, and each try would start another copy of it.
        let accepted = config.kind == .claudeCode ? Set(Thinking.allCases) : await withTaskGroup(of: Thinking?.self) { group in
            for level in Thinking.allCases where level != .automatic {
                var probe = config
                probe.thinking = level
                let client = make(probe)
                group.addTask {
                    do {
                        for try await _ in client.stream(question) {}
                        return level
                    } catch { return error as? ProviderError == .unannouncedEnd ? level : nil }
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

    /// Asks where a few rectangles are, once in each way of counting, and returns the way the model gets right.
    /// Nil when it answered none, `isExact` false when it missed them all by a lot.
    static func pointing(_ config: ProviderConfig, _ make: @escaping ModelMaker) async -> (space: CoordinateSpace, isExact: Bool)? {
        let image = picture(Pointing.size, back: CGColor(gray: 0.16, alpha: 1), Pointing.targets.map { (CGColor(red: $0.red, green: $0.green, blue: $0.blue, alpha: 1), $0.area) })
        let found = await withTaskGroup(of: (CoordinateSpace, Double)?.self) { group in
            for space in CoordinateSpace.allCases {
                let client = make(config)
                group.addTask {
                    var reply = ""
                    do { for try await text in client.stream(Pointing.question(space, image: image)) { reply += text } }
                    catch { guard error as? ProviderError == .unannouncedEnd else { return nil } }
                    return Pointing.mistake(reply, space).map { (space, $0) }
                }
            }
            var found: [CoordinateSpace: Double] = [:]
            for await result in group { if let result { found[result.0] = result.1 } }
            return found
        }
        // Pixels are kept unless another way is clearly better.
        guard let best = found.min(by: { $0.value + ($0.key == .pixels ? 0 : 0.01) < $1.value + ($1.key == .pixels ? 0 : 0.01) }) else { return nil }
        return (best.key, best.value < 0.05)
    }

    private static var question: ModelRequest {
        let size = CGSize(width: 128, height: 128)
        let green = CGColor(red: 0, green: 0.65, blue: 0.2, alpha: 1)
        return ModelRequest(instructions: "Answer with one lowercase word and nothing else.", text: "What colour fills this image?", images: [picture(size, back: green, [])])
    }

    /// Rectangles are measured from the top left.
    private static func picture(_ size: CGSize, back: CGColor, _ rects: [(CGColor, CGRect)]) -> ScreenImage {
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(back)
        context.fill(CGRect(origin: .zero, size: size))
        for (colour, rect) in rects {
            context.setFillColor(colour)
            context.fill(CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height))
        }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return ScreenImage(jpeg: data as Data, pixelSize: size, region: CGRect(origin: .zero, size: size))
    }
}

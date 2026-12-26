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

/// Checks streaming, image reading and which thinking levels a model accepts.
enum ConnectionTester {
    /// Tries the settings as they are, then the other ways to reach the same model. Returns the settings that worked.
    static func find(_ config: ProviderConfig, secret: @escaping @Sendable () async throws -> String) async throws -> (config: ProviderConfig, report: ConnectionReport) {
        do { return (config, try await run(config, secret: secret)) }
        catch let first as ProviderError where first.mayWorkElsewhere {
            var telling: ProviderError?
            for other in config.alternatives {
                do {
                    var report = try await run(other, secret: secret)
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

    static func run(_ config: ProviderConfig, secret: @escaping @Sendable () async throws -> String) async throws -> ConnectionReport {
        var base = config
        base.thinking = .automatic
        let start = ContinuousClock.now
        var first: Duration?
        var reply = ""
        do {
            for try await text in HTTPModelClient(config: base, secret: secret).stream(question) {
                if first == nil { first = start.duration(to: .now) }
                reply += text
            }
        } catch let error as ProviderError where error == .unannouncedEnd {
            // Nothing is acted on here, so a one-word reply without a formal end is fine.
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

import Foundation
import AssistantCore

struct SpeedResult: Sendable, Identifiable, Equatable {
    let id: String
    var firstText: [Int] = []
    var fullReply: [Int] = []

    static func middle(_ values: [Int]) -> Int? { values.isEmpty ? nil : values.sorted()[values.count / 2] }
}

/// Runs the same short task a few ways. Rounds are interleaved, so a slow moment on the network affects all of them alike.
enum SpeedComparison {
    static func run(_ config: ProviderConfig, levels: [Thinking], screen: Snapshot, _ make: ModelMaker,
                    update: @Sendable ([SpeedResult]) async -> Void) async throws {
        let full = PromptBuilder(coordinates: config.coordinates).request(task: "This is a speed check. Reply with exactly: answer \"ready\"", journal: [], snapshot: screen)
        var plain = full
        plain.images = []
        var ways = levels.flatMap { level in [(level, full, "with picture", false), (level, plain, "without picture", false)] }
        if config.offersFast { ways += levels.map { ($0, full, "with picture, Fast", true) } }
        var results = ways.map { SpeedResult(id: "Thinking \($0.0.title), \($0.2)") }
        for _ in 0..<3 {
            for (index, way) in ways.enumerated() {
                var config = config
                config.thinking = way.0
                config.isFast = way.3
                let client = make(config)
                if config.kind == .claudeCode {
                    // In real use a copy is already waiting.
                    client.warmUp(for: way.1.instructions)
                    try await Task.sleep(for: .seconds(1.5))
                }
                let start = ContinuousClock.now
                var first: Int?
                for try await _ in client.stream(way.1) {
                    if first == nil { first = Int(start.duration(to: .now) / .milliseconds(1)) }
                }
                results[index].firstText.append(first ?? 0)
                results[index].fullReply.append(Int(start.duration(to: .now) / .milliseconds(1)))
                await update(results)
            }
        }
    }
}

import Foundation

public enum Stage: String, Sendable, CaseIterable {
    case voice = "You stop talking to request"
    case settle = "Wait for screen to settle"
    case snapshot = "Read screen"
    case request = "Prepare request"
    case firstText = "Model: first text"
    case reply = "Model: full reply"
    case dispatch = "Command to action"
    case action = "Perform action"
    case local = "Task without the model"
    case task = "Task with the model"
}

/// Stage timings, kept in memory only. No content is recorded.
public final class Metrics: @unchecked Sendable {
    public struct Row: Sendable, Identifiable {
        public let stage: Stage
        public let count: Int
        public let p50: Double
        public let p95: Double
        public var id: String { stage.rawValue }
    }

    private let lock = NSLock()
    private var samples: [Stage: [Double]] = [:]

    public init() {}

    public func record(_ stage: Stage, since start: ContinuousClock.Instant) {
        let elapsed = start.duration(to: .now)
        let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        lock.withLock {
            var list = samples[stage, default: []]
            if list.count >= 500 { list.removeFirst() }
            list.append(ms)
            samples[stage] = list
        }
    }

    public func rows() -> [Row] {
        lock.withLock {
            Stage.allCases.compactMap { stage in
                guard let list = samples[stage]?.sorted(), !list.isEmpty else { return nil }
                func at(_ p: Double) -> Double { list[min(list.count - 1, Int(Double(list.count) * p))] }
                return Row(stage: stage, count: list.count, p50: at(0.5), p95: at(0.95))
            }
        }
    }
}

import Foundation

/// Finds the user's own words in speech that several people share.
///
/// In a busy room somebody else fills the user's pauses, so one phrase may hold both. Judging it as a whole would throw the user's
/// words away with the others'. It is judged in overlapping pieces instead, and only the pieces that clearly aren't the user go.
/// People who speak at exactly the same moment can't be told apart this way.
public struct VoicePieces: Sendable {
    public enum Owner: Sendable, Equatable { case user, doubtful, other }

    /// Seconds of speech compared at a time. Less says too little about a voice.
    public static let window = 1.5
    static let step = 0.5
    /// Phrases with less speech than this are judged as a whole.
    public static let least = 2.0
    /// How far below the limit a voice must be before its words are dropped.
    public static let margin = 0.08

    public static func owner(likeness: Double, limit: Double) -> Owner {
        likeness >= limit ? .user : likeness >= limit - margin ? .doubtful : .other
    }

    /// Where each spoken frame begins in the recording. Quiet frames aren't listed.
    private let frames: [Int]
    private let frame: Int
    private let perWindow: Int
    private let perStep: Int

    /// `frame` is the length of a frame in samples.
    public init(spoken frames: [Int], frame: Int, rate: Double) {
        self.frames = frames
        self.frame = frame
        perWindow = max(1, Int(Self.window * rate) / frame)
        perStep = max(1, Int(Self.step * rate) / frame)
    }

    /// The pieces to judge, as places in the list of spoken frames.
    public var windows: [Range<Int>] {
        guard frames.count > perWindow else { return [frames.indices] }
        var found = stride(from: 0, through: frames.count - perWindow, by: perStep).map { $0..<($0 + perWindow) }
        if let last = found.last, last.upperBound < frames.count { found.append((frames.count - perWindow)..<frames.count) }
        return found
    }

    /// Who spoke each part of the recording. `likeness` has one value for each window.
    /// `endsWithOther` when somebody else is known to have been speaking at the end.
    public func owners(_ likeness: [Double], limit: Double, endsWithOther: Bool = false) -> [(range: Range<Int>, owner: Owner)] {
        let windows = windows
        guard windows.count == likeness.count, !frames.isEmpty else { return [] }
        // Several windows cover each step, and their average settles whose it is.
        var parts: [(from: Int, owner: Owner)] = []
        for start in stride(from: 0, to: frames.count, by: perStep) {
            let middle = min(start + perStep / 2, frames.count - 1)
            let near = windows.indices.filter { windows[$0].contains(middle) }.map { likeness[$0] }
            let owner = Self.owner(likeness: near.reduce(0, +) / Double(max(near.count, 1)), limit: limit)
            if parts.last?.owner != owner { parts.append((start, owner)) }
        }
        var reach = [Int: Int]()
        if endsWithOther, parts.count > 1, let last = parts.last, last.owner == .doubtful {
            parts[parts.count - 1].owner = .other
            reach[last.from] = perStep
        }
        // People change over at a pause, so the cut goes to the longest one nearby rather than through a word.
        // Where the user and somebody else meet, the windows hold both and seem doubtful. That is one change, somewhere in the middle.
        for index in parts.indices.dropFirst().dropLast().reversed() where parts[index].owner == .doubtful && parts[index - 1].owner != parts[index + 1].owner {
            let length = parts[index + 1].from - parts[index].from
            guard length <= 3 * perStep else { continue }
            parts[index + 1].from -= length / 2
            reach[parts[index + 1].from] = length / 2
            parts.remove(at: index)
        }
        for index in parts.indices.dropFirst() {
            let far = perStep + (reach[parts[index].from] ?? 0)
            let low = max(parts[index - 1].from + 1, parts[index].from - far), high = min(frames.count - 1, parts[index].from + far)
            guard low <= high, let best = (low...high).max(by: { gap(before: $0) < gap(before: $1) }), gap(before: best) > 0 else { continue }
            parts[index].from = best
        }
        return parts.enumerated().map { index, part in
            let from = index == 0 ? 0 : frames[part.from]
            let to = index + 1 < parts.count ? frames[parts[index + 1].from] : frames[frames.count - 1] + frame
            return (from..<max(from, to), part.owner)
        }
    }

    /// The parts to keep: the user's, and doubtful ones only next to them. Nil when nothing has to go, empty when nothing is the user's.
    public func kept(_ likeness: [Double], limit: Double, endsWithOther: Bool = false) -> [Range<Int>]? {
        let owners = owners(likeness, limit: limit, endsWithOther: endsWithOther)
        guard owners.contains(where: { $0.owner == .user }) else { return [] }
        guard owners.contains(where: { $0.owner == .other }) else { return nil }
        return owners.indices.filter { index in
            switch owners[index].owner {
            case .user: true
            case .other: false
            case .doubtful: (index > 0 && owners[index - 1].owner == .user) || (index + 1 < owners.count && owners[index + 1].owner == .user)
            }
        }.map { owners[$0].range }
    }

    private func gap(before index: Int) -> Int { frames[index] - frames[index - 1] - frame }
}

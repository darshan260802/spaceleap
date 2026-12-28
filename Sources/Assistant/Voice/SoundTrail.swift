import os

/// The last seconds of a microphone, so that whoever takes over listening hears what was said before that too, without a gap.
final class SoundTrail: Sendable {
    private struct State: Sendable {
        /// Kept as it came in. Letting go of the oldest is then free, however often it happens.
        var pieces: [[Int16]] = []
        /// How many samples came before the first one kept.
        var dropped = 0
        var kept = 0
        var follower: Microphone.OnSamples?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Longer than anyone takes for the phrase and a request.
    private static let longest = 15 * 16_000

    func add(_ samples: [Int16], _ level: Float) {
        state.withLock { state in
            if let follower = state.follower { return follower(samples, level) }
            state.pieces.append(samples)
            state.kept += samples.count
            while state.kept > Self.longest, let first = state.pieces.first {
                state.pieces.removeFirst()
                state.kept -= first.count
                state.dropped += first.count
            }
        }
    }

    /// Passes on everything since sample number `start`, and from then on whatever comes in. Nothing is lost or heard twice in between.
    func follow(from start: Int, _ follower: @escaping Microphone.OnSamples) {
        state.withLock { state in
            let all = state.pieces.flatMap { $0 }
            follower(Array(all.dropFirst(max(0, start - state.dropped))), 0)
            state.pieces = []
            state.follower = follower
        }
    }
}

/// An open microphone on its way from the wake phrase to the request.
struct Handover: Sendable {
    let microphone: Microphone
    let trail: SoundTrail
    /// The sample at which the wake phrase begins.
    let start: Int
}

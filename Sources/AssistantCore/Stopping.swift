import Foundation

/// Decides whether a "stop" is obeyed when only the user's voice should count.
///
/// One short word says too little about a voice, and a shouted one sounds unlike the calm voice that was learned. Demanding a match meant that the
/// user's own "stop" was refused again and again. Going on against somebody's will is far worse than stopping once too often, so only a voice that is
/// clearly somebody else's is turned away, and only the first time.
public struct Stopping: Sendable {
    /// Seconds in which a second "stop" counts, whoever says it.
    static let reach = 12.0

    private var refused: Double?

    public init() {}

    /// `isEcho` when it may be the reply being read aloud that said it.
    public mutating func counts(_ text: String, verdict: SpeakerCheck.Verdict, isDoubtful: Bool, isEcho: Bool = false, at time: Double) -> Bool {
        let isClearlyOther = verdict == .stranger && !isDoubtful, isMatch = verdict == .user || verdict == .sure
        let isInsisting = VoiceIntent.stopWords(in: text) >= 2 || refused.map { time - $0 <= Self.reach } == true
        guard isMatch || isInsisting || (!isClearlyOther && !isEcho) else {
            refused = time
            return false
        }
        refused = nil
        return true
    }
}

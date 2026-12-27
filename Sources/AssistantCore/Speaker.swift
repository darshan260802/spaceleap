import Foundation

/// Decides whether a phrase came from the person whose voice was learned.
///
/// The limits come from 18 men with the same accent on the same microphone, which is what two people at one Mac sound like. Measured on
/// readers of audiobooks, each with a microphone of their own, others seemed far less alike, and limits set by that let 88% of them in.
public enum SpeakerCheck {
    /// `unclear` when too little was said to tell.
    public enum Verdict: Sendable, Equatable { case unclear, user, sure, stranger }

    /// Seconds of actual speech, and the least likeness accepted for it. Short words carry little of a voice.
    private static let limits: [(seconds: Double, likeness: Double)] = [(0.4, 0.3), (0.5, 0.34), (0.8, 0.42), (1, 0.44), (1.5, 0.46), (2, 0.48), (3, 0.5)]

    /// How alike a voice must be. A cold, another room or sitting further away make a voice less like itself.
    public enum Strictness: String, Codable, Sendable, CaseIterable {
        case relaxed, balanced, strict

        /// Taken off the limits. At the same Mac, balanced lets in about one phrase in four from somebody else and strict one in ten.
        /// Two or three metres away the user is turned away one time in twenty with balanced and one in six with strict.
        var ease: Double {
            switch self {
            case .relaxed: 0.12
            case .balanced: 0.06
            case .strict: 0
            }
        }
    }

    public static func judge(likeness: Double, seconds: Double, strictness: Strictness = .strict) -> Verdict {
        guard seconds >= limits[0].seconds else { return .unclear }
        let limit = limit(for: seconds) - strictness.ease
        if likeness < limit { return .stranger }
        return likeness >= limit + 0.1 && seconds >= 0.8 ? .sure : .user
    }

    static func limit(for seconds: Double) -> Double {
        guard let next = limits.firstIndex(where: { $0.seconds >= seconds }) else { return limits[limits.count - 1].likeness }
        if next == 0 { return limits[0].likeness }
        let low = limits[next - 1], high = limits[next]
        return low.likeness + (high.likeness - low.likeness) * (seconds - low.seconds) / (high.seconds - low.seconds)
    }
}

/// The phrases of one request, kept apart so that one spoken by somebody else can be taken out again.
public struct PhraseBook: Sendable {
    private var phrases: [(id: Int, words: SpokenTurn)] = []

    public init() {}

    public var text: String { phrases.reduce("") { SpokenTurn.join($0, $1.words.text) } }
    public var patience: Double { SpokenTurn.patience(for: text) }

    public func words(of id: Int) -> String { phrases.first { $0.id == id }?.words.text ?? "" }

    public mutating func update(_ words: String, isFinal: Bool, phrase id: Int) {
        if let index = phrases.firstIndex(where: { $0.id == id }) { phrases[index].words.update(words, isFinal: isFinal) }
        else {
            var turn = SpokenTurn()
            turn.update(words, isFinal: isFinal)
            phrases.append((id, turn))
        }
    }

    /// Better words for a phrase that is already here.
    public mutating func replace(_ words: String, phrase id: Int) {
        guard let index = phrases.firstIndex(where: { $0.id == id }) else { return }
        phrases[index].words = SpokenTurn()
        phrases[index].words.update(words, isFinal: true)
    }

    public mutating func remove(_ id: Int) { phrases.removeAll { $0.id == id } }

    public mutating func take() -> String {
        defer { phrases = [] }
        return text
    }
}

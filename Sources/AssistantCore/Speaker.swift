import Foundation

/// Decides whether a phrase came from the person whose voice was learned.
///
/// The limits come from 18 men with the same accent on the same microphone, which is what two people at one Mac sound like. Measured on
/// readers of audiobooks, each with a microphone of their own, others seemed far less alike, and limits set by that let 88% of them in.
public enum SpeakerCheck {
    /// `unclear` when too little was said to tell.
    public enum Verdict: Sendable, Equatable { case unclear, user, sure, stranger }

    /// Whether words said while a reply is read aloud are the user's. The reply itself may leak into the microphone, so it takes a learned
    /// voice, and no doubt about it. Without one everything is `sure`.
    public static func countsOverReply(_ verdict: Verdict, knowsVoice: Bool) -> Bool { knowsVoice && verdict == .sure }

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

    /// The least likeness that counts as the user. `own` as in `judge`, nil for a microphone the voice wasn't learned on.
    public static func least(for seconds: Double, own: Double?, strictness: Strictness) -> Double {
        guard let own else { return limit(for: seconds) - strictness.ease }
        let slack: Double = switch strictness { case .strict: 0.18; case .balanced: 0.26; case .relaxed: 0.34 }
        return max(limit(for: seconds) - 0.12, own - slack - value(at: seconds, in: shortness.map { ($0.seconds, $0.less) }))
    }

    public static func judge(likeness: Double, seconds: Double, strictness: Strictness = .strict) -> Verdict {
        guard seconds >= limits[0].seconds else { return .unclear }
        let limit = least(for: seconds, own: nil, strictness: strictness)
        if likeness < limit { return .stranger }
        return likeness >= limit + 0.1 && seconds >= 0.8 ? .sure : .user
    }

    /// How much less alike a short phrase is to the learned voice than one of two seconds.
    private static let shortness: [(seconds: Double, less: Double)] = [(0.4, 0.24), (0.5, 0.2), (0.8, 0.1), (1, 0.06), (1.5, 0.03), (2, 0), (3, -0.03)]

    /// For a voice learned on the microphone now in use. `own` is how alike the user's own sentences were on it.
    ///
    /// A headset or a far microphone colours every voice the same way, so on it strangers seem alike too, and one limit for all
    /// microphones lets them in. The user is more alike to themselves there as well, and a limit that hangs from that works on each.
    public static func judge(likeness: Double, seconds: Double, own: Double, strictness: Strictness) -> Verdict {
        guard seconds >= limits[0].seconds else { return .unclear }
        let limit = least(for: seconds, own: own, strictness: strictness)
        if likeness < limit { return .stranger }
        return likeness >= limit + 0.08 && seconds >= 0.8 ? .sure : .user
    }

    static func limit(for seconds: Double) -> Double { value(at: seconds, in: limits.map { ($0.seconds, $0.likeness) }) }

    /// Between two entries, a value in proportion. Beyond the ends, the last one.
    private static func value(at seconds: Double, in table: [(Double, Double)]) -> Double {
        guard let next = table.firstIndex(where: { $0.0 >= seconds }) else { return table[table.count - 1].1 }
        if next == 0 { return table[0].1 }
        let low = table[next - 1], high = table[next]
        return low.1 + (high.1 - low.1) * (seconds - low.0) / (high.0 - low.0)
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

    /// Everything but one phrase, which stays behind.
    public mutating func take(except id: Int) -> String {
        let rest = phrases.filter { $0.id == id }
        phrases.removeAll { $0.id == id }
        defer { phrases = rest }
        return text
    }

    public func text(except id: Int) -> String { phrases.reduce("") { $1.id == id ? $0 : SpokenTurn.join($0, $1.words.text) } }

    public mutating func take() -> String {
        defer { phrases = [] }
        return text
    }
}

import Foundation

/// Decides whether a phrase came from the person whose voice was learned.
///
/// The limits come from a test with 26 people reading different sentences, in quiet and with others talking behind them.
/// They lean toward the user: turning them away is more annoying than now and then hearing someone else.
public enum SpeakerCheck {
    public enum Verdict: Sendable, Equatable { case user, sure, stranger }

    /// Seconds of actual speech, and the least likeness accepted for it. Short words carry little of a voice.
    private static let limits: [(seconds: Double, likeness: Double)] = [(0.6, 0.08), (1, 0.16), (1.5, 0.2), (2, 0.24), (3, 0.31), (4, 0.34)]

    public static func judge(likeness: Double, seconds: Double) -> Verdict {
        guard seconds >= limits[0].seconds else { return .user }
        let limit = limit(for: seconds)
        if likeness < limit { return .stranger }
        return likeness >= limit + 0.14 && seconds >= 0.8 ? .sure : .user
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

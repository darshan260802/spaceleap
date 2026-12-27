import Foundation

/// How long to wait after somebody goes quiet before doing what they said. People stop to think in the middle of a sentence.
///
/// The AI model starts working at the first pause and takes over a second, so for most requests this wait costs nothing.
public enum Patience: String, Codable, Sendable, CaseIterable {
    case quick, natural, patient

    private var factor: Double {
        switch self {
        case .quick: 0.6
        case .natural: 1
        case .patient: 1.7
        }
    }

    /// Seconds from the last sound. `finished` is how much it sounded like the end, 0 to 1. `isKnown` is for a request that is
    /// complete as it stands, such as "scroll down".
    public func wait(after text: String, finished: Double?, isKnown: Bool) -> Double {
        // The words leave no doubt: "open Notes and".
        if SpokenTurn.patience(for: text) > 0 || Self.isDangling(text) { return 3 * factor }
        let doubt = 1 - (finished ?? 0.4)
        if isKnown { return (doubt < 0.5 ? 0.45 : 0.45 + (doubt - 0.5) * 1.3) * factor }
        // Below one half it probably isn't the end. The surer that is, the longer the wait.
        return (doubt < 0.5 ? 1.2 : 1.4 + (doubt - 0.5) * 2.2) * factor
    }

    /// Requests that need something after them, however they sounded.
    static func isDangling(_ text: String) -> Bool {
        let words = Instant.normal(text).split(separator: " ").map(String.init)
        guard let first = words.first, let last = words.last else { return false }
        if words.count == 1 { return ["open", "search", "play", "type", "write", "send", "find", "show", "make", "create", "add", "click", "tell", "go", "set", "turn", "put"].contains(first) }
        return ["search for", "look up", "go to", "send a message", "write a", "make a", "create a", "make a new", "create a new", "i need", "i want you to", "can you", "tell me", "show me", "find me"].contains(words.joined(separator: " "))
            || ["which", "whose", "where", "what", "how", "like", "than", "between", "without", "until", "while", "after", "before", "except", "using", "named", "every", "some", "this is", "are", "was", "will", "would", "should", "could", "it's", "that's", "i'm", "we", "they"].contains(last)
    }
}

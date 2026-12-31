/// Decides whether a reply is read aloud.
///
/// Off means off by the user's choice: muted by hand, or a bar that opens for typing. With push to talk the microphone waits for the key,
/// and it closes by itself after a while. Neither is a reason for silence.
public struct Aloud: Sendable, Equatable {
    public enum Answer: Sendable, Equatable { case now, afterKey, never }

    /// The user wants the microphone off. It ends when they talk again or open the bar anew.
    public private(set) var isMicOff = false

    public init() {}

    public mutating func micOff() { isMicOff = true }
    public mutating func micOn() { isMicOff = false }

    /// `isWanted` is "Speak replies" and `evenWhenOff` "Speak when the mic is off". Nothing is said over a user who holds the talk key.
    public func answer(isWanted: Bool, evenWhenOff: Bool, isKeyHeld: Bool) -> Answer {
        guard isWanted, evenWhenOff || !isMicOff else { return .never }
        return isKeyHeld ? .afterKey : .now
    }
}

/// Whether two sentences tell the user the same thing.
public enum Said {
    private static let turning: Set<String> = ["not", "no", "never", "don't", "can't", "couldn't", "didn't", "isn't", "wasn't", "won't", "नहीं", "ન", "નથી", "નહીં"]

    /// The same words, but for one here and there. A different number, or a "not", makes it news.
    public static func isSame(_ a: String, _ b: String) -> Bool {
        let one = words(a), other = words(b)
        guard !one.isEmpty, !other.isEmpty else { return false }
        if one == other { return true }
        let changed = one.symmetricDifference(other)
        guard changed.isDisjoint(with: turning), !changed.contains(where: { $0.contains(where: \.isNumber) }) else { return false }
        return Double(one.intersection(other).count) >= 0.8 * Double(one.union(other).count)
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().replacingOccurrences(of: "’", with: "'").split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init))
    }
}

/// What is read aloud next, when more comes while something is still being said.
///
/// Short updates during a task may be overtaken, and the last one is enough. A reply is never lost, and doesn't cut an update off mid-word.
public struct SpokenQueue: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case update, reply }
    public enum Next: Sendable, Equatable { case now, later, never }

    private var current: Kind?
    private var waiting: (kind: Kind, text: String)?
    /// The last update of this request, whether or not it was heard to its end.
    private var lastUpdate = ""
    /// The update being said, or the last one that was heard.
    private var heard = ""

    public init() {}

    public static func == (a: Self, b: Self) -> Bool { a.current == b.current && a.waiting?.kind == b.waiting?.kind && a.waiting?.text == b.waiting?.text && a.lastUpdate == b.lastUpdate && a.heard == b.heard }

    /// `now` takes the place of whatever is being said.
    public mutating func add(_ text: String, _ kind: Kind) -> Next {
        if kind == .update {
            // Models repeat themselves when they look at the screen again.
            guard !Said.isSame(text, lastUpdate) else { return .never }
            lastUpdate = text
        } else if Said.isSame(text, heard) {
            // They often end a task with the very sentence they have just said.
            waiting = nil
            return .never
        }
        guard let current else {
            self.current = kind
            heard = kind == .update ? text : ""
            return .now
        }
        switch (kind, current) {
        case (.reply, .reply):
            self.current = .reply
            heard = ""
            waiting = nil
            return .now
        case (.reply, .update): waiting = (.reply, text)
        case (.update, _):
            guard waiting?.kind != .reply else { return .never }
            waiting = (.update, text)
        }
        return .later
    }

    /// The last text was said to its end. Returns what comes after it.
    public mutating func ended() -> String? {
        current = waiting?.kind
        if let waiting { heard = waiting.kind == .update ? waiting.text : "" }
        defer { waiting = nil }
        return waiting?.text
    }

    /// Silence at once, for good. The update stays known: after an interruption the model plans again and tends to begin with the same words.
    public mutating func clear() { (current, waiting, heard) = (nil, nil, "") }

    /// Another request may well be answered with the same words.
    public mutating func newRequest() { (lastUpdate, heard) = ("", "") }
}

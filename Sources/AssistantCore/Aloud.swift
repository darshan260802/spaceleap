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

/// What is read aloud next, when more comes while something is still being said.
///
/// Short updates during a task may be overtaken, and the last one is enough. A reply is never lost, and doesn't cut an update off mid-word.
public struct SpokenQueue: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case update, reply }
    public enum Next: Sendable, Equatable { case now, later, never }

    private var current: Kind?
    private var waiting: (kind: Kind, text: String)?
    private var lastUpdate = ""

    public init() {}

    public static func == (a: Self, b: Self) -> Bool { a.current == b.current && a.waiting?.kind == b.waiting?.kind && a.waiting?.text == b.waiting?.text && a.lastUpdate == b.lastUpdate }

    /// `now` takes the place of whatever is being said.
    public mutating func add(_ text: String, _ kind: Kind) -> Next {
        if kind == .update {
            // Models repeat themselves when they look at the screen again.
            guard text != lastUpdate else { return .never }
            lastUpdate = text
        }
        guard let current else { self.current = kind; return .now }
        switch (kind, current) {
        case (.reply, .reply):
            self.current = .reply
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
        defer { waiting = nil }
        return waiting?.text
    }

    /// Silence at once, for good.
    public mutating func clear() { self = SpokenQueue() }
}

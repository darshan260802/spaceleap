import Foundation

/// Decides when someone is speaking. Only speech is passed on, because recognisers invent words when fed silence.
public struct VoiceGate: Sendable {
    public enum Event: Sendable, Equatable { case began, ended }

    public private(set) var isOpen = false
    private let pause: Double
    private var floor = 0.002
    private var loud = 0.0
    private var quiet = 0.0
    private var openFor = 0.0
    private var average = 0.0

    /// `pause` is how much quiet ends a phrase, in seconds.
    public init(pause: Double = 0.28) { self.pause = pause }

    /// Anything quieter than this isn't speech.
    public var quietLevel: Double { threshold * 0.6 }

    private var threshold: Double { min(max(floor * 3.5, 0.006), 0.05) }

    public mutating func hear(level: Double, seconds: Double) -> Event? {
        if isOpen {
            openFor += seconds
            average += (level - average) * 0.02
            quiet = level < threshold * 0.6 ? quiet + seconds : 0
            // Nobody speaks this long without a breath, so treat it as noise and raise the floor above it.
            let isNoise = openFor > 20
            if isNoise { floor = max(floor, average) }
            guard quiet >= pause || isNoise else { return nil }
            isOpen = false
            loud = 0
            return .ended
        }
        if level > threshold { loud += seconds } else {
            loud = max(0, loud - seconds)
            floor += (level - floor) * 0.05
        }
        guard loud >= 0.06 else { return nil }
        isOpen = true
        quiet = 0
        openFor = 0
        average = level
        return .began
    }
}

/// Collects recognised words into one request and judges whether the speaker has finished.
public struct SpokenTurn: Sendable {
    private var settled = ""
    private var live = ""

    public init() {}

    public var text: String { Self.join(settled, live) }
    public var hasLiveWords: Bool { !live.isEmpty }

    public mutating func update(_ words: String, isFinal: Bool) {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            settled = Self.join(settled, words)
            live = ""
        } else {
            live = words
        }
    }

    public mutating func take() -> String {
        defer { settled = ""; live = "" }
        return text
    }

    /// Extra time to wait after a pause. Phrases that stop on a joining word are almost certainly unfinished.
    public var patience: Double { Self.patience(for: text) }

    static func patience(for text: String) -> Double {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
        guard let last = words.last else { return 0 }
        return unfinished.contains(last) || text.hasSuffix(",") ? 1.3 : 0
    }

    private static let unfinished: Set<String> = [
        "and", "or", "but", "then", "to", "the", "a", "an", "of", "in", "into", "on", "for", "with", "from", "called", "named", "titled", "saying",
        "that", "my", "is", "at", "by", "about", "um", "uh", "so", "because", "if", "when", "like", "please", "can", "you", "i", "want", "also", "his", "her", "their",
    ]

    private static let joining: Set<String> = [
        "and", "then", "but", "or", "for", "to", "on", "in", "with", "from", "at", "by", "about", "called", "of", "the", "a", "is", "that",
    ]

    /// The recogniser ends every phrase like a sentence. Where the speaker clearly carried on, the join reads as one.
    static func join(_ first: String, _ second: String) -> String {
        if first.isEmpty || second.isEmpty { return first + second }
        func word(_ part: Substring?) -> String { (part ?? "").lowercased().filter { $0.isLetter || $0 == "'" } }
        let carriesOn = joining.contains(word(second.split(separator: " ").first))
        var first = first
        if carriesOn || unfinished.contains(word(first.split(separator: " ").last)) {
            while let last = first.last, ".,?!".contains(last) { first.removeLast() }
        }
        return first + " " + (carriesOn ? second.prefix(1).lowercased() + second.dropFirst() : second)
    }
}

/// What the user has asked for so far. People pause mid-sentence, so speech after a pause belongs to the same request
/// until Spaceleap has acted on it. After that it is a correction or an addition.
public struct SpokenRequest: Sendable, Equatable {
    public enum Next: Sendable, Equatable {
        /// Start, or start again, with the whole request.
        case start(String)
        case steer(String)
    }

    public private(set) var text = ""
    public private(set) var hasActed = false

    public init() {}

    /// Whether words said now would still belong to this request.
    public var isOpen: Bool { !text.isEmpty && !hasActed }

    /// `whole` is the request so far including these words, when it was read again in one piece.
    public mutating func add(_ words: String, whole: String? = nil, isRunning: Bool) -> Next {
        guard isRunning, !text.isEmpty else {
            text = words
            hasActed = false
            return .start(words)
        }
        if !hasActed, let whole, !whole.isEmpty {
            text = whole
            return .start(text)
        }
        text = SpokenTurn.join(text, words)
        return hasActed ? .steer(words) : .start(text)
    }

    public mutating func acted() { hasActed = true }
    public mutating func correct(to words: String) { text = words }
}

/// Parts of an unfinished request that wait to hear whether they were meant for it, in the order they were said.
///
/// Each may take seconds, and people go on talking. A part is never passed on before the ones said earlier, and none gets lost.
public struct SpokenPieces<Piece: Sendable>: Sendable {
    private var waiting: [(id: Int, piece: Piece, isMeant: Bool?)] = []
    private var lastID = 0

    public init() {}

    public var isEmpty: Bool { waiting.isEmpty }

    public mutating func add(_ piece: Piece) -> Int {
        lastID += 1
        waiting.append((lastID, piece, nil))
        return lastID
    }

    /// Returns every part whose turn has come. None for a part that was cleared.
    public mutating func settle(_ id: Int, isMeant: Bool) -> [(piece: Piece, isMeant: Bool)] {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return [] }
        waiting[index].isMeant = isMeant
        var ready: [(piece: Piece, isMeant: Bool)] = []
        while let first = waiting.first, let isMeant = first.isMeant {
            ready.append((first.piece, isMeant))
            waiting.removeFirst()
        }
        return ready
    }

    /// The request is over. Answers that still come in change nothing.
    public mutating func clear() { waiting = [] }
}

/// Small talk answered on the spot, without the model.
public enum Greeting {
    private static let replies: [String: String] = [
        "hi": "Hi! Where to?", "hello": "Hello! Where to?", "hey": "Hey! Where to?", "hi there": "Hi! Where to?", "hello there": "Hello! Where to?", "hey there": "Hey! Where to?",
        "good morning": "Good morning! Where to?", "good afternoon": "Good afternoon! Where to?", "good evening": "Good evening! Where to?", "good night": "Good night!",
        "how are you": "Doing great. Where to?", "how are you doing": "Doing great. Where to?", "thanks": "Any time.", "thank you": "Any time.", "thanks a lot": "Any time.",
        "thank you so much": "Any time.", "bye": "See you soon!", "goodbye": "See you soon!", "bye bye": "See you soon!",
        "who are you": "I'm \(Brand.name). Tell me what you need, and I do it in your apps.", "what's your name": "I'm \(Brand.name).",
    ]

    public static func reply(to text: String) -> String? {
        let plain = Brand.joined(text.lowercased().replacingOccurrences(of: "’", with: "'").split { !$0.isLetter && $0 != "'" }.joined(separator: " "))
        let words = plain.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return nil }
        let unnamed = words.filter { $0 != Brand.spoken }.joined(separator: " ")
        // Just the name is a greeting too. "Hi, how are you" answers the second part.
        if unnamed.isEmpty { return "Yes? Where to?" }
        if let reply = replies[unnamed] { return reply }
        for opening in ["hi ", "hello ", "hey "] where unnamed.hasPrefix(opening) { if let reply = replies[String(unnamed.dropFirst(opening.count))] { return reply } }
        return nil
    }
}

public enum VoiceIntent: Sendable, Equatable {
    public enum Situation: Sendable { case idle, working, confirming, asking }

    case ignore, stop, allow, deny
    /// A new request, a correction or an answer, depending on the situation.
    case say(String)

    private static let stops: Set<String> = [
        "stop", "stop it", "stop that", "stop now", "stop stop", "please stop", "stop please", "cancel", "cancel that", "cancel it", "never mind", "nevermind",
        "abort", "halt", "stop \(Brand.spoken)", "\(Brand.spoken) stop", "stop listening", "stop the task", "cancel the task",
    ]
    private static let stopping: Set<String> = ["stop", "cancel", "abort", "halt"]
    /// What people say around a "stop" without asking for anything else.
    private static let aroundStop: Set<String> = [
        "it", "that", "this", "now", "please", "just", "hey", "hi", "oh", "oi", "ah", "wait", "no", "yes", "yeah", "ok", "okay", "right", "already", "immediately", "at", "once", "here", "there",
        "i", "said", "say", "you", "can", "could", "will", "would", "bro", "buddy", "man", "dude", "guys", "everything", "all", "doing", "working", "talking", "speaking", "reading", "listening", Brand.spoken,
    ]
    private static let never: Set<String> = ["don't", "dont", "not", "never", "won't", "can't", "cannot"]

    /// Whether this asks to stop and for nothing else, however it is shouted: "Stop, stop, stop!", "Bro, stop it now." `names` are what the assistant is called.
    public static func isStop(_ text: String, names: [String] = []) -> Bool {
        let words = plainWords(text), called = Set(names.flatMap(plainWords))
        guard words.contains(where: stopping.contains) else { return false }
        if let first = words.first, stopping.contains(first), denies.contains(words.dropFirst().joined(separator: " ")) { return true }
        guard Set(words).isDisjoint(with: never) else { return false }
        func isPure(_ words: [String]) -> Bool { words.contains(where: stopping.contains) && words.allSatisfy { stopping.contains($0) || aroundStop.contains($0) || called.contains($0) } }
        // A word shouted before it is easily misheard: "Broke, stop it." for "Bro, stop it."
        let parts = text.split { ",.!?;…".contains($0) }.map { plainWords(String($0)) }.filter { !$0.isEmpty }
        return isPure(words) || (parts.count > 1 && isPure(parts[parts.count - 1]) && parts.dropLast().reduce(0) { $0 + $1.count } <= 3)
    }

    /// How often it is asked for in one breath.
    static func stopWords(in text: String) -> Int { plainWords(text).count(where: stopping.contains) }

    private static func plainWords(_ text: String) -> [String] {
        Brand.joined(text.lowercased().replacingOccurrences(of: "’", with: "'").split { !$0.isLetter && !$0.isNumber && $0 != "'" }.joined(separator: " ")).split(separator: " ").map(String.init)
    }

    /// Said in answer to a question these are enough. For everything else people say, `Consent` asks the model.
    private static let agrees: Set<String> = ["yes", "yeah", "yep", "yup", "ok", "okay", "sure", "alright", "all right", "haan", "haa", "हाँ", "हां", "हा", "હા", "sí", "si", "oui", "ja"]
    private static let allows: Set<String> = ["allow", "allowed", "approve", "approved", "go ahead", "go for it", "do it", "do that", "confirm", "confirmed", "proceed", "continue", "carry on", "permit"]
    private static let opening: Set<String> = ["yes", "yeah", "yep", "ok", "okay", "sure", "please", "just", "now", "i", Brand.spoken]
    private static let closing: Set<String> = ["please", "it", "that", "this", "now", "them", "thanks", "the", "message", "mail", "email", "file", "yes"]
    private static let denies: Set<String> = ["no", "nope", "don't", "don't allow", "do not allow", "don't do it", "don't do that", "no don't", "deny", "no stop", "nah", "no no", "nahi", "nahin", "नहीं", "ना", "ના", "નહીં", "non", "nein"]
    private static let fillers: Set<String> = [
        "yeah", "yes", "no", "ok", "okay", "um", "uh", "hmm", "mm", "mhm", "ah", "oh", "thanks", "thank you", "great", "nice", "cool", "good", "perfect",
        "you", "bye", "hello", "hi", "hey", "so", "and", "the", Brand.spoken, "hey \(Brand.spoken)", "right", "wow",
    ]

    /// Whether this clearly gives permission for `step`, such as "Press “Send”".
    static func allows(_ plain: String, _ step: String) -> Bool {
        var words = plain.split(separator: " ").map(String.init)
        // "Yes", "yes, please" and "okay, sure". It was asked a moment ago, so that is the answer.
        if words.contains(where: agrees.contains), words.allSatisfy({ agrees.contains($0) || opening.contains($0) || $0 == "thanks" }) { return true }
        guard words.count <= 7, Set(words).isDisjoint(with: ["don't", "dont", "not", "no", "never", "stop", "wait", "instead"]) else { return false }
        while let first = words.first, opening.contains(first) { words.removeFirst() }
        if allows.contains(words.joined(separator: " ")) { return true }
        while let last = words.last, closing.contains(last) { words.removeLast() }
        if allows.contains(words.joined(separator: " ")) { return true }
        // "Send it" allows pressing Send, and nothing else.
        let named = Set(step.lowercased().split { !$0.isLetter }.map(String.init))
        return words.count == 1 && words[0].count >= 3 && named.contains(words[0])
    }

    /// `step` is what is waiting for permission.
    public static func read(_ text: String, in situation: Situation, step: String = "") -> VoiceIntent {
        let heard = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }.joined(separator: " ")
        let plain = Brand.joined(heard)
        guard !plain.isEmpty else { return .ignore }
        if stops.contains(plain) || (isStop(text) && !(situation == .confirming && denies.contains(plain))) { return .stop }
        if SpokenTidy.isEnding(plain) { return .ignore }
        switch situation {
        case .asking: return .say(text)
        case .confirming:
            if allows(plain, step) { return .allow }
            if denies.contains(plain) { return .deny }
            // "That's good" and "perfect" may be an answer, and "um" isn't.
            return ["um", "uh", "hmm", "mm", "ah", "oh", "so", "and", "the"].contains(plain) ? .ignore : .say(text)
        case .idle where Greeting.reply(to: text) != nil: return .say(text)
        case .idle, .working: return fillers.contains(plain) ? .ignore : .say(text)
        }
    }
}

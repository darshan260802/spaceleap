import Foundation

/// Decides whether somebody who talks while a reply is read aloud is the user talking to Spaceleap, and keeps what they said until that is known.
///
/// Two things have to be true: it is the user's voice, when that was learned, and the words are meant for Spaceleap. Other people, noise and the
/// reply itself, which may leak into the microphone, change nothing.
public struct Interruption: Sendable {
    public enum Answer: Sendable, Equatable {
        case no, yes
        /// It is the user, but they may be talking to somebody else. The model decides.
        case ask
    }

    /// Words said this many seconds before the ones that count still belong to them, such as "wait" and then the request.
    static let reach = 6.0

    private var isSure = false
    /// The first moments of the phrase were clearly the user's voice, close to the microphone.
    private var isConfirmed = false
    private var alike = 0
    /// The last thing heard was clearly somebody else.
    private var isOther = false
    private var pieces: [(id: Int, text: String, time: Double)] = []
    private var lastID = 0

    public init() {}

    // MARK: Whose voice

    /// The voice so far in a phrase that is still being said, a second or so at a time. One close match may be chance, so it takes two of them.
    public mutating func hear(_ verdict: SpeakerCheck.Verdict) {
        switch verdict {
        case .sure: (isSure, isOther) = (true, false)
        case .user: (alike, isOther) = (alike + 1, false)
        case .stranger: (alike, isOther) = (0, true)
        case .unclear: break
        }
    }

    /// Known from the first word, which may be too short for the check of the whole phrase.
    public mutating func confirm() { (isConfirmed, isOther) = (true, false) }

    public var isUser: Bool { isSure || isConfirmed || alike >= 2 }

    /// The phrase is over, or somebody else speaks now.
    public mutating func forgetVoice() { (isSure, isConfirmed, alike, isOther) = (false, false, 0, false) }

    // MARK: Whether it counts

    /// `whole` is what the finished phrase sounded like, nil while it is still being said. `reply` is what is being read aloud.
    /// `isKnown` means the words are a command Spaceleap knows by heart.
    public func judge(_ words: String, over reply: String, whole: SpeakerCheck.Verdict? = nil, knowsVoice: Bool, in situation: VoiceIntent.Situation = .idle, step: String = "",
                      care: Addressed.Care = .balanced, isKnown: Bool = false, isEnglish: Bool = true) -> Answer {
        // A short "stop" is over before a voice can be told. It ends the reply unless it is clearly somebody else or the reply's own word.
        if knowsVoice, !isOther, whole != .stranger, !Echo.saysStop(reply), VoiceIntent.isStop(words) { return .yes }
        if knowsVoice { guard isSure || alike >= 2 || (isConfirmed && whole != .stranger) || whole == .sure || whole == .user else { return .no } }
        // The learned voice already tells the reply from the user, who may well use the same words.
        else if Echo.isEcho(words, of: reply) { return .no }
        let own = Echo.without(reply, in: words)
        switch VoiceIntent.read(own, in: situation, step: step) {
        case .stop, .allow, .deny: return .yes
        case .ignore: return .no
        case .say: break
        }
        let verdict = Addressed.judge(own, isWorking: situation == .working, care: care, isKnown: isKnown, isEnglish: isEnglish)
        // A question was asked, so nearly anything the user says next is the answer.
        if situation == .asking { return verdict == .no && own.split(separator: " ").count > 3 ? .no : .yes }
        return switch verdict { case .yes: .yes; case .no: .no; case .unsure: .ask }
    }

    // MARK: What was said

    /// Keeps the words of a finished phrase until it is clear whether they count.
    public mutating func keep(_ text: String, at time: Double) -> Int {
        lastID += 1
        if !text.isEmpty { pieces.append((lastID, text, time)) }
        return lastID
    }

    /// They were meant for somebody else.
    public mutating func drop(_ id: Int) { pieces.removeAll { $0.id == id } }

    /// False when they were taken along with other words, or dropped.
    public func holds(_ id: Int) -> Bool { pieces.contains { $0.id == id } }

    /// Everything the user said over the reply, from the first word, in order. `last` are words that weren't kept before.
    public mutating func take(with last: String = "", at time: Double) -> String {
        defer { pieces = [] }
        return pieces.filter { time - $0.time <= Self.reach }.map(\.text).reduce("") { SpokenTurn.join($0, $1) }.joined(last)
    }

    public mutating func clear() {
        forgetVoice()
        pieces = []
    }
}

private extension String {
    func joined(_ next: String) -> String { SpokenTurn.join(self, next) }
}

/// Recognises the reply's own words when the microphone picks them up from the speakers.
public enum Echo {
    /// Nearly all the words stand next to each other in the reply too. A few may have been misheard.
    public static func isEcho(_ text: String, of reply: String) -> Bool {
        let isForeign = isForeign(reply), heard = words(text, bySound: isForeign)
        guard !heard.isEmpty else { return false }
        let share = Double(marks(heard, words(reply, bySound: isForeign), least: 2).count { $0 }) / Double(heard.count)
        return share >= 0.8
    }

    /// Whether something was said that the reply doesn't say. A misheard word or two of its own don't count.
    public static func addsWords(_ text: String, to reply: String) -> Bool {
        let isForeign = isForeign(reply), heard = words(text, bySound: isForeign), said = Set(words(reply, bySound: isForeign))
        let new = heard.count { $0.count > 1 && !said.contains($0) }
        return new > 0 && new * 2 >= heard.count
    }

    /// A "stop" that is heard now may then be the reply's own.
    public static func saysStop(_ reply: String) -> Bool { VoiceIntent.stopWords(in: reply) > 0 }

    /// The text without longer passages of the reply. All of it when nothing else would be left.
    public static func without(_ reply: String, in text: String) -> String {
        let parts = text.split(whereSeparator: \.isWhitespace).map(String.init).filter { !words($0).isEmpty }
        let isForeign = isForeign(reply), heard = parts.map { words($0, bySound: isForeign).joined() }, said = words(reply, bySound: isForeign)
        let marks = marks(heard, said, least: 4)
        guard marks.contains(true), marks.contains(false) else { return text }
        return zip(parts, marks).filter { !$1 }.map(\.0).joined(separator: " ")
    }

    /// Written in other letters. What was heard of it may come in Latin ones, since recognisers choose their own.
    private static func isForeign(_ reply: String) -> Bool { SpokenLanguage.script(of: reply).map { $0 != .latin } ?? false }

    /// With `bySound` only the consonants count, and those that are easily written differently are one: "खोल" and "khol", or "क्रोम" and "Chrome", are then the same.
    private static func words(_ text: String, bySound: Bool = false) -> [String] {
        guard !bySound else {
            let latin = SpokenLanguage.written(text, for: "en").lowercased()
            return words(latin).map { word in
                var bones = word
                for (written, said) in [("ph", "f"), ("[cq]", "k"), ("z", "j"), ("w", "v"), ("x", "ks"), ("n", "m"), ("[aeiouhy]", ""), ("(.)\\1+", "$1")] {
                    bones = bones.replacingOccurrences(of: written, with: said, options: .regularExpression)
                }
                return bones.isEmpty ? word : bones
            }
        }
        return text.lowercased().filter { $0 != "'" && $0 != "’" }.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Which words are part of a run of at least `least` that the reply has in the same order.
    private static func marks(_ heard: [String], _ said: [String], least: Int) -> [Bool] {
        var found = [Bool](repeating: false, count: heard.count)
        for start in heard.indices {
            for from in said.indices where said[from] == heard[start] {
                var length = 1
                while start + length < heard.count, from + length < said.count, heard[start + length] == said[from + length] { length += 1 }
                if length >= least { for index in start..<(start + length) { found[index] = true } }
            }
        }
        return found
    }
}

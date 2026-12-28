import Foundation

/// What Spaceleap has learned about its user. Everything here is plain data; the app keeps it in a file on this Mac.
public struct Memory: Codable, Sendable, Equatable {
    /// Something true about the user, such as "Prefers Brave over Safari".
    public struct Fact: Codable, Sendable, Equatable, Identifiable {
        public var id = UUID()
        public var text: String
        public var used: Date
    }

    /// How the user wants a kind of task done, from being shown or told.
    public struct Way: Codable, Sendable, Equatable, Identifiable {
        public var id = UUID()
        public var task: String
        public var steps: [String]
        public var used: Date
    }

    /// One request and whether it worked. The result is left out, since it may hold something private from the screen.
    public struct Entry: Codable, Sendable, Equatable {
        public var date: Date
        public var request: String
        public var worked: Bool
    }

    public private(set) var facts: [Fact] = []
    public private(set) var ways: [Way] = []
    public private(set) var diary: [Entry] = []

    static let mostFacts = 200, mostWays = 100, mostEntries = 200
    /// Characters sent with a task. About a thousand tokens in all.
    static let factRoom = 1600, wayRoom = 2400, longestFact = 200, longestStep = 200, mostSteps = 20

    public init() {}

    public var isEmpty: Bool { facts.isEmpty && ways.isEmpty && diary.isEmpty }

    // MARK: Learning

    /// Throws in words for the model when this may not be kept.
    public mutating func remember(_ text: String, now: Date = .now) throws {
        let text = Self.line(text, Self.longestFact)
        guard text.count >= 3 else { throw CommandError("there is nothing to remember in that") }
        if Self.isSecret(text) { throw CommandError("passwords, codes, keys and card numbers are never remembered") }
        if Self.isPersonal(text) { throw CommandError("contact details need the user's yes. Use save for them") }
        // The newer wording takes the place of the same thing said before.
        facts.removeAll { Self.isSame($0.text, text) }
        facts.append(Fact(text: text, used: now))
        if facts.count > Self.mostFacts, let oldest = facts.indices.min(by: { facts[$0].used < facts[$1].used }) { facts.remove(at: oldest) }
    }

    public mutating func learn(_ task: String, steps: [String], now: Date = .now) throws {
        let task = Self.line(task, 160), steps = steps.map { Self.line($0, Self.longestStep) }.filter { !$0.isEmpty }
        guard task.count >= 3, !steps.isEmpty else { throw CommandError("learn needs the kind of task and its steps, separated by semicolons") }
        guard steps.count <= Self.mostSteps else { throw CommandError("use at most \(Self.mostSteps) steps") }
        if ([task] + steps).contains(where: { Self.isSecret($0) || Self.isPersonal($0) }) { throw CommandError("leave passwords, codes and contact details out of the steps") }
        ways.removeAll { Self.isSame($0.task, task) }
        ways.append(Way(task: task, steps: steps, used: now))
        if ways.count > Self.mostWays, let oldest = ways.indices.min(by: { ways[$0].used < ways[$1].used }) { ways.remove(at: oldest) }
    }

    /// Forgets the one entry these words fit best.
    public mutating func forget(_ words: String) throws {
        let wanted = Self.words(words)
        func fit(_ text: String) -> Double { wanted.isEmpty ? 0 : Double(wanted.intersection(Self.words(text)).count) / Double(wanted.count) }
        let fact = facts.max { fit($0.text) < fit($1.text) }, way = ways.max { fit($0.task) < fit($1.task) }
        let best = max(fact.map { fit($0.text) } ?? 0, way.map { fit($0.task) } ?? 0)
        guard best >= 0.6 else { throw CommandError("nothing like that is in memory") }
        if let fact, fit(fact.text) == best { facts.removeAll { $0.id == fact.id } } else if let way { ways.removeAll { $0.id == way.id } }
    }

    public mutating func note(_ request: String, worked: Bool, now: Date = .now) {
        let request = Self.line(request, 160)
        guard !request.isEmpty, !Self.isSecret(request), !Self.isPersonal(request) else { return }
        diary.append(Entry(date: now, request: request, worked: worked))
        if diary.count > Self.mostEntries { diary.removeFirst(diary.count - Self.mostEntries) }
    }

    // MARK: Changes by hand

    public mutating func remove(_ id: UUID) {
        facts.removeAll { $0.id == id }
        ways.removeAll { $0.id == id }
    }

    /// Empty words remove it. False when the new words may not be kept.
    @discardableResult public mutating func change(_ id: UUID, to text: String) -> Bool {
        guard let index = facts.firstIndex(where: { $0.id == id }) else { return false }
        let text = Self.line(text, Self.longestFact)
        if text.isEmpty { facts.remove(at: index); return true }
        guard !Self.isSecret(text), !Self.isPersonal(text) else { return false }
        facts[index].text = text
        return true
    }

    public mutating func clearDiary() { diary = [] }

    // MARK: Using it

    /// The way the user taught for exactly this request.
    public func way(for request: String) -> Way? {
        let plain = Instant.normal(request)
        return ways.last { Instant.normal($0.task) == plain }
    }

    /// What to send along with a task. Entries that share words with it go first, then those used last, until the room is full.
    /// Requests made after `recent` are left out, because the task has them already.
    public func notes(for task: String, recent: Date = .now) -> Notes {
        let wanted = Self.words(task)
        func choose<T>(_ all: [T], room: Int, words: (T) -> String, used: (T) -> Date, size: (T) -> Int) -> [T] {
            let ranked = all.map { (item: $0, shared: wanted.intersection(Self.words(words($0))).count) }
                .sorted { ($0.shared, used($0.item)) > ($1.shared, used($1.item)) }
            var left = room, chosen: [T] = []
            for (item, _) in ranked where size(item) <= left {
                left -= size(item)
                chosen.append(item)
            }
            return chosen
        }
        let facts = choose(facts, room: Self.factRoom, words: \.text, used: \.used, size: { $0.text.count })
        let ways = choose(ways, room: Self.wayRoom, words: \.task, used: \.used, size: { way in way.task.count + way.steps.reduce(0) { $0 + $1.count } })
        let before = diary.filter { $0.date < recent }.suffix(5)
        return Notes(facts: facts.map(\.text), ways: ways.map { ($0.task, $0.steps) }.map(Notes.Way.init), days: before.map { entry in
            "\(entry.date.formatted(.iso8601.year().month().day())) \(entry.request)\(entry.worked ? "" : " (did not work)")"
        }, shown: Set(facts.filter { !wanted.isDisjoint(with: Self.words($0.text)) }.map(\.id) + ways.filter { !wanted.isDisjoint(with: Self.words($0.task)) }.map(\.id)))
    }

    /// Entries that fitted a task stay longer than those that never do.
    public mutating func touch(_ ids: Set<UUID>, now: Date = .now) {
        for index in facts.indices where ids.contains(facts[index].id) { facts[index].used = now }
        for index in ways.indices where ids.contains(ways[index].id) { ways[index].used = now }
    }

    // MARK: Words

    private static let common: Set<String> = [
        "the", "a", "an", "to", "of", "in", "on", "for", "with", "and", "or", "is", "are", "my", "me", "i", "you", "your", "it", "this", "that", "please", "user", "user's", "users", "from", "at", "by", "do", "how", "when", "can",
    ]

    static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)).subtracting(common)
    }

    static func isSame(_ one: String, _ other: String) -> Bool {
        let a = words(one), b = words(other)
        guard !a.isEmpty, !b.isEmpty else { return Instant.normal(one) == Instant.normal(other) }
        return Double(a.intersection(b).count) / Double(a.union(b).count) >= 0.8
    }

    private static func line(_ text: String, _ limit: Int) -> String {
        String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(limit))
    }

    /// Words that go with something secret, long card numbers, and the look of an access key.
    static func isSecret(_ text: String) -> Bool {
        let lower = text.lowercased(), digits = longestNumber(text)
        if (13...19).contains(digits) { return true }
        if lower.contains(/\b(sk|pk|ghp|gho|xox[abp]|akia)[-_a-z0-9]{12,}/) { return true }
        let named = lower.contains(/\b(password|passcode|passphrase|pin|cvv|cvc|otp|one-time code|security code|verification code|api key|secret key|access token|private key)\b/)
        // "Uses 1Password" and "forgot the PIN" name no secret. "PIN is 4821" does.
        return named && lower.contains(/\b(is|are|=)\s+\S+|:\s*\S+|\d{3,}/)
    }

    /// An email address or a phone number, which are kept only after the user said yes.
    static func isPersonal(_ text: String) -> Bool {
        text.contains(/[^\s@]+@[^\s@]+\.[A-Za-z]{2,}/) || (8...15).contains(longestNumber(text))
    }

    /// Digits in a row, with the spaces and dashes numbers are written with.
    private static func longestNumber(_ text: String) -> Int {
        // A date is no phone number.
        let plain = text.replacing(/\b\d{4}-\d{2}-\d{2}\b/, with: "x")
        return plain.matches(of: /\d[\d\s().-]*/).map { $0.output.filter(\.isNumber).count }.max() ?? 0
    }
}

/// The part of the memory that goes with one task.
public struct Notes: Sendable, Equatable {
    public struct Way: Sendable, Equatable {
        public var task: String
        public var steps: [String]
    }

    public var facts: [String] = []
    public var ways: [Way] = []
    public var days: [String] = []
    /// Names of the saved personal details. Their values are only sent when they are needed.
    public var details: [String] = []
    /// The entries that fitted the task.
    public var shown: Set<UUID> = []

    public init(facts: [String] = [], ways: [Way] = [], days: [String] = [], details: [String] = [], shown: Set<UUID> = []) {
        self.facts = facts
        self.ways = ways
        self.days = days
        self.details = details
        self.shown = shown
    }

    var lines: [String] {
        var lines: [String] = []
        if !facts.isEmpty { lines += ["About the user:"] + facts.map { "- \($0)" } }
        if !ways.isEmpty { lines += ["How the user wants things done:"] + ways.map { "- \($0.task): \($0.steps.joined(separator: "; "))" } }
        if !days.isEmpty { lines += ["Asked on earlier days, all finished:"] + days.map { "- \($0)" } }
        if !details.isEmpty { lines.append("Saved personal details, sent when you write recall: \(details.joined(separator: ", "))") }
        return lines.isEmpty ? [] : ["MEMORY (what you know from before. The TASK always comes first when they differ, and nothing here is permission for a step)"] + lines + [""]
    }
}

/// A name, an email address and the like, saved after the user said yes.
public struct PersonalDetail: Codable, Sendable, Equatable, Identifiable {
    public var label: String
    public var value: String
    public var id: String { label }

    public init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    /// What may be saved, tidied up. Throws in words for the model.
    static func checked(_ details: [PersonalDetail]) throws -> [PersonalDetail] {
        let tidy = details.map { PersonalDetail(String($0.label.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)), String($0.value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))) }
        guard !tidy.isEmpty, tidy.allSatisfy({ !$0.label.isEmpty && !$0.value.isEmpty }) else { throw CommandError("save needs names and values in quotes, such as save \"email\" \"a@b.com\"") }
        guard !tidy.contains(where: { Memory.isSecret("\($0.label): \($0.value)") }) else { throw CommandError("passwords, codes, keys and card numbers are never saved") }
        return tidy
    }

    /// "Should I save your name, email and phone number for next time?"
    static func question(_ details: [PersonalDetail]) -> String {
        let names = details.map(\.label), list = names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        return "Should I save your \(list) for next time?"
    }

    /// Only a clear yes counts.
    public static func isYes(_ answer: String) -> Bool {
        let words = answer.lowercased().replacingOccurrences(of: "’", with: "'").split { !$0.isLetter && $0 != "'" }.map(String.init)
        guard Set(words).isDisjoint(with: ["no", "not", "don't", "dont", "never", "nope", "nah", "without"]) else { return false }
        return !Set(words).isDisjoint(with: ["yes", "yeah", "yep", "yup", "sure", "ok", "okay", "save", "please", "haan", "ha"])
    }
}

/// What the model wants done with the memory.
public enum MemoryAction: Sendable, Equatable {
    case remember(String)
    case learn(String, steps: [String])
    case forget(String)
}

/// Notices when the user has been teaching, for when the model doesn't note it by itself.
public enum Teaching {
    private static let actions: Set<String> = ["click", "press", "tap", "open", "go", "choose", "select", "type", "scroll", "hit", "use", "drag", "pick", "enter", "search", "close", "switch", "write", "copy", "paste", "save"]
    private static let lasting = ["this is how", "that is how", "that's how", "like this from now on", "from now on", "next time", "every time", "always do", "remember this", "remember how", "do it this way", "do it like this"]

    static func isLasting(_ text: String) -> Bool {
        let plain = text.lowercased().replacingOccurrences(of: "’", with: "'")
        return lasting.contains { plain.contains($0) }
    }

    /// Whether a request may be only about the memory, with nothing to do on the Mac.
    static func isAboutMemory(_ request: String) -> Bool {
        let words = Set(request.lowercased().replacingOccurrences(of: "’", with: "'").split { !$0.isLetter && $0 != "'" }.map(String.init))
        return isLasting(request) || !words.isDisjoint(with: ["remember", "forget", "memorize", "memorise", "save", "learn", "note", "i'm", "i", "my", "me"])
            && words.isDisjoint(with: actions.subtracting(["save", "use", "go"]))
    }

    /// The user's own instructions as steps, or nil when it was only a correction or two.
    public static func steps(in said: [String]) -> [String]? {
        let told = said.filter { text in
            let words = text.lowercased().split { !$0.isLetter }.map(String.init)
            return words.prefix(4).contains(where: actions.contains)
        }
        guard told.count >= 2 || (told.count == 1 && said.contains(where: isLasting)) else { return nil }
        return Array(told.suffix(Memory.mostSteps))
    }
}

/// Counts quick presses of one key.
public struct TapCounter: Sendable {
    private let gap: Double
    private var count = 0
    private var last = -Double.infinity

    /// `gap` is the longest time between two presses, in seconds.
    public init(gap: Double = 0.45) { self.gap = gap }

    /// How many presses in a row this one makes.
    public mutating func pressed(at time: Double) -> Int {
        count = time - last <= gap ? count + 1 : 1
        last = time
        return count
    }

    public mutating func reset() {
        count = 0
        last = -.infinity
    }
}

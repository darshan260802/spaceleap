import Foundation

/// What Spaceleap has learned about its user. Everything here is plain data; the app keeps it in a file on this Mac.
///
/// Everything is kept, and only what fits a task is sent with it. With ten thousand facts, finding those takes a few milliseconds.
public struct Memory: Codable, Sendable, Equatable {
    /// What an entry is found by. Worked out when it is added or read from the file, never saved.
    public struct Key: Sendable, Equatable {
        var words: Set<String> = []
        var topics: Set<String> = []
        var vector: [Float] = []
    }

    /// Something true about the user, such as "Prefers Brave over Safari".
    public struct Fact: Codable, Sendable, Equatable, Identifiable {
        public var id = UUID()
        public var text: String
        /// Words a request may hold when this matters, in any language the user mixes in.
        public var topics: String?
        public var used: Date
        var key = Key()

        private enum CodingKeys: CodingKey { case id, text, topics, used }
    }

    /// How the user wants a kind of task done, from being shown or told.
    public struct Way: Codable, Sendable, Equatable, Identifiable {
        public var id = UUID()
        public var task: String
        public var steps: [String]
        public var used: Date
        var key = Key()

        private enum CodingKeys: CodingKey { case id, task, steps, used }
        var size: Int { steps.reduce(task.count) { $0 + $1.count } }
    }

    /// One request and whether it worked. The result is left out, since it may hold something private from the screen.
    public struct Entry: Codable, Sendable, Equatable {
        public var date: Date
        public var request: String
        public var worked: Bool

        var line: String { "\(date.formatted(.iso8601.year().month().day())) \(request)\(worked ? "" : " (did not work)")" }
    }

    public private(set) var facts: [Fact] = []
    public private(set) var ways: [Way] = []
    public private(set) var diary: [Entry] = []
    /// Without it, entries are found by shared words alone.
    private var meaning: Meaning?

    private enum CodingKeys: CodingKey { case facts, ways, diary }

    /// Far more than anyone will reach. They only keep a mistake from filling the disk.
    static let mostFacts = 10_000, mostWays = 2_000, mostEntries = 20_000
    static let longestFact = 200, longestStep = 200, longestTopics = 200, mostSteps = 20

    /// Characters to send.
    struct Room {
        var facts: Int, ways: Int, days: Int
        /// With a task. About a thousand tokens at the very most.
        static let task = Room(facts: 1600, ways: 2400, days: 3)
        /// When the user asks what is known about them, or the model looks something up.
        static let overview = Room(facts: 12_000, ways: 4000, days: 40)
        static let search = Room(facts: 3000, ways: 3000, days: 20)
    }

    public init() {}

    public var isEmpty: Bool { facts.isEmpty && ways.isEmpty && diary.isEmpty }

    /// Works out what every entry is found by. Call this once, after reading the file.
    public mutating func index(with meaning: Meaning?) {
        self.meaning = meaning
        for index in facts.indices { facts[index].key = key(facts[index].text, facts[index].topics ?? "") }
        for index in ways.indices { ways[index].key = key(ways[index].task, "") }
    }

    private func key(_ text: String, _ topics: String) -> Key {
        Key(words: Self.words(text), topics: Self.words(topics), vector: meaning?.vector(topics.isEmpty ? text : text + " " + topics) ?? [])
    }

    // MARK: Learning

    /// Throws in words for the model when this may not be kept.
    public mutating func remember(_ text: String, topics: String = "", now: Date = .now) throws {
        let text = Self.line(text, Self.longestFact), topics = Self.line(topics, Self.longestTopics)
        guard text.count >= 3 else { throw CommandError("there is nothing to remember in that") }
        if Self.isSecret(text) || Self.isSecret(topics) { throw CommandError("passwords, codes, keys and card numbers are never remembered") }
        if Self.isPersonal(text) || Self.isPersonal(topics) { throw CommandError("contact details need the user's yes. Use save for them") }
        let key = key(text, topics)
        // The newer wording takes the place of the same thing said before.
        facts.removeAll { Self.isSame($0.key.words, key.words) || $0.text == text }
        facts.append(Fact(text: text, topics: topics.isEmpty ? nil : topics, used: now, key: key))
        if facts.count > Self.mostFacts, let oldest = facts.indices.min(by: { facts[$0].used < facts[$1].used }) { facts.remove(at: oldest) }
    }

    public mutating func learn(_ task: String, steps: [String], now: Date = .now) throws {
        let task = Self.line(task, 160), steps = steps.map { Self.line($0, Self.longestStep) }.filter { !$0.isEmpty }
        guard task.count >= 3, !steps.isEmpty else { throw CommandError("learn needs the kind of task and its steps, separated by semicolons") }
        guard steps.count <= Self.mostSteps else { throw CommandError("use at most \(Self.mostSteps) steps") }
        if ([task] + steps).contains(where: { Self.isSecret($0) || Self.isPersonal($0) }) { throw CommandError("leave passwords, codes and contact details out of the steps") }
        let key = key(task, "")
        ways.removeAll { Self.isSame($0.key.words, key.words) || $0.task == task }
        ways.append(Way(task: task, steps: steps, used: now, key: key))
        if ways.count > Self.mostWays, let oldest = ways.indices.min(by: { ways[$0].used < ways[$1].used }) { ways.remove(at: oldest) }
    }

    /// Forgets the one entry these words fit best. Only words count here: what is close in meaning may be the very thing to keep.
    public mutating func forget(_ words: String) throws {
        let wanted = Self.words(words)
        func fit(_ key: Key) -> Double { wanted.isEmpty ? 0 : Double(wanted.intersection(key.words).count) / Double(wanted.count) }
        let fact = facts.max { fit($0.key) < fit($1.key) }, way = ways.max { fit($0.key) < fit($1.key) }
        let best = max(fact.map { fit($0.key) } ?? 0, way.map { fit($0.key) } ?? 0)
        guard best >= 0.6 else { throw CommandError("nothing like that is in memory") }
        if let fact, fit(fact.key) == best { facts.removeAll { $0.id == fact.id } } else if let way { ways.removeAll { $0.id == way.id } }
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
        // The topics were for the old words.
        facts[index].text = text
        facts[index].topics = nil
        facts[index].key = key(text, "")
        return true
    }

    public mutating func clearDiary() { diary = [] }

    public mutating func removeAll() { (facts, ways, diary) = ([], [], []) }

    // MARK: Using it

    /// Every request a way was taught for, written the way `Instant` compares them.
    public var taught: Set<String> { Set(ways.map { Instant.normal($0.task) }) }
    public static func plain(_ request: String) -> String { Instant.normal(request) }

    /// What to send along with a task: what fits it best, until the room is full.
    /// Requests made after `recent` are left out, because the task has them already.
    public func notes(for task: String, recent: Date = .now) -> Notes {
        if MemoryQuestion.isAboutUser(task) { return overview() }
        var days: [String] = []
        for entry in diary.reversed() where entry.date < recent {
            days.append(entry.line)
            if days.count == Room.task.days { break }
        }
        return find(task, .task, days: days.reversed())
    }

    /// Entries for words the model looks up, with the days on which something like it was asked.
    public func search(_ words: String) -> Notes {
        let wanted = Self.words(words)
        var days: [String] = []
        for entry in diary.reversed() where !wanted.isDisjoint(with: Self.words(entry.request)) {
            days.append(entry.line)
            if days.count == Room.search.days { break }
        }
        return find(words, .search, days: days)
    }

    /// As much as can be told at once, newest first.
    public func overview() -> Notes {
        var left = Room.overview.facts, chosen: [Fact] = []
        for fact in facts.reversed() {
            left -= fact.text.count
            guard left >= 0 else { break }
            chosen.append(fact)
        }
        var space = Room.overview.ways
        let some = ways.reversed().prefix { space -= $0.size; return space >= 0 }
        var notes = Notes(facts: chosen.map(\.text), ways: some.map { .init(task: $0.task, steps: $0.steps) }, days: diary.suffix(Room.overview.days).map(\.line))
        notes.isOverview = true
        notes.unsent = facts.count - chosen.count + ways.count - some.count
        return notes
    }

    private func find(_ text: String, _ room: Room, days: [String]) -> Notes {
        let wanted = Self.words(text), vector = meaning?.vector(text) ?? []
        // How close it is in meaning, and a good deal more for each word they share. Measured on 63 made-up requests and 200 facts: 62 found.
        func score(_ key: Key) -> Float {
            var shared = 0
            for word in wanted where key.words.contains(word) || key.topics.contains(word) { shared += 1 }
            return Meaning.likeness(vector, key.vector) + 0.2 * Float(min(shared, 3))
        }
        typealias Rank = (score: Float, used: Double, index: Int)
        // Only numbers are sorted. Moving thousands of whole entries around takes far longer.
        func ranked(_ all: [Rank]) -> [Rank] { all.sorted { $0.score != $1.score ? $0.score > $1.score : $0.used > $1.used } }
        var left = room.facts, facts: [Fact] = []
        for rank in ranked(self.facts.indices.map { (score(self.facts[$0].key), self.facts[$0].used.timeIntervalSinceReferenceDate, $0) }) {
            // Hardly any is shorter than this, so there is no use in going through thousands more.
            // Past the first few hundred characters it has to have something to do with the task: every word sent is one the model has to read.
            if left < 12 || (!vector.isEmpty && rank.score < 0.15 && room.facts - left >= 500) { break }
            let fact = self.facts[rank.index]
            guard fact.text.count <= left else { continue }
            left -= fact.text.count
            facts.append(fact)
        }
        // A way for something else could lead the model astray, so beyond the first few they have to fit.
        var space = room.ways, ways: [Way] = []
        for rank in ranked(self.ways.indices.map { (score(self.ways[$0].key), self.ways[$0].used.timeIntervalSinceReferenceDate, $0) }) {
            let way = self.ways[rank.index]
            if self.ways.count > 3, rank.score < (ways.count < 3 ? 0.15 : 0.35) { break }
            guard way.size <= space else { continue }
            space -= way.size
            ways.append(way)
        }
        var notes = Notes(facts: facts.map(\.text), ways: ways.map { .init(task: $0.task, steps: $0.steps) }, days: days)
        notes.unsent = self.facts.count - facts.count + self.ways.count - ways.count
        notes.shown = Set(facts.prefix(5).map(\.id) + ways.prefix(1).map(\.id))
        return notes
    }

    /// Of two entries that fit equally well, the one used last goes first.
    public mutating func touch(_ ids: Set<UUID>, now: Date = .now) {
        guard !ids.isEmpty else { return }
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

    static func isSame(_ one: Set<String>, _ other: Set<String>) -> Bool {
        // Four fifths can't be shared by sets of very different sizes, which settles nearly all of them at once.
        guard !one.isEmpty, !other.isEmpty, min(one.count, other.count) * 5 >= max(one.count, other.count) * 4 else { return false }
        let shared = one.count(where: other.contains)
        return Double(shared) / Double(one.count + other.count - shared) >= 0.8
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

extension Meaning: Equatable {
    public static func == (one: Meaning, other: Meaning) -> Bool { one === other }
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
    /// How many entries are left out.
    public var unsent = 0
    /// The user asked what is known about them.
    public var isOverview = false
    /// The entries that fitted the task best.
    public var shown: Set<UUID> = []

    public init(facts: [String] = [], ways: [Way] = [], days: [String] = [], details: [String] = []) {
        self.facts = facts
        self.ways = ways
        self.days = days
        self.details = details
    }

    private var content: [String] {
        var lines: [String] = []
        if !facts.isEmpty { lines += ["About the user:"] + facts.map { "- \($0)" } }
        if !ways.isEmpty { lines += ["How the user wants things done:"] + ways.map { "- \($0.task): \($0.steps.joined(separator: "; "))" } }
        if !days.isEmpty { lines += ["Asked on earlier days, all finished:"] + days.map { "- \($0)" } }
        return lines
    }

    var lines: [String] {
        var lines = content
        if unsent > 0 { lines.append("\(unsent) more \(unsent == 1 ? "entry isn't" : "entries aren't") listed\(isOverview ? ". Say so, and that all of it is in Settings, Memory" : ". recall \"topic\" looks through all of them")") }
        if !details.isEmpty { lines.append("Saved personal details, sent when you write recall: \(details.joined(separator: ", "))") }
        if isOverview {
            if lines.isEmpty { lines.append("Nothing yet.") }
            lines.append("If the user asks what you know about them or what you did together, reply with answer: the most telling things in at most six short sentences, by subject. Name saved details without their values, unless they ask for those.")
        }
        // Saves a turn spent on looking.
        if details.isEmpty { lines.append("No personal details are saved.") }
        return ["MEMORY (what you know from before. The TASK always comes first when they differ, and nothing here is permission for a step)"] + lines + [""]
    }

    /// The answer to a search, for the journal.
    public var found: String { content.isEmpty ? "nothing about that is in memory" : content.joined(separator: "\n") }
}

/// Questions about the memory as a whole. They need an overview, not what comes closest to the words.
enum MemoryQuestion {
    private static let asks = ["know about me", "remember about me", "remember of me", "learned about me", "learnt about me", "learn about me", "have you learned", "have you learnt", "who am i", "are my preferences",
                               "what do you remember", "tell me about myself", "in your memory", "mere baare mein", "mere bare me", "main kaun"]
    private static let asksPast = ["what have we", "what did we", "what have you done for me", "what did i ask", "what have i asked"]

    static func isAboutUser(_ task: String) -> Bool {
        let plain = task.lowercased().replacingOccurrences(of: "’", with: "'")
        // A long request only mentions it: "write a letter about what you know about me and send it to Sam" still gets what fits.
        return plain.split(separator: " ").count <= 14 && (asks + asksPast).contains { plain.contains($0) }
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
    case remember(String, topics: String = "")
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

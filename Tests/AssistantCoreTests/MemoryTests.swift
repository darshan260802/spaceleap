import Foundation
import Testing
@testable import AssistantCore

@Suite struct MemoryTests {
    @Test func keepsTheNewerWordingOnce() throws {
        var memory = Memory()
        try memory.remember("Prefers window seats on flights")
        try memory.remember("prefers window seats on flights.")
        #expect(memory.facts.map(\.text) == ["prefers window seats on flights."])
    }

    @Test(arguments: ["Password is hunter2", "The PIN is 4821", "card 4111 1111 1111 1111", "api key: sk-abcdefghijklmnop"])
    func neverKeepsSecrets(_ text: String) {
        var memory = Memory()
        #expect(throws: CommandError.self) { try memory.remember(text) }
        #expect(throws: CommandError.self) { try memory.learn("sign in", steps: ["type it", text]) }
        #expect(throws: CommandError.self) { try PersonalDetail.checked([.init("login", text)]) }
        memory.note(text, worked: true)
        #expect(memory.isEmpty)
    }

    /// These need the user's yes, so they can't slip in as ordinary facts.
    @Test func contactDetailsNeedPermission() {
        var memory = Memory()
        #expect(throws: CommandError.self) { try memory.remember("Email is asha@example.com") }
        #expect(throws: CommandError.self) { try memory.remember("Phone +91 98765 43210") }
        #expect(memory.isEmpty)
    }

    @Test(arguments: ["Uses 1Password for passwords", "Flies on 2026-12-30", "Works on the 2026 budget"])
    func ordinaryFactsPass(_ text: String) throws {
        var memory = Memory()
        try memory.remember(text)
        #expect(memory.facts.count == 1)
    }

    @Test func aTaughtWayReplacesTheOldOne() throws {
        var memory = Memory()
        try memory.learn("export the weekly report", steps: ["open Numbers"])
        try memory.learn("Export the weekly report", steps: ["open Excel", " ", "choose Export"])
        #expect(memory.ways.map(\.steps) == [["open Excel", "choose Export"]])
        #expect(memory.taught.contains(Memory.plain("Please export the weekly report.")) && !memory.taught.contains(Memory.plain("export the photos")))
    }

    @Test func forgetsTheBestMatchOnly() throws {
        var memory = Memory()
        try memory.remember("Prefers window seats")
        try memory.remember("Prefers dark mode")
        try memory.forget("window seats")
        #expect(memory.facts.map(\.text) == ["Prefers dark mode"])
        #expect(throws: CommandError.self) { try memory.forget("favourite restaurant") }
    }

    /// Everything is kept, and only what fits is sent. Without the model, words alone still find it.
    @Test func sendsWhatFitsAndStaysSmall() throws {
        var memory = Memory()
        try memory.remember("Flies from Ahmedabad airport", now: .distantPast)
        for number in 0..<400 { try memory.remember("Topic\(number) word\(number) detail\(number) thing\(number) extra\(number)") }
        let notes = memory.notes(for: "book a flight from ahmedabad")
        #expect(memory.facts.count == 401)
        #expect(notes.facts.first == "Flies from Ahmedabad airport")
        #expect(notes.facts.reduce(0) { $0 + $1.count } <= Memory.Room.task.facts)
        #expect(notes.unsent == 401 - notes.facts.count)
        #expect(notes.lines.contains { $0.contains("recall \"topic\"") })
    }

    private struct Sample: Decodable {
        struct Case: Decodable { var query: String; var fact: Int }
        var facts: [String], topics: [String], cases: [Case], mixed: [Case]
    }

    private static let root = URL(filePath: #filePath).deletingLastPathComponent()

    /// 200 made-up facts, and requests that hardly share a word with the one they need. The topics were written by a small model that saw only the facts.
    @Test func findsFactsByMeaning() throws {
        let sample = try JSONDecoder().decode(Sample.self, from: Data(contentsOf: Self.root.appending(path: "Data/memory-facts.json")))
        var memory = Memory()
        memory.index(with: try Meaning(folder: Self.root.appending(path: "../../Resources/Memory")))
        for (fact, topics) in zip(sample.facts, sample.topics) { try memory.remember(fact, topics: topics) }
        #expect(memory.facts.count == 200)
        func found(_ cases: [Sample.Case]) -> Int { cases.count { memory.notes(for: $0.query).facts.contains(sample.facts[$0.fact]) } }
        #expect(found(sample.cases) >= 61)
        #expect(found(sample.mixed) == 8)
        // A plain step has nothing to do with most of them, and every word sent is one the model has to read.
        #expect(memory.notes(for: "scroll down").facts.reduce(0) { $0 + $1.count } < 700)
    }

    @Test func aQuestionAboutTheUserGetsEverything() throws {
        var memory = Memory()
        for number in 0..<150 { try memory.remember("Topic\(number) word\(number) detail\(number)") }
        memory.note("open notes", worked: true)
        for question in ["What do you know about me?", "Okay, so what do you remember about me", "What have we been doing this month?"] {
            let notes = memory.notes(for: question)
            #expect(notes.facts.count == 150 && notes.unsent == 0 && notes.isOverview && notes.days.count == 1)
            #expect(Addressed.judge(question, isWorking: false) == .yes)
        }
        #expect(!memory.notes(for: "book a flight").isOverview)
        // Never silently incomplete.
        for number in 150..<900 { try memory.remember("Topic\(number) word\(number) detail\(number)") }
        #expect(memory.notes(for: "who am I").lines.contains { $0.contains("Settings, Memory") })
        #expect(Memory().notes(for: "who am I").lines.contains("Nothing yet."))
    }

    @Test func searchLooksThroughThePastToo() throws {
        var memory = Memory()
        memory.note("send the invoice to Nimora", worked: true, now: .now - 5_000_000)
        for number in 0..<60 { memory.note("task number\(number)", worked: true) }
        #expect(memory.search("invoice").found.contains("send the invoice to Nimora"))
        #expect(memory.search("giraffe").found == "nothing about that is in memory")
    }

    @Test func diaryLeavesOutWhatTheTaskKnows() {
        var memory = Memory()
        memory.note("open notes", worked: true, now: .now - 90_000)
        memory.note("play music", worked: true)
        let days = memory.notes(for: "x", recent: .now - 1800).days
        #expect(days.count == 1 && days[0].hasSuffix("open notes"))
    }

    @Test func survivesTheFile() throws {
        var memory = Memory()
        try memory.remember("Prefers dark mode", topics: "theme look")
        try memory.learn("send the report", steps: ["open Mail"])
        var read = try JSONDecoder().decode(Memory.self, from: JSONEncoder().encode(memory))
        read.index(with: nil)
        #expect(read == memory)
        // One written by the version before topics.
        let old = #"{"facts":[{"id":"7D1C1B0E-0B0A-4F0C-9C39-0A3E2E9D4B11","text":"Likes tea","used":0}],"ways":[],"diary":[]}"#
        #expect(try JSONDecoder().decode(Memory.self, from: Data(old.utf8)).facts.map(\.text) == ["Likes tea"])
    }

    @Test func readsItsCommands() throws {
        #expect(try CommandParser.parse("remember \"Likes tea\"") == .memory(.remember("Likes tea")))
        #expect(try CommandParser.parse("remember \"Likes tea\" \"drink chai\"") == .memory(.remember("Likes tea", topics: "drink chai")))
        #expect(try CommandParser.parse("recall") == .recall(nil) && CommandParser.parse("recall \"flights\"") == .recall("flights"))
        #expect(try CommandParser.parse("learn \"send it\" \"open Mail; click Send\"") == .memory(.learn("send it", steps: ["open Mail", " click Send"])))
        #expect(try CommandParser.parse("save \"Email\" \"a@b.com\" \"phone\" \"+91 98765 43210\"") == .save([.init("email", "a@b.com"), .init("phone", "+91 98765 43210")]))
        #expect(throws: CommandError.self) { try CommandParser.parse("save") }
    }

    @Test(arguments: [("Yes", true), ("yeah save it please", true), ("Sure.", true), ("No", false), ("no, don’t save it", false), ("not now", false), ("maybe", false), ("", false)])
    func onlyAClearYesCounts(_ answer: String, _ isYes: Bool) { #expect(PersonalDetail.isYes(answer) == isYes) }

    @Test func noticesTeaching() {
        #expect(Teaching.steps(in: ["click on File", "now press Export"]) == ["click on File", "now press Export"])
        #expect(Teaching.steps(in: ["click on File", "this is how we do it"]) == ["click on File"])
        #expect(Teaching.steps(in: ["click the other one"]) == nil)
        #expect(Teaching.steps(in: ["make it blue", "a bit darker"]) == nil)
        #expect(Addressed.judge("this is how we do it", isWorking: false) == .yes)
    }

    @Test func countsQuickPresses() {
        var taps = TapCounter()
        #expect(taps.pressed(at: 1) == 1 && taps.pressed(at: 1.3) == 2 && taps.pressed(at: 1.6) == 3)
        #expect(taps.pressed(at: 3) == 1)
        taps.reset()
        #expect(taps.pressed(at: 3.1) == 1)
    }

    @Test func memoryGoesWithTheTaskNotTheInstructions() {
        let off = PromptBuilder(), empty = PromptBuilder(notes: Notes()), full = PromptBuilder(notes: Notes(facts: ["Likes tea"], details: ["email"]))
        let request = full.request(task: "t", journal: [], snapshot: Fixture.snapshot())
        #expect(empty.instructions == full.instructions && !off.instructions.contains("recall"))
        #expect(request.text.contains("- Likes tea") && request.text.contains("recall: email"))
        // One that remembers the conversation has them already.
        #expect(full.request(task: "t", journal: [], snapshot: Fixture.snapshot(), told: 0).update?.contains("Likes tea") == false)
    }
}

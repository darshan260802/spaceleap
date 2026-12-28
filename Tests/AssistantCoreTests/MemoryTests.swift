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
        #expect(memory.way(for: "Please export the weekly report.") != nil && memory.way(for: "export the photos") == nil)
    }

    @Test func forgetsTheBestMatchOnly() throws {
        var memory = Memory()
        try memory.remember("Prefers window seats")
        try memory.remember("Prefers dark mode")
        try memory.forget("window seats")
        #expect(memory.facts.map(\.text) == ["Prefers dark mode"])
        #expect(throws: CommandError.self) { try memory.forget("favourite restaurant") }
    }

    @Test func sendsWhatFitsAndStaysSmall() throws {
        var memory = Memory()
        try memory.remember("Flies from Ahmedabad airport", now: .distantPast)
        for number in 0..<150 { try memory.remember("Topic\(number) word\(number) detail\(number) thing\(number) extra\(number)") }
        let notes = memory.notes(for: "book a flight from ahmedabad")
        #expect(notes.facts.first == "Flies from Ahmedabad airport")
        #expect(notes.facts.reduce(0) { $0 + $1.count } <= Memory.factRoom)
        #expect(notes.shown.count == 1)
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
        try memory.remember("Prefers dark mode")
        try memory.learn("send the report", steps: ["open Mail"])
        #expect(try JSONDecoder().decode(Memory.self, from: JSONEncoder().encode(memory)) == memory)
    }

    @Test func readsItsCommands() throws {
        #expect(try CommandParser.parse("remember \"Likes tea\"") == .memory(.remember("Likes tea")))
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

import CoreGraphics
import Foundation
import Testing
@testable import AssistantCore

@Suite struct LocalTests {
    private func app(_ name: String) -> String? { ["notes": "Notes", "brave": "Brave Browser"][name] }

    @Test(arguments: [("Open Notes.", "open \"Notes\""), ("Hey Space Leap, can you open the Notes app please", "open \"Notes\""), ("switch to Brave", "open \"Brave Browser\""),
                      ("Scroll down.", "scroll down 12"), ("New tab", "key cmd+t"), ("zoom in", "key cmd++")])
    func instantRequests(_ request: String, _ line: String) throws {
        let plan = try #require(Instant.plan(for: request, app: app))
        #expect(plan.steps.map(\.line) == [line])
        _ = try CommandParser.parse(line)
    }

    @Test(arguments: ["open notes and type hello", "click reply and then send it", "write a poem", "scroll down until you see the price", ""])
    func everythingElseGoesOn(_ request: String) { #expect(Instant.plan(for: request, app: app) == nil) }

    private func element(_ id: String, _ role: String, _ label: String) -> ScreenElement {
        ScreenElement(id: id, role: role, label: label, frame: CGRect(x: 0, y: 0, width: 10, height: 10))
    }

    @Test func reflexPicksOnlyWhenSure() {
        let elements = [element("e1", "button", "Reply"), element("e2", "button", "Reply All"), element("e3", "link", "Settings"), element("e4", "text", "Archive"),
                        element("e5", "button", "Save"), element("e6", "button", "Save")]
        #expect(Reflex.pick("reply", from: elements)?.id == "e1")
        #expect(Reflex.pick("reply all button", from: elements)?.id == "e2")
        #expect(Reflex.pick("the settings link", from: elements)?.id == "e3")
        #expect(Reflex.pick("save", from: elements) == nil)
        #expect(Reflex.pick("forward", from: elements) == nil)
        for words in ["reply", "reply all", "settings", "save"] {
            #expect(Reflex.pick(words, from: elements)?.id == Reflex.pick(words, from: elements.reversed())?.id)
        }
    }

    @Test func learnsAPatternFromASearch() throws {
        let trail = [TrailStep(command: .url("https://www.youtube.com/results?search_query=lofi+music", browser: "Brave Browser"))]
        let lesson = try #require(Lesson.make(from: "Search YouTube for lofi music.", trail: trail, startApp: "a", endApp: "b", summary: "s"))
        #expect(lesson.pattern == "search youtube for ⟦x⟧")
        let plan = try #require(lesson.plan(for: "search YouTube for rock & roll"))
        #expect(plan.steps[0].line == "url \"https://www.youtube.com/results?search_query=rock%20%26%20roll\" \"Brave Browser\"")
        #expect(plan.startApp == nil && plan.endApp == "b")
        #expect(lesson.plan(for: "search youtube for cats and then play the first one") == nil)
        #expect(lesson.plan(for: "search google for cats") == nil)
    }

    @Test func learnsAPlainSite() throws {
        let lesson = try #require(Lesson.make(from: "Open YouTube", trail: [TrailStep(command: .url("https://www.youtube.com", browser: nil))], startApp: "a", endApp: "b", summary: "s"))
        #expect(lesson.plan(for: "Please open youtube.")?.steps == [Step("url \"https://www.youtube.com\"")])
        #expect(lesson.plan(for: "open gmail") == nil)
    }

    @Test func neverStoresTextTheUserDidNotSay() {
        func make(_ command: Command) -> Lesson? {
            Lesson.make(from: "log my hours", trail: [TrailStep(command: command, target: .known(role: "field", label: "Notes"))], startApp: "a", endApp: "a", summary: "s")
        }
        #expect(make(.type("private words", into: "e1")) == nil)
        #expect(make(.url("https://example.com/?token=abc", browser: nil)) == nil)
        #expect(make(.url("https://example.com/users/42/file", browser: nil)) == nil)
        #expect(make(.click(.click, .point(.zero, "blue icon"))) == nil)
    }

    @Test func quotesInSpokenTextStayText() throws {
        let trail = [TrailStep(command: .fill("milk", into: "e1"), target: .known(role: "field", label: "Item"))]
        let lesson = try #require(Lesson.make(from: "add milk to my list", trail: trail, startApp: "a", endApp: "a", summary: "s"))
        let line = try #require(lesson.plan(for: "add bob's 5+5 to my list")).steps[0].line
        #expect(try CommandParser.parse(line.replacingOccurrences(of: "e0", with: "e1")) == .fill("bob's 5+5", into: "e1"))
    }

    @Test func learnsOnlyRequestsThatNameTheirDestination() {
        func learns(_ request: String, _ command: Command) -> Bool {
            Lesson.make(from: request, trail: [TrailStep(command: command)], startApp: "a", endApp: "b", summary: "s") != nil
        }
        let search = Command.url("https://www.youtube.com/results?search_query=cats", browser: "Brave")
        #expect(!learns("search for cats", search))
        #expect(learns("search youtube for cats", search))
        #expect(!learns("notepad", .open("TextEdit")))
        #expect(learns("start writing in text edit", .open("TextEdit")))
        #expect(learns("open gmail", .url("https://mail.google.com/", browser: nil)))
    }

    @Test func aSearchLearnedOnASiteStaysOnThatSite() throws {
        let search = TrailStep(command: .url("https://www.youtube.com/results?search_query=lofi+songs", browser: nil))
        let lesson = try #require(Lesson.make(from: "search for lofi songs", trail: [search], startApp: "a", startSite: "youtube.com", endApp: "b", summary: "s"))
        #expect(lesson.startSite == "youtube.com")
        let plan = try #require(lesson.plan(for: "search for jazz"))
        #expect(plan.startSite == "youtube.com" && plan.isOpenEnded && plan.steps[0].line.contains("search_query=jazz"))
        #expect(Lesson.make(from: "search for lofi songs", trail: [search], startApp: "a", startSite: "google.com", endApp: "b", summary: "s") == nil)
    }

    @Test func goingSomewhereLooksAtThePageFirst() throws {
        let plan = try #require(Instant.plan(for: "Go to the models page.", app: app))
        #expect(plan.steps == [Step("click e0", target: .named("models"))])
        let page = [element("e1", "link", "Overview"), element("e2", "link", "Models"), element("e3", "link", "Model access")]
        #expect(Reflex.pick("models", from: page)?.id == "e2")
        #expect(Reflex.pick("model", from: page)?.id == "e2")
        #expect(Instant.plan(for: "go to example.com", app: app) == nil)
    }

    @Test func inventedAddressesAreSpotted() {
        let here = URL(string: "https://ap-south-1.console.aws.amazon.com/bedrock/home")
        #expect(Web.isGuess("https://models.com", for: "go to models", on: here))
        #expect(!Web.isGuess("https://models.com", for: "go to models.com", on: here))
        #expect(!Web.isGuess("https://www.netflix.com/", for: "open netflix", on: here))
        #expect(!Web.isGuess("https://docs.aws.amazon.com/", for: "go to the docs", on: here))
        #expect(!Web.isGuess("https://models.com", for: "go to models", on: nil))
    }
}

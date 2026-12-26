import CoreGraphics
import Testing
@testable import AssistantCore

@Suite struct RiskTests {
    let rules = RiskRules(blockedApps: ["com.example.vault"])

    func risk(_ line: String, _ snapshot: Snapshot = Fixture.snapshot()) throws -> Risk {
        rules.assess(try CommandParser.parse(line), in: snapshot)
    }

    func confirms(_ risk: Risk) -> Bool { if case .confirm = risk { true } else { false } }
    func blocks(_ risk: Risk) -> Bool { if case .blocked = risk { true } else { false } }

    @Test func ordinaryStepsAreSafe() throws {
        for line in ["click e1", "type e2 \"hi\"", "key cmd+c", "scroll down", "open \"Notes\"", "url \"https://example.com\"", "key return"] {
            #expect(try risk(line) == .safe, "\(line)")
        }
    }

    @Test func riskyButtonsAsk() throws {
        #expect(confirms(try risk("click e3")))
        #expect(confirms(try risk("drag e1 to e3")))
    }

    @Test func coordinatesCannotHideARiskyButton() throws {
        #expect(confirms(try risk("click 320,110 \"blue icon\"")))
        #expect(confirms(try risk("click 900,700 \"Delete forever\"")))
    }

    @Test func keyboardSubmitAsks() throws {
        var snapshot = Fixture.snapshot(focus: "e4")
        #expect(confirms(try risk("key return", snapshot)))
        #expect(confirms(try risk("type e4 \"hello\\n\"", snapshot)))
        #expect(confirms(try risk("key cmd+return", snapshot)))
        snapshot = Fixture.snapshot(focus: "e3")
        #expect(confirms(try risk("key space", snapshot)))
        snapshot = Fixture.snapshot()
        snapshot.defaultButton = "Delete"
        #expect(confirms(try risk("key return", snapshot)))
        #expect(confirms(try risk("key delete")))
        #expect(try risk("key delete", Fixture.snapshot(focus: "e2")) == .safe)
    }

    @Test func terminalAndSettingsAsk() throws {
        var snapshot = Fixture.snapshot(focus: "e2")
        snapshot.bundleID = "com.apple.Terminal"
        #expect(confirms(try risk("key return", snapshot)))
        #expect(confirms(try risk("type \"rm -rf x\\n\"", snapshot)))
        snapshot.bundleID = "com.apple.systempreferences"
        #expect(confirms(try risk("click e1", snapshot)))
    }

    @Test func blockedThings() throws {
        #expect(blocks(try risk("type e5 \"secret\"")))
        #expect(blocks(try risk("key a", Fixture.snapshot(focus: "e5"))))
        #expect(blocks(try risk("url \"file:///etc/passwd\"")))
        #expect(blocks(try risk("url \"shortcuts://run\"")))
        var vault = Fixture.snapshot()
        vault.bundleID = "com.example.vault"
        #expect(blocks(try risk("click e1", vault)))
    }
}

enum Fixture {
    static func snapshot(focus: String? = nil) -> Snapshot {
        let region = CGRect(x: 0, y: 0, width: 1280, height: 832)
        var elements = [
            ScreenElement(id: "e1", role: "button", label: "Bold", frame: CGRect(x: 100, y: 100, width: 40, height: 20)),
            ScreenElement(id: "e2", role: "field", label: "Search", frame: CGRect(x: 200, y: 100, width: 80, height: 20)),
            ScreenElement(id: "e3", role: "button", label: "Send", frame: CGRect(x: 300, y: 100, width: 40, height: 20)),
            ScreenElement(id: "e4", role: "textarea", label: "Message", frame: CGRect(x: 400, y: 100, width: 200, height: 60)),
            ScreenElement(id: "e5", role: "field", label: "Password", frame: CGRect(x: 100, y: 300, width: 80, height: 20), isSecure: true),
        ]
        for index in elements.indices { elements[index].isFocused = elements[index].id == focus }
        return Snapshot(appName: "Demo", bundleID: "com.example.demo", windowTitle: "Demo", elements: elements,
                        overview: ScreenImage(jpeg: .init([1]), pixelSize: region.size, region: region))
    }
}

import Foundation
import Testing
@testable import AssistantCore

@Suite struct OwnTests {
    private func line(_ request: String) -> String? { Instant.plan(for: request, app: { $0 == "settings" ? "System Settings" : nil })?.steps.first?.line }

    @Test(arguments: [("Open your settings.", "settings general"), ("open your voice settings", "settings voice"), ("Show me Spaceleap's settings", "settings general"), ("Switch to push to talk mode", "set opening push-to-talk"),
                      ("turn on push-to-talk", "set opening push-to-talk"), ("Turn off push to talk", "set opening listen"), ("switch to live mode", "set opening listen"), ("Update yourself", "update")])
    func knowsItself(_ request: String, _ expected: String) throws {
        #expect(line(request) == expected)
        guard case .own = try CommandParser.parse(expected) else { Issue.record("not about itself"); return }
    }

    /// "Settings" alone is the Mac's, and longer requests are for the model.
    @Test func leavesOtherSettingsAlone() {
        #expect(line("open settings") == "open \"System Settings\"")
        for request in ["explain what push to talk means", "open your settings and send me a picture", "search for push to talk radios", "open the settings of this page"] { #expect(line(request)?.hasPrefix("set") != true) }
    }

    private let own = OwnSettings(settings: [.init("opening", "What happens when it opens", "listen", ["listen", "push-to-talk", "type"]), .init("wake-phrase", "Phrase", "Hey buddy", []),
                                             .init("approve-by-voice", "Approve steps by voice", "off", ["on", "off"], guarded: ["on"])], facts: ["Version 1.2.0"])

    @Test func theModelIsToldAboutIt() {
        let request = PromptBuilder(own: own).request(task: "t", journal: [], snapshot: Fixture.snapshot())
        #expect(request.text.contains("YOURSELF (Spaceleap, this app)\nVersion 1.2.0\nopening = listen  (listen, push-to-talk, type)"))
        #expect(!PromptBuilder().request(task: "t", journal: [], snapshot: Fixture.snapshot()).text.contains("YOURSELF"))
    }

    @Test func checksValues() throws {
        #expect(try own.checked("opening", "Push-To-Talk").value == "push-to-talk")
        #expect(try own.checked("wake-phrase", "Hey Max").value == "Hey Max")
        #expect(throws: CommandError.self) { try own.checked("opening", "loud") }
        #expect(throws: CommandError.self) { try own.checked("api-key", "x") }
        #expect(try CommandParser.parse("set wake-phrase \"Hey Max\"") == .own(.set("wake-phrase", "Hey Max")))
    }

    @Test func versionsCompareByNumber() throws {
        func v(_ text: String) -> Version { Version(text)! }
        #expect(v("1.10.0") > v("1.9.9") && v("v1.2") == v("1.2.0") && v("2") > v("1.99") && !(v("1.1.0") < v("1.1")))
        for text in ["", "one", "1..2", "1.2-beta", "1.2.3.4.5"] { #expect(Version(text) == nil) }
    }

    @Test func readsAReleaseAndRefusesHalfOnes() throws {
        func json(_ extra: String = "", digest: String = "\"sha256:\(String(repeating: "a", count: 64))\"") -> Data {
            Data(#"{"tag_name":"v1.2.0","html_url":"https://github.com/x/y/releases/tag/v1.2.0","body":"New\n\n- One\n\n## Install\n1. Drag"\#(extra),"assets":[{"name":"A.dmg","size":5,"browser_download_url":"https://github.com/x/y/A.dmg","digest":\#(digest)}]}"#.utf8)
        }
        let release = try #require(Release(json: json()))
        #expect(release.version == Version("1.2.0")! && release.notes == "New\n\n- One" && release.sha256.count == 64)
        #expect(Release(json: json(",\"prerelease\":true")) == nil && Release(json: json(digest: "null")) == nil && Release(json: Data("{}".utf8)) == nil)
    }

    @Test func strictnessMovesTheLimit() {
        #expect(SpeakerCheck.judge(likeness: 0.45, seconds: 2, strictness: .strict) == .stranger)
        #expect(SpeakerCheck.judge(likeness: 0.45, seconds: 2, strictness: .balanced) == .user)
        #expect(SpeakerCheck.judge(likeness: 0.38, seconds: 2, strictness: .balanced) == .stranger && SpeakerCheck.judge(likeness: 0.38, seconds: 2, strictness: .relaxed) == .user)
    }

    /// On a headset everybody seems more alike, the user to themselves as well.
    @Test func eachMicrophoneHasItsOwnLimit() {
        func judge(_ likeness: Double, own: Double, _ seconds: Double = 2, _ strictness: SpeakerCheck.Strictness = .balanced) -> SpeakerCheck.Verdict { SpeakerCheck.judge(likeness: likeness, seconds: seconds, own: own, strictness: strictness) }
        #expect(judge(0.54, own: 0.84) == .stranger && judge(0.72, own: 0.84) == .sure)
        #expect(judge(0.5, own: 0.7) == .user)
        #expect(judge(0.55, own: 0.84, 0.8) == .user && judge(0.62, own: 0.84, 2, .strict) == .stranger && judge(0.52, own: 0.84, 2, .relaxed) == .user)
        // However unsteady the recording was, a voice that is nothing like it stays out.
        #expect(judge(0.3, own: 0.4) == .stranger && judge(0.9, own: 0.8, 0.2) == .unclear)
    }
}

import Foundation
import Testing
@testable import AssistantCore

@Suite struct ReplyPhrasesTests {
    static let long = """
    # Your trip

    I found **three** flights to Lisbon. Dr. Costa's costs $3.50 more, i.e. it isn't worth it! Want me to book it?
    - Leaves at 9:40
    - See [the page](https://www.example.com/a?b=c) for more

    ```swift
    let secret = "never. read. this."
    ```
    That's all… Bye.
    """

    @Test func anySplitGivesTheSamePhrases() {
        let whole = ReplyPhrases.of(Self.long)
        for size in 1...23 {
            var phrases = ReplyPhrases(), found: [SpokenPhrase] = [], rest = Substring(Self.long)
            while !rest.isEmpty { found += phrases.feed(String(rest.prefix(size))); rest = rest.dropFirst(size) }
            #expect(found + phrases.finish() == whole, "pieces of \(size)")
        }
        #expect(whole.map(\.text) == ["Your trip", "I found three flights to Lisbon.", "Dr. Costa's costs $3.50 more, that is, it isn't worth it!", "Want me to book it?",
                                      "Leaves at 9 40", "See the page for more", "There’s some code here.", "That's all…", "Bye."])
    }

    @Test func firstPhraseDoesNotWaitForTheRest() {
        var phrases = ReplyPhrases()
        #expect(phrases.feed("It's done. And I al").map(\.text) == ["It's done."])
        #expect(phrases.finish().map(\.text) == ["And I al"])
    }

    @Test func pausesFollowThePunctuation() {
        let pauses = ReplyPhrases.of("One is. Two is? Three is.\n\nFour.").map(\.pause)
        #expect(pauses[0] == 0)
        #expect(pauses[2] > pauses[1])
        #expect(pauses[3] > pauses[2])
    }

    @Test func sentencesOfAParagraphFlowTogether() {
        #expect(ReplyPhrases.flowing("All done. It leaves on Friday. Book it?\n\nNew thought.").map(\.text) == ["All done. It leaves on Friday. Book it?", "New thought."])
        #expect(ReplyPhrases.flowing("- Milk\n- Eggs").map(\.text) == ["Milk. Eggs"])
        let many = (1...30).map { "Sentence number \($0) is here." }.joined(separator: " "), groups = ReplyPhrases.flowing(many)
        #expect(groups.map(\.text).joined(separator: " ") == many)
        #expect(groups.allSatisfy { $0.text.count <= ReplyPhrases.together + 1 })
    }

    @Test func longSentencesAreCutWithoutLosingWords() {
        let text = (1...60).map { "word\($0)" + ($0 % 9 == 0 ? "," : "") }.joined(separator: " ") + "."
        let phrases = ReplyPhrases.of(text)
        #expect(phrases.count > 1)
        #expect(phrases.allSatisfy { $0.text.count <= ReplyPhrases.longest + 1 })
        #expect(phrases.map(\.text).joined(separator: " ") == text)
    }

    @Test(arguments: ["", "  \n ", "🎉", "---", "***", "```"]) func nothingToSay(_ text: String) {
        #expect(ReplyPhrases.of(text).allSatisfy { $0.text == "There’s some code here." })
    }

    @Test(arguments: [
        ("Done", "Done"), ("Saved to /Users/me/Desktop/report.pdf.", "Saved to report.pdf."), ("Run `git_push` now", "Run git push now"),
        ("Go to https://www.github.com/a/b?c=1.", "Go to github.com."), ("It is *very* good 🎉", "It is very good"), ("2 * 3 = 6", "2 * 3 = 6"),
        ("At 9:00 AM or 14:00 or 9:05", "At 9 AM or 14 o'clock or 9 oh 5"), ("<b>Hi</b> there", "Hi there"), ("snake_case and _this_", "snake case and this"),
        ("| A | B |", "A, B"), ("5 < 6 and 7 > 6", "5 < 6 and 7 > 6"), ("and/or", "and/or"),
    ]) func plain(_ written: String, _ said: String) { #expect(SpokenText.plain(written) == said) }

    @Test func theEnglishVoiceGetsLatinLettersOnly() {
        #expect(SpokenText.plain("Café at 9, $5!") == "Café at 9, $5!")
        #expect(SpokenText.plain("Playing तुम ही हो now") == "Playing tum hi ho now")
    }
}

@Suite struct SpeechLineTests {
    private let loud = [Float](repeating: 0.5, count: 2_000), quiet = [Float](repeating: 0, count: 2_000)

    @Test func keepsOrderAndDropsWhatWasCancelled() {
        var line = SpeechLine()
        let old = line.begin([.init("Old.")])
        let new = line.begin([.init("One."), .init("Two.", pause: 0.3)])
        #expect(line.sound(loud, for: old[0].id).isEmpty)
        #expect(line.sound(loud, for: new[1].id).isEmpty)
        #expect(line.sound(loud, for: new[0].id).count == 2_000)
        _ = line.ended(new[0].id)
        #expect(line.unspoken.map(\.text) == ["Two."])
        // The pause comes before the first sound of the second phrase, once.
        #expect(line.sound(loud, for: new[1].id).count == 2_000 + 7_200)
        #expect(line.sound(loud, for: new[1].id).count == 2_000)
        #expect(line.cancel() == new[1].id)
        #expect(line.sound(loud, for: new[1].id).isEmpty)
        #expect(line.isDone)
    }

    @Test func trimsTheEndsButNotTheMiddle() {
        var line = SpeechLine()
        let id = line.begin([.init("One.")])[0].id
        #expect(line.sound(quiet, for: id).isEmpty)
        let start = line.sound(loud, for: id)
        #expect(start.count == 2_120)
        #expect(start[0] == 0)
        #expect(line.sound(quiet, for: id).isEmpty)
        #expect(line.sound(loud, for: id).count == 4_000)
        #expect(line.sound(quiet, for: id).isEmpty)
        #expect(line.ended(id).count == PhraseEdges.tail)
    }

    @Test func messagesSurviveAnySplit() {
        let answers: [SpeechWire.Answer] = [.init(id: 0, kind: .ready), .init(id: 7, kind: .sound, samples: [0.1, -0.2, 0.3]), .init(id: 7, kind: .ended)]
        let bytes = answers.reduce(Data()) { $0 + SpeechWire.answer($1) }
        for size in 1...bytes.count {
            var reader = SpeechWire.Reader(), found: [SpeechWire.Answer] = [], rest = bytes
            while !rest.isEmpty { found += reader.answers(Data(rest.prefix(size))); rest = Data(rest.dropFirst(size)) }
            #expect(found == answers)
        }
        var reader = SpeechWire.Reader()
        #expect(reader.orders(SpeechWire.order(3, voice: "en_us_Miles", text: "Héllo.") + SpeechWire.order(3)) == [.init(id: 3, voice: "en_us_Miles", text: "Héllo."), .init(id: 3, voice: "", text: "")])
        var broken = SpeechWire.Reader()
        #expect(broken.answers(Data(repeating: 0xFF, count: 40)).isEmpty)
        #expect(broken.isBroken)
    }
}

@Suite struct ReplySpeechTests {
    @Test func feelingDoesNotHideARefusal() {
        #expect(TaskRunner.isRefusal("Oh no... I can’t play that."))
        #expect(TaskRunner.isRefusal("I can't play that."))
        #expect(!TaskRunner.isRefusal("Oh, I can see it now."))
        #expect(!TaskRunner.isRefusal("Oh no... that show just sold out."))
    }

    @Test func onlySpokenRepliesAreWrittenForTheEar() {
        #expect(PromptBuilder(isSpoken: true).instructions.contains("read aloud"))
        #expect(!PromptBuilder().instructions.contains("read aloud by"))
        // Updates are spoken too, and somebody who speaks up during a task gets an answer.
        #expect(PromptBuilder(isSpoken: true).instructions.contains("texts of say, answer") && PromptBuilder(isSpoken: true).instructions.contains("one short say that answers it"))
    }

    @Test func everyChoiceHasAVoice() {
        for gender in ReplyVoice.Gender.allCases { for age in ReplyVoice.Age.allCases { #expect(!ReplyVoice.group(gender, age).isEmpty) } }
        #expect(Set(ReplyVoice.all.map(\.id)).count == 27)
        let young = ReplyVoice.group(.female, .young)
        #expect(young.filter { $0.accent == .american }.count == 3 && young.filter { $0.accent == .british }.count == 3)
        #expect(ReplySpeech().voice.age == .young)
    }

    @Test func everyVoiceHasItsFile() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Speech/phonon.json")
        let list = try String(contentsOf: file, encoding: .utf8)
        for voice in ReplyVoice.all {
            let own = file.deletingLastPathComponent().appending(path: "voices/\(voice.id).safetensors")
            #expect(list.contains("voices/\(voice.id).safetensors") || FileManager.default.fileExists(atPath: own.path))
        }
    }

    @Test func genderAndAgeChooseAVoice() {
        var speech = ReplySpeech()
        speech.gender = .male
        #expect(speech.voice.gender == .male && speech.voice.age == .young)
        speech.age = .middle
        #expect(speech.voice.gender == .male && speech.voice.age == .middle)
    }

    @Test func choicesAreKept() throws {
        var speech = ReplySpeech()
        speech.voiceID = "en_gb_Teddy"
        speech.speed = 1.15
        speech.engine = .apple
        #expect(try JSONDecoder().decode(ReplySpeech.self, from: JSONEncoder().encode(speech)) == speech)
    }

    @Test func oldOrDamagedSettingsStillWork() throws {
        #expect(try JSONDecoder().decode(ReplySpeech.self, from: Data("{}".utf8)) == ReplySpeech())
        let odd = try JSONDecoder().decode(ReplySpeech.self, from: Data(#"{"voiceID":"gone","speed":9,"engine":"other"}"#.utf8))
        #expect(odd.voice == ReplyVoice.all[0] && odd.speed == 1.3 && odd.engine == .natural)
    }
}

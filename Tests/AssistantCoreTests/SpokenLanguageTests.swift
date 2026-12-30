import Foundation
import Testing
@testable import AssistantCore

@Suite struct SpokenLanguageTests {
    @Test(arguments: [
        ("hi", "नमस्ते! आपका काम हो गया है।"), ("hi", "मैंने Chrome खोल दिया है और YouTube पर गाना चला दिया है।"), ("hi", "हाँ।"),
        ("gu", "નમસ્તે! તમારું કામ થઈ ગયું છે."), ("gu", "મેં Chrome ખોલી દીધું છે અને YouTube પર ગીત ચાલુ કર્યું છે."), ("gu", "હા."),
        ("mr", "तुमचं काम झालं आहे. मी हॉटेल पण शोधू का?"), ("bn", "আপনার কাজ হয়ে গেছে।"), ("as", "আপোনাৰ কাম হৈ গ'ল।"), ("ta", "உங்கள் வேலை முடிந்துவிட்டது."),
        ("te", "మీ పని అయిపోయింది."), ("kn", "ನಿಮ್ಮ ಕೆಲಸ ಮುಗಿದಿದೆ."), ("ml", "നിങ്ങളുടെ ജോലി കഴിഞ്ഞു."), ("pa", "ਤੁਹਾਡਾ ਕੰਮ ਹੋ ਗਿਆ ਹੈ।"), ("or", "ଆପଣଙ୍କ କାମ ହୋଇଗଲା।"),
        ("es", "¡Listo! Tu mesa está reservada."), ("fr", "Voilà, c'est fait."), ("de", "Ich habe Safari geöffnet."), ("it", "Ho aperto Safari."), ("tr", "Tamam, bitti."), ("lv", "Jūsu tikšanās ir piektdien, trijos pēcpusdienā."), ("lt", "Jūsų susitikimas yra penktadienį."), ("lt", "Taip! Radau, ir tai nuostabi žinia! Jūsų bilietas užsakytas!"), ("vi", "Có rồi! Vé của bạn đã được đặt."),
        ("ja", "会議は金曜日の午後三時です。"), ("ko", "예약이 완료되었습니다."), ("ar", "تم الأمر. اجتماعك يوم الجمعة."), ("ru", "Готово! Встреча в пятницу."), ("uk", "Готово! Зустріч у п'ятницю."), ("bg", "Срещата ви е в петък, в три часа следобед."), ("el", "Έτοιμο!"),
        ("zh", "你的会议在星期五。"), ("th", "เสร็จแล้ว"),
    ]) func everyLanguageIsRecognised(_ language: String, _ text: String) { #expect(SpokenLanguage.of(text) == language) }

    /// The English voice must never lose a reply to another one because of a name in it.
    @Test(arguments: ["Done!", "OK.", "Opened Safari.", "Playing Despacito by Luis Fonsi.", "Playing La Vie en Rose", "Tum Hi Ho by Arijit Singh", "Arz Kiya Hai is playing.", "El Niño", "9:40", "Dalia Grybauskaitė spoke on Friday.",
                      "Yes! Your table at La Trattoria della Nonna is booked for eight.", "Bonjour means hello.", "Playing तुम ही हो by Arijit Singh.", "", "Your turn. I'll wait."])
    func englishStaysEnglish(_ text: String) {
        #expect(SpokenLanguage.of(text) == "en")
        #expect(ReplyPhrases.flowing(text).allSatisfy { $0.language == "en" })
    }

    @Test func theChosenLanguageDecidesWhatCouldBeEither() {
        #expect(SpokenLanguage.of("Oui.", usual: "fr") == "fr")
        #expect(SpokenLanguage.of("Your meeting is at nine on Friday.", usual: "fr") == "en")
        #expect(SpokenLanguage.of("金曜日", usual: "ja") == "ja")
    }

    @Test func eachSentenceKeepsItsVoice() {
        let mixed = ReplyPhrases.flowing("તમારું કામ થઈ ગયું. Google Chrome. હવે શું કરું?")
        #expect(mixed.map(\.language) == ["gu"])
        let two = ReplyPhrases.flowing("Your message is ready to send. તમારું કામ થઈ ગયું.")
        #expect(two.map(\.language) == ["en", "gu"] || two.map(\.language) == ["gu", "en"])
        #expect(two.count == 2)
        #expect(ReplyPhrases.of("काम हो गया।अब क्या करूँ?").map(\.text) == ["काम हो गया।", "अब क्या करूँ?"])
    }

    @Test func englishReadingsStayInEnglish() {
        #expect(SpokenText.plain("मीटिंग 9:00 पर है", language: "hi") == "मीटिंग 9:00 पर है")
        #expect(ReplyPhrases.of("यह देखिए:\n```\nlet a = 1\n```").map(\.text) == ["यह देखिए:", "यहाँ कुछ कोड है।"])
        // Code says nothing about the language of the reply.
        #expect(ReplyPhrases.of("```\nlet meeting = Calendar.current.nextMeeting()\n```\nહા.").last?.language == "gu")
    }

    @Test func relativesCanBeReadInHindi() {
        #expect(SpokenLanguage.written("તમારું કામ થઈ ગયું.", for: "hi") == "तमारुं काम थई गयुं.")
        #expect(SpokenLanguage.written("Plain words", for: "gu") == "Plain words")
        #expect(SpokenLanguage.hasHindiSounds("gu") && !SpokenLanguage.hasHindiSounds("ta"))
    }

    @Test func everyOfferedLanguageHasAVoiceAndASample() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Speech")
        struct List: Decodable { struct File: Decodable { var path: String, bytes: Int, sha256: String, to: String? }; var revision: String, files: [File] }
        let indic = try JSONDecoder().decode([String: List].self, from: Data(contentsOf: folder.appending(path: "indic.json")))
        #expect(Set(indic.keys) == Set(SpokenLanguage.single + ["moody"]))
        #expect(indic.values.allSatisfy { $0.revision.count == 40 && $0.files.allSatisfy { $0.sha256.count == 64 && $0.bytes > 0 } })
        for language in SpokenLanguage.single {
            let files = try #require(indic[language]?.files)
            #expect(files.count == 7 && files.contains { $0.to == "../vocoder.onnx" } && files.contains { $0.to == "words.tsv.gz" })
        }
        for language in SpokenLanguage.moody { #expect(indic["moody"]?.files.contains { $0.to == "words/\(language).tsv.gz" } == true) }
        for language in SpokenLanguage.indic { #expect(SpokenLanguage.engine(for: language) == .indic && SpokenLanguage.of(SpokenLanguage.sample(language)) == language) }
        // They share it, so it has to be the same file.
        #expect(Set(indic.values.compactMap { $0.files.first { $0.to == "../vocoder.onnx" }?.sha256 }).count == 1)
        let wide = try JSONDecoder().decode(List.self, from: Data(contentsOf: folder.appending(path: "supertonic.json")))
        #expect(["voice_styles/F2.json", "voice_styles/M1.json", "LICENSE"].allSatisfy { name in wide.files.contains { $0.path == name } })
        #expect(Set(SpokenLanguage.wide).isDisjoint(with: SpokenLanguage.indic) && SpokenLanguage.engine(for: "en") == .phonon && SpokenLanguage.engine(for: "zh") == nil)
    }

    /// The best voices are told how each part should feel, and don't get digits, which they would read in English.
    @Test func theBestVoicesGetMoodsAndWords() throws {
        let phrases = ReplyPhrases.flowing("અરેરે... એ શો 9:40 વાગ્યે વેચાઈ ગયો. શું હું બીજો શોધું? મળી ગયો!"), felt = ReplyPhrases.felt(phrases, in: ["gu"])
        #expect(felt.map(\.mood) == [.sad, .plain, .happy] && felt.allSatisfy { $0.language == "gu" && !$0.text.contains(where: \.isNumber) })
        #expect(felt[0].pause == 0 && felt[1].pause > 0.3 && felt[0].text.contains("નવ ચાલીસ"))
        #expect(ReplyPhrases.felt(phrases, in: []) == phrases)
        #expect(ReplyPhrases.felt(ReplyPhrases.flowing("મેં Chrome ખોલી દીધું છે."), in: ["gu"]).map(\.text) == ["મેં Chrome ખોલી દીધું છે."])
        #expect(SpokenVoice("gu", .male).expressive(.sad) == "gu:Arjun:-1" && SpokenVoice("hi", .female).expressive(.plain) == "hi:Ananya:0")
        let list = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Speech/zonos.json"), encoding: .utf8)
        for language in SpokenLanguage.expressive { #expect(SpokenLanguage.indic.contains(language) && list.contains("reading/zonos3_mini_heads_\(language).json")) }
        #expect(["voices/Ananya.npy", "voices/Arjun.npy", "backbone-ptq-edit.gguf", "zac-keep2.gguf", "steer.gguf"].allSatisfy(list.contains))
    }

    @Test func voicesAreNamedForTheHelper() {
        #expect(SpokenVoice(id: SpokenVoice("gu", .male).id) == SpokenVoice("gu", .male))
        #expect(SpokenVoice(id: "") == SpokenVoice("", .female))
    }

    @Test func theModelIsAskedForTheUsersLanguage() {
        let spoken = PromptBuilder(isSpoken: true).instructions
        #expect(spoken.contains("Speak the user's language") && spoken.contains("Gujarati") && spoken.contains("in its own script"))
        #expect(PromptBuilder().instructions.contains("in the language they use themselves"))
    }
}

@Suite struct IndicTextTests {
    private func text(_ language: String, _ words: [String: String] = [:]) -> IndicText {
        // Every letter, sign and mark of the Indian scripts, and what the voices know beside them.
        let known = (0x900...0xD7F).compactMap(Unicode.Scalar.init).filter { $0.properties.isAlphabetic || $0.properties.generalCategory == .nonspacingMark } + Array(" ,.?!।'\"-".unicodeScalars)
        return IndicText(language: language, words: words, known: Set(known))
    }

    /// With the voices' own alphabets. All vowel signs were once lost on the way, and Hindi and Gujarati were gibberish.
    @Test func everyLetterReachesTheVoice() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/alphabets.json")
        let alphabets = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: file))
        for (language, symbols) in alphabets {
            let letters = try #require(IndicText.letters(in: symbols))
            #expect(letters.count == symbols.count - 2, "\(language)")
            let voice = IndicText(language: language, words: [:], known: Set(letters.keys))
            let sample = SpokenLanguage.sample(language).precomposedStringWithCanonicalMapping
            func parts(_ text: String) -> [Unicode.Scalar] { text.unicodeScalars.filter { $0.properties.isAlphabetic || $0.properties.generalCategory == .nonspacingMark } }
            #expect(parts(voice.readable(sample)) == parts(sample), "\(language)")
        }
        #expect(IndicText.letters(in: ["", "", "p:a"]) == nil && IndicText.letters(in: []) == nil)
        #expect(IndicText.letters(inLines: "  16\nA 17\nા 45\n् 46\n") == [" ": 16, "A": 17, "\u{0ABE}": 45, "\u{094D}": 46])
    }

    @Test func numbersAreReadInTheLanguage() {
        let gujarati = text("gu"), hindi = text("hi")
        #expect(gujarati.readable("25 મિનિટ") == "પચ્ચીસ મિનિટ")
        #expect(gujarati.readable("૨૫ મિનિટ") == "પચ્ચીસ મિનિટ")
        #expect(gujarati.readable("9:40 વાગ્યે") == "નવ ચાલીસ વાગ્યે" && gujarati.readable("3:00 વાગ્યે") == "ત્રણ વાગ્યે")
        #expect(gujarati.readable("₹500 અને 50%") == "પાંચ સો રૂપિયા અને પચાસ ટકા")
        #expect(hindi.readable("1,50,000 रुपये") == "एक लाख पचास हज़ार रुपये")
        #expect(hindi.readable("3.5 घंटे") == "तीन दशमलव पाँच घंटे")
        #expect(hindi.readable("098").split(separator: " ").count == 3)
        #expect(text("as").readable("25") == "দুই পাঁচ")
    }

    @Test func englishWordsAreWrittenInTheScript() {
        let words = ["chrome": "ક્રોમ", "you": "યુ", "tube": "ટ્યુબ", "p": "પી", "d": "ડી", "f": "એફ"]
        #expect(text("gu", words).readable("મેં Chrome ખોલ્યું.") == "મેં ક્રોમ ખોલ્યું.")
        #expect(text("gu", words).readable("YouTube") == "યુ ટ્યુબ")
        #expect(text("gu", words).readable("PDF") == "પી ડી એફ")
        for language in SpokenLanguage.indic {
            let read = text(language).readable("Darshan Despacito")
            #expect(!read.isEmpty && !read.contains { $0.isASCII && $0.isLetter }, "\(language): \(read)")
        }
    }

    @Test func onlyKnownCharactersAreLeft() {
        #expect(text("gu").readable("અરે… (સાચે) 🎉 વાહ\u{200D}!").unicodeScalars.allSatisfy { $0.value != 0x200D && $0 != "(" && $0 != "🎉" })
        #expect(text("gu").sentences("હા. ના? અરે વાહ!").map(\.text) == ["હા.", "ના?", "અરે વાહ!"])
        #expect(text("gu").sentences("ડૉ. શાહ 3.5 વાગ્યે આવશે.").count == 1)
        #expect(text("hi").sentences("🎉 … !").isEmpty)
    }

    /// The voice is told how to feel by the marks, and rests longest after a sentence that trails off.
    @Test func moodAndPausesFollowTheMarks() {
        let sad = text("gu").sentences("અરેરે... એ શો વેચાઈ ગયો, મને અફસોસ છે. શું હું બીજો શોધું?")
        #expect(sad.map(\.mood) == [.sad, .sad, .plain])
        #expect(sad[0].pause > sad[2].pause && sad[2].pause > sad[1].pause)
        #expect(text("hi").sentences("अरे वाह! टिकट मिल गई! बैठक शुक्रवार को है।").map(\.mood) == [.happy, .happy, .plain])
        #expect(text("hi").sentences("ओह… वह बिक गया।").map(\.mood) == [.sad, .sad])
    }

    @Test func wordListIsRead() { #expect(IndicText.words(in: "#v\tlatin\tnative\tsource\nok\tઓકે\tletters\n") == ["ok": "ઓકે"]) }
}

@Suite struct IndicSoundTests {
    @Test func lettersLastAsLongAsTheyShould() {
        // Two letters: exp(0) = 1 moment, and exp(0.9), rounded up to 3.
        let means: [Float] = (0..<IndicSound.bands).flatMap { _ -> [Float] in [1, 2] }
        let shape = IndicSound.stretched(means, logLengths: [0, 0.9], scale: 1)
        #expect(shape.count == 4 && shape.mask == [1, 1, 1, 1])
        #expect(Array(shape.means.prefix(4)) == [1, 2, 2, 2])
        let odd = IndicSound.stretched(means, logLengths: [0, 0.5], scale: 1)
        #expect(odd.count == 3 && odd.mask == [1, 1, 1, 0])
    }

    /// A steady tone, put into a spectrum by hand, has to come out as the same tone.
    @Test func spectrumBecomesSound() {
        let moments = 20, rows = IndicSound.size / 2 + 1, row = 32
        var real = [Float](repeating: 0, count: rows * moments), imaginary = real
        // 32 whole turns in a window, a quarter of a window further each moment, which is a whole number of turns too.
        for moment in 0..<moments {
            real[row * moments + moment] = 256
            for (side, share) in [(row - 1, Float(-128)), (row + 1, -128)] { real[side * moments + moment] = share }
        }
        imaginary[0] = 5
        let sound = IndicSound.sound(real: real, imaginary: imaginary)
        #expect(sound.count == IndicSound.hop * (moments - 1))
        for index in 2_000..<2_500 { #expect(abs(sound[index] - cos(2 * .pi * Float(row * index) / Float(IndicSound.size))) < 0.01) }
        #expect(IndicSound.sound(real: [], imaginary: []).isEmpty)
    }

    @Test func everyVoiceIsEquallyLoud() {
        func tone(_ size: Float) -> [Float] { (0..<4_800).map { $0 < 2_400 ? 0 : sin(Float($0) / 10) * size } }
        let quiet = IndicSound.levelled(tone(0.02)), loud = IndicSound.levelled(tone(1))
        #expect(abs(quiet.max()! - loud.max()!) < 0.01 && loud.max()! < 0.9)
        #expect(IndicSound.levelled([]).isEmpty && IndicSound.levelled([0, 0]) == [0, 0])
        // One loud moment sets the limit.
        #expect(IndicSound.levelled(tone(0.02) + [0.5]).max()! <= 0.901)
    }

    @Test func noiseIsEvenAndRepeats() {
        let noise = IndicSound.noise(20_000, scale: 1), mean = noise.reduce(0, +) / 20_000, spread = noise.reduce(0) { $0 + $1 * $1 } / 20_000
        #expect(abs(mean) < 0.03 && abs(spread - 1) < 0.05 && noise == IndicSound.noise(20_000, scale: 1))
    }
}

@Suite struct DeliveryTests {
    /// A buzz, as a voice makes it, whose pitch swings by `swing` semitones to both sides of 150 Hz twice a second.
    private func voice(swing: Double, rate: Double = 24_000, seconds: Double = 3) -> [Float] {
        var turn = 0.0
        return (0..<Int(rate * seconds)).map { index in
            turn += 150 * pow(2, swing * sin(4 * .pi * Double(index) / rate) / 12) / rate
            return Float((1...8).reduce(0) { $0 + sin(2 * .pi * Double($1) * turn) / Double($1) }) * 0.2
        }
    }
    private func middle(_ samples: [Float]) -> Float {
        // Counts the turns, one for each time it rises through zero after having been well below.
        var turns = 0, isLow = false
        for sample in samples { if sample < -0.2 { isLow = true } else if isLow, sample > 0.2 { turns += 1; isLow = false } }
        return Float(turns) / Float(samples.count) * 24_000
    }

    @Test func aFlatVoiceGetsMoreMelody() {
        let flat = voice(swing: 2.5), before = Delivery.spread(Delivery.melody(of: flat, rate: 24_000))
        let after = Delivery.spread(Delivery.melody(of: Delivery.shaped(flat, from: 24_000), rate: 24_000))
        #expect(abs(before - 1.77) < 0.25, "\(before)")
        #expect(after > before * 1.2 && after < before * 1.5, "\(before) to \(after)")
    }

    @Test func aLivelyVoiceIsLeftAlone() {
        let lively = voice(swing: 6.5)
        #expect(Delivery.shaped(lively, from: 24_000) == lively)
    }

    @Test func liftAndRateChangeThePitchAsAsked() {
        let even = voice(swing: 0), lifted = Delivery.shaped(even, from: 24_000, lift: 2)
        #expect(abs(middle(lifted) / middle(even) - pow(2, 2 / 12)) < 0.02)
        #expect(abs(Float(lifted.count) / Float(even.count) - pow(2, -2 / 12)) < 0.01)
        let other = Delivery.shaped(voice(swing: 0, rate: 22_050), from: 22_050)
        #expect(abs(middle(other) - middle(even)) < 3 && abs(other.count - 72_000) < 10)
    }

    @Test func neighboursOfOneMoodStayTogether() {
        let pieces = SpokenSentence.pieces(in: "¡Sí! ¡Lo encontré, a las 3.5! Tu reunión es el viernes. Oh, no... se agotó. ¿Busco otro?")
        #expect(pieces.map(\.text) == ["¡Sí! ¡Lo encontré, a las 3.5!", "Tu reunión es el viernes.", "Oh, no... se agotó.", "¿Busco otro?"])
        #expect(pieces.map(\.mood) == [.happy, .plain, .sad, .plain])
        #expect(SpokenSentence.pieces(in: "やった！見つかりました！会議は金曜日です。").map(\.mood) == [.happy, .plain])
        #expect(SpokenSentence.all(in: "... !").isEmpty && SpokenSentence.all(in: "5").map(\.text) == ["5"])
        #expect(Mood.plain.length == 1 && Mood.sad.length > 0.98 && Mood.happy.lift > 0 && Mood.sad.lift < 0)
    }

    @Test func silenceAndScrapsAreSafe() {
        #expect(Delivery.shaped([], from: 24_000).isEmpty && Delivery.shaped([0.1], from: 22_050).count <= 1)
        #expect(Delivery.trimmed([Float](repeating: 0, count: 9_000)).isEmpty && Delivery.trimmed([]).isEmpty)
        let padded = [Float](repeating: 0, count: 9_000) + [Float](repeating: 0.5, count: 2_000) + [Float](repeating: 0, count: 9_000)
        #expect(Delivery.trimmed(padded).count == 480 + 1_999 + 1_200)
        #expect(Delivery.shaped([Float](repeating: 0, count: 24_000), from: 24_000).count == 24_000)
    }
}

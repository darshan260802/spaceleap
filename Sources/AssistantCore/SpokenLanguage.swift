import Foundation
import NaturalLanguage

/// Finds out which language a reply is written in, and which of the natural voices can read it.
public enum SpokenLanguage {
    /// The models that make natural speech on this Mac.
    public enum Engine: String, Sendable, CaseIterable { case phonon, indic, supertonic, zonos }

    /// Languages with a voice of their own, each a download.
    public static let single = ["hi", "gu", "or"]
    /// Those that share one download. Its voices were recorded in several moods.
    public static let moody = ["mr", "bn", "ta", "te", "kn", "ml", "pa", "as"]
    public static let indic = single + moody
    /// Those that the best voices speak, ZONOS3-Mini. One large download for all of them, which is used before any of the small ones.
    public static let expressive = ["hi", "gu", "mr", "bn", "ta", "te", "kn", "ml", "pa", "or"]
    /// Languages of the one download that speaks many.
    public static let wide = ["es", "fr", "de", "it", "pt", "nl", "ja", "ko", "ar", "ru", "uk", "pl", "tr", "vi", "id", "sv", "da", "fi", "cs", "sk", "hu", "ro", "bg", "hr", "el", "sl", "et", "lv", "lt"]

    /// The one that every download for this language can do without, so the best voices aren't meant here.
    public static func engine(for language: String) -> Engine? {
        language == "en" ? .phonon : indic.contains(language) ? .indic : wide.contains(language) ? .supertonic : nil
    }

    // MARK: Which language

    /// `usual` is the language the user has chosen to talk in. It decides only where the text could be either.
    public static func of(_ text: String, usual: String = "en") -> String {
        let script = script(of: text)
        switch script {
        case .none, .latin: return latin(text, usual: usual)
        case .devanagari: return likeliest(text, of: ["hi", "mr"], else: "hi")
        // Assamese has two letters of its own.
        case .bengali: return text.unicodeScalars.contains { $0.value == 0x09F0 || $0.value == 0x09F1 } ? "as" : "bn"
        case .cyrillic:
            // Letters that only one of them has are the surest sign, above all in a short sentence.
            for (language, letters) in [("kk", "әғқңөұүһ"), ("uk", "іїєґ"), ("ru", "ыэё")] where text.lowercased().contains(where: letters.contains) { return language }
            // Bulgarian can hardly do without this one, which Russian seldom needs.
            return usual == "bg" ? usual : text.lowercased().contains("ъ") ? likeliest(text, of: ["bg", "ru"], else: "bg") : "ru"
        case .arabic: return likeliest(text, of: ["ar", "ur", "fa"], else: "ar")
        case .han: return usual == "ja" || text.unicodeScalars.contains { Script($0) == .kana } ? "ja" : "zh"
        case .kana: return "ja"
        case .other: return NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue ?? usual
        default: return script.map { Self.only[$0]! } ?? usual
        }
    }

    /// The language of one sentence of a reply that is in `main` as a whole. English names in it don't change the voice, but a sentence of its own does.
    static func of(_ sentence: String, within main: String) -> String {
        guard let script = script(of: sentence) else { return main }
        let own = Script.of(main)
        if script == own || (script == .han || script == .kana) && own == .kana { return main }
        // "Google Chrome." is read by the voice of the sentences around it.
        if script == .latin, sentence.split(whereSeparator: \.isWhitespace).count < 4 { return main }
        return of(sentence)
    }

    /// Scripts that are used for one language here.
    private static let only: [Script: String] = [.gujarati: "gu", .gurmukhi: "pa", .oriya: "or", .tamil: "ta", .telugu: "te", .kannada: "kn", .malayalam: "ml",
                                                 .greek: "el", .hebrew: "he", .thai: "th", .hangul: "ko"]

    /// Those that use Latin letters and that macOS can tell apart.
    private static let latinOnes = ["es", "fr", "de", "it", "pt", "nl", "pl", "tr", "vi", "id", "sv", "da", "fi", "cs", "sk", "hu", "ro", "hr", "nb", "ca"]

    private static func latin(_ text: String, usual: String) -> String {
        guard text.contains(where: \.isLetter) else { return usual }
        // macOS doesn't know these two, but no other language here has their letters. A single word may be a name.
        let marked = [("lv", "āēīģķļņ"), ("lt", "ėįų")].map { language, letters in (language, text.lowercased().split(separator: " ").count { $0.contains(where: letters.contains) }) }
        if let sure = marked.first(where: { $0.1 >= 2 }) { return sure.0 }
        // Most replies are in English and name songs, films and places in other languages, so another one has to be clear.
        let isOther = latinOnes.contains(usual), share = 0.1 / Double(latinOnes.count)
        var hints = Dictionary(uniqueKeysWithValues: latinOnes.map { (NLLanguage($0), share) })
        hints[.english] = isOther ? 0.45 : 0.9
        if isOther { hints[NLLanguage(usual)] = 0.45 }
        let recogniser = NLLanguageRecognizer()
        recogniser.languageConstraints = Array(hints.keys)
        recogniser.languageHints = hints
        recogniser.processString(text)
        guard let best = recogniser.languageHypotheses(withMaximum: 1).first, best.key != .english else { return "en" }
        if let likely = marked.first(where: { $0.1 == 1 }), best.key != .vietnamese { return likely.0 }
        // These are taken for something else as well.
        if ["sl", "et", "lv", "lt"].contains(usual) { return usual }
        return best.value >= 0.65 || best.key.rawValue == usual ? best.key.rawValue : "en"
    }

    private static func likeliest(_ text: String, of languages: [String], else usual: String) -> String {
        let recogniser = NLLanguageRecognizer()
        recogniser.languageConstraints = languages.map { NLLanguage($0) }
        // The first is by far the most common. Short sentences could be either.
        recogniser.languageHints = Dictionary(uniqueKeysWithValues: languages.map { (NLLanguage($0), $0 == languages[0] ? 0.9 : 0.1 / Double(languages.count - 1)) })
        recogniser.processString(text)
        return recogniser.dominantLanguage?.rawValue ?? usual
    }

    // MARK: Scripts

    enum Script: Sendable {
        case latin, devanagari, bengali, gurmukhi, gujarati, oriya, tamil, telugu, kannada, malayalam, arabic, cyrillic, greek, hebrew, thai, han, kana, hangul, other

        init(_ scalar: Unicode.Scalar) {
            self = switch scalar.value {
            case ..<0x250, 0x1E00...0x1EFF: .latin
            case 0x370...0x3FF, 0x1F00...0x1FFF: .greek
            case 0x400...0x52F: .cyrillic
            case 0x590...0x5FF: .hebrew
            case 0x600...0x77F, 0xFB50...0xFDFF, 0xFE70...0xFEFF: .arabic
            case 0x900...0x97F: .devanagari
            case 0x980...0x9FF: .bengali
            case 0xA00...0xA7F: .gurmukhi
            case 0xA80...0xAFF: .gujarati
            case 0xB00...0xB7F: .oriya
            case 0xB80...0xBFF: .tamil
            case 0xC00...0xC7F: .telugu
            case 0xC80...0xCFF: .kannada
            case 0xD00...0xD7F: .malayalam
            case 0xE00...0xE7F: .thai
            case 0x3040...0x30FF: .kana
            case 0x3400...0x9FFF, 0xF900...0xFAFF: .han
            case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: .hangul
            default: .other
            }
        }

        static func of(_ language: String) -> Script {
            switch language {
            case "hi", "mr": .devanagari
            case "bn", "as": .bengali
            case "ru", "uk", "bg", "kk": .cyrillic
            case "ar", "ur", "fa": .arabic
            case "ja": .kana
            case "zh": .han
            default: SpokenLanguage.only.first { $0.value == language }?.key ?? .latin
            }
        }

        /// What macOS calls it when it writes one Indian script in another.
        var transform: String? {
            switch self {
            case .devanagari: "Devanagari"
            case .bengali: "Bengali"
            case .gurmukhi: "Gurmukhi"
            case .gujarati: "Gujarati"
            case .oriya: "Oriya"
            case .tamil: "Tamil"
            case .telugu: "Telugu"
            case .kannada: "Kannada"
            case .malayalam: "Malayalam"
            default: nil
            }
        }
    }

    /// The script the sentences are written in. Names in Latin letters are common in every language, so they need a clear majority. Nil without letters.
    static func script(of text: String) -> Script? {
        var counts: [Script: Int] = [:], all = 0
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            counts[Script(scalar), default: 0] += 1
            all += 1
        }
        guard all > 0 else { return nil }
        // Japanese uses both.
        if let kana = counts[.kana] { counts[.kana] = kana + (counts.removeValue(forKey: .han) ?? 0) }
        let latin = counts.removeValue(forKey: .latin) ?? 0
        guard let most = counts.max(by: { $0.value < $1.value }), Double(most.value) >= Double(most.value + latin) * 0.3 else { return .latin }
        return most.key
    }

    // MARK: Without a voice

    /// Languages whose words can be read with a Hindi voice when there is none for them. They share its sounds, and only the letters differ.
    public static func hasHindiSounds(_ language: String) -> Bool { ["gu", "mr", "pa"].contains(language) }

    /// The same words in the letters a voice for `language` knows.
    public static func written(_ text: String, for language: String) -> String {
        let own = Script.of(language)
        var text = text
        for script in Set(text.unicodeScalars.filter(\.properties.isAlphabetic).map { Script($0) }) where script != own {
            guard let from = script.transform else { continue }
            if let to = own.transform { text = text.applyingTransform(StringTransform("\(from)-\(to)"), reverse: false) ?? text }
        }
        guard own == .latin, text.unicodeScalars.contains(where: { $0.properties.isAlphabetic && Script($0) != .latin }) else { return text }
        return text.split(separator: " ", omittingEmptySubsequences: false).map { word in
            guard let script = Self.script(of: String(word)), script != .latin, var latin = String(word).applyingTransform(.toLatin, reverse: false) else { return String(word) }
            // An "a" that is written but not said, as in "tuma" for "tum".
            if [.devanagari, .gujarati, .gurmukhi].contains(script) { latin = latin.replacingOccurrences(of: "(?<=[^aeiouāīūēō\\W])a(?!\\w)", with: "", options: .regularExpression) }
            return latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
        }.joined(separator: " ")
    }

    // MARK: Settings

    /// For hearing a voice before relying on it.
    public static func sample(_ language: String) -> String { samples[language] ?? samples["es"]! }
    private static let samples = [
        "hi": "अरे वाह! आपका काम हो गया है। शुक्रवार सुबह दस बजे की टिकट मिल गई। क्या मैं होटल भी ढूँढूँ?",
        "gu": "અરે વાહ! તમારું કામ થઈ ગયું છે. શુક્રવારે સવારે દસ વાગ્યાની ટિકિટ મળી ગઈ. શું હું હોટલ પણ શોધું?",
        "mr": "अरे वा! तुमचं काम झालं आहे. शुक्रवारी सकाळी दहा वाजताचं तिकीट मिळालं. मी हॉटेल पण शोधू का?",
        "bn": "আরে বাহ! আপনার কাজ হয়ে গেছে। শুক্রবার সকাল দশটার টিকিট পাওয়া গেছে। আমি কি হোটেলও খুঁজব?",
        "ta": "அருமை! உங்கள் வேலை முடிந்துவிட்டது. வெள்ளிக்கிழமை காலை பத்து மணிக்கு டிக்கெட் கிடைத்துவிட்டது. ஹோட்டலும் தேடட்டுமா?",
        "te": "చాలా బాగుంది! మీ పని అయిపోయింది. శుక్రవారం ఉదయం పది గంటలకు టికెట్ దొరికింది. హోటల్ కూడా వెతకమంటారా?",
        "kn": "ಅದ್ಭುತ! ನಿಮ್ಮ ಕೆಲಸ ಮುಗಿದಿದೆ. ಶುಕ್ರವಾರ ಬೆಳಿಗ್ಗೆ ಹತ್ತು ಗಂಟೆಗೆ ಟಿಕೆಟ್ ಸಿಕ್ಕಿದೆ. ಹೋಟೆಲ್ ಕೂಡ ಹುಡುಕಲೇ?",
        "ml": "കൊള്ളാം! നിങ്ങളുടെ ജോലി കഴിഞ്ഞു. വെള്ളിയാഴ്ച രാവിലെ പത്ത് മണിക്ക് ടിക്കറ്റ് കിട്ടി. ഹോട്ടലും നോക്കട്ടെ?",
        "pa": "ਵਾਹ! ਤੁਹਾਡਾ ਕੰਮ ਹੋ ਗਿਆ ਹੈ। ਸ਼ੁੱਕਰਵਾਰ ਸਵੇਰੇ ਦਸ ਵਜੇ ਦੀ ਟਿਕਟ ਮਿਲ ਗਈ। ਕੀ ਮੈਂ ਹੋਟਲ ਵੀ ਲੱਭਾਂ?",
        "or": "ବାଃ! ଆପଣଙ୍କ କାମ ହୋଇଗଲା। ଶୁକ୍ରବାର ସକାଳ ଦଶଟାରେ ଟିକେଟ ମିଳିଗଲା। ମୁଁ ହୋଟେଲ ମଧ୍ୟ ଖୋଜିବି କି?",
        "as": "বাঃ! আপোনাৰ কাম হৈ গ'ল। শুকুৰবাৰে ৰাতিপুৱা দহ বজাৰ টিকট পোৱা গ'ল। মই হোটেলো বিচাৰিম নেকি?",
        "es": "¡Sí, lo encontré! El vuelo más barato a Lisboa sale el viernes por la mañana. ¿Quieres que lo reserve?",
        "fr": "Oui, je l'ai trouvé ! Le vol le moins cher pour Lisbonne part vendredi matin. Je le réserve ?",
        "de": "Ja, ich hab’s gefunden! Der günstigste Flug nach Lissabon geht am Freitagmorgen. Soll ich ihn buchen?",
        "it": "Sì, l'ho trovato! Il volo più economico per Lisbona parte venerdì mattina. Lo prenoto?",
        "pt": "Sim, encontrei! O voo mais barato para Lisboa sai na sexta-feira de manhã. Quer que eu reserve?",
        "ja": "見つかりました！リスボン行きの一番安い便は、金曜日の朝に出発します。予約しましょうか？",
        "ko": "찾았어요! 리스본으로 가는 가장 저렴한 항공편은 금요일 아침에 출발해요. 예약할까요?",
        "ar": "نعم، وجدتها! أرخص رحلة إلى لشبونة تغادر صباح يوم الجمعة. هل تريد أن أحجزها؟",
        "ru": "Да, нашёл! Самый дешёвый рейс в Лиссабон вылетает в пятницу утром. Забронировать?",
    ]
}

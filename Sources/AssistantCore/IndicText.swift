import Foundation

/// Prepares text for the voices of Indian languages. They read letters of their own script and nothing else, so numbers, signs and
/// English words are written out in it first.
public struct IndicText: Sendable {
    public let language: String
    /// English words, in small letters, and how they are written in this script. Single letters are their names.
    private let words: [String: String]
    /// Every character the voice knows.
    private let known: Set<Unicode.Scalar>

    public init(language: String, words: [String: String], known: Set<Unicode.Scalar>) {
        self.language = language
        self.words = words
        self.known = known
    }

    /// The voice's alphabet, from entries such as "c:ક". It has to be taken apart by code points: Swift sees ":" and a vowel sign after it as one
    /// character, and every vowel would be lost. Nil when an entry isn't understood, since a voice with letters missing speaks nonsense.
    public static func letters(in symbols: [String]) -> [Unicode.Scalar: Int64]? {
        var found: [Unicode.Scalar: Int64] = [:]
        // The first two stand for a gap and for anything unknown.
        for (number, symbol) in symbols.enumerated().dropFirst(2) {
            let parts = Array(symbol.unicodeScalars)
            guard parts.count == 3, parts[0] == "c", parts[1] == ":" else { return nil }
            found[parts[2]] = Int64(number)
        }
        return found.isEmpty ? nil : found
    }

    /// The same for a voice that lists a character, a space and its number on each line.
    public static func letters(inLines table: String) -> [Unicode.Scalar: Int64] {
        table.unicodeScalars.split(separator: "\n").reduce(into: [:]) { found, line in
            let parts = Array(line)
            if parts.count >= 3, parts[1] == " ", let number = Int64(String(String.UnicodeScalarView(parts[2...]))) { found[parts[0]] = number }
        }
    }

    /// Reads the voice's word list: English word, tab, the same in its script, tab, where it comes from.
    public static func words(in table: String) -> [String: String] {
        table.split(separator: "\n").reduce(into: [:]) { found, line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            if parts.count >= 2, !line.hasPrefix("#") { found[String(parts[0])] = String(parts[1]) }
        }
    }

    /// Sentences, ready to be read one by one.
    public func sentences(_ text: String) -> [SpokenSentence] {
        SpokenSentence.all(in: text).compactMap { sentence in
            let ready = readable(sentence.text)
            return ready.unicodeScalars.contains(where: \.properties.isAlphabetic) ? SpokenSentence(text: ready, mood: sentence.mood, pause: sentence.pause) : nil
        }
    }

    public func readable(_ text: String) -> String {
        var text = SpokenLanguage.written(text, for: language).precomposedStringWithCanonicalMapping
        // Joiners change how letters look, not how they sound.
        text.unicodeScalars.removeAll { (0x200B...0x200D).contains($0.value) || $0.value == 0xFEFF }
        text = String(text.map { character in character.isWholeNumber && !character.isASCII ? character.wholeNumberValue.map { Character("\($0 % 10)") } ?? character : character })
        text = Self.numbers(in: text, language)
        text = Self.swap(text, #"[A-Za-z]+(?:['’][A-Za-z]+)?"#) { word in " " + self.word(word) + " " }
        return fitted(text)
    }

    // MARK: Numbers

    /// Numbers, amounts and times in words, for voices that read everything else by themselves.
    public static func numbers(in text: String, _ language: String) -> String {
        let number = #"\d+(?:\.\d+)?"#, signs = Self.signs[language] ?? Self.signs["hi"]!
        var text = Self.swap(text, #"(?<=\d),(?=\d{2,3}(?!\d)|\d{2,3},)"#) { _ in "" }
        // The sign is written first and said last.
        text = Self.swap(text, "[₹$]\\s?\(number)") { "\($0.drop { !$0.isNumber }) \($0.hasPrefix("₹") ? signs.rupees : signs.dollars)" }
        text = Self.swap(text, "\(number)\\s?%") { "\($0.prefix { $0.isNumber || $0 == "." }) \(signs.percent)" }
        text = Self.swap(text, #"(?<!\d)(?:[01]?\d|2[0-3]):[0-5]\d(?!\d)"#) { time in
            let parts = time.split(separator: ":").compactMap { Int($0) }
            return parts[1] == 0 ? "\(parts[0])" : "\(parts[0]) \(parts[1])"
        }
        return Self.swap(text, number) { spelled($0, language) }
    }

    private static func spelled(_ digits: String, _ language: String) -> String {
        // Phone numbers and codes are read digit by digit.
        guard language != "as", !(digits.hasPrefix("0") && digits.count > 1 && !digits.hasPrefix("0.")), digits.prefix(while: \.isNumber).count < 8, let value = Decimal(string: digits, locale: Locale(identifier: "en_US")) else {
            return digits.compactMap { $0.wholeNumberValue.map { digit($0, language) } }.joined(separator: " ")
        }
        return spell(value, language) ?? digits
    }

    private static func digit(_ value: Int, _ language: String) -> String { language == "as" ? assamese[value] : spell(Decimal(value), language) ?? "" }

    private static func spell(_ value: Decimal, _ language: String) -> String? {
        let format = NumberFormatter()
        format.locale = Locale(identifier: language + "_IN")
        format.numberStyle = .spellOut
        return format.string(from: value as NSDecimalNumber)
    }

    /// macOS has no number words for Assamese.
    private static let assamese = ["শূন্য", "এক", "দুই", "তিনি", "চাৰি", "পাঁচ", "ছয়", "সাত", "আঠ", "ন"]

    private static let signs: [String: (rupees: String, dollars: String, percent: String)] = [
        "hi": ("रुपये", "डॉलर", "प्रतिशत"), "gu": ("રૂપિયા", "ડોલર", "ટકા"), "mr": ("रुपये", "डॉलर", "टक्के"), "bn": ("টাকা", "ডলার", "শতাংশ"),
        "ta": ("ரூபாய்", "டாலர்", "சதவீதம்"), "te": ("రూపాయలు", "డాలర్లు", "శాతం"), "kn": ("ರೂಪಾಯಿ", "ಡಾಲರ್", "ಪ್ರತಿಶತ"), "ml": ("രൂപ", "ഡോളർ", "ശതമാനം"),
        "pa": ("ਰੁਪਏ", "ਡਾਲਰ", "ਪ੍ਰਤੀਸ਼ਤ"), "or": ("ଟଙ୍କା", "ଡଲାର", "ପ୍ରତିଶତ"), "as": ("টকা", "ডলাৰ", "শতাংশ"),
    ]

    // MARK: English words

    private func word(_ word: String) -> String {
        let small = word.lowercased().filter { $0 != "'" && $0 != "’" }
        if let found = words[small] { return found }
        // "YouTubeMusic" is two words, and "NDTV" four letters.
        let parts = Self.swap(word, "(?<=[a-z])(?=[A-Z])") { _ in " " }.split(separator: " ").map(String.init)
        if parts.count > 1 { return parts.map(self.word).joined(separator: " ") }
        if word.count <= 5, word.allSatisfy(\.isUppercase) { return small.compactMap { words[String($0)] }.joined(separator: " ") }
        return bySound(small)
    }

    /// A name that isn't on the list, letter by letter, with the spellings that would mislead put right.
    private func bySound(_ word: String) -> String {
        var sound = word
        for (written, said) in [("([b-df-hj-np-tv-z])\\1", "$1"), ("tch|ch", "ç"), ("ck|q|c(?![eiy])", "k"), ("c", "s"), ("ç", "c"), ("sh", "ś"), ("ph|f", "ph"), ("w", "v"), ("x", "ks"), ("z", "j"),
                                ("ee|ea", "ī"), ("oo|ou", "ū"), ("(?<=[^aeiouīū])e$", ""), ("y$", "ī")] {
            sound = sound.replacingOccurrences(of: written, with: said, options: .regularExpression)
        }
        guard let script = SpokenLanguage.Script.of(language).transform, let latin = sound.applyingTransform(StringTransform("Latin-\(script)"), reverse: false) else { return "" }
        // The mark for "no vowel" isn't written at the end of a word.
        return Self.virama.contains(latin.unicodeScalars.last?.value ?? 0) && !["ta", "te", "kn", "ml"].contains(language) ? String(String.UnicodeScalarView(latin.unicodeScalars.dropLast())) : latin
    }

    private static let virama: Set<UInt32> = [0x94D, 0x9CD, 0xA4D, 0xACD, 0xB4D]

    // MARK: Characters

    private func fitted(_ text: String) -> String {
        var ready = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if known.contains(scalar) { ready.append(scalar) }
            else if let other = Self.alike[scalar], known.contains(other) { ready.append(other) }
            else { ready.append(" ") }
        }
        return String(ready).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+([,.!?;:।])"#, with: "$1", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    private static let alike: [Unicode.Scalar: Unicode.Scalar] = ["।": ".", "॥": ".", "…": ".", ".": "।", ";": ",", "–": ",", "—": ",", "(": ",", ")": ",", "“": "\"", "”": "\"", "’": "'", "‘": "'"]

    private static func swap(_ text: String, _ pattern: String, _ new: (String) -> String) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return text }
        var result = "", end = text.startIndex
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            result += text[end..<range.lowerBound] + new(String(text[range]))
            end = range.upperBound
        }
        return result + text[end...]
    }
}

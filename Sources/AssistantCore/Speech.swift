import Foundation

/// Decides when someone is speaking from how likely each moment is to be speech, which tells a voice from a fan or typing.
public struct SpeechGate: Sendable {
    public private(set) var isOpen = false
    /// How long it has been quiet while a phrase is open, in seconds.
    public private(set) var quietFor = 0.0
    private let pause: Double
    private var spoken = 0.0
    private var openFor = 0.0

    /// The recogniser reads at most this much in one piece.
    static let longest = 30.0

    public init(pause: Double = 0.28) { self.pause = pause }

    public static func isSpeech(_ probability: Double) -> Bool { probability >= 0.5 }

    public mutating func hear(probability: Double, seconds: Double) -> VoiceGate.Event? {
        guard isOpen else {
            spoken = Self.isSpeech(probability) ? spoken + seconds : 0
            guard spoken >= 0.06 else { return nil }
            isOpen = true
            quietFor = 0
            openFor = 0
            return .began
        }
        openFor += seconds
        // Voices dip within words, so it takes less to stay open than to open.
        quietFor = probability < 0.35 ? quietFor + seconds : 0
        guard quietFor >= pause || openFor >= Self.longest else { return nil }
        isOpen = false
        spoken = 0
        return .ended
    }
}

/// Takes out what people say while thinking: "umm", "hmm" and words said twice. Corrections such as "no, wait" stay.
public enum SpokenTidy {
    private static let sounds: Set<String> = ["um", "umm", "ummm", "uh", "uhh", "uhhh", "uhm", "erm", "ehm", "hm", "hmm", "hmmm", "mm", "mmm", "mmmm", "mhm", "mmhmm"]
    /// These are also words, so they only count when set apart by a comma or a full stop.
    private static let doubtful: Set<String> = ["hum", "ah", "ahh", "eh", "er"]
    /// Said twice, these are always a stumble.
    private static let small: Set<String> = ["the", "a", "an", "to", "and", "of", "my", "i", "for", "with"]
    private static let numbers: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "twenty", "thirty", "forty", "fifty",
        "sixty", "seventy", "eighty", "ninety", "hundred", "thousand",
    ]

    public static func tidy(_ text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var kept: [String] = []
        for word in words {
            let plain = core(word), last = kept.last.map(core) ?? ""
            let isMeasure = plain == "mm" && last.last?.isNumber == true
            if (sounds.contains(plain) && !isMeasure) || (doubtful.contains(plain) && ending(word) != "") {
                // The sentence still ends where it ended.
                if let end = ending(word).last, end != ",", let previous = kept.popLast() { kept.append(bare(previous) + String(end)) }
                continue
            }
            if let previous = kept.last, !plain.isEmpty, plain == last, small.contains(plain) || (isRepeatable(plain) && (previous.hasSuffix(",") || (previous.hasSuffix(".") && word.first?.isLowercase == true))) {
                kept[kept.count - 1] = bare(previous) + ending(word)
                continue
            }
            // Taking a sound out can leave "and, check".
            if let previous = kept.last, previous.hasSuffix(","), small.contains(last) { kept[kept.count - 1] = bare(previous) }
            kept.append(word)
        }
        let result = kept.joined(separator: " ")
        return words.first?.first?.isUppercase == true ? result.prefix(1).uppercased() + result.dropFirst() : result
    }

    /// "Play it on YouTube and then stop" asks for nothing after playing. A model may take that "stop" for the whole request.
    public static func withoutEnding(_ text: String) -> String {
        guard !wantsExactWords(text), let end = text.firstMatch(of: /[\s,.]+(?:and then|then|and)[\s,]+stop(?:\s+(?:there|here|after that))?[\s.!]*$/.ignoresCase()) else { return text }
        let rest = String(text[..<end.range.lowerBound])
        return rest.split(separator: " ").count >= 2 ? rest : text
    }

    /// Those last words on their own, said after a pause.
    static func isEnding(_ plain: String) -> Bool { ["and then stop", "then stop", "and stop", "and then stop there", "then stop there", "and then you can stop", "then you can stop"].contains(plain) }

    /// Requests to type something are read word for word.
    public static func wantsExactWords(_ text: String) -> Bool {
        let text = text.lowercased()
        return text.hasPrefix("type ") || text.hasPrefix("dictate ") || ["and type ", "then type ", "word for word", "exactly as i say"].contains { text.contains($0) }
    }

    private static func core(_ word: String) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" } }
    private static func ending(_ word: String) -> String { String(word.reversed().prefix { ",.!?…".contains($0) }.reversed()) }
    private static func bare(_ word: String) -> String { String(word.dropLast(ending(word).count)) }
    /// "Twenty, twenty" and "B, B" are meant.
    private static func isRepeatable(_ word: String) -> Bool { word.count > 1 && !numbers.contains(word) && !word.contains(where: \.isNumber) }
}

/// Puts names from another language into an English sentence. The same speech is read twice, and the reading made for the
/// other language is used only where the English one wrote something that isn't English.
public enum MixedSpeech {
    /// Words only in `english` or `other` that stand in the same place.
    struct Difference: Equatable { var english: Range<Int>; var other: Range<Int> }

    /// `isKnown` tells whether a word, in small letters, is English or the name of an app or a site.
    public static func mix(_ english: String, _ other: String, isKnown: (String) -> Bool) -> String {
        let mine = english.split(separator: " ").map(String.init), theirs = other.split(separator: " ").map(String.init)
        let strange = theirs.filter { !isKnown(core($0)) }.count
        // Mostly another language: then it was spoken in that language. The English reading may still be all English words, since a recogniser that knows
        // nothing else writes "Arch cone sardine hey" for "aaj kaun sa din hai". The other one knows English too, and wouldn't write English like that.
        if strange * 2 > theirs.count, theirs.count > 2 || (theirs.count > 1 && mine.contains { !isKnown(core($0)) }) { return theirs.joined(separator: " ") }
        var result: [String] = [], next = 0
        for part in differences(mine.map(core), theirs.map(core)) {
            let heard = mine[part.english].map(core).filter { !$0.isEmpty }, instead = theirs[part.other].map(core).filter { !$0.isEmpty }
            // Fewer words would mean one was swallowed, such as "Open" in "OpenWop".
            // Letters said one by one, such as "REA" or "API", were heard as letters. In another language they become nonsense words.
            guard !mine[part.english].contains(where: isSpelledOut) else { continue }
            guard !instead.isEmpty, instead.count >= heard.count, heard.contains(where: { !isKnown($0) }),
                  // Plain English in the other reading is a mishearing too, unless it is the same letters: "Tumhiho", "tum hi ho".
                  instead.contains(where: { !isKnown($0) }) || heard.joined() == instead.joined() else { continue }
            result += mine[next..<part.english.lowerBound]
            var words = theirs[part.other].map { $0.trimmingCharacters(in: .punctuationCharacters) }
            words[words.count - 1] += String(mine[part.english.upperBound - 1].reversed().prefix { ",.?!".contains($0) }.reversed())
            result += words
            next = part.english.upperBound
        }
        return (result + mine[next...]).joined(separator: " ")
    }

    /// False when much of it is in no English dictionary: another language, written down in Latin letters or its own.
    public static func isEnglish(_ text: String, isKnown: (String) -> Bool) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace).map { core(String($0)) }.filter { !$0.isEmpty }
        return words.count { !isKnown($0) } * 5 < max(words.count, 1) * 2
    }

    private static func core(_ word: String) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }

    private static func isSpelledOut(_ word: String) -> Bool {
        let letters = word.filter(\.isLetter)
        return (2...5).contains(letters.count) && letters.allSatisfy(\.isUppercase)
    }

    /// The places where both have words, and the words differ.
    static func differences(_ a: [String], _ b: [String]) -> [Difference] {
        // The longest run of words both have in common, in order.
        var common = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in a.indices.reversed() { for j in b.indices.reversed() { common[i][j] = a[i] == b[j] ? common[i + 1][j + 1] + 1 : max(common[i + 1][j], common[i][j + 1]) } }
        var found: [Difference] = [], i = 0, j = 0, startA = 0, startB = 0
        func close() { if startA < i, startB < j { found.append(Difference(english: startA..<i, other: startB..<j)) } }
        while i < a.count, j < b.count {
            if a[i] == b[j] {
                close()
                i += 1; j += 1
                startA = i; startB = j
            } else if common[i + 1][j] >= common[i][j + 1] { i += 1 } else { j += 1 }
        }
        i = a.count; j = b.count
        close()
        return found
    }
}

/// A recognition model that can be downloaded.
public struct SpeechModel: Sendable, Equatable {
    /// The owner and name of the place it comes from on Hugging Face.
    public let source: String
    public let revision: String
    public let file: String
    public let bytes: Int64
    public let sha256: String

    public init(source: String, revision: String, file: String, bytes: Int64, sha256: String) {
        self.source = source
        self.revision = revision
        self.file = file
        self.bytes = bytes
        self.sha256 = sha256
    }

    public var address: URL { URL(string: "https://huggingface.co/\(source)/resolve/\(revision)/\(file)")! }

    private static let cohere = "handy-computer/cohere-transcribe-2.0-gguf", cohereRevision = "c5ee570b152bafdede71a08da15a10526d889209"
    public static let full = SpeechModel(source: cohere, revision: cohereRevision, file: "cohere-transcribe-2.0-Q8_0.gguf",
                                         bytes: 2_352_361_856, sha256: "5541edf296d1c2eac72aa299d653ad750dc1161c8986e1a3df560c3f1507d9ca")
    public static let small = SpeechModel(source: cohere, revision: cohereRevision, file: "cohere-transcribe-2.0-Q4_K_M.gguf",
                                          bytes: 1_404_711_296, sha256: "27ce7f9d9a69bf00353e8d69a17a4a79f070fad993a3e836ab76514589da8890")
    public static let nano = SpeechModel(source: "handy-computer/cohere-transcribe-2.0-nano-gguf", revision: "e964315c3683c5c767418452ccce0819f455ac11",
                                         file: "cohere-transcribe-2.0-nano-Q8_0.gguf", bytes: 527_797_280, sha256: "2afb16bce03e75f2c25aefc3dbc0eaba8734a98a6ddb3bba50147d6b6fcbcd89")

    /// The sizes that suit this Mac, the better one first. The larger needs over 2 GB while listening, too much for a Mac with 8 GB.
    public static func fitting(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> [SpeechModel] { memory >= 16 << 30 ? [full, small] : [small] }

    public static func knows(_ locale: Locale) -> Bool { locale.language.languageCode?.identifier == "en" }

    /// The second language to listen for when the user hasn't chosen one. In India, English is full of names from other languages.
    public static func usualSecond(region: String? = Locale.current.region?.identifier, languages: [String] = Locale.preferredLanguages) -> String {
        region == "IN" || languages.contains { ["hi", "gu"].contains($0.prefix(2)) } ? "hi_IN" : ""
    }
}

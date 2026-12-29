import Foundation

/// A piece of a reply that is spoken in one breath.
public struct SpokenPhrase: Sendable, Equatable {
    public var text: String
    /// Seconds of quiet before it.
    public var pause: Double

    public init(_ text: String, pause: Double = 0) {
        self.text = text
        self.pause = pause
    }
}

/// Cuts a reply into phrases where a person would pause. The text may come in pieces of any size, and the result is the same.
public struct ReplyPhrases: Sendable {
    private var rest: [Character] = []
    private var isInCode = false
    private var isLineStart = true
    /// The quiet owed before the next phrase.
    private var pause = 0.0
    private var hasSpoken = false

    /// Longer sentences are cut where they have a comma, since the voice loses its breath.
    static let longest = 220
    private static let shortened: Set<String> = ["mr", "mrs", "ms", "dr", "prof", "st", "vs", "no", "fig", "approx", "e.g", "i.e", "etc", "jr", "sr", "inc", "ltd", "a.m", "p.m", "u.s", "u.k"]

    public init() {}

    public static func of(_ text: String) -> [SpokenPhrase] {
        var phrases = ReplyPhrases()
        return phrases.feed(text) + phrases.finish()
    }

    /// Sentences that belong together, in one go. The voice then finds its own rhythm and melody across them; one by one, each starts
    /// afresh and every pause is the same length.
    public static func flowing(_ text: String) -> [SpokenPhrase] {
        of(text).reduce(into: []) { found, next in
            guard let last = found.last, next.pause < 0.5, last.text.count + next.text.count < together else { return found.append(next) }
            // A heading or a point of a list has no mark at its end, and would run into the next one.
            let end = last.text.last.map { ".!?…,;:—\"”’')".contains($0) } ?? true
            found[found.count - 1].text += (end ? " " : ". ") + next.text
        }
    }

    /// The model reads at most 50 of its tokens in one go, which is a little more than this many characters.
    static let together = 180

    public mutating func feed(_ text: String) -> [SpokenPhrase] {
        // "\r\n" is one character in Swift.
        rest += text.map { $0 == "\r\n" ? "\n" : $0 }
        return take(isOver: false)
    }

    public mutating func finish() -> [SpokenPhrase] {
        defer { self = ReplyPhrases() }
        return take(isOver: true)
    }

    private mutating func take(isOver: Bool) -> [SpokenPhrase] {
        var found: [SpokenPhrase] = []
        while !rest.isEmpty {
            if isLineStart {
                let line = rest.prefix { $0 != "\n" }, isWhole = line.count < rest.count || isOver
                let start = line.drop { $0 == " " || $0 == "\t" }
                let isFence = start.starts(with: "```") || start.starts(with: "~~~")
                if isInCode || isFence {
                    guard isWhole else { return found }
                    if isFence {
                        if !isInCode { add("There’s some code here.", &found, then: 0.4) }
                        isInCode.toggle()
                    }
                    rest.removeFirst(min(line.count + 1, rest.count))
                    continue
                }
                // It may still become a fence.
                if !isWhole, start.count < 3, start.allSatisfy({ $0 == "`" || $0 == "~" }) { return found }
                if line.isEmpty || (isWhole && start.isEmpty) {
                    rest.removeFirst(min(line.count + 1, rest.count))
                    if hasSpoken { pause = max(pause, 0.55) }
                    continue
                }
            }
            guard let cut = nextCut(isOver: isOver) else { return found }
            let piece = String(rest[..<cut.end])
            rest.removeFirst(cut.end)
            isLineStart = cut.endsLine
            add(SpokenText.plain(piece), &found, then: cut.pause)
        }
        return found
    }

    private mutating func add(_ text: String, _ found: inout [SpokenPhrase], then next: Double) {
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        found.append(SpokenPhrase(text, pause: hasSpoken ? pause : 0))
        hasSpoken = true
        pause = next
    }

    private func nextCut(isOver: Bool) -> (end: Int, pause: Double, endsLine: Bool)? {
        var open = 0, isQuoted = false, comma: Int?, space: Int?
        for (index, character) in rest.enumerated() {
            if character == "\n" { return (index + 1, 0.35, true) }
            // Links and names in backquotes stay in one piece, so their marks can be taken off.
            if character == "`" { isQuoted.toggle() }
            if character == "[" || character == "(" { open += 1 }
            if character == "]" || character == ")" { open = max(0, open - 1) }
            let next = index + 1 < rest.count ? rest[index + 1] : nil
            if character == " " { space = index + 1 }
            if ",;:—".contains(character), next == " ", index >= 60 { comma = index + 1 }
            if index >= Self.longest, let end = comma ?? space { return (end, comma == nil ? 0 : 0.12, false) }
            guard !isQuoted, open == 0 || ")]".contains(character) else { continue }
            if "。！？।".contains(character) { return (index + 1, 0.32, false) }
            guard ".!?…".contains(character) || "\"”’')*_".contains(character) && endsSentence(before: index) else { continue }
            // Without what follows it can't be told from "3.5" or "...".
            guard let next else { continue }
            guard next == " ", !isShortened(at: index) else { continue }
            let mark = rest[...index].last { ".!?…".contains($0) }
            return (index + 1, mark == "?" ? 0.38 : mark == "…" ? 0.45 : 0.32, false)
        }
        return isOver ? (rest.count, 0, true) : nil
    }

    /// Whether a closing quote or bracket comes right after the end of a sentence.
    private func endsSentence(before index: Int) -> Bool {
        rest[..<index].last { !"\"”’')*_".contains($0) }.map { ".!?…".contains($0) } ?? false
    }

    private func isShortened(at index: Int) -> Bool {
        guard rest[index] == "." else { return false }
        let word = String(rest[..<index].reversed().prefix { !$0.isWhitespace && $0 != "(" }.reversed())
        // "1. Open Mail" and an initial, as in "J. Smith".
        if word.count == 1, word != "I", word.first!.isUppercase { return true }
        if !word.isEmpty, word.allSatisfy(\.isNumber), rest[..<(index - word.count)].allSatisfy(\.isWhitespace), isLineStart { return true }
        return Self.shortened.contains(word.lowercased())
    }
}

/// Turns written text into what a person would say: no markup, and addresses by their name.
public enum SpokenText {
    public static func plain(_ text: String) -> String {
        var text = text
        func swap(_ pattern: String, _ new: String) { text = text.replacingOccurrences(of: pattern, with: new, options: .regularExpression) }
        swap(#"!?\[([^\]]*)\]\([^)]*\)"#, "$1")
        swap(#"</?[A-Za-z][^<>]*>"#, " ")
        swap(#"(?m)^\s*(#{1,6}\s+|>\s?|[-*+•]\s+(\[[ xX]\]\s*)?|\d{1,2}[.)]\s+)"#, "")
        swap(#"(?m)^\s*\|?(\s*:?-{3,}:?\s*\|?)+\s*$"#, "")
        swap(#"^\s*\||\|\s*$"#, "")
        swap(#"\s*\|\s*"#, ", ")
        swap(#"(\*\*|__|~~|`)"#, "")
        swap(#"(?<![\w*])\*(?=\S)|(?<=\S)\*(?![\w*])"#, "")
        swap(#"(?<!\w)_(?=\w)|(?<=\w)_(?!\w)"#, "")
        // An address by its site only: nobody wants the rest read out.
        swap(#"\bhttps?://(?:www\.)?([^\s/?#:)]+)(?:[:/?#][^\s)]*[^\s).,;:!?]|/)?"#, "$1")
        swap(#"(?<![\w.])(?:~|\.{1,2})?(?:/[\w.@+-]+)+/([\w@+-]+(?:\.\w+)*)"#, "$1")
        swap(#"(?<=[A-Za-z0-9])_(?=[A-Za-z0-9])"#, " ")
        swap(#"\be\.g\.,?"#, "for example,")
        swap(#"\bi\.e\.,?"#, "that is,")
        // Times. The voice reads "9:40" as two unrelated numbers.
        swap(#"\b(\d{1,2}):00(?=\s?[AaPp]\.?[Mm]\b)"#, "$1")
        swap(#"\b(1?\d|2[0-3]):00\b(?!:)"#, "$1 o'clock")
        swap(#"\b([01]?\d|2[0-3]):0([1-9])\b(?!:)"#, "$1 oh $2")
        swap(#"\b([01]?\d|2[0-3]):([1-5]\d)\b(?!:)"#, "$1 $2")
        text = String(String.UnicodeScalarView(text.unicodeScalars.filter { !isPicture($0) }))
        swap(#"\s+"#, " ")
        swap(#"\s+([,.!?;:])"#, "$1")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isPicture(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isEmojiPresentation || scalar.value == 0xFE0F || (0x1F000...0x1FAFF).contains(scalar.value)
    }

    /// Whether the English voices can read it.
    public static func isLatin(_ text: String) -> Bool { text.unicodeScalars.allSatisfy { !$0.properties.isAlphabetic || $0.value < 0x250 } }
}

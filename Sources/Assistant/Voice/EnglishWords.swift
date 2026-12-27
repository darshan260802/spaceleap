import AppKit

/// The Mac's own English dictionary.
@MainActor enum EnglishWords {
    static func contains(_ word: String) -> Bool {
        if word.contains(where: \.isNumber) { return true }
        return NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }
}

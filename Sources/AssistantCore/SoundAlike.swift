import Foundation

/// Recognisers write names they don't know as ordinary words that sound the same: "get up" for GitHub, "for sale" for Vercel.
/// Where a request must name an app or a site, the words are compared by sound with the names that exist.
public enum SoundAlike {
    /// Sites people ask for by name. Installed apps are added to these.
    public static let sites = [
        "GitHub", "GitLab", "Bitbucket", "YouTube", "Google", "Gmail", "Google Maps", "Google Drive", "Google Docs", "Google Sheets", "Google Calendar", "Google Meet", "Wikipedia", "Reddit", "Netflix", "LinkedIn", "Instagram",
        "Facebook", "Twitter", "WhatsApp", "Telegram", "Discord", "Pinterest", "Quora", "Medium", "Substack", "Amazon", "Flipkart", "Myntra", "Swiggy", "Zomato", "Zepto", "Blinkit", "Hotstar", "Spotify", "Twitch", "Zerodha",
        "Groww", "Paytm", "PhonePe", "MakeMyTrip", "Airbnb", "Booking.com", "Stack Overflow", "Vercel", "Netlify", "Cloudflare", "Supabase", "Firebase", "Heroku", "DigitalOcean", "Hugging Face", "Kaggle", "LeetCode", "HackerRank",
        "Hacker News", "Product Hunt", "ChatGPT", "Claude", "Gemini", "Perplexity", "OpenAI", "Anthropic", "OpenRouter", "Figma", "Canva", "Notion", "Trello", "Jira", "Confluence", "Asana", "ClickUp", "Airtable", "Miro",
        "Dribbble", "Behance", "Dropbox", "OneDrive", "Outlook", "Microsoft Teams", "Coursera", "Udemy", "Khan Academy", "Duolingo", "PayPal", "Stripe", "Razorpay", "Shopify", "WordPress", "Postman", "Docker Hub",
    ]

    private static let openers = ["open up the ", "open up ", "open the ", "open ", "go to the ", "go to ", "launch ", "switch to ", "take me to ", "visit "]

    /// The request with a misheard name put right, or nil when nothing needs it or it isn't clear enough.
    public static func corrected(_ request: String, names: [String]) -> String? {
        let text = Instant.normal(request)
        for opener in openers where text.hasPrefix(opener) {
            let rest = String(text.dropFirst(opener.count)), end = [" and ", " then ", " for ", " in ", " on "].compactMap { rest.range(of: $0)?.lowerBound }.min() ?? rest.endIndex
            // "For" may also be a part of the name as it was heard.
            for cut in [rest.endIndex, end] { if let name = name(for: String(rest[..<cut]), among: names) { return opener + name + rest[cut...] } }
            return nil
        }
        if text.hasPrefix("search "), !text.hasPrefix("search for "), let split = text.range(of: " for ") {
            let words = String(text[text.index(text.startIndex, offsetBy: 7)..<split.lowerBound])
            return name(for: words, among: names).map { "search " + $0 + text[split.lowerBound...] }
        }
        if let split = text.range(of: " on ", options: .backwards), let name = name(for: String(text[split.upperBound...]), among: names) { return text[..<split.upperBound] + name }
        return nil
    }

    static func name(for words: String, among names: [String]) -> String? {
        func isName(_ words: String) -> Bool { names.contains { letters($0) == letters(words) } }
        guard !isName(words) else { return nil }
        var words = words
        for ending in [" website", " site", " app", ".com"] where words.hasSuffix(ending) { words.removeLast(ending.count) }
        guard !words.isEmpty, words.split(separator: " ").count <= 4 else { return nil }
        // "Contact us" was heard well. It only looks like the app Contacts.
        guard !isName(words), let first = words.split(separator: " ").first, first.count < 5 || first.count == words.count || !names.contains(where: { letters($0).hasPrefix(first) }) else { return nil }
        let heard = sounds(words), ranked = Set(names).map { ($0, likeness(heard, sounds($0))) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        guard let best = ranked.first, best.1 >= 0.79 else { return nil }
        if let second = ranked.dropFirst().first(where: { letters($0.0) != letters(best.0) }), best.1 - second.1 < 0.06 { return nil }
        return best.0
    }

    private static func letters(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    // MARK: Sounds

    /// One letter per sound. All vowels become "a": accents differ most in those.
    static func sounds(_ text: String) -> [Character] {
        var text = text.lowercased()
        for (digit, word) in zip("0123456789", ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]) { text = text.replacingOccurrences(of: String(digit), with: word) }
        text = text.filter { $0.isLetter }
        for (written, spoken) in [("tch", "C"), ("sch", "sk"), ("ch", "C"), ("sh", "S"), ("tion", "San"), ("ph", "f"), ("gh", "g"), ("th", "t"), ("wh", "w"), ("ck", "k"), ("dg", "j"), ("x", "ks"), ("q", "k"), ("ce", "sa"), ("ci", "sa"), ("cy", "sa"), ("c", "k"), ("w", "v"), ("z", "s")] {
            text = text.replacingOccurrences(of: written, with: spoken)
        }
        var result: [Character] = []
        for letter in text {
            let sound: Character = "aeiouy".contains(letter) ? "a" : letter
            if sound != "h", result.last != sound { result.append(sound) }
        }
        return result
    }

    private static let close: [(Set<Character>, Double)] = [
        (["p", "b"], 0.25), (["t", "d"], 0.25), (["k", "g"], 0.25), (["f", "v"], 0.25), (["s", "S"], 0.25), (["S", "C"], 0.25), (["j", "C"], 0.35), (["j", "g"], 0.4), (["m", "n"], 0.4),
        (["l", "r"], 0.5), (["m", "b"], 0.5), (["b", "v"], 0.4), (["p", "f"], 0.4), (["j", "s"], 0.5),
    ]

    /// 1 for the same sounds. Each different consonant counts against the length of the name, a vowel hardly.
    static func likeness(_ a: [Character], _ b: [Character]) -> Double {
        let size = max(a.count { $0 != "a" }, b.count { $0 != "a" })
        // Short names are too easily like something else.
        guard size >= 3, !a.isEmpty, !b.isEmpty else { return 0 }
        func alone(_ sound: Character) -> Double { sound == "a" ? 0.12 : sound == "r" ? 0.8 : 0.85 }
        var row = b.reduce(into: [0.0]) { $0.append($0.last! + alone($1)) }
        for one in a {
            var next = [row[0] + alone(one)]
            for (index, other) in b.enumerated() {
                let swap = one == other ? 0 : one == "a" || other == "a" ? 1 : close.first { $0.0 == [one, other] }?.1 ?? 1
                next.append(min(row[index] + swap, row[index + 1] + alone(one), next[index] + alone(other)))
            }
            row = next
        }
        // The first sound is the one heard best.
        let start = a[0] == b[0] ? 0 : close.contains { $0.0 == [a[0], b[0]] } ? 0 : 0.5
        return max(0, 1 - (row[b.count] + start) / Double(size))
    }
}

import Foundation

/// Requests about well-known sites, which need no model and no learning.
public enum Web {
    private struct Known { let name: String; let home: String; let search: String? }

    private static let sites: [String: Known] = [
        "youtube": Known(name: "YouTube", home: "https://www.youtube.com/", search: "https://www.youtube.com/results?search_query="),
        "google": Known(name: "Google", home: "https://www.google.com/", search: "https://www.google.com/search?q="),
        "github": Known(name: "GitHub", home: "https://github.com/", search: "https://github.com/search?q="),
        "wikipedia": Known(name: "Wikipedia", home: "https://en.wikipedia.org/", search: "https://en.wikipedia.org/w/index.php?search="),
        "reddit": Known(name: "Reddit", home: "https://www.reddit.com/", search: "https://www.reddit.com/search/?q="),
        "google maps": Known(name: "Google Maps", home: "https://www.google.com/maps", search: "https://www.google.com/maps/search/?api=1&query="),
        "gmail": Known(name: "Gmail", home: "https://mail.google.com/", search: nil),
        "netflix": Known(name: "Netflix", home: "https://www.netflix.com/", search: "https://www.netflix.com/search?q="),
        "linkedin": Known(name: "LinkedIn", home: "https://www.linkedin.com/", search: nil),
        "instagram": Known(name: "Instagram", home: "https://www.instagram.com/", search: nil),
        "whatsapp web": Known(name: "WhatsApp", home: "https://web.whatsapp.com/", search: nil),
        "flipkart": Known(name: "Flipkart", home: "https://www.flipkart.com/", search: "https://www.flipkart.com/search?q="),
    ]
    /// Whether an address looks made up from the user's words: "go to models" is about the page in front, not models.com.
    static func isGuess(_ address: String, for request: String, on page: URL?) -> Bool {
        guard let page, let url = URL(string: address), let site = Site.name(url), site != Site.name(page), url.path().count <= 1, url.query() == nil else { return false }
        let words = Instant.normal(request)
        if words.contains(".") || words.contains("website") || words.contains(" site") { return false }
        if sites.values.contains(where: { URL(string: $0.home).flatMap(Site.name) == site }) { return false }
        // Part of the same company's address is a real place, such as console.aws.amazon.com from aws.amazon.com.
        let family = Site.name(page)?.split(separator: ".").suffix(2).joined(separator: ".") ?? ""
        return !site.hasSuffix(family)
    }

    /// Shops with one address per country are searched only when already open, so the country is never guessed.
    private static let amazon = ["amazon.in", "amazon.com", "amazon.co.uk", "amazon.de", "amazon.ca", "amazon.com.au"]

    private static let leads = ["search for ", "search of ", "search ", "look up ", "look for "]
    private static let openers = ["open the ", "open up ", "open ", "go to ", "launch ", "take me to "]

    public static func plans(for request: String) -> [LocalPlan] {
        var text = Instant.normal(request)
        for opener in openers where text.hasPrefix(opener) {
            var name = String(text.dropFirst(opener.count))
            for ending in [" website", " site", ".com"] where name.hasSuffix(ending) { name.removeLast(ending.count) }
            guard let site = sites[name] else { return [] }
            return [LocalPlan(steps: [Step("url \(Instant.quoted(site.home))")], summary: "\(site.name) is open")]
        }
        if text.hasPrefix("google "), !text.hasPrefix("google maps") { text = "search google for " + text.dropFirst(7) }
        guard let lead = leads.first(where: text.hasPrefix) else { return [] }
        let rest = String(text.dropFirst(lead.count))

        // "search youtube for cats" and "search for cats on youtube" name the site themselves.
        for (key, site) in sites.sorted(by: { $0.key.count > $1.key.count }) {
            for name in [key, "\(key).com"] {
                if rest.hasPrefix("\(name) for "), let plan = plan(site, String(rest.dropFirst(name.count + 5))) { return [plan] }
                for joint in [" on ", " in "] where rest.hasSuffix(joint + name) {
                    if let plan = plan(site, String(rest.dropLast(joint.count + name.count))) { return [plan] }
                }
            }
        }
        // Otherwise it means the site in front, whichever of these that is.
        var plans = sites.values.compactMap { site -> LocalPlan? in
            guard var plan = plan(site, rest), site.name != "Google Maps" else { return nil }
            plan.startSite = URL(string: site.home).flatMap(Site.name)
            return plan
        }
        plans += amazon.compactMap { host in
            guard var plan = plan(Known(name: "Amazon", home: "", search: "https://www.\(host)/s?k="), rest) else { return nil }
            plan.startSite = host
            return plan
        }
        return plans
    }

    private static func plan(_ site: Known, _ words: String) -> LocalPlan? {
        guard let search = site.search else { return nil }
        var words = words
        for start in ["the ", "some ", "a "] where words.hasPrefix(start) { words.removeFirst(start.count) }
        let parts = words.split(separator: " ")
        // A second instruction would otherwise be searched for as if it were part of the first.
        let verbs: Set<String> = ["play", "open", "click", "send", "show", "tell", "find", "select", "download", "copy", "sort", "filter", "add", "buy", "close", "scroll", "then"]
        guard !parts.isEmpty, parts.count <= 12, !zip(parts, parts.dropFirst()).contains(where: { ["and", "then"].contains($0) && verbs.contains(String($1)) }) else { return nil }
        var plan = LocalPlan(steps: [Step("url \(Instant.quoted(search + encoded(words)))")], summary: "Searched \(site.name) for \(words)")
        plan.isOpenEnded = true
        plan.isEasyToRedo = true
        return plan
    }

    static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? ""
    }
}

/// "Play the third one": picking from a list of results by position.
public enum Ordinal {
    private static let numbers: [String: Int] = [
        "first": 1, "1st": 1, "second": 2, "2nd": 2, "third": 3, "3rd": 3, "fourth": 4, "4th": 4, "fifth": 5, "5th": 5, "sixth": 6, "6th": 6,
        "seventh": 7, "7th": 7, "eighth": 8, "8th": 8, "ninth": 9, "9th": 9, "tenth": 10, "10th": 10,
    ]
    private static let verbs: Set<String> = ["play", "open", "click", "select", "choose", "watch", "start", "pick"]
    private static let nouns: Set<String> = ["one", "video", "result", "link", "song", "item", "article", "post", "option"]
    private static let extras: Set<String> = ["the", "on", "me", "of", "them", "these", "those"]

    static func position(in request: String) -> Int? {
        var words = Instant.normal(request).split(separator: " ").map(String.init).filter { !extras.contains($0) }
        guard let verb = words.first, verbs.contains(verb) else { return nil }
        words.removeFirst()
        guard let found = words.first.flatMap({ numbers[$0] }) else { return nil }
        words.removeFirst()
        return words.allSatisfy(nouns.contains) && words.count <= 2 ? found : nil
    }

    /// `returnTo` is the browser used last, for when the user has since moved to another app.
    public static func plan(for request: String, returnTo browser: String?) -> [LocalPlan] {
        guard let position = position(in: request) else { return [] }
        let choose = Step("click e0", target: .position(position))
        var here = LocalPlan(steps: [choose], summary: "Opened number \(position)")
        here.opensPage = true
        guard let browser else { return [here] }
        var back = LocalPlan(steps: [Step("open \(Instant.quoted(browser))"), choose], summary: here.summary)
        back.opensPage = true
        back.needsNoPage = true
        return [here, back]
    }

    /// Results are headings that are also links. Only the most common kind counts, so a stray advert or menu heading
    /// doesn't shift the numbering.
    static func pick(_ position: Int, from elements: [ScreenElement]) -> ScreenElement? {
        let links = elements.filter { $0.role == "link" && $0.isEnabled && !$0.label.isEmpty }
        let results = elements.filter { $0.role == "heading" && !$0.label.isEmpty }.compactMap { heading -> ScreenElement? in
            links.first { heading.frame.insetBy(dx: -3, dy: -3).contains($0.center) && ($0.label.contains(heading.label) || heading.label.contains($0.label)) }
        }
        var seen: Set<String> = []
        let unique = results.filter { seen.insert($0.id).inserted }
        let kinds = Dictionary(grouping: unique) { $0.destination.map { "\($0.host() ?? "")/\($0.pathComponents.dropFirst().first ?? "")" } ?? "" }
        // Results on a search engine all lead to different places, so there no kind stands out and all of them count.
        let most = kinds.values.max { $0.count < $1.count } ?? []
        let chosen = most.count >= 3 || most.count == unique.count ? most : unique
        // Reading order: rows from the top, then left to right within a row.
        let sorted = chosen.sorted { abs($0.frame.minY - $1.frame.minY) > 12 ? $0.frame.minY < $1.frame.minY : $0.frame.minX < $1.frame.minX }
        guard sorted.count >= max(2, position) else { return nil }
        return sorted[position - 1]
    }
}

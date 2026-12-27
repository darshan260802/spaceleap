import Foundation

/// Recognises a few harmless requests however they are worded: "give me a fresh tab", "head to the top of this page".
///
/// Every word has to be known. One that isn't, such as "sidebar" or "comments", means the request is about something else, and the
/// model gets it. That is what keeps this safe, so a word belongs here only if it can't change what is meant.
enum WordRules {
    private struct Rule {
        let line: String, summary: String
        /// One of each is needed.
        let topic: Set<String>, sign: Set<String>
        let extra: Set<String>
    }

    private static let rules = [
        Rule(line: "key cmd+t", summary: "Opened a new tab", topic: ["tab"], sign: ["new", "another", "fresh", "blank", "empty", "extra", "clean"], extra: ["open", "make", "start", "add", "create", "launch", "brand"]),
        Rule(line: "key ctrl+tab", summary: "Moved to the next tab", topic: ["tab"], sign: ["next", "right", "following"], extra: ["flip", "hop", "slide", "skip", "along"]),
        Rule(line: "key ctrl+shift+tab", summary: "Moved to the previous tab", topic: ["tab"], sign: ["previous", "left", "preceding", "prior"], extra: ["flip", "hop", "slide", "skip", "return"]),
        Rule(line: "key cmd+up", summary: "Went to the top", topic: ["top"], sign: ["top"], extra: ["scroll", "scrolling", "head", "return"]),
        Rule(line: "key cmd+down", summary: "Went to the bottom", topic: ["bottom"], sign: ["bottom"], extra: ["scroll", "scrolling", "head", "down"]),
        Rule(line: "key cmd++", summary: "Zoomed in", topic: ["zoom"], sign: ["in", "increase"], extra: ["closer"]),
        Rule(line: "key cmd+-", summary: "Zoomed out", topic: ["zoom"], sign: ["out", "decrease", "reduce"], extra: []),
        Rule(line: "scroll down 12", summary: "Scrolled down", topic: ["scroll", "scrolling"], sign: ["down", "lower"], extra: ["keep", "carry", "continue"]),
        Rule(line: "scroll up 12", summary: "Scrolled up", topic: ["scroll", "scrolling"], sign: ["up", "higher"], extra: ["keep", "carry", "continue"]),
    ]

    private static let filler: Set<String> = [
        "a", "an", "the", "me", "my", "this", "that", "it", "for", "to", "of", "on", "in", "up", "out", "please", "can", "could", "we", "you", "i", "want", "need", "let", "let's", "have", "get", "give",
        "one", "some", "more", "bit", "little", "further", "again", "just", "page", "here", "now", "over", "go", "move", "take", "bring", "show", "see", "jump", "switch", "change", "back", "very",
        "right", "all", "way", "whole", "straight", "there", "browser", "site",
    ]
    /// Said about a thing, these ask for it to be moved, not for going somewhere: "move this tab to the right".
    private static let movers: Set<String> = ["move", "take", "bring", "get", "change", "switch", "give"]
    private static let things: Set<String> = ["this", "that", "the", "my", "it", "a"]
    private static let refusals: Set<String> = ["don't", "dont", "not", "never", "no", "stop", "without", "and", "then", "until"]
    private static let questions: Set<String> = ["what", "what's", "which", "who", "why", "how", "is", "where", "when", "does", "do", "are"]

    /// `words` is a request in the form `Instant.normal` gives.
    static func plan(for request: String) -> LocalPlan? {
        let list = request.split(separator: " ").map(String.init), words = Set(list)
        guard let first = list.first, list.count <= 9, words.isDisjoint(with: refusals), !questions.contains(first) else { return nil }
        for (word, next) in zip(list, list.dropFirst()) {
            if movers.contains(word), things.contains(next) { return nil }
            // A corner of the screen, not the start or end of the page.
            if ["top", "bottom"].contains(word), ["left", "right"].contains(next) { return nil }
        }
        let fitting = rules.filter { !words.isDisjoint(with: $0.topic) && !words.isDisjoint(with: $0.sign) && words.isSubset(of: $0.topic.union($0.sign).union($0.extra).union(filler)) }
        guard fitting.count == 1, var rule = fitting.first else { return nil }
        if rule.topic.contains("scroll") {
            let isDown = rule.line.contains("down")
            if words.isSuperset(of: ["all", "way"]) { rule = rules[isDown ? 4 : 3] }
            else if !words.isDisjoint(with: ["bit", "little"]) { return plan("scroll \(isDown ? "down" : "up") 5", rule.summary) }
        }
        return plan(rule.line, rule.summary)
    }

    private static func plan(_ line: String, _ summary: String) -> LocalPlan {
        var plan = LocalPlan(steps: [Step(line)], summary: summary)
        // "Open another tab" may go on with "and look for flights", so give the speaker a moment.
        plan.isOpenEnded = true
        return plan
    }
}

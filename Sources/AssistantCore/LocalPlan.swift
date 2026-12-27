import Foundation

/// Steps Spaceleap can take without asking the model. The runner still applies every safety check to each one.
public struct LocalPlan: Sendable, Equatable {
    public var steps: [Step]
    public var summary: String
    /// Set when the steps only make sense starting from a particular app.
    public var startApp: String?
    /// Set when the steps only make sense on a particular site.
    public var startSite: String?
    /// Part of the request is free text, so more of it may still be on the way.
    public var isOpenEnded = false
    /// Doing it again with more words does no harm, so there is little need to wait for them.
    public var isEasyToRedo = false
    /// Success means the page in front changes.
    public var opensPage = false
    /// For starting outside a browser.
    public var needsNoPage = false
    /// Which learned task this came from.
    public var lessonID: String?
    /// The app that should be in front afterwards. Anything else hands over to the model.
    public var endApp: String?

    public init(steps: [Step], summary: String, startApp: String? = nil, endApp: String? = nil) {
        self.steps = steps
        self.summary = summary
        self.startApp = startApp
        self.endApp = endApp
    }
}

public struct Step: Codable, Sendable, Equatable {
    public enum Target: Codable, Sendable, Equatable {
        /// The same element as last time.
        case known(role: String, label: String)
        /// Whatever best fits the user's own words.
        case named(String)
        /// The result at this place in a list.
        case position(Int)
    }

    /// A command line in which `e0` stands for the target.
    public var line: String
    public var target: Target?

    public init(_ line: String, target: Target? = nil) {
        self.line = line
        self.target = target
    }

    /// Showing something needs the whole screen, and it needn't be something to press.
    var isShowing: Bool { ["point ", "circle ", "box "].contains { line.hasPrefix($0) } }

    /// The runnable line, or nil when the target can't be identified with confidence.
    func resolved(in snapshot: Snapshot) -> String? {
        guard let target else { return line }
        let found: ScreenElement? = switch target {
        case .known(let role, let label): only(snapshot.elements.filter { $0.role == role && $0.label == label })
        case .named(let words): Reflex.pick(words, from: snapshot.elements, isShowing: isShowing)
        case .position(let place): Ordinal.pick(place, from: snapshot.elements)
        }
        guard let found, let start = line.range(of: " e0") else { return nil }
        return line.replacingCharacters(in: start, with: " \(found.id)")
    }

    private func only(_ matches: [ScreenElement]) -> ScreenElement? { matches.count == 1 ? matches[0] : nil }
}

// MARK: Instant

/// Requests with exactly one sensible meaning.
public enum Instant {
    private static let phrases: [String: (line: String, summary: String)] = [
        "new tab": ("key cmd+t", "Opened a new tab"), "open new tab": ("key cmd+t", "Opened a new tab"), "open a new tab": ("key cmd+t", "Opened a new tab"),
        "close tab": ("key cmd+w", "Closed the tab"), "close this tab": ("key cmd+w", "Closed the tab"), "close the tab": ("key cmd+w", "Closed the tab"),
        "reopen tab": ("key cmd+shift+t", "Reopened the tab"), "reopen closed tab": ("key cmd+shift+t", "Reopened the tab"),
        "next tab": ("key ctrl+tab", "Moved to the next tab"), "previous tab": ("key ctrl+shift+tab", "Moved to the previous tab"),
        "new window": ("key cmd+n", "Opened a new window"), "close window": ("key cmd+w", "Closed the window"), "close this window": ("key cmd+w", "Closed the window"),
        "minimize": ("key cmd+m", "Minimised the window"), "minimise": ("key cmd+m", "Minimised the window"), "minimize window": ("key cmd+m", "Minimised the window"),
        "undo": ("key cmd+z", "Undone"), "undo that": ("key cmd+z", "Undone"), "redo": ("key cmd+shift+z", "Redone"),
        "copy": ("key cmd+c", "Copied"), "copy that": ("key cmd+c", "Copied"), "paste": ("key cmd+v", "Pasted"), "paste it": ("key cmd+v", "Pasted"),
        "select all": ("key cmd+a", "Selected everything"), "save": ("key cmd+s", "Saved"), "save it": ("key cmd+s", "Saved"),
        "refresh": ("key cmd+r", "Refreshed"), "reload": ("key cmd+r", "Refreshed"), "refresh the page": ("key cmd+r", "Refreshed"), "reload the page": ("key cmd+r", "Refreshed"),
        "go back": ("key cmd+[", "Went back"), "go forward": ("key cmd+]", "Went forward"),
        "zoom in": ("key cmd++", "Zoomed in"), "zoom out": ("key cmd+-", "Zoomed out"),
        "scroll down": ("scroll down 12", "Scrolled down"), "scroll up": ("scroll up 12", "Scrolled up"), "scroll more": ("scroll down 12", "Scrolled down"),
        "scroll down a bit": ("scroll down 5", "Scrolled down"), "scroll up a bit": ("scroll up 5", "Scrolled up"),
        "scroll to the top": ("key cmd+up", "Went to the top"), "scroll to top": ("key cmd+up", "Went to the top"), "go to the top": ("key cmd+up", "Went to the top"),
        "scroll to the bottom": ("key cmd+down", "Went to the bottom"), "scroll to bottom": ("key cmd+down", "Went to the bottom"),
        "press enter": ("key return", "Pressed Return"), "press return": ("key return", "Pressed Return"), "press escape": ("key escape", "Pressed Escape"),
        "press space": ("key space", "Pressed Space"), "press tab": ("key tab", "Pressed Tab"),
    ]
    private static let openers = ["open the ", "open up ", "open ", "launch the ", "launch ", "start the ", "switch to the ", "switch to ", "go to the ", "go to ", "show me ", "bring up "]
    private static let pressers = ["click on the ", "click on ", "click the ", "click ", "press on the ", "press on ", "press the ", "press ", "tap on the ", "tap on ", "tap the ", "tap ",
                                   "select the ", "choose the ", "hit the "]

    private static let pointers = ["show me where is the ", "show me where the ", "show me where ", "where is the ", "where is ", "where's the ", "where's ", "point at the ", "point to the ", "point at ",
                                   "point to ", "highlight the ", "highlight ", "circle the ", "circle ", "which one is the ", "which one is ", "which is the ", "show me the ", "find the ", "draw a circle around the ", "draw a circle on the ", "draw an arrow to the "]

    /// `app` returns an installed app's name when the words clearly mean that app.
    public static func plan(for request: String, app: (String) -> String?) -> LocalPlan? {
        let text = normal(request)
        if let match = phrases[text] { return LocalPlan(steps: [Step(match.line)], summary: match.summary) }
        if ["clear", "clear the screen", "clear the drawing", "clear the drawings", "clear drawings", "erase", "erase that", "remove the arrow", "remove the arrows", "remove the drawing", "hide the arrow",
            "clear the board", "remove the board", "erase the board", "close the board", "clear everything", "remove the drawings"].contains(text) {
            return LocalPlan(steps: [Step("clear")], summary: "Cleared")
        }
        if text.contains("tic tac toe") || text.contains("tic-tac-toe") || text.contains("noughts and crosses"), text.split(separator: " ").count <= 9, !text.contains(" and "), !text.contains("where") {
            return LocalPlan(steps: [Step("clear"), Step("grid 3x3")], summary: "You’re X. Where do you want it?")
        }
        if let plan = OwnRequest.plan(for: text) ?? WordRules.plan(for: text) { return plan }
        for pointer in pointers where text.hasPrefix(pointer) {
            var name = String(text.dropFirst(pointer.count))
            if name.hasSuffix(" is") { name.removeLast(3) }
            guard isShort(name) else { break }
            let shape = pointer.contains("circle") ? "circle" : pointer.hasPrefix("highlight") ? "box" : "point"
            return LocalPlan(steps: [Step("\(shape) e0 \"This one\"", target: .named(name))], summary: "Here it is")
        }
        for opener in openers where text.hasPrefix(opener) {
            var name = String(text.dropFirst(opener.count))
            if name.hasSuffix(" app") { name.removeLast(4) }
            guard !name.isEmpty else { break }
            if let found = app(name) { return LocalPlan(steps: [Step("open \(quoted(found))")], summary: "\(found) is open") }
            // Not an app, so it may be a link or button in front. If none fits, the model decides.
            for ending in [" page", " section", " screen"] where name.hasSuffix(ending) { name.removeLast(ending.count) }
            guard isShort(name) else { break }
            return LocalPlan(steps: [Step("click e0", target: .named(name))], summary: "Opened \(name)")
        }
        for presser in pressers where text.hasPrefix(presser) {
            let name = String(text.dropFirst(presser.count))
            // Longer requests usually describe more than one step.
            guard isShort(name) else { break }
            return LocalPlan(steps: [Step("click e0", target: .named(name))], summary: "Clicked \(name)")
        }
        return nil
    }

    private static func isShort(_ name: String) -> Bool {
        let words = name.split(separator: " ")
        return !words.isEmpty && words.count <= 5 && !words.contains("and") && !words.contains("then") && !words.contains("on") && !name.contains(".")
    }

    static func normal(_ text: String) -> String {
        var words = Brand.joined(text.lowercased()).replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && !$0.isNumber && !"'+-.&/".contains($0) }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".-'")) }.filter { !$0.isEmpty }
        let polite: Set<String> = ["please", "hey", Brand.spoken, "ok", "okay", "um", "uh", "just", "now", "and", "so"]
        while let first = words.first, polite.contains(first) { words.removeFirst() }
        while let last = words.last, ["please", "now", "thanks"].contains(last) { words.removeLast() }
        for lead in [["can", "you"], ["could", "you"], ["would", "you"], ["i", "want", "you", "to"]] where words.starts(with: lead) { words.removeFirst(lead.count) }
        if words.first == "please" { words.removeFirst() }
        return words.joined(separator: " ")
    }

    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: "\\t") + "\""
    }
}

// MARK: Reflex

/// Finds the control a few spoken words refer to. Each candidate is scored on its own, so the order of the list can't
/// change the answer, and a near tie counts as not knowing.
public enum Reflex {
    static let threshold = 0.82
    static let lead = 0.12

    private static let roleWords: [String: Set<String>] = [
        "button": ["button"], "link": ["link"], "tab": ["tab", "radio"], "checkbox": ["checkbox", "switch"], "switch": ["switch", "checkbox"],
        "menu": ["menu", "popup"], "field": ["field", "search", "textarea", "combobox"], "box": ["field", "search", "textarea", "checkbox"], "icon": ["icon", "button", "image", "link"],
    ]
    private static let pressable: Set<String> = ["button", "link", "tab", "radio", "checkbox", "switch", "menuitem", "menu", "popup", "field", "search", "disclosure"]

    static func pick(_ words: String, from elements: [ScreenElement], isShowing: Bool = false) -> ScreenElement? {
        var query = tokens(words)
        var roles: Set<String>?
        if query.count > 1, let last = query.last, let hinted = roleWords[last] { roles = hinted; query.removeLast() }
        guard !query.isEmpty else { return nil }
        let ranked = elements.filter { $0.isEnabled && !$0.isSecure && !$0.frame.isEmpty }
            .map { ($0, score(query, roles, $0) + (isShowing && !pressable.contains($0.role) ? 0.15 : 0)) }.sorted { $0.1 > $1.1 }
        guard let best = ranked.first, best.1 >= threshold else { return nil }
        // The same thing can be listed twice, once by its app and once as text read from the picture.
        if let rival = ranked.dropFirst().first(where: { !isSame($0.0, best.0) }), best.1 - rival.1 < lead { return nil }
        return best.0
    }

    /// Text read from the picture that sits on a listed control is that control's own name.
    private static func isSame(_ one: ScreenElement, _ other: ScreenElement) -> Bool {
        guard (one.source == .text) != (other.source == .text) else { return false }
        return one.frame.insetBy(dx: -4, dy: -4).contains(other.center) || other.frame.insetBy(dx: -4, dy: -4).contains(one.center)
    }

    static func score(_ query: [String], _ roles: Set<String>?, _ element: ScreenElement) -> Double {
        let label = tokens(element.label)
        guard !label.isEmpty else { return 0 }
        let shared = Double(Set(query).intersection(label).count)
        var score: Double
        if label == query || label.joined() == query.joined() { score = 1 }
        else if shared == Double(Set(query).count) {
            // All the words are there. Extra words in the label make it a weaker match.
            score = 0.72 + 0.2 * Double(query.count) / Double(label.count)
        } else { score = 0.6 * shared / Double(max(query.count, label.count)) }
        if let roles { score += roles.contains(element.role) ? 0.04 : -0.2 }
        if !pressable.contains(element.role) { score -= 0.15 }
        return score
    }

    private static func tokens(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !["the", "a", "an", "my"].contains($0) }
            // "models" and "model" name the same thing.
            .map { $0.count > 3 && $0.hasSuffix("s") && !$0.hasSuffix("ss") ? String($0.dropLast()) : $0 }
    }
}

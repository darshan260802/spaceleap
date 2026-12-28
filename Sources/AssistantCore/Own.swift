import Foundation

/// What Spaceleap knows about itself, so "you" and "your settings" mean this app whichever model is in use.
public struct OwnSettings: Sendable, Equatable {
    public struct Setting: Sendable, Equatable {
        /// The name used in commands, such as "opening".
        public var name: String
        public var about: String
        public var value: String
        /// What it can be set to. Empty when any words will do.
        public var choices: [String]
        /// Values that loosen a protection. The user approves those by hand.
        public var guarded: Set<String>

        public init(_ name: String, _ about: String, _ value: String, _ choices: [String], guarded: Set<String> = []) {
            self.name = name
            self.about = about
            self.value = value
            self.choices = choices
            self.guarded = guarded
        }
    }

    public static let pages = ["general", "voice", "memory", "model", "control", "privacy"]

    public var settings: [Setting]
    /// Facts that can be told but not changed here, such as the version.
    public var facts: [String]

    public init(settings: [Setting] = [], facts: [String] = []) {
        self.settings = settings
        self.facts = facts
    }

    var lines: [String] {
        guard !settings.isEmpty else { return [] }
        return ["YOURSELF (\(Brand.name), this app)"] + facts + settings.map { "\($0.name) = \($0.value)  (\($0.choices.isEmpty ? "any words, in quotes" : $0.choices.joined(separator: ", "))) \($0.about)" } + [""]
    }

    /// The setting and the value as it is written here, or why it can't be done.
    func checked(_ name: String, _ value: String) throws -> (setting: Setting, value: String) {
        guard let setting = settings.first(where: { $0.name == name }) else { throw CommandError("you have no setting called \(name). For anything not listed, open your settings window with settings") }
        if setting.choices.isEmpty { return (setting, value) }
        guard let choice = setting.choices.first(where: { $0 == value.lowercased() }) else { throw CommandError("\(name) can be \(setting.choices.joined(separator: ", "))") }
        return (setting, choice)
    }
}

public enum OwnAction: Sendable, Equatable {
    case set(String, String)
    case open(page: String)
    case update
}

/// Requests about Spaceleap itself with exactly one sensible meaning. They need no model.
enum OwnRequest {
    private static let own: Set<String> = ["your", "own", "yourself", Brand.spoken, "\(Brand.spoken)'s"]
    private static let polite: Set<String> = ["the", "to", "me", "up", "window", "menu", "page", "please", "app", "of", "for", "mode", "a", "an", "back"]
    private static let openers: Set<String> = ["open", "show", "go", "bring", "launch", "see"]
    private static let starters: Set<String> = ["switch", "turn", "use", "enable", "start", "go", "set", "change", "activate", "on", "yourself", "you"]
    private static let enders: Set<String> = ["turn", "off", "disable", "stop", "leave", "using", "exit"]

    static func plan(for request: String) -> LocalPlan? {
        // "Push-to-talk" and "push to talk" are the same words.
        let words = request.replacingOccurrences(of: "-", with: " ").split(separator: " ").map(String.init), set = Set(words), text = words.joined(separator: " ")
        guard !words.isEmpty, words.count <= 9 else { return nil }
        func only(_ allowed: Set<String>...) -> Bool { set.isSubset(of: allowed.reduce(polite) { $0.union($1) }) }

        if !set.isDisjoint(with: own), !set.isDisjoint(with: ["settings", "setting", "preferences"]) {
            let page = OwnSettings.pages.first(where: set.contains) ?? "general"
            if only(own, openers, ["settings", "setting", "preferences"], Set(OwnSettings.pages)), !set.isDisjoint(with: openers) || words.count <= 3 { return plan("settings \(page)", "My settings are open") }
        }
        if ["update yourself", "check for updates for yourself", "check for your updates", "check your updates", "are you up to date", "update \(Brand.spoken)", "check for \(Brand.spoken) updates"].contains(text) { return plan("update", "Checking for a new version") }
        if text.contains("push to talk") {
            let rest = Set(text.replacingOccurrences(of: "push to talk", with: "").split(separator: " ").map(String.init))
            if !rest.isDisjoint(with: ["off", "disable", "stop", "leave", "exit"]), rest.isSubset(of: polite.union(enders)) { return plan("set opening listen", "I’ll listen as soon as I open") }
            if rest.isSubset(of: polite.union(starters)) { return plan("set opening push-to-talk", "I’ll listen only while you hold the key") }
        }
        if ["switch to live mode", "switch to live listening", "switch to live voice", "go to live mode", "use live mode", "turn on live mode", "switch to live", "go live", "switch back to live mode"].contains(text) { return plan("set opening listen", "I’ll listen as soon as I open") }
        return nil
    }

    private static func plan(_ line: String, _ summary: String) -> LocalPlan { LocalPlan(steps: [Step(line)], summary: summary) }
}

import Foundation

/// Names for the small icons at the right of the menu bar. macOS describes its own in one phrase, such as "Wi-Fi, connected,
/// 3 bars", and most apps don't describe theirs at all.
public enum StatusItems {
    /// macOS can list an icon more than once. Two equal names in one place would look like a choice between two things.
    public static func unique(_ elements: [ScreenElement]) -> [Int] {
        var kept: [Int] = []
        for index in elements.indices where !kept.contains(where: { abs(elements[$0].center.x - elements[index].center.x) < 4 && abs(elements[$0].center.y - elements[index].center.y) < 4 }) { kept.append(index) }
        return kept
    }

    /// "TextInputMenuAgent" becomes "Text Input Menu".
    static func plain(_ name: String) -> String {
        let words = name.replacing(/([a-z])([A-Z])/) { "\($0.1) \($0.2)" }.split(separator: " ").filter { $0 != "Agent" }
        return words.joined(separator: " ").prefix(1).uppercased() + words.joined(separator: " ").dropFirst()
    }

    public static func name(title: String, description: String, value: String, identifier: String, app: String, isSystem: Bool) -> (label: String, value: String) {
        func clean(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let own = [description, title].map(clean).first { !$0.isEmpty } ?? "", state = clean(value)
        guard isSystem else {
            let isNew = !own.isEmpty && own.caseInsensitiveCompare(app) != .orderedSame
            return (app, [isNew ? own : "", state].filter { !$0.isEmpty }.joined(separator: ", "))
        }
        // "com.apple.menuextra.battery" still says what an icon without a name is.
        let last = identifier.split(separator: ".").last.map(String.init) ?? "", fallback = last.allSatisfy(\.isLetter) ? plain(last) : ""
        let parts = own.split(separator: ",", maxSplits: 1).map { clean(String($0)) }
        guard let first = parts.first, first.contains(where: \.isLetter) else { return (fallback, [own, state].filter { !$0.isEmpty }.joined(separator: ", ")) }
        return (first, (parts.dropFirst() + (state == first ? [] : [state])).filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

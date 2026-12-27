import CoreGraphics
import Foundation

/// Requests to be shown something, or to have something drawn, need the whole screen and a picture of it.
public enum Showing {
    private static let words: Set<String> = [
        "where", "where's", "which", "show", "point", "circle", "highlight", "underline", "draw", "drawing", "sketch", "arrow", "locate", "find", "spot", "outline",
        "board", "grid", "game", "tic", "diagram", "whiteboard", "teach", "guide", "how", "look", "looking", "erase", "screen", "desktop", "describe",
    ]
    private static let lasting: Set<String> = ["board", "grid", "game", "tic", "toe", "chess", "hangman", "whiteboard", "diagram", "sketch", "plan", "keep", "leave", "stay", "permanent", "permanently"]

    /// These ask to be shown something only when the request isn't an instruction: "search how to cook rice" isn't.
    private static let weak: Set<String> = ["which", "find", "spot", "game", "guide", "how", "look", "looking", "screen", "desktop", "describe"]
    private static let instructions: Set<String> = [
        "open", "search", "play", "send", "reply", "write", "type", "email", "message", "text", "call", "close", "delete", "create", "add", "set", "turn", "start", "download", "install",
        "copy", "paste", "rename", "buy", "book", "order", "google", "schedule", "remind", "save", "share", "launch",
    ]

    /// Whether the request tells Spaceleap to do something, rather than asking about something.
    static func isInstruction(_ request: String) -> Bool { Instant.normal(request).split(separator: " ").first.map { instructions.contains(String($0)) } ?? false }

    static func isAsked(_ request: String) -> Bool { !(isInstruction(request) ? words.subtracting(weak) : words).isDisjoint(with: split(request)) }

    /// Whether drawings for this request should stay until they are cleared.
    static func shouldLast(_ request: String) -> Bool {
        let said = split(request)
        return !lasting.isDisjoint(with: said) || (said.contains("don't") && !said.isDisjoint(with: ["remove", "clear", "erase"]))
    }

    /// Whether the user expects to see where something is, not only to read about it.
    static func wantsPlace(_ request: String) -> Bool { !split(request).isDisjoint(with: ["where", "where's", "show", "point", "circle", "highlight", "locate"]) }

    private static func split(_ request: String) -> Set<String> { Set(Instant.normal(request).split(separator: " ").map(String.init)) }

    // MARK: Checking the choice

    /// Words that say nothing about what is being pointed at.
    private static let filler: Set<String> = [
        "this", "that", "one", "here", "there", "it", "is", "it's", "the", "a", "an", "your", "you", "my", "me", "to", "on", "in", "at", "of", "for", "and", "or", "then", "now", "first", "second",
        "third", "next", "last", "step", "click", "press", "tap", "choose", "select", "open", "use", "go", "look", "see", "found", "yes", "button", "icon", "link", "tab", "menu", "field", "box",
        "area", "section", "window", "text", "word", "item", "app", "image", "picture", "with", "1", "2", "3", "4", "5",
    ]

    private static func content(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init).filter { !filler.contains($0) }.map(stem))
    }

    /// A label without the words that say nothing: "OK button here" is about "ok".
    static func core(_ label: String) -> String {
        label.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init).filter { !filler.contains($0) }.joined(separator: " ")
    }

    private static func stem(_ word: String) -> String {
        for ending in ["ing", "ed", "es", "s"] where word.count > ending.count + 3 && word.hasSuffix(ending) { return String(word.dropLast(ending.count)) }
        return word
    }

    /// True when a label names something and the chosen element shares not one word with it. Small models often write the
    /// right label next to the wrong id: "OK button here" on a paragraph, or "Human face" on a menu.
    static func contradicts(_ label: String, _ element: ScreenElement) -> Bool {
        let named = content(label)
        guard !named.isEmpty, element.role != ScreenElement.markRole else { return false }
        let own = content([element.label, element.value, element.role, element.place].joined(separator: " "))
        return named.isDisjoint(with: own) && !named.contains { word in own.contains { $0.count >= 4 && word.count >= 4 && ($0.hasPrefix(word) || word.hasPrefix($0)) } }
    }

    public static func differs(_ label: String, _ element: ScreenElement) -> Bool { contradicts(label, element) }

    /// Something macOS itself found inside the area whose name fits the label. Its outline is exact, a model's is a guess.
    static func known(_ label: String, in area: CGRect, from elements: [ScreenElement]) -> ScreenElement? {
        let named = content(label)
        guard !named.isEmpty else { return nil }
        let reach = area.insetBy(dx: -area.width * 0.25 - 12, dy: -area.height * 0.25 - 12)
        let fitting = elements.filter { element in
            reach.contains(element.center) && !element.frame.isEmpty && element.frame.width * element.frame.height <= max(reach.width * reach.height * 1.6, 2500)
                && !named.isDisjoint(with: content(element.label + " " + element.role))
        }
        return fitting.min { distance($0, area) < distance($1, area) }
    }

    private static func distance(_ element: ScreenElement, _ area: CGRect) -> CGFloat { hypot(element.center.x - area.midX, element.center.y - area.midY) }
}

/// A drawing that is already on the screen, for telling the model about it. The model can't see drawings in its pictures.
public struct Drawing: Sendable, Equatable {
    /// "g1" for a grid, "d1" for anything else.
    public var id: String
    public var kind: String
    /// Global points, top-left origin.
    public var rect: CGRect
    public var label: String
    public var columns: Int, rows: Int
    /// What has been written in a grid's squares, by number.
    public var cells: [Int: String]
    public var lasts: Bool
    /// A picture's shapes, written out as SVG.
    public var source: String

    public init(id: String, kind: String, rect: CGRect, label: String = "", columns: Int = 0, rows: Int = 0, cells: [Int: String] = [:], lasts: Bool = false, source: String = "") {
        self.id = id
        self.kind = kind
        self.rect = rect
        self.label = label
        self.columns = columns
        self.rows = rows
        self.cells = cells
        self.lasts = lasts
        self.source = source
    }

    /// Squares are numbered from 1, left to right and then down.
    public func cell(_ number: Int) -> CGRect? {
        guard columns > 0, rows > 0, (1...(columns * rows)).contains(number) else { return nil }
        let wide = rect.width / CGFloat(columns), tall = rect.height / CGFloat(rows)
        return CGRect(x: rect.minX + CGFloat((number - 1) % columns) * wide, y: rect.minY + CGFloat((number - 1) / columns) * tall, width: wide, height: tall)
    }

    func describe(in snapshot: Snapshot, space: CoordinateSpace) -> String {
        var text = "\(id) \(kind)"
        if !label.isEmpty { text += " \"\(label)\"" }
        if let from = snapshot.modelPoint(fromScreen: rect.origin, space: space), let to = snapshot.modelPoint(fromScreen: CGPoint(x: rect.maxX - 0.5, y: rect.maxY - 0.5), space: space) {
            text += " at \(space.text(from)),\(space.text(to))"
        }
        guard columns > 0 else { return text }
        // Written out as rows, which small models read far better than a list of numbers.
        let lines = (0..<rows).map { row in (0..<columns).map { column in cells[row * columns + column + 1] ?? "\(row * columns + column + 1)" }.joined(separator: " ") }
        return text + ", \(columns)x\(rows). A number is an empty square:\n" + lines.map { "   " + $0 }.joined(separator: "\n")
    }
}

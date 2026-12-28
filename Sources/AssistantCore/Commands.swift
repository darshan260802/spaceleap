import CoreGraphics
import Foundation

public enum Target: Sendable, Equatable {
    case element(String)
    /// Coordinates in the overview image, with the model's own description of what is there.
    case point(CGPoint, String)
}

public enum ClickKind: String, Sendable { case click, double, right }
public enum ScrollDirection: String, Sendable { case up, down, left, right }
public enum ExpectKind: String, Sendable { case window, text, gone }

public struct KeyCombo: Sendable, Equatable {
    public var key: String
    public var command = false, shift = false, option = false, control = false

    public init(key: String, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.key = key
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }
}

public enum Command: Sendable, Equatable {
    case click(ClickKind, Target)
    case hover(Target)
    case drag(from: Target, to: Target)
    case scroll(ScrollDirection, amount: Int, Target?)
    case type(String, into: String?)
    case fill(String, into: String)
    case key(KeyCombo)
    case open(String)
    /// A web address, and the browser to use if not the usual one. Stays in the current tab when it already shows that site.
    case url(String, browser: String?, newTab: Bool = false)
    /// A close-up of one area, or the whole screen when a turn came without a picture.
    case look(CGRect?)
    case wait(milliseconds: Int)
    case expect(ExpectKind, String)
    /// Draws on the screen for the user to see.
    /// `lasts` keeps the drawing until it is cleared.
    case mark(Mark, lasts: Bool = false)
    case clearMarks
    /// Waits for the user to do the step they were just shown.
    case watch
    /// The user wants something drawn, which has its own tool.
    case draw
    /// One smooth line on the canvas of the app in front, with the tool that is selected there.
    case stroke([CGPoint])
    /// Fills the area inside these corners with that tool. `gap` is the distance between its lines.
    case shade([CGPoint], gap: CGFloat)
    case say(String)
    case ask(String)
    /// Replies to a question about the screen, where nothing needs doing.
    case answer(String)
    case done(String)
    case fail(String)
    /// The words weren't meant for Spaceleap.
    case ignore
    /// Something about Spaceleap itself.
    case own(OwnAction)
    /// Keeps or drops something for later tasks.
    case memory(MemoryAction)
    /// Personal details to keep, once the user has said yes.
    case save([PersonalDetail])
    /// Asks for the values of the saved personal details, or for what is remembered about something.
    case recall(String?)

    /// Short text for the launcher. Typed content is left out on purpose.
    public func summary(in snapshot: Snapshot) -> String {
        func name(_ target: Target) -> String {
            switch target {
            case .element(let id): snapshot.element(id).map { $0.label.isEmpty ? $0.role : $0.label } ?? id
            case .point(_, let label): label
            }
        }
        return switch self {
        case .click(.double, let t): "Double-clicking \(name(t))"
        case .click(.right, let t): "Right-clicking \(name(t))"
        case .click(_, let t): "Clicking \(name(t))"
        case .hover(let t): "Pointing at \(name(t))"
        case .drag(let from, let to): "Dragging \(name(from)) to \(name(to))"
        case .scroll(let direction, _, _): "Scrolling \(direction.rawValue)"
        case .type, .fill: "Typing"
        case .key(let combo): "Pressing \(combo.display)"
        case .open(let app): "Opening \(app)"
        case .url(let url, _, _): "Opening \(URL(string: url)?.host() ?? "link")"
        case .look: "Looking closer"
        case .wait, .expect: "Waiting"
        case .mark(.grid, _), .mark(.picture, _): "Drawing"
        case .mark(.erase, _): "Erasing"
        case .mark(.write(_, let text, _), _): "Writing \(text)"
        case .mark(let mark, _): mark.label.isEmpty ? "Showing you" : mark.label
        case .clearMarks: "Clearing"
        case .ignore: "Ignoring"
        case .own(.set): "Changing my settings"
        case .own(.open): "Opening my settings"
        case .own(.update): "Checking for a new version"
        case .memory(.forget): "Forgetting"
        case .memory, .save: "Remembering"
        case .recall(nil): "Looking up your details"
        case .recall: "Thinking back"
        case .watch: "Your turn. I’ll watch."
        case .draw: "Drawing"
        case .stroke, .shade: "Drawing in \(snapshot.appName)"
        case .say(let text), .ask(let text), .answer(let text), .done(let text), .fail(let text): text
        }
    }
}

extension KeyCombo {
    public var display: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + (key.count == 1 ? key.uppercased() : key.capitalized)
    }
}

public struct CommandError: Error, Equatable, Sendable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public struct ParsedLine: Sendable, Equatable {
    public let source: String
    public let result: Result<Command, CommandError>
}

public enum CommandParser {
    private enum Token: Equatable { case word(String), text(String) }

    public static let namedKeys: Set<String> = [
        "return", "tab", "space", "delete", "forwarddelete", "escape", "up", "down", "left", "right",
        "home", "end", "pageup", "pagedown", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12",
    ]

    public static func parse(_ line: String) throws -> Command {
        var tokens = try tokenize(line)[...]
        guard case .word(let raw)? = tokens.popFirst() else { throw CommandError("expected a command") }
        let name = raw.lowercased()

        func word() throws -> String {
            guard case .word(let value)? = tokens.popFirst() else { throw CommandError("\(name): missing value") }
            return value
        }
        func text() throws -> String {
            guard case .text(let value)? = tokens.popFirst() else { throw CommandError("\(name): expected quoted text") }
            return value
        }
        func target() throws -> Target {
            let value = try word()
            if isElement(value) { return .element(value) }
            guard let numbers = numbers(value), numbers.count == 2 else { throw CommandError("\(name): unknown target \(value)") }
            guard case .text(let label)? = tokens.popFirst(), !label.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw CommandError("\(name): coordinates need a quoted description")
            }
            return .point(CGPoint(x: numbers[0], y: numbers[1]), label)
        }

        /// Labels are optional and kept short, because they cover part of the screen.
        func label() throws -> String {
            guard case .text(let value)? = tokens.first else { return "" }
            tokens.removeFirst()
            return String(value.replacingOccurrences(of: "\n", with: " ").prefix(80))
        }
        func lasts() -> Bool {
            guard tokens.first == .word("keep") else { return false }
            tokens.removeFirst()
            return true
        }
        func spot() throws -> CGPoint {
            guard let place = numbers(try word()), place.count == 2 else { throw CommandError("\(name): use X,Y") }
            return CGPoint(x: place[0], y: place[1])
        }

        let command: Command
        switch name {
        case "click", "double", "right": command = .click(ClickKind(rawValue: name)!, try target())
        case "hover": command = .hover(try target())
        case "drag":
            let from = try target()
            if tokens.first == .word("to") { tokens.removeFirst() }
            command = .drag(from: from, to: try target())
        case "scroll":
            guard let direction = ScrollDirection(rawValue: try word().lowercased()) else { throw CommandError("scroll: use up, down, left or right") }
            var amount = 5
            if case .word(let value)? = tokens.first, let number = Int(value) { amount = min(max(number, 1), 50); tokens.removeFirst() }
            command = .scroll(direction, amount: amount, tokens.isEmpty ? nil : try target())
        case "type":
            var id: String?
            if case .word(let value)? = tokens.first {
                guard isElement(value) else { throw CommandError("type: unknown target \(value)") }
                id = value
                tokens.removeFirst()
            }
            command = .type(try text(), into: id)
        case "fill":
            let id = try word()
            guard isElement(id) else { throw CommandError("fill: unknown target \(id)") }
            command = .fill(try text(), into: id)
        case "key": command = .key(try combo(try word()))
        case "open": command = .open(try text())
        case "url":
            let address = try text()
            var browser: String?
            if case .text(let name)? = tokens.first { browser = name; tokens.removeFirst() }
            let isNew = tokens.first == .word("new")
            if isNew { tokens.removeFirst() }
            command = .url(address, browser: browser, newTab: isNew)
        case "look" where tokens.isEmpty: command = .look(nil)
        case "look":
            guard let n = numbers(try word()), n.count == 4, n[2] > n[0], n[3] > n[1] else { throw CommandError("look: use X,Y,X2,Y2") }
            command = .look(CGRect(x: n[0], y: n[1], width: n[2] - n[0], height: n[3] - n[1]))
        case "wait":
            guard let value = Int(try word()), value > 0 else { throw CommandError("wait: use milliseconds") }
            command = .wait(milliseconds: min(value, 5000))
        case "expect":
            guard let kind = ExpectKind(rawValue: try word().lowercased()) else { throw CommandError("expect: use window, text or gone") }
            command = .expect(kind, try text())
        case "point", "circle", "box":
            let shape = Mark.Shape(rawValue: name)!
            let isZoomed = tokens.first == .word("zoom")
            if isZoomed { tokens.removeFirst() }
            if case .word(let value)? = tokens.first, let area = numbers(value), area.count == 4 {
                tokens.removeFirst()
                guard area[2] > area[0], area[3] > area[1] else { throw CommandError("\(name): use X,Y,X2,Y2") }
                command = .mark(.region(shape, CGRect(x: area[0], y: area[1], width: area[2] - area[0], height: area[3] - area[1]), try label(), inCloseUp: isZoomed), lasts: lasts())
            } else {
                guard !isZoomed else { throw CommandError("\(name): zoom needs X,Y,X2,Y2") }
                command = .mark(.around(shape, try target(), try label()), lasts: lasts())
            }
        case "arrow":
            let from = try spot()
            if tokens.first == .word("to") { tokens.removeFirst() }
            command = .mark(.line([from, try spot()], isArrow: true, try label()), lasts: lasts())
        case "draw":
            // Whatever follows would be guesswork. The drawing tool works positions out.
            tokens = []
            command = .draw
        case "stroke", "shade":
            var gap: CGFloat = 0
            if name == "shade" {
                guard let value = numbers(try word()), value.count == 1, value[0] > 0 else { throw CommandError("shade: begin with the distance between the lines, such as shade 12 X,Y X,Y X,Y") }
                gap = value[0]
            }
            var points: [CGPoint] = []
            while !tokens.isEmpty { points.append(try spot()) }
            guard points.count >= (name == "shade" ? 3 : 2), points.count <= 200 else { throw CommandError("\(name): give \(name == "shade" ? 3 : 2) to 200 points as X,Y") }
            command = name == "shade" ? .shade(points, gap: gap) : .stroke(points)
        case "grid":
            var area: CGRect?, value = try word()
            if let place = numbers(value), place.count == 4 {
                guard place[2] > place[0], place[3] > place[1] else { throw CommandError("grid: use X,Y,X2,Y2") }
                area = CGRect(x: place[0], y: place[1], width: place[2] - place[0], height: place[3] - place[1])
                value = try word()
            }
            let size = value.lowercased().split(separator: "x").compactMap { Int($0) }
            guard size.count == 2, size.allSatisfy({ (1...20).contains($0) }) else { throw CommandError("grid: use a size such as 3x3") }
            _ = lasts()
            command = .mark(.grid(area, columns: size[0], rows: size[1]), lasts: true)
        case "write":
            let value = try word(), parts = value.split(separator: ".")
            let place: Mark.Place
            if value.hasPrefix("g"), parts.count == 2, let number = Int(parts[1]) { place = .cell(String(parts[0]), number) }
            else if let point = numbers(value), point.count == 2 { place = .at(CGPoint(x: point[0], y: point[1])) }
            else { throw CommandError("write: use a square such as g1.5, or X,Y") }
            let words = try text()
            var size: Int?
            if case .word(let number)? = tokens.first, let found = Int(number) { size = min(max(found, 10), 400); tokens.removeFirst() }
            command = .mark(.write(place, String(words.prefix(120)), size: size), lasts: lasts())
        case "erase": command = .mark(.erase(try word()))
        case "clear": command = .clearMarks
        case "ignore": command = .ignore
        case "set":
            let setting = try word().lowercased()
            if case .text(let value)? = tokens.first {
                tokens.removeFirst()
                command = .own(.set(setting, String(value.prefix(60))))
            } else { command = .own(.set(setting, try word())) }
        case "settings":
            var page = "general"
            if case .word(let value)? = tokens.first, OwnSettings.pages.contains(value.lowercased()) { page = value.lowercased(); tokens.removeFirst() }
            command = .own(.open(page: page))
        case "update": command = .own(.update)
        case "remember": command = .memory(.remember(try text(), topics: tokens.isEmpty ? "" : try text()))
        case "forget": command = .memory(.forget(try text()))
        case "learn":
            let task = try text()
            var steps: [String] = []
            while !tokens.isEmpty { steps += try text().split { $0 == ";" || $0.isNewline }.map(String.init) }
            command = .memory(.learn(task, steps: steps))
        case "save":
            var details: [PersonalDetail] = []
            while !tokens.isEmpty { details.append(PersonalDetail(try text(), try text())) }
            command = .save(try PersonalDetail.checked(details))
        case "recall": command = .recall(tokens.isEmpty ? nil : try text())
        case "watch": command = .watch
        case "say": command = .say(try text())
        case "ask": command = .ask(try text())
        case "answer": command = .answer(try text())
        case "done": command = .done(tokens.isEmpty ? "Done" : try text())
        case "fail": command = .fail(try text())
        default: throw CommandError("not a command. Reply only with commands, one per line")
        }
        guard tokens.isEmpty else { throw CommandError("\(name): unexpected extra text") }
        return command
    }

    private static func isElement(_ value: String) -> Bool {
        value.first == "e" && value.count > 1 && value.dropFirst().allSatisfy(\.isNumber)
    }

    private static func numbers(_ value: String) -> [Double]? {
        let parts = value.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
        guard parts.allSatisfy({ $0?.isFinite == true }) else { return nil }
        return parts.compactMap { $0 }
    }

    private static func combo(_ value: String) throws -> KeyCombo {
        var parts = value.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        if value.hasSuffix("++") || value == "+" { parts = parts.filter { !$0.isEmpty } + ["+"] }
        guard var key = parts.popLast(), !key.isEmpty else { throw CommandError("key: missing key") }
        key = ["enter": "return", "esc": "escape", "backspace": "delete"][key] ?? key
        guard key.count == 1 || namedKeys.contains(key) else { throw CommandError("key: unknown key \(key)") }
        var combo = KeyCombo(key: key)
        for part in parts {
            switch part {
            case "cmd", "command": combo.command = true
            case "shift": combo.shift = true
            case "opt", "option", "alt": combo.option = true
            case "ctrl", "control": combo.control = true
            default: throw CommandError("key: unknown modifier \(part)")
            }
        }
        return combo
    }

    private static func tokenize(_ line: String) throws -> [Token] {
        var tokens: [Token] = []
        var iterator = line.makeIterator()
        var word = ""
        func flush() { if !word.isEmpty { tokens.append(.word(word)); word = "" } }

        while let character = iterator.next() {
            if character == "\"" {
                flush()
                var text = "", closed = false
                while let next = iterator.next() {
                    if next == "\"" { closed = true; break }
                    guard next == "\\" else { text.append(next); continue }
                    switch iterator.next() {
                    case "n": text.append("\n")
                    case "t": text.append("\t")
                    case let other?: text.append(other)
                    case nil: throw CommandError("unfinished text")
                    }
                }
                guard closed else { throw CommandError("unfinished text") }
                tokens.append(.text(text))
            } else if character.isWhitespace {
                flush()
            } else {
                word.append(character)
            }
        }
        flush()
        return tokens
    }
}

/// Turns streamed text into commands. A line is released only once its newline arrives,
/// or when the caller confirms the reply ended normally.
public struct CommandStream: Sendable {
    private var buffer = ""

    public init() {}

    public mutating func feed(_ text: String) -> [ParsedLine] {
        buffer += text
        var lines: [ParsedLine] = []
        while let end = buffer.firstIndex(where: \.isNewline) {
            if let line = Self.line(String(buffer[..<end])) { lines.append(line) }
            buffer = String(buffer[buffer.index(after: end)...])
        }
        return lines
    }

    public mutating func finish() -> [ParsedLine] {
        defer { buffer = "" }
        return Self.line(buffer).map { [$0] } ?? []
    }

    private static func line(_ raw: String) -> ParsedLine? {
        let source = raw.trimmingCharacters(in: .whitespaces)
        guard !source.isEmpty, !source.hasPrefix("```") else { return nil }
        do { return ParsedLine(source: source, result: .success(try CommandParser.parse(source))) }
        catch let error as CommandError { return ParsedLine(source: source, result: .failure(error)) }
        catch { return ParsedLine(source: source, result: .failure(CommandError("\(error)"))) }
    }
}

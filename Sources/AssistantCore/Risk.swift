import CoreGraphics
import Foundation

public enum Risk: Sendable, Equatable {
    case safe
    case confirm(String)
    case blocked(String)
}

/// Local checks that never rely on the model's judgement. Labels are matched in English for now.
public struct RiskRules: Sendable {
    public var blockedApps: Set<String>
    public var coordinates: CoordinateSpace

    public init(blockedApps: Set<String> = [], coordinates: CoordinateSpace = .pixels) {
        self.blockedApps = blockedApps
        self.coordinates = coordinates
    }

    private static let riskyWords: Set<String> = [
        "send", "post", "publish", "submit", "reply", "tweet", "buy", "pay", "purchase", "order", "checkout", "subscribe", "donate",
        "transfer", "delete", "remove", "erase", "trash", "discard", "uninstall", "install", "share", "invite", "authorize", "allow",
        "grant", "sign", "confirm", "accept", "agree", "book", "reserve", "reset", "format", "replace", "overwrite", "unsubscribe",
        "deactivate", "disable", "airdrop", "upload",
    ]
    private static let riskyPhrases = ["place order", "check out", "empty bin", "move to bin", "don't save", "don’t save", "log out", "shut down"]
    private static let messageWords: Set<String> = ["message", "imessage", "reply", "comment", "chat", "compose", "tweet", "post", "whatsapp"]
    private static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty",
    ]
    private static let settings = "com.apple.systempreferences"

    public func assess(_ command: Command, in snapshot: Snapshot) -> Risk {
        switch command {
        // Those about the memory never touch the Mac.
        case .say, .ask, .answer, .done, .fail, .ignore, .own, .memory, .save, .recall, .wait, .mark, .clearMarks, .watch, .draw: return .safe
        case .url(let raw, _, _):
            guard let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else {
                return .blocked("Only web links can be opened")
            }
            return .safe
        case .open: return .safe
        default: break
        }
        if blockedApps.contains(snapshot.bundleID) { return .blocked("\(snapshot.appName) is on your blocked list") }

        switch command {
        case .click(let kind, let target):
            if snapshot.bundleID == Self.settings { return .confirm("Change something in System Settings") }
            return kind == .right ? .safe : pointer(target, in: snapshot)
        case .drag(let from, let to):
            if case .confirm(let reason) = pointer(to, in: snapshot) { return .confirm(reason) }
            return pointer(from, in: snapshot)
        // Where the button goes down decides what is pressed.
        case .stroke(let points), .shade(let points, _): return pointer(.point(points[0], "canvas"), in: snapshot)
        case .type(let text, let id): return typing(text, into: id.flatMap(snapshot.element) ?? snapshot.focused, in: snapshot)
        case .fill(let text, let id): return typing(text, into: snapshot.element(id), in: snapshot)
        case .key(let combo): return key(combo, in: snapshot)
        default: return .safe
        }
    }

    static func isRisky(_ label: String) -> Bool {
        let lower = label.lowercased()
        return !words(lower).isDisjoint(with: riskyWords) || riskyPhrases.contains { lower.contains($0) }
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init))
    }

    private func pointer(_ target: Target, in snapshot: Snapshot) -> Risk {
        var labels: [String] = []
        switch target {
        case .element(let id):
            // Text and fields are read or focused by a click, so only their role matters.
            if let element = snapshot.element(id), !element.isTextInput { labels.append(element.label) }
        case .point(let point, let description):
            labels.append(description)
            if let screen = snapshot.screenPoint(fromModel: point, space: coordinates), let hit = snapshot.element(at: screen), !hit.isTextInput {
                labels.append(hit.label)
            }
        }
        // Long labels are content such as a message preview, not a button name.
        return labels.first { $0.count <= 60 && Self.isRisky($0) }.map { .confirm("Press “\($0)”") } ?? .safe
    }

    private func typing(_ text: String, into element: ScreenElement?, in snapshot: Snapshot) -> Risk {
        if element?.isSecure == true { return .blocked("Passwords are yours to type") }
        return text.contains(where: \.isNewline) ? submit(from: element, in: snapshot, multiline: element?.role == "textarea") : .safe
    }

    private func key(_ combo: KeyCombo, in snapshot: Snapshot) -> Risk {
        if snapshot.focused?.isSecure == true, combo.key != "tab", combo.key != "escape" { return .blocked("Passwords are yours to type") }
        let isEditing = snapshot.focused?.isTextInput == true
        switch combo.key {
        case "return":
            if combo.command { return .confirm("Press \(combo.display) in \(snapshot.appName)") }
            return combo.shift ? .safe : submit(from: snapshot.focused, in: snapshot, multiline: false)
        case "space":
            if !isEditing, let label = snapshot.focused?.label, Self.isRisky(label) { return .confirm("Press “\(label)”") }
            return .safe
        case "delete", "forwarddelete":
            return isEditing && !combo.command ? .safe : .confirm("Delete in \(snapshot.appName)")
        case "d" where combo.command && combo.shift: return .confirm("Press \(combo.display) in \(snapshot.appName)")
        default: return .safe
        }
    }

    private func submit(from element: ScreenElement?, in snapshot: Snapshot, multiline: Bool) -> Risk {
        if Self.terminals.contains(snapshot.bundleID) { return .confirm("Run a command in \(snapshot.appName)") }
        if let element, !Self.words(element.label).isDisjoint(with: Self.messageWords) {
            return .confirm("Send from \(snapshot.appName)")
        }
        if multiline { return .safe }
        if let element, !element.isTextInput, Self.isRisky(element.label) { return .confirm("Press “\(element.label)”") }
        if Self.isRisky(snapshot.defaultButton) { return .confirm("Press “\(snapshot.defaultButton)”") }
        return .safe
    }
}

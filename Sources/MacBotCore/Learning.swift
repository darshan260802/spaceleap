import Foundation

/// One thing the runner did, with enough to find the same target again.
public struct TrailStep: Sendable, Equatable {
    public var command: Command
    public var target: Step.Target?
}

/// A request that worked, kept so the next one like it needs no model.
public struct Lesson: Codable, Sendable, Equatable, Identifiable {
    /// The request in plain lowercase words, with `slot` where the changing part goes.
    public var pattern: String
    public var steps: [Step]
    public var summary: String
    public var startApp: String?
    public var endApp: String
    public var id: String { pattern }

    static let slot = "⟦x⟧"
    static let encodedSlot = "⟦x+⟧"

    /// Returns nil when repeating the steps blindly could be wrong, or when they contain text the user didn't say.
    public static func make(from request: String, trail: [TrailStep], startApp: String, endApp: String, summary: String) -> Lesson? {
        guard !trail.isEmpty, trail.count <= 12 else { return nil }
        let words = Instant.normal(request)
        guard words.count <= 160 else { return nil }

        // The longest typed or searched text that also appears in the request becomes the changing part.
        let said = trail.compactMap { step -> String? in
            switch step.command {
            case .type(let text, _), .fill(let text, _): Instant.normal(text)
            case .url(let address, _): query(of: address).map(Instant.normal)
            default: nil
            }
        }
        let value = said.filter { $0.count >= 2 && words.components(separatedBy: $0).count == 2 }.max { $0.count < $1.count }
        var pattern = words
        if let value {
            pattern = words.replacingOccurrences(of: value, with: slot)
            // "play X" is too open to trust. "search X on youtube" is not.
            let fixed = pattern.replacingOccurrences(of: slot, with: " ").split(separator: " ")
            guard fixed.count >= 2 else { return nil }
        }

        var steps: [Step] = []
        for item in trail {
            switch item.command {
            case .open(let name): steps.append(Step("open \(Instant.quoted(name))"))
            case .key(let combo): steps.append(Step("key \(combo.line)"))
            case .scroll(let direction, let amount, nil): steps.append(Step("scroll \(direction.rawValue) \(amount)"))
            case .click(let kind, .element):
                guard let target = item.target else { return nil }
                steps.append(Step("\(kind.rawValue) e0", target: target))
            case .type(let text, let id):
                guard let text = kept(text, value) else { return nil }
                if id != nil, item.target == nil { return nil }
                steps.append(Step("type\(id == nil ? "" : " e0") \(Instant.quoted(text))", target: id == nil ? nil : item.target))
            case .fill(let text, _):
                guard let text = kept(text, value), let target = item.target else { return nil }
                steps.append(Step("fill e0 \(Instant.quoted(text))", target: target))
            case .url(let address, let browser):
                guard let address = keptAddress(address, value) else { return nil }
                steps.append(Step("url \(Instant.quoted(address))" + (browser.map { " " + Instant.quoted($0) } ?? "")))
            case .hover, .look, .wait, .expect, .say: continue
            default: return nil
            }
        }
        guard let first = steps.first else { return nil }
        let isAnywhere = first.line.hasPrefix("open ") || first.line.hasPrefix("url ")
        let lesson = Lesson(pattern: pattern, steps: steps, summary: value == nil ? summary : "Done", startApp: isAnywhere ? nil : startApp, endApp: endApp)
        return lesson.isSelfContained ? lesson : nil
    }

    /// Whether the request itself names every app and site it leads to. "Search for cats" may have meant YouTube once
    /// because of what came before, but it must not mean YouTube for ever.
    public var isSelfContained: Bool {
        let said = pattern.replacingOccurrences(of: Self.slot, with: " ").filter { $0.isLetter || $0.isNumber }
        return steps.allSatisfy { step in
            guard let command = try? CommandParser.parse(step.line) else { return !step.line.hasPrefix("open ") && !step.line.hasPrefix("url ") }
            switch command {
            case .open(let app):
                return app.lowercased().split(separator: " ").contains { said.contains($0.filter { $0.isLetter || $0.isNumber }) }
            case .url(let address, _):
                let host = URLComponents(string: address.replacingOccurrences(of: Self.encodedSlot, with: "x"))?.host?.lowercased() ?? ""
                return host.split(separator: ".").dropLast().contains { $0 != "www" && $0.count >= 3 && said.contains($0) }
            default: return true
            }
        }
    }

    /// The steps for a new request, if it fits the pattern.
    public func plan(for request: String) -> LocalPlan? {
        let words = Instant.normal(request)
        var value = ""
        let parts = pattern.components(separatedBy: Self.slot)
        if parts.count == 2 {
            guard words.count > parts[0].count + parts[1].count, words.hasPrefix(parts[0]), words.hasSuffix(parts[1]) else { return nil }
            value = String(words.dropFirst(parts[0].count).dropLast(parts[1].count))
            // A joined-on second request would otherwise be typed as if it were part of the first.
            let extra = value.split(separator: " ")
            guard extra.count <= 10, !extra.contains("then"), !extra.contains("and") else { return nil }
        } else if words != pattern { return nil }

        let steps = steps.map { step in
            var step = step
            step.line = step.line.replacingOccurrences(of: Self.slot, with: String(Instant.quoted(value).dropFirst().dropLast()))
                .replacingOccurrences(of: Self.encodedSlot, with: Self.encoded(value))
            return step
        }
        return LocalPlan(steps: steps, summary: summary, startApp: startApp, endApp: endApp)
    }

    private static func kept(_ text: String, _ value: String?) -> String? {
        let hasReturn = text.hasSuffix("\n")
        let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value, Instant.normal(plain) == value { return slot + (hasReturn ? "\n" : "") }
        // A bare web address says nothing private. Any other typed text the user didn't say isn't stored.
        return plain.wholeMatch(of: /(https?:\/\/)?([a-z0-9-]+\.)+[a-z]{2,}\/?/.ignoresCase()) != nil ? text : nil
    }

    private static func keptAddress(_ address: String, _ value: String?) -> String? {
        guard var parts = URLComponents(string: address), parts.user == nil else { return nil }
        guard let found = query(of: address) else {
            guard parts.queryItems?.isEmpty ?? true, (parts.path.split(separator: "/").count) <= 1 else { return nil }
            parts.fragment = nil
            return parts.string
        }
        guard let value, Instant.normal(found) == value, let items = parts.percentEncodedQueryItems, items.count == 1 else { return nil }
        parts.percentEncodedQuery = nil
        parts.fragment = nil
        return parts.string.map { "\($0)?\(items[0].name)=\(encodedSlot)" }
    }

    /// The text of an address's only search field.
    private static func query(of address: String) -> String? {
        guard let items = URLComponents(string: address.replacingOccurrences(of: "+", with: "%20"))?.queryItems, items.count == 1 else { return nil }
        return items[0].value
    }

    private static func encoded(_ text: String) -> String {
        (text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.intersection(CharacterSet(charactersIn: "\u{0}"..."\u{7F}"))) ?? "")
    }
}

extension KeyCombo {
    var line: String { (command ? "cmd+" : "") + (control ? "ctrl+" : "") + (option ? "opt+" : "") + (shift ? "shift+" : "") + key }
}

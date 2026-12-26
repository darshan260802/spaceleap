import CoreGraphics
import Foundation
import AssistantCore

enum PointerSpeed: String, Codable, CaseIterable, Sendable {
    case instant, fast, relaxed

    var duration: Double {
        switch self {
        case .instant: 0
        case .fast: 0.12
        case .relaxed: 0.4
        }
    }
}

/// Sends mouse and keyboard events and remembers what is held, so everything can be let go at once.
actor InputDriver {
    /// Marks our own events, so the takeover monitor can tell them from the user's.
    static let marker: Int64 = 0x4D42_4F54

    private let source = CGEventSource(stateID: .privateState)
    private var heldButton: CGMouseButton?
    private var heldKeys: Set<CGKeyCode> = []
    var speed: PointerSpeed = .fast

    func set(speed: PointerSpeed) { self.speed = speed }

    private var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    private func send(_ event: CGEvent?) {
        event?.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        event?.post(tap: .cghidEventTap)
    }

    // MARK: Pointer

    func move(to point: CGPoint) async throws { try await glide(to: point, type: .mouseMoved, duration: speed.duration) }

    func click(_ kind: ClickKind, at point: CGPoint) async throws {
        try await move(to: point)
        let isRight = kind == .right
        let button: CGMouseButton = isRight ? .right : .left
        for count in 1...(kind == .double ? 2 : 1) {
            for isDown in [true, false] {
                let type: CGEventType = isRight ? (isDown ? .rightMouseDown : .rightMouseUp) : (isDown ? .leftMouseDown : .leftMouseUp)
                let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                event?.flags = []
                heldButton = isDown ? button : nil
                send(event)
                if isDown { try await Task.sleep(for: .milliseconds(12)) }
            }
        }
    }

    func drag(from: CGPoint, to: CGPoint) async throws {
        try await move(to: from)
        heldButton = .left
        send(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: from, mouseButton: .left))
        // Apps need a moment to recognise a drag at each end.
        try await Task.sleep(for: .milliseconds(80))
        try await glide(to: to, type: .leftMouseDragged, duration: max(0.25, speed.duration))
        try await Task.sleep(for: .milliseconds(80))
        releaseButton(at: to)
    }

    func scroll(_ direction: ScrollDirection, amount: Int, at point: CGPoint?) async throws {
        if let point { try await move(to: point) }
        let lines = Int32(amount)
        let (vertical, horizontal): (Int32, Int32) = switch direction {
        case .up: (lines, 0)
        case .down: (-lines, 0)
        case .left: (0, lines)
        case .right: (0, -lines)
        }
        send(CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: vertical, wheel2: horizontal, wheel3: 0))
    }

    private func glide(to end: CGPoint, type: CGEventType, duration: Double) async throws {
        let start = pointer
        let steps = Int(duration / 0.008)
        if steps > 1, hypot(end.x - start.x, end.y - start.y) > 4 {
            for step in 1..<steps {
                try Task.checkCancellation()
                let t = Double(step) / Double(steps), eased = 1 - pow(1 - t, 3)
                let point = CGPoint(x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased)
                send(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
                try await Task.sleep(for: .milliseconds(8))
            }
        }
        send(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: end, mouseButton: .left))
    }

    // MARK: Keyboard

    func press(_ combo: KeyCombo) async throws {
        guard let stroke = KeyMap.shared.stroke(for: combo.key) else { throw CommandError("this keyboard layout has no \(combo.key) key") }
        var flags: CGEventFlags = []
        if combo.command { flags.insert(.maskCommand) }
        if combo.shift || stroke.shift { flags.insert(.maskShift) }
        if combo.option { flags.insert(.maskAlternate) }
        if combo.control { flags.insert(.maskControl) }
        try await tap(stroke.code, flags: flags)
    }

    func type(_ text: String) async throws {
        for piece in Self.pieces(of: text) {
            try Task.checkCancellation()
            switch piece {
            case .key(let code): try await tap(code, flags: [])
            case .text(let units):
                for isDown in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown)
                    event?.flags = []
                    event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    send(event)
                }
                try await Task.sleep(for: .milliseconds(3))
            }
        }
    }

    private enum Piece { case text([UniChar]), key(CGKeyCode) }

    /// Events carry a limited amount of text, and a character must never be split across two of them.
    private static func pieces(of text: String) -> [Piece] {
        var pieces: [Piece] = [], units: [UniChar] = []
        func flush() { if !units.isEmpty { pieces.append(.text(units)); units = [] } }
        for character in text {
            if character.isNewline { flush(); pieces.append(.key(36)); continue }
            if character == "\t" { flush(); pieces.append(.key(48)); continue }
            if units.count + character.utf16.count > 16 { flush() }
            units += character.utf16
        }
        flush()
        return pieces
    }

    private func tap(_ code: CGKeyCode, flags: CGEventFlags) async throws {
        heldKeys.insert(code)
        let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
        down?.flags = flags
        send(down)
        defer {
            let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
            up?.flags = flags
            send(up)
            heldKeys.remove(code)
        }
        try await Task.sleep(for: .milliseconds(8))
    }

    // MARK: Release

    func releaseAll() {
        releaseButton(at: pointer)
        for code in heldKeys {
            let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
            up?.flags = []
            send(up)
        }
        heldKeys = []
    }

    private func releaseButton(at point: CGPoint) {
        guard let button = heldButton else { return }
        heldButton = nil
        send(CGEvent(mouseEventSource: source, mouseType: button == .right ? .rightMouseUp : .leftMouseUp, mouseCursorPosition: point, mouseButton: button))
    }
}

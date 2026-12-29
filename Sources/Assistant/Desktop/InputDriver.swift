import AppKit
@preconcurrency import ApplicationServices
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

/// Spaceleap's own pointer on the screen. Without one, the user's pointer does everything.
struct PointerShow: Sendable {
    var move: @Sendable (CGPoint, Double) async -> Void
    var press: @Sendable () async -> Void
    var hide: @Sendable () async -> Void
}

/// Sends mouse and keyboard events and remembers what is held, so everything can be let go at once.
actor InputDriver {
    /// Marks our own events, so the takeover monitor can tell them from the user's.
    static let marker: Int64 = 0x4D42_4F54

    private let source = CGEventSource(stateID: .privateState)
    private var heldButton: CGMouseButton?
    private var heldKeys: Set<CGKeyCode> = []
    var speed: PointerSpeed = .fast

    /// Set while Spaceleap has a pointer of its own. Events are then handed straight to the window they are for, and the user's pointer stays free.
    /// Only what can't work that way borrows it: hovering, dragging and drawing.
    private var show: PointerShow?
    /// The window its own pointer is working in, and where in it the pointer is.
    private var aim: ScreenWindow?
    private var place = CGPoint.zero
    /// Where the user's pointer was before it was borrowed. Nil while it isn't.
    private var home: CGPoint?
    /// Where it was taken.
    private var away = CGPoint.zero
    private var homecoming: Task<Void, Never>?

    func set(speed: PointerSpeed, show: PointerShow?) {
        self.speed = speed
        self.show = show
    }

    private var pointer: CGPoint { show == nil || home != nil ? CGEvent(source: nil)?.location ?? .zero : place }

    private func send(_ event: CGEvent?) {
        event?.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        event?.post(tap: .cghidEventTap)
    }

    /// Tells a window where in it an event happened. Without that, apps drop events that didn't come from the real pointer. It isn't part of the
    /// public interface, so it is looked up, and if a later macOS lacks it the user's pointer is borrowed.
    private static let setWindowPlace: (@convention(c) (CGEvent, CGPoint) -> Void)? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation")
        .map { unsafeBitCast($0, to: (@convention(c) (CGEvent, CGPoint) -> Void).self) }
    /// The number of the window an event belongs to.
    private static let windowField = CGEventField(rawValue: 51)!

    /// With the user's pointer, also a borrowed one, this is an ordinary event. With its own, the event goes to the window in `aim`, and the user's pointer stays free.
    private func sendMouse(_ event: CGEvent?) {
        guard show != nil, home == nil else { return send(event) }
        guard let event, let aim else { return }
        event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        event.setIntegerValueField(Self.windowField, value: Int64(aim.id))
        for field in [CGEventField.mouseEventWindowUnderMousePointer, .mouseEventWindowUnderMousePointerThatCanHandleThisEvent] { event.setIntegerValueField(field, value: Int64(aim.id)) }
        if event.type != .mouseMoved, event.type != .scrollWheel, event.getIntegerValueField(.mouseEventClickState) == 0 { event.setIntegerValueField(.mouseEventClickState, value: 1) }
        event.flags = []
        place = event.location
        Self.setWindowPlace?(event, CGPoint(x: place.x - aim.frame.minX, y: place.y - aim.frame.minY))
        event.postToPid(aim.processID)
    }

    // MARK: Pointer

    /// Apps learn from macOS that the pointer rests on something, and it only knows the real one. That has to stay where it is, so it goes home
    /// when the next step or the task ends it.
    func move(to point: CGPoint) async throws { try await approach(point, borrows: true) }

    private func approach(_ point: CGPoint, borrows: Bool = false) async throws {
        guard let show else { return try await glide(to: point, type: .mouseMoved, duration: speed.duration) }
        // What opened under a hovering pointer closes when it leaves, so the step after that still uses it.
        let window = borrows || home != nil ? nil : Self.window(at: point)
        guard let window else { return try await borrow(point, show) }
        aim = window
        await show.move(point, speed.duration)
        try Task.checkCancellation()
        place = point
        sendMouse(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
        await show.press()
    }

    /// macOS has one pointer of its own. It is taken for as long as the step lasts and then put back.
    private func borrow(_ point: CGPoint, _ show: PointerShow) async throws {
        await show.move(point, speed.duration)
        try Task.checkCancellation()
        // Taking the pointer in the middle of the user's own drag would drop what they hold.
        for _ in 0..<150 where CGEventSource.buttonState(.hidSystemState, button: .left) { try await Task.sleep(for: .milliseconds(20)) }
        homecoming?.cancel()
        if home == nil { home = pointer }
        away = point
        send(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
        await show.press()
    }

    private func goHome() {
        guard let place = home else { return }
        home = nil
        putPointer(at: place)
        // Our own last event may still be on its way, held up by whatever watches input. It takes the pointer back to the target
        // when it arrives. If it is found there, and only there, it goes home again.
        let away = away
        homecoming = Task {
            for wait in [6, 10, 16, 30, 60, 120] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled else { return }
                let now = pointer
                if hypot(now.x - away.x, now.y - away.y) < 1.5, hypot(place.x - away.x, place.y - away.y) > 3 { putPointer(at: place) }
            }
        }
    }

    private func putPointer(at place: CGPoint) {
        CGWarpMouseCursorPosition(place)
        // Otherwise macOS ignores the user's mouse for a quarter of a second.
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// Nil when nothing there can be reached without the user's pointer.
    private static func window(at point: CGPoint) -> ScreenWindow? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] ?? []
        let windows = list.compactMap { info -> ScreenWindow? in
            guard let id = info[kCGWindowNumber] as? Int, let pid = info[kCGWindowOwnerPID] as? pid_t, let bounds = info[kCGWindowBounds], let frame = CGRect(dictionaryRepresentation: bounds as! CFDictionary) else { return nil }
            return ScreenWindow(id: id, processID: pid, layer: info[kCGWindowLayer] as? Int ?? 0, frame: frame)
        }
        guard setWindowPlace != nil else { return nil }
        return WindowPick.window(at: point, owner: element(at: point)?.processID, own: ProcessInfo.processInfo.processIdentifier, in: windows)
    }

    private static func element(at point: CGPoint) -> AXNode? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var found: AXUIElement?
        return AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success ? found.map(AXNode.init) : nil
    }

    /// The menu bar belongs to macOS and not to a window of the app, so what is in it is pressed by name. False when it is something else.
    private func pressInMenuBar(at point: CGPoint) async throws -> Bool {
        guard let show, let node = Self.element(at: point), node.string(kAXRoleAttribute) == kAXMenuBarItemRole else { return false }
        await show.move(point, speed.duration)
        try Task.checkCancellation()
        await show.press()
        // An app that shows its menu answers only once the menu is closed.
        let result = AXUIElementPerformAction(node.ref, kAXPressAction as CFString)
        guard result == .success || result == .cannotComplete else { throw CommandError("that menu didn't open") }
        return true
    }

    func click(_ kind: ClickKind, at point: CGPoint) async throws {
        defer { goHome() }
        if kind == .click, try await pressInMenuBar(at: point) { return }
        try await approach(point)
        let isRight = kind == .right
        let button: CGMouseButton = isRight ? .right : .left
        for count in 1...(kind == .double ? 2 : 1) {
            for isDown in [true, false] {
                let type: CGEventType = isRight ? (isDown ? .rightMouseDown : .rightMouseUp) : (isDown ? .leftMouseDown : .leftMouseUp)
                let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                event?.flags = []
                heldButton = isDown ? button : nil
                sendMouse(event)
                if isDown || show != nil { try await Task.sleep(for: .milliseconds(isDown ? 12 : 4)) }
            }
        }
    }

    func drag(from: CGPoint, to: CGPoint) async throws {
        // macOS follows the real pointer when something is dropped.
        try await approach(from, borrows: true)
        defer { goHome() }
        heldButton = .left
        sendMouse(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: from, mouseButton: .left))
        // Apps need a moment to recognise a drag at each end.
        try await Task.sleep(for: .milliseconds(80))
        try await glide(to: to, type: .leftMouseDragged, duration: max(0.25, speed.duration))
        try await Task.sleep(for: .milliseconds(80))
        releaseButton(at: to)
    }

    /// Moves with the button held through every point. Pages look at the pointer about 60 times a second, so it isn't moved faster than they can follow.
    func stroke(_ path: [CGPoint]) async throws {
        guard let first = path.first, let last = path.last else { return }
        await show?.move(first, 0.03)
        let usual = speed
        speed = .instant
        defer { speed = usual }
        // Many canvases draw only while the real button is held.
        try await approach(first, borrows: true)
        defer { goHome() }
        try await Task.sleep(for: .milliseconds(12))
        heldButton = .left
        sendMouse(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: first, mouseButton: .left))
        try await Task.sleep(for: .milliseconds(20))
        var ran = 0.0, before = first
        for point in path.dropFirst() {
            // On Stop, the button is let go by `releaseAll`.
            try Task.checkCancellation()
            sendMouse(CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left))
            away = point
            ran += hypot(point.x - before.x, point.y - before.y)
            before = point
            if ran >= 14 {
                ran = 0
                await show?.move(point, 0)
                try await Task.sleep(for: .milliseconds(7))
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        releaseButton(at: last)
        try await Task.sleep(for: .milliseconds(12))
    }

    func scroll(_ direction: ScrollDirection, amount: Int, at point: CGPoint?) async throws {
        if let point { try await approach(point) }
        defer { goHome() }
        let lines = Int32(amount)
        let (vertical, horizontal): (Int32, Int32) = switch direction {
        case .up: (lines, 0)
        case .down: (-lines, 0)
        case .left: (0, lines)
        case .right: (0, -lines)
        }
        let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: vertical, wheel2: horizontal, wheel3: 0)
        guard show != nil, let point else { return send(event) }
        if home == nil { event?.location = point }
        sendMouse(event)
        // It goes to whatever is under the pointer when it arrives.
        if home != nil { try await Task.sleep(for: .milliseconds(12)) }
    }

    private func glide(to end: CGPoint, type: CGEventType, duration: Double) async throws {
        let start = pointer
        let steps = Int(duration / 0.008)
        if steps > 1, hypot(end.x - start.x, end.y - start.y) > 4 {
            for step in 1..<steps {
                try Task.checkCancellation()
                let t = Double(step) / Double(steps), eased = 1 - pow(1 - t, 3)
                let point = CGPoint(x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased)
                sendMouse(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
                away = point
                await show?.move(point, 0)
                try await Task.sleep(for: .milliseconds(8))
            }
        }
        away = end
        sendMouse(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: end, mouseButton: .left))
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

    func releaseAll() async {
        releaseButton(at: pointer)
        goHome()
        await show?.hide()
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
        sendMouse(CGEvent(mouseEventSource: source, mouseType: button == .right ? .rightMouseUp : .leftMouseUp, mouseCursorPosition: point, mouseButton: button))
    }
}

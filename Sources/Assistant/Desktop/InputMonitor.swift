import AssistantCore
import CoreGraphics
import Foundation

/// Watches for the user taking over and for the stop key. Events pass through untouched and are never stored.
final class InputMonitor: @unchecked Sendable {
    /// `touched` is false when only the pointer moved.
    enum Signal: Sendable { case stop, userActive(touched: Bool) }

    private let onSignal: @Sendable (Signal) -> Void
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var stopKey = StopKey()
    private var taps = TapCounter(gap: 1)
    /// When the stop key went down, if it is a modifier and nothing else has joined in.
    private var downSince: CGEventTimestamp?
    private var lastReport: CGEventTimestamp = 0
    private var ignoresKeyboard = false
    private var ignoresMovement = false
    private var travel: Int64 = 0
    private var lastMove: CGEventTimestamp = 0

    init(onSignal: @escaping @Sendable (Signal) -> Void) { self.onSignal = onSignal }

    /// Typing into Spaceleap itself is steering, not taking over.
    func setIgnoresKeyboard(_ value: Bool) { lock.withLock { ignoresKeyboard = value } }

    /// While Spaceleap has a pointer of its own, the user is free to move theirs.
    func setIgnoresMovement(_ value: Bool) { lock.withLock { ignoresMovement = value } }

    func setStopKey(_ value: StopKey) {
        lock.withLock {
            guard stopKey != value else { return }
            stopKey = value
            // Modifiers are pressed all day, so theirs have to follow each other closely.
            taps = TapCounter(gap: value.key.flag == nil ? 1 : 0.45)
            downSince = nil
        }
    }

    func start() -> Bool {
        if lock.withLock({ tap != nil }) { return true }
        let types: [CGEventType] = [.keyDown, .flagsChanged, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let callback: CGEventTapCallBack = { _, type, event, context in
            if let context { Unmanaged<InputMonitor>.fromOpaque(context).takeUnretainedValue().handle(type, event) }
            return Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                                           callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        lock.withLock { tap = port }

        // Its own thread, so a busy interface never delays the user's input.
        // The thread keeps this object alive until the run loop ends, since the tap points at it.
        let thread = Thread { [self] in
            guard let port = self.lock.withLock({ self.tap }) else { return }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
            self.lock.withLock { self.runLoop = CFRunLoopGetCurrent() }
            CFRunLoopRun()
        }
        thread.name = "app.spaceleap.input-monitor"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    func stop() {
        lock.withLock {
            if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
            if let runLoop { CFRunLoopStop(runLoop) }
            tap = nil
            runLoop = nil
        }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.withLock { if let tap { CGEvent.tapEnable(tap: tap, enable: true) } }
            return
        }
        guard event.getIntegerValueField(.eventSourceUserData) != InputDriver.marker else { return }

        let now = event.timestamp
        let signal: Signal? = lock.withLock {
            let isStopKey = event.getIntegerValueField(.keyboardEventKeycode) == Int64(stopKey.key.code)
            if type == .flagsChanged {
                if isStopKey, let flag = stopKey.key.flag, releasedAlone(event.flags, flag, now) { return pressedStop(at: now) }
                return nil
            }
            if type != .mouseMoved, stopKey.key.flag != nil {
                // It was part of a shortcut or a click.
                downSince = nil
                taps.reset()
            }
            if type == .keyDown {
                if isStopKey, event.getIntegerValueField(.keyboardEventAutorepeat) == 0, let stop = pressedStop(at: now) { return stop }
                if ignoresKeyboard { return nil }
            }
            if type == .mouseMoved {
                if ignoresMovement { return nil }
                let distance = abs(event.getIntegerValueField(.mouseEventDeltaX)) + abs(event.getIntegerValueField(.mouseEventDeltaY))
                // A bump of the desk is not taking over, so only a deliberate movement counts.
                travel = now - lastMove > 300_000_000 ? distance : travel + distance
                lastMove = now
                if travel < 40 { return nil }
            }
            let touched = type != .mouseMoved
            guard touched || now - lastReport > 100_000_000 else { return nil }
            lastReport = now
            return .userActive(touched: touched)
        }
        if let signal { onSignal(signal) }
    }

    // Both are only called with the lock held.

    /// True when a modifier comes up after a short press by itself.
    private func releasedAlone(_ flags: CGEventFlags, _ flag: CGEventFlags, _ now: CGEventTimestamp) -> Bool {
        let held = flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
        defer { downSince = held == flag ? now : nil }
        return held.isEmpty && downSince.map { now - $0 < 300_000_000 } == true
    }

    private func pressedStop(at now: CGEventTimestamp) -> Signal? {
        guard taps.pressed(at: Double(now) / 1_000_000_000) >= stopKey.presses else { return nil }
        taps.reset()
        return .stop
    }
}

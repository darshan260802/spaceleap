import Carbon.HIToolbox
import os

/// Finds the physical key for a character on the user's current keyboard layout, so ⌘Z is ⌘Z on every layout.
final class KeyMap: Sendable {
    struct Stroke: Sendable { let code: CGKeyCode; let shift: Bool }

    static let shared = KeyMap()

    private static let named: [String: Int] = [
        "return": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "delete": kVK_Delete, "forwarddelete": kVK_ForwardDelete, "escape": kVK_Escape,
        "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow, "home": kVK_Home, "end": kVK_End,
        "pageup": kVK_PageUp, "pagedown": kVK_PageDown, "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6,
        "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]
    private let characters = OSAllocatedUnfairLock(initialState: [String: Stroke]())

    func stroke(for key: String) -> Stroke? {
        if let code = Self.named[key] { return Stroke(code: CGKeyCode(code), shift: false) }
        return characters.withLock { $0[key.lowercased()] ?? $0[key] }
    }

    /// Text Input Sources must be read on the main thread.
    @MainActor func reload() {
        let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var map: [String: Stroke] = [:]
        data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            for shift in [false, true] {
                for code in UInt16(0)..<128 where !(65...92).contains(code) {
                    var dead: UInt32 = 0, length = 0
                    var characters = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), shift ? UInt32(shiftKey >> 8) : 0, UInt32(LMGetKbdType()),
                                                OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &characters)
                    guard status == noErr, length == 1, characters[0] > 32, characters[0] != 127 else { continue }
                    let text = String(utf16CodeUnits: characters, count: length)
                    if map[text] == nil { map[text] = Stroke(code: CGKeyCode(code), shift: shift) }
                }
            }
        }
        let result = map
        characters.withLock { $0 = result }
    }
}

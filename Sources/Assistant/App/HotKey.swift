import Carbon.HIToolbox

/// A system-wide shortcut. Needs no permission because it only hears its own key.
@MainActor final class HotKey {
    static let shared = HotKey()
    var action: () -> Void = {}
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// Returns false if another app already owns the shortcut.
    @discardableResult func register(_ shortcut: Shortcut) -> Bool {
        if let key { UnregisterEventHotKey(key) }
        key = nil
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                MainActor.assumeIsolated { HotKey.shared.action() }
                return noErr
            }, 1, &type, nil, &handler)
        }
        let id = EventHotKeyID(signature: 0x4D42_4F54, id: 1)
        return RegisterEventHotKey(UInt32(kVK_Space), shortcut.modifiers, id, GetApplicationEventTarget(), 0, &key) == noErr
    }
}

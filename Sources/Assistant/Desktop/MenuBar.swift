import AppKit
@preconcurrency import ApplicationServices
import AssistantCore
import IOKit.ps
import os

/// The icons at the right of the menu bar. They belong to many apps, and none of them to the one in front.
enum MenuBar {
    private static let system: Set<String> = ["com.apple.controlcenter", "com.apple.MenuBarAgent", "com.apple.systemuiserver", "com.apple.TextInputMenuAgent", "com.apple.Spotlight"]
    private static let owners = OSAllocatedUnfairLock(initialState: (ids: Set<pid_t>(), time: Date.distantPast))

    /// `all` also asks other apps for theirs, which takes a moment the first time.
    static func items(on screen: CGRect, all: Bool) -> [AXItem] {
        let own = ProcessInfo.processInfo.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter { $0.processIdentifier != own && !$0.isTerminated }
        var found = apps.first { $0.bundleIdentifier == agent }.map { slots(of: $0.processIdentifier, on: screen) } ?? []
        // Up to macOS 26 every app lists its own.
        if found.isEmpty { found = extras(of: apps, all: all) }
        found = StatusItems.unique(found.map(\.element)).map { found[$0] }
        return found.filter { screen.contains($0.element.center) }.sorted { $0.element.frame.minX < $1.element.frame.minX }
    }

    private static let agent = "com.apple.MenuBarAgent"

    private static func item(_ entry: AXNode, slot: AXNode? = nil, app: (id: pid_t, name: String, isSystem: Bool)) -> AXItem? {
        guard var item = AccessibilityReader.describe(entry) ?? slot.flatMap(AccessibilityReader.describe) else { return nil }
        let name = StatusItems.name(title: entry.string(kAXTitleAttribute), description: entry.string(kAXDescriptionAttribute), value: item.element.value,
                                    identifier: entry.string(kAXIdentifierAttribute), app: app.name, isSystem: app.isSystem)
        if let slot, let frame = AccessibilityReader.frame(of: slot), !frame.isEmpty {
            // An app that doesn't answer still has its place in the bar.
            if item.element.frame.isEmpty || !frame.insetBy(dx: -4, dy: -4).contains(item.element.center) { item = AXItem(element: item.element, node: slot, axRole: item.axRole) }
            item.element.frame = frame
        }
        guard !name.label.isEmpty, !item.element.frame.isEmpty else { return nil }
        item.element.role = "icon"
        item.element.label = name.label
        item.element.value = name.value
        item.element.place = "menu bar"
        item.element.owner = app.id
        return item
    }

    /// From macOS 27 on one process draws every icon. It has a window per display, holding a slot per icon, and in the slot is
    /// either one of macOS's own, inside a host view, or another app's button.
    private static func slots(of id: pid_t, on screen: CGRect) -> [AXItem] {
        let root = AXNode(ref: AXUIElementCreateApplication(id))
        AXUIElementSetMessagingTimeout(root.ref, 0.25)
        let slots = root.nodes(kAXWindowsAttribute).filter { AccessibilityReader.frame(of: $0).map(screen.intersects) ?? true }.flatMap { $0.nodes(kAXChildrenAttribute) }
        let found = OSAllocatedUnfairLock(initialState: [AXItem]())
        DispatchQueue.concurrentPerform(iterations: slots.count) { index in
            let slot = slots[index]
            AXUIElementSetMessagingTimeout(slot.ref, 0.1)
            guard var entry = slot.nodes(kAXChildrenAttribute).first else { return }
            if entry.string(kAXRoleAttribute) == kAXGroupRole, let inner = entry.nodes(kAXChildrenAttribute).first { entry = inner }
            let owner = entry.processID, app = NSRunningApplication(processIdentifier: owner), isSystem = owner == id || system.contains(app?.bundleIdentifier ?? "")
            guard let item = item(entry, slot: slot, app: (owner, app?.localizedName ?? "", isSystem)), item.element.label != "MenuBarAgent" else { return }
            found.withLock { $0.append(item) }
        }
        return found.withLock { $0 }
    }

    private static func extras(of apps: [NSRunningApplication], all: Bool) -> [AXItem] {
        let known = owners.withLock { $0 }, isFresh = known.time > .now - 60
        let asked = apps.filter { app in system.contains(app.bundleIdentifier ?? "") || (all && (!isFresh || known.ids.contains(app.processIdentifier))) }
            .map { (id: $0.processIdentifier, name: $0.localizedName ?? "", isSystem: system.contains($0.bundleIdentifier ?? "")) }
        let found = OSAllocatedUnfairLock(initialState: [pid_t: [AXItem]]())
        DispatchQueue.concurrentPerform(iterations: asked.count) { index in
            let app = asked[index], node = AXNode(ref: AXUIElementCreateApplication(app.id))
            AXUIElementSetMessagingTimeout(node.ref, app.isSystem ? 0.25 : 0.1)
            guard let bar = node.node(kAXExtrasMenuBarAttribute) else { return }
            let items = bar.nodes(kAXChildrenAttribute).compactMap { item($0, app: app) }
            found.withLock { $0[app.id] = items }
        }
        let result = found.withLock { $0 }
        if all, !isFresh { owners.withLock { $0 = (Set(result.filter { !$0.value.isEmpty }.keys), .now) } }
        return Array(result.values.joined())
    }

    /// Notes in the system log how many icons could be read, and the names of macOS's own, to tell when a macOS update moves them.
    static func check() {
        guard AXIsProcessTrusted() else { return }
        let start = ContinuousClock.now, items = items(on: .infinite, all: true)
        let named = items.filter { $0.element.owner.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }.map { system.contains($0) || $0 == agent } == true }
        Logger(subsystem: "app.spaceleap", category: "menubar").notice("\(items.count) icons in \(start.duration(to: .now) / .milliseconds(1), format: .fixed(precision: 0)) ms. macOS: \(named.map { "\($0.element.label) \(Int($0.element.frame.minX)),\(Int($0.element.frame.minY)) \(Int($0.element.frame.width))x\(Int($0.element.frame.height))" }.joined(separator: "; "), privacy: .public)")
    }

    /// The date and the battery, straight from macOS rather than read off a picture.
    static func facts() -> String {
        let now = Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute())
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return now }
        for source in list {
            guard let about = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any], about[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let level = about[kIOPSCurrentCapacityKey] as? Int, let full = about[kIOPSMaxCapacityKey] as? Int, full > 0 else { continue }
            let isPlugged = about[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            return "\(now). Battery \(level * 100 / full)%, \(about[kIOPSIsChargingKey] as? Bool == true ? "charging" : isPlugged ? "plugged in" : "not plugged in")"
        }
        return now
    }
}

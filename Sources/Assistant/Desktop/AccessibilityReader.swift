import AppKit
@preconcurrency import ApplicationServices
import AssistantCore

/// Accessibility references are thread-safe Core Foundation objects without a Sendable annotation.
struct AXNode: @unchecked Sendable, Equatable {
    let ref: AXUIElement
    static func == (a: AXNode, b: AXNode) -> Bool { CFEqual(a.ref, b.ref) }

    var processID: pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(ref, &pid)
        return pid
    }

    /// Reading our own windows would run interface code on the wrong thread and crash, so it is refused here for every caller.
    private var isOwn: Bool { processID == ProcessInfo.processInfo.processIdentifier }

    func value(_ name: String) -> CFTypeRef? {
        guard !isOwn else { return nil }
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(ref, name as CFString, &result) == .success ? result : nil
    }

    func string(_ name: String) -> String { value(name) as? String ?? "" }
    func nodes(_ name: String) -> [AXNode] { (value(name) as? [AXUIElement] ?? []).map(AXNode.init) }

    func node(_ name: String) -> AXNode? {
        guard let result = value(name), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return AXNode(ref: result as! AXUIElement)
    }

    /// Reads many attributes in one round trip to the other app.
    func values(_ names: [String]) -> [String: CFTypeRef]? {
        guard !isOwn else { return nil }
        var result: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(ref, names as CFArray, AXCopyMultipleAttributeOptions(), &result) == .success,
              let list = result as? [CFTypeRef], list.count == names.count else { return nil }
        var found: [String: CFTypeRef] = [:]
        for (name, item) in zip(names, list) {
            // Missing attributes come back as an error wrapped in an AXValue.
            if CFGetTypeID(item) == AXValueGetTypeID(), AXValueGetType(item as! AXValue) == .axError { continue }
            if CFGetTypeID(item) != CFNullGetTypeID() { found[name] = item }
        }
        return found
    }
}

struct FrontApp: Sendable {
    let name: String
    let bundleID: String
    let node: AXNode
    let processID: pid_t

    /// The app the user is working in. While one of Spaceleap's own windows is in front, that is the app behind it.
    static func current() -> FrontApp? {
        let own = ProcessInfo.processInfo.processIdentifier
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != own { return FrontApp(app) }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        for window in windows where window[kCGWindowLayer] as? Int == 0 {
            if let pid = window[kCGWindowOwnerPID] as? pid_t, pid != own, let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular {
                return FrontApp(app)
            }
        }
        return nil
    }

    init(_ app: NSRunningApplication) {
        let node = AXNode(ref: AXUIElementCreateApplication(app.processIdentifier))
        AXUIElementSetMessagingTimeout(node.ref, 0.25)
        self.node = node
        name = app.localizedName ?? "Unknown"
        bundleID = app.bundleIdentifier ?? ""
        processID = app.processIdentifier
    }

    /// Asks Electron apps to share their contents. Other apps ignore it.
    func exposeContents() {
        AXUIElementSetAttributeValue(node.ref, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    var focused: AXNode? { node.node(kAXFocusedUIElementAttribute) }
    var window: AXNode? { node.node(kAXFocusedWindowAttribute) ?? node.node(kAXMainWindowAttribute) }

    var defaultButton: String {
        guard let button = window?.node(kAXDefaultButtonAttribute) else { return "" }
        return AccessibilityReader.describe(button)?.element.label ?? ""
    }
}

struct AXItem: Sendable {
    var element: ScreenElement
    let node: AXNode
    let axRole: String
}

enum AccessibilityReader {
    static let maxElements = 400
    private static let timeLimit = Duration.milliseconds(250)

    private static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPositionAttribute,
        kAXSizeAttribute, kAXEnabledAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute, "AXURL",
    ]
    private static let roles: [String: String] = [
        kAXButtonRole: "button", kAXPopUpButtonRole: "popup", kAXMenuButtonRole: "popup", kAXCheckBoxRole: "checkbox", kAXRadioButtonRole: "radio",
        kAXTextFieldRole: "field", kAXTextAreaRole: "textarea", kAXComboBoxRole: "combobox", "AXLink": "link", kAXMenuItemRole: "menuitem",
        kAXMenuBarItemRole: "menu", kAXStaticTextRole: "text", kAXImageRole: "image", kAXSliderRole: "slider", kAXDisclosureTriangleRole: "disclosure",
        kAXIncrementorRole: "stepper", kAXColorWellRole: "colorwell", "AXHeading": "heading",
    ]
    private static let pressable: Set<String> = ["button", "link", "tab", "menuitem", "popup", "checkbox", "radio", "switch"]
    private static let leaves: Set<String> = [
        kAXCheckBoxRole, kAXRadioButtonRole, kAXTextFieldRole, kAXTextAreaRole, kAXStaticTextRole, kAXImageRole, kAXSliderRole,
        kAXDisclosureTriangleRole, kAXScrollBarRole, kAXValueIndicatorRole,
    ]

    /// Visible items in the focused window, then the menu bar and any open menu.
    static func read(_ app: FrontApp) -> [AXItem] { readPage(app).items }

    /// What is visible inside one window or panel.
    static func contents(of node: AXNode, clip: CGRect, limit: Int, for time: Duration) -> [AXItem] {
        var items: [AXItem] = [], page: URL?
        walk(node, clip: clip, into: &items, page: &page, limit: limit, deadline: ContinuousClock.now + time)
        return items
    }

    static func readPage(_ app: FrontApp) -> (items: [AXItem], page: URL?) {
        let deadline = ContinuousClock.now + timeLimit
        var items: [AXItem] = []
        var page: URL?
        let window = app.window
        if let window {
            walk(window, clip: frame(of: window) ?? .infinite, into: &items, page: &page, limit: maxElements - 60, deadline: deadline)
        }
        // Context menus hang off the app rather than the window.
        for child in app.node.nodes(kAXChildrenAttribute) where child.string(kAXRoleAttribute) == kAXMenuRole {
            walk(child, clip: .infinite, into: &items, page: &page, limit: maxElements, deadline: deadline + .milliseconds(100))
        }
        if let bar = app.node.node(kAXMenuBarAttribute) {
            for entry in bar.nodes(kAXChildrenAttribute) {
                guard let item = describe(entry), !item.element.label.isEmpty else { continue }
                items.append(item)
                if entry.value(kAXSelectedAttribute) as? Bool == true {
                    for menu in entry.nodes(kAXChildrenAttribute) {
                        walk(menu, clip: .infinite, into: &items, page: &page, limit: maxElements, deadline: deadline + .milliseconds(100))
                    }
                }
            }
        }

        // Until a browser shares its page, the address bar still says where it is.
        if page == nil, window != nil { page = items.lazy.compactMap { address($0.element) }.first }

        if let focused = app.focused {
            if let index = items.firstIndex(where: { $0.node == focused }) { items[index].element.isFocused = true }
            else if var item = describe(focused), item.element.role != "group" {
                item.element.isFocused = true
                items.append(item)
            }
        }
        for index in items.indices { items[index].element.id = "e\(index + 1)" }
        return (items, page)
    }

    private static func address(_ element: ScreenElement) -> URL? {
        guard element.isTextInput, element.role != "textarea", !element.isSecure else { return nil }
        return Site.address(shown: element.value)
    }

    /// The address a browser window is showing, found without reading the page's contents.
    static func page(in window: AXNode) -> URL? {
        var queue = [window], seen = 0
        while !queue.isEmpty, seen < 250 {
            let node = queue.removeFirst()
            seen += 1
            let role = node.string(kAXRoleAttribute)
            if role == "AXWebArea" { return node.value("AXURL") as? URL }
            if role == kAXTextFieldRole || role == kAXComboBoxRole, let found = describe(node).flatMap({ address($0.element) }) { return found }
            if !leaves.contains(role), role != kAXButtonRole { queue += node.nodes(kAXChildrenAttribute) }
        }
        return nil
    }

    static func describe(_ node: AXNode) -> AXItem? {
        guard let found = node.values(attributes), let axRole = found[kAXRoleAttribute] as? String else { return nil }
        let subrole = found[kAXSubroleAttribute] as? String ?? ""
        var role = roles[axRole] ?? "group"
        if subrole == kAXSearchFieldSubrole { role = "search" }
        if subrole == "AXSwitch" { role = "switch" }
        if subrole == "AXTabButton" { role = "tab" }
        let isSecure = subrole == kAXSecureTextFieldSubrole

        var value = ""
        if !isSecure, let raw = found[kAXValueAttribute] {
            if let text = raw as? String { value = String(text.prefix(500)) }
            else if ["checkbox", "switch", "radio", "tab"].contains(role), let number = raw as? Int { value = number == 1 ? "on" : "off" }
            else if let number = raw as? NSNumber { value = number.stringValue }
        }
        let names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute]
        var label = names.lazy.compactMap { found[$0] as? String }.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        if role == "text", label.isEmpty { label = value; value = "" }

        var element = ScreenElement(id: "", role: role, label: label, value: value, frame: rect(found) ?? .zero,
                                    isEnabled: found[kAXEnabledAttribute] as? Bool ?? true, isSecure: isSecure)
        if role == "link" { element.destination = found["AXURL"] as? URL }
        return AXItem(element: element, node: node, axRole: axRole)
    }

    /// The control under a point. Clicking the text inside a button should count as the button.
    static func hit(at point: CGPoint) -> AXItem? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success, let found else { return nil }
        let node = AXNode(ref: found)
        guard var item = describe(node) else { return nil }
        var parent = node.node(kAXParentAttribute)
        for _ in 0..<3 where ["text", "image", "group"].contains(item.element.role) {
            guard let next = parent, var outer = describe(next) else { break }
            if ["button", "link", "popup", "menuitem", "tab"].contains(outer.element.role) {
                if outer.element.label.isEmpty { outer.element.label = item.element.label }
                item = outer
                break
            }
            parent = next.node(kAXParentAttribute)
        }
        return item
    }

    static func isVisible(_ node: AXNode, at point: CGPoint) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success, let found else { return false }
        var current: AXNode? = AXNode(ref: found)
        for _ in 0..<8 {
            guard let here = current else { return false }
            if here == node { return true }
            current = here.node(kAXParentAttribute)
        }
        return false
    }

    private static func walk(_ node: AXNode, clip: CGRect, into items: inout [AXItem], page: inout URL?, limit: Int,
                             deadline: ContinuousClock.Instant, depth: Int = 0) {
        guard items.count < limit, depth < 60, ContinuousClock.now < deadline, var item = describe(node) else { return }
        let frame = item.element.frame
        // Browsers report items below the fold as slivers along the window's edge. They can't be seen or clicked.
        let visible = frame.intersection(clip)
        let isVisible = !visible.isNull && visible.width >= 4 && visible.height >= 4
        if !frame.isEmpty, !isVisible { return }

        // The outermost web area is the page itself. Those inside it are embedded frames.
        if page == nil, item.axRole == "AXWebArea" { page = node.value("AXURL") as? URL }
        let start = items.count
        let isListed = isVisible && item.element.role != "group"
        if isListed {
            item.element.frame = frame.intersection(clip)
            items.append(item)
        }
        guard !leaves.contains(item.axRole) else {
            if isListed, item.element.label.isEmpty, ["text", "image"].contains(item.element.role) { items.removeLast() }
            return
        }

        let inner = [kAXScrollAreaRole, "AXWebArea"].contains(item.axRole) && isVisible ? clip.intersection(frame) : clip
        for child in children(of: node, role: item.axRole) {
            walk(child, clip: inner, into: &items, page: &page, limit: limit, deadline: deadline, depth: depth + 1)
        }

        // An unnamed button takes its name from the text inside it, which then need not be listed twice.
        if isListed, item.element.label.isEmpty, items.count > start + 1 {
            let inside = items[(start + 1)...]
            let text = inside.filter { ["text", "image", "heading"].contains($0.element.role) }.map(\.element.label).joined(separator: " ")
            items[start].element.label = String(text.prefix(120))
        }
        // Text already in a control's name would only make the list longer.
        if isListed, pressable.contains(item.element.role), items.count > start + 1 {
            let name = items[start].element.label
            let isRepeat = items[(start + 1)...].allSatisfy {
                ["text", "image", "heading"].contains($0.element.role) && (name.count >= 120 || name.localizedCaseInsensitiveContains($0.element.label))
            }
            if isRepeat { items.removeSubrange((start + 1)...) }
        }
    }

    /// Long lists can hold thousands of rows, so only the visible ones are requested.
    private static func children(of node: AXNode, role: String) -> [AXNode] {
        if role == kAXTableRole || role == kAXOutlineRole {
            let rows = node.nodes(kAXVisibleRowsAttribute)
            if !rows.isEmpty { return rows }
        }
        if role == kAXListRole {
            let visible = node.nodes(kAXVisibleChildrenAttribute)
            if !visible.isEmpty { return visible }
        }
        return node.nodes(kAXChildrenAttribute)
    }

    static func frame(of node: AXNode) -> CGRect? {
        node.values([kAXPositionAttribute, kAXSizeAttribute]).flatMap(rect)
    }

    private static func rect(_ found: [String: CFTypeRef]) -> CGRect? {
        guard let position = found[kAXPositionAttribute], let extent = found[kAXSizeAttribute],
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(extent) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(extent as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
}

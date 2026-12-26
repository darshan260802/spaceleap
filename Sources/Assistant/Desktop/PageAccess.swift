import AppKit
@preconcurrency import ApplicationServices

/// Chromium browsers share only their toolbar until an assistive app announces itself, and then need about two seconds
/// to prepare the page. Spaceleap announces itself when it is opened and withdraws once it has been idle for a while,
/// because sharing costs the browser a little work.
struct PageAccess {
    private static let attribute = "AXEnhancedUserInterface"
    private static let browsers: Set<String> = [
        "com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly", "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "com.microsoft.edgemac", "company.thebrowser.Browser", "company.thebrowser.dia", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        "org.chromium.Chromium", "ai.perplexity.comet", "com.openai.atlas",
    ]
    /// Browsers this copy of Spaceleap switched on. One that was already on belongs to another assistive app.
    private var enabled: Set<pid_t> = []

    mutating func announce() {
        for app in NSWorkspace.shared.runningApplications where Self.browsers.contains(app.bundleIdentifier ?? "") { announce(to: FrontApp(app)) }
    }

    mutating func announce(to app: FrontApp) {
        guard Self.browsers.contains(app.bundleID), !enabled.contains(app.processID), app.node.value(Self.attribute) as? Bool != true else { return }
        // The browser reports an error here even though it accepts the change, so the result says nothing.
        AXUIElementSetAttributeValue(app.node.ref, Self.attribute as CFString, kCFBooleanTrue)
        enabled.insert(app.processID)
    }

    mutating func withdraw() {
        for pid in enabled { AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), Self.attribute as CFString, kCFBooleanFalse) }
        enabled = []
    }
}

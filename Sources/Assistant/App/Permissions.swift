import AppKit
@preconcurrency import ApplicationServices
import Observation

@MainActor @Observable final class Permissions {
    private(set) var screen = CGPreflightScreenCaptureAccess()
    private(set) var accessibility = AXIsProcessTrusted()
    var allGranted: Bool { screen && accessibility }

    func refresh() {
        screen = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
    }

    func requestScreen() {
        if !CGRequestScreenCaptureAccess() { open("Privacy_ScreenCapture") }
    }

    func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) { open("Privacy_Accessibility") }
    }

    private func open(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

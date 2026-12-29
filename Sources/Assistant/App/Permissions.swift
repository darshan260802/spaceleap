import AppKit
@preconcurrency import ApplicationServices
import AVFoundation
import Observation

@MainActor @Observable final class Permissions {
    private(set) var screen = CGPreflightScreenCaptureAccess()
    private(set) var accessibility = AXIsProcessTrusted()
    /// Only needed for talking, so typing works without it.
    private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    var allGranted: Bool { screen && accessibility }

    func refresh() {
        screen = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
        microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    func requestScreen() {
        if !CGRequestScreenCaptureAccess() { open("Privacy_ScreenCapture") }
    }

    func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) { open("Privacy_Accessibility") }
    }

    func requestMicrophone() {
        // macOS asks only once. After a no, it can only be changed in System Settings.
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else { return open("Privacy_Microphone") }
        Task { _ = await AVCaptureDevice.requestAccess(for: .audio) }
    }

    private func open(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

import AssistantCore
import AppKit
import SwiftUI

// A second copy of the app that only runs one drawing program and leaves.
if CommandLine.arguments.dropFirst().first == DrawingProcess.argument { DrawingProcess.serve() }
// Another one that only holds the speech model.
if CommandLine.arguments.dropFirst().first == TranscriberProcess.argument { TranscriberProcess.serve() }
// And one that only holds the voice for replies.
if CommandLine.arguments.dropFirst().first == SpeechProcess.argument { SpeechProcess.serve() }
if CommandLine.arguments.dropFirst().first == TranscriberProcess.namesArgument { TranscriberProcess.serveNames() }

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var model: AppModel!
    private var panel: LauncherPanel!
    private var statusItem: NSStatusItem!
    private let ink = Ink()
    private let cursor = OwnCursor()
    private var settingsWindow: NSWindow?
    private var setupWindow: NSWindow?
    private var drawingsWindow: NSWindow?
    private var updateWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Theme.registerFonts()
        model = AppModel(hooks: DesktopHooks(
            ownsKeyboard: { [weak self] in await self?.panel.ownsKeyboard ?? false },
            makeRoom: { [weak self] point in await self?.panel.makeRoom(for: point) },
            draw: { [weak self] request in await self?.draw(request) },
            stepAside: { [weak self] in await self?.ink.stepAside() },
            clearDrawings: { [weak self] in await self?.ink.clear() },
            erase: { [weak self] name in await self?.ink.erase(name) ?? false },
            drawings: { [weak self] in await self?.ink.drawings ?? [] },
            pointer: PointerShow(move: { [weak self] in await self?.cursor.move(to: $0, duration: $1) }, press: { [weak self] in await self?.cursor.press() },
                                 hide: { [weak self] in await self?.cursor.hide() })
        ))
        panel = LauncherPanel(model: model)
        model.onPhaseChange = { [weak self] in self?.panel.phaseChanged() }
        model.showDrawings = { [weak self] in self?.showDrawings() }
        model.showSettings = { [weak self] in self?.showWhatIsMissing() }
        model.showSettingsPage = { [weak self] in self?.showSettings($0) }
        model.showSetup = { [weak self] in self?.showSetup() }
        model.updater.onFound = { [weak self] in self?.showUpdate() }
        model.clearDrawings = { [weak self] all in all ? self?.ink.clear() : self?.ink.clearPassing() }
        model.ownPointer = { [weak self] in self?.cursor.spot }
        cursor.isTrusted = { [weak self] in self?.model.allowsEverything ?? false }
        model.drawings = { [weak self] in self?.ink.drawings ?? [] }
        model.hasLastingDrawings = { [weak self] in self?.ink.hasLasting ?? false }
        ink.isBusy = { [weak self] in self?.model.phase.isRunning ?? false }
        ink.obstacle = { [weak self] in self?.panel.screenRect }
        model.closeLauncher = { [weak self] in self?.panel.dismiss() }
        model.showLauncher = { [weak self] in self?.panel.showQuietly() ?? false }
        model.closeWindows = { [weak self] in
            self?.settingsWindow?.close()
            self?.setupWindow?.close()
            NSApp.deactivate()
        }
        HotKey.shared.action = { [weak self] in self?.panel.toggle() }
        makeMenus()
        model.start()
        // On a new Mac, and once after updating from a version without it.
        if model.settings.setup.isDue { showSetup() }
        // Test builds open where there is something to test.
        else if let page = (Bundle.main.infoDictionary?["OpensSettingsPage"] as? String).flatMap(SettingsPage.init) { showSettings(page) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        model.settings.setup.isDue ? showSetup() : panel.summon()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.stopAll()
        Task {
            await model.memory.keeper.flush()
            await model.leaveBrowsers()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func draw(_ request: InkRequest) {
        ink.add(request)
        // Letters written on a board aren't for reading out.
        if case .text = request.shape { return }
        model.speak(request.label)
    }

    // MARK: Windows

    /// Where to do what a task is still waiting for.
    private func showWhatIsMissing() {
        model.settings.setup.isDue ? showSetup() : showSettings(model.permissions.allGranted ? .model : .general)
    }

    private func showSettings(_ page: SettingsPage) {
        settingsWindow?.close()
        let window = window(SettingsView(model: model, page: page), title: "\(Brand.name) Settings")
        settingsWindow = window
        present(window)
    }

    private func showDrawings() {
        drawingsWindow?.close()
        let window = window(DrawingComparisonView(model: model), title: "Compare Drawings")
        drawingsWindow = window
        present(window)
    }

    private func showUpdate() {
        updateWindow?.close()
        let window = window(UpdateView(model: model, close: { [weak self] in self?.updateWindow?.close() }), title: "Software Update")
        updateWindow = window
        present(window)
    }

    private func showSetup() {
        // It takes the place of the settings, so nothing is changed in two windows at once.
        settingsWindow?.close()
        if let setupWindow, setupWindow.isVisible || setupWindow.isMiniaturized { return present(setupWindow) }
        let view = SetupView(model: model) { [weak self] finished in
            self?.endSetup()
            self?.setupWindow?.close()
            guard finished else { return }
            Task {
                // The closing window still passes the keyboard on, and the bar goes away when it loses it.
                try? await Task.sleep(for: .milliseconds(200))
                self?.panel.summon()
            }
        }
        let window = window(view, title: "Set Up \(Brand.name)")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        setupWindow = window
        present(window)
        // Otherwise the first text field is selected, and a stray key would replace what the user saved in it.
        Task { window.makeFirstResponder(nil) }
    }

    /// Finished or skipped, so it doesn't come back by itself.
    private func endSetup() {
        model.settings.setup.end()
        model.settings.hasFinishedWelcome = true
    }

    /// Only asked when the user closes a window. Quitting, or a task that needs the screen, leaves the setup unfinished.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === setupWindow { endSetup() }
        return true
    }

    private func window(_ view: some View, title: String) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.delegate = self
        // Open on the desktop the user is looking at, not the one it was last on.
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.center()
        return window
    }

    /// Menu bar apps are easily left behind other windows. While a window is open Spaceleap acts as a regular app,
    /// which puts it in front and in the app switcher.
    private func present(_ window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        // macOS may refuse to bring a background app forward, so the window floats until it has really been given focus.
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        Task {
            for _ in 0..<10 where !NSApp.isActive {
                // Closed in the meantime, so it must not come back.
                guard window.isVisible else { return }
                NSApp.activate(ignoringOtherApps: true)
                NSRunningApplication.current.activate(options: [.activateAllWindows])
                window.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .milliseconds(60))
            }
            if NSApp.isActive { window.level = .normal }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if NSApp.isActive { (notification.object as? NSWindow)?.level = .normal }
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        let isLast = ![settingsWindow, setupWindow, drawingsWindow, updateWindow].contains { $0 != nil && $0 !== closing && $0?.isVisible == true }
        if closing === drawingsWindow { model.drawingComparison.stop() }
        if isLast { NSApp.setActivationPolicy(.accessory) }
        // SwiftUI doesn't end the views of a closed window by itself. They save what was typed and stop their checks when they go.
        // Every window is made anew when it is shown. Later, because the button that closed it may still be at work.
        Task { closing?.contentViewController = nil }
    }

    // MARK: Menus

    private func makeMenus() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = MenuBarIcon.image
        statusItem.button?.setAccessibilityLabel("\(Brand.name)")
        let menu = NSMenu()
        menu.addItem(item("Open \(Brand.name)", #selector(openLauncher)))
        menu.addItem(item("Clear Drawings", #selector(clearDrawings)))
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        if model.updater.isAvailable { menu.addItem(item("Check for Updates…", #selector(checkForUpdates))) }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit \(Brand.name)", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
        statusItem.menu = menu

        // Without a main menu, copy and paste shortcuts do nothing in text fields.
        let main = NSMenu(), app = NSMenuItem(), edit = NSMenuItem(), file = NSMenuItem()
        app.submenu = NSMenu()
        app.submenu?.addItem(item("Settings…", #selector(openSettings), key: ","))
        app.submenu?.addItem(NSMenuItem(title: "Quit \(Brand.name)", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
        file.submenu = NSMenu(title: "File")
        file.submenu?.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w"))
        edit.submenu = NSMenu(title: "Edit")
        edit.submenu?.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        edit.submenu?.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        edit.submenu?.addItem(.separator())
        edit.submenu?.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut), keyEquivalent: "x"))
        edit.submenu?.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.submenu?.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste), keyEquivalent: "v"))
        edit.submenu?.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a"))
        main.items = [app, file, edit]
        NSApp.mainMenu = main
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func openLauncher() { panel.summon() }
    @objc private func clearDrawings() { ink.clear() }
    @objc private func checkForUpdates() { model.updater.check(byHand: true) }
    @objc private func openSettings() { showSettings(.general) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

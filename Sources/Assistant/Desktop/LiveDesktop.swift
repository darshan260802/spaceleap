import AppKit
@preconcurrency import ApplicationServices
import AssistantCore

/// Asks the interface to get out of the way when needed.
struct DesktopHooks: Sendable {
    /// True while the user is typing in one of Spaceleap's own windows.
    var ownsKeyboard: @Sendable () async -> Bool
    /// Moves Spaceleap's bar if it sits over this point.
    var makeRoom: @Sendable (CGPoint) async -> Void
    var draw: @Sendable (InkRequest) async -> Void = { _ in }
    /// Puts passing drawings away and lifts the sheet for a moment, so a click or a check meets only what is really there.
    var stepAside: @Sendable () async -> Void = {}
    var clearDrawings: @Sendable () async -> Void = {}
    var erase: @Sendable (String) async -> Bool = { _ in false }
    var drawings: @Sendable () async -> [Drawing] = { [] }
    var pointer: PointerShow?
}

actor LiveDesktop: Desktop {
    private let capture = ScreenCapture()
    private let input = InputDriver()
    private let hooks: DesktopHooks
    private var imageWidth = 1280
    /// Apps the user has blocked. Their window titles are not passed on either.
    private var hidden: Set<String> = []
    private var pages = PageAccess()
    private var usualBrowser = ""
    private var nodes: [String: AXItem] = [:]

    init(hooks: DesktopHooks) { self.hooks = hooks }

    func configure(imageWidth: Int, speed: PointerSpeed, usesOwnPointer: Bool, hidden: Set<String>, browser: String) async {
        usualBrowser = browser
        self.hidden = hidden
        self.imageWidth = imageWidth
        await input.set(speed: speed, show: usesOwnPointer ? hooks.pointer : nil)
    }

    /// Starts capture early, while the user is still typing the request.
    func prepare() async {
        if AXIsProcessTrusted() { pages.announce() }
        guard CGPreflightScreenCaptureAccess() else { return }
        try? await capture.start(containing: windowCenter(FrontApp.current()))
    }

    func rest() async { await capture.stop() }

    func withdrawFromBrowsers() { pages.withdraw() }

    // MARK: Reading

    func settle() async throws { try await capture.settle() }

    func snapshot(closeUp: CGRect?, picture: PictureUse, wide: Bool) async throws -> Snapshot {
        guard CGPreflightScreenCaptureAccess() else { throw ProviderError("\(Brand.name) needs Screen Recording permission. Turn it on in System Settings.") }
        guard AXIsProcessTrusted() else { throw ProviderError("\(Brand.name) needs Accessibility permission. Turn it on in System Settings.") }
        guard let app = FrontApp.current() else { throw CommandError("no app is in front") }
        try await capture.start(containing: windowCenter(app))
        app.exposeContents()
        pages.announce(to: app)
        let frame = try await capture.frame()
        // The image is prepared while the elements are being read, in case it is needed.
        // Pointing at something needs all the detail the model can take.
        let width = wide ? max(imageWidth, 1568) : imageWidth
        let image = picture == .none ? nil : Task.detached(priority: .userInitiated) { [capture] in try capture.overview(frame, maxWidth: width) }
        let reading = AccessibilityReader.readPage(app)
        var items = reading.items
        var elements = items.map(\.element)

        let window = app.window
        let windowFrame = window.flatMap(AccessibilityReader.frame) ?? frame.region
        let readable = elements.filter { !["menu", "image"].contains($0.role) && windowFrame.intersects($0.frame) }
        if readable.count < 8, let crop = capture.crop(frame, area: windowFrame) {
            let texts = TextReader.read(crop, region: windowFrame.intersection(frame.region)).filter { text in
                !readable.contains { $0.frame.intersects(text.frame) && $0.label.localizedCaseInsensitiveContains(text.label) }
            }
            for (offset, text) in texts.prefix(200).enumerated() {
                var text = text
                text.id = "e\(items.count + offset + 1)"
                elements.append(text)
            }
        }
        // Whatever covers the front window is what the user sees there, so it replaces what is underneath.
        let layers = Scene.layers(), front = Scene.layer(of: window, in: layers)
        let covering = Layers.covering(front?.id, frame: windowFrame, owner: app.processID, in: layers).filter { !isHidden($0.owner) }
        if !covering.isEmpty {
            elements.removeAll { $0.role != "menu" && Layers.hides($0.frame, of: front?.id, in: layers.filter { $0.owner != app.processID || $0.id == front?.id }) }
        }
        var extra = covering.prefix(4).flatMap { Scene.read($0, in: layers, limit: 90) }
        let status = MenuBar.items(on: frame.region, all: wide).filter { !isHidden($0.element.owner ?? 0) }
        extra += status
        if wide {
            let others = layers.filter { layer in layer.id != front?.id && !covering.contains(layer) && layer.frame.intersects(frame.region) && !isHidden(layer.owner) }
            extra += others.prefix(6).flatMap { Scene.read($0, in: layers, limit: 70) }
            extra += Scene.desktopIcons(in: layers, on: frame.region)
        }
        var next = (elements.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1
        for var item in extra {
            item.element.id = "e\(next)"
            next += 1
            items.append(item)
            elements.append(item.element)
        }
        if wide, TextReader.isReady, let whole = capture.crop(frame, area: frame.region) {
            let known = elements
            let read = TextReader.read(whole, region: frame.region).filter { text in
                !known.contains { $0.frame.insetBy(dx: -6, dy: -6).contains(text.center) && ($0.label + $0.value).localizedCaseInsensitiveContains(text.label) }
                    // Small icons read as letters are only noise next to their real names.
                    && !status.contains { $0.element.frame.intersects(text.frame) }
            }
            for var found in Scene.recognise(whole, region: frame.region) + read.prefix(140) {
                // Nothing read from the picture may come from an app the user has blocked.
                guard !isHidden(Layers.top(at: found.center, in: layers)?.owner ?? 0) else { continue }
                found.id = "e\(next)"
                next += 1
                elements.append(found)
            }
        }
        items.removeAll { $0.element.id.isEmpty }
        nodes = Dictionary(items.map { ($0.element.id, $0) }, uniquingKeysWith: { first, _ in first })

        var result = Snapshot(appName: app.name, bundleID: app.bundleID, processID: app.processID, windowTitle: window?.string(kAXTitleAttribute) ?? "",
                              defaultButton: app.defaultButton, elements: elements)
        result.page = reading.page
        result.display = frame.region
        result.facts = MenuBar.facts()
        result.isCovered = !covering.isEmpty
        result.drawings = await hooks.drawings()
        if picture == .always || (picture == .ifNeeded && !result.isWellDescribed) { result.overview = try await image?.value }
        if picture != .none { (result.otherWindows, result.otherApps) = otherWindows(besides: app) }
        if let closeUp {
            let region = closeUp.intersection(frame.region).integral
            // When something is to be shown, everything in the close-up gets a number to choose from.
            if wide, !region.isEmpty, let crop = capture.crop(frame, area: region), let marked = Marker.mark(crop, region: region, elements: result.elements, next: next) {
                result.details = [marked.image]
                result.elements += marked.found
            } else { result.details = [try capture.closeUp(frame, area: closeUp)] }
        }
        return result
    }

    func refresh(_ snapshot: Snapshot, for command: Command) async -> Snapshot {
        guard let app = FrontApp.current() else { return snapshot }
        var result = snapshot
        result.appName = app.name
        result.bundleID = app.bundleID
        result.processID = app.processID
        result.defaultButton = app.defaultButton
        result.elements.removeAll { $0.id.hasPrefix("live") }
        for index in result.elements.indices { result.elements[index].isFocused = false }

        if let focused = app.focused, let item = AccessibilityReader.describe(focused) {
            if let id = nodes.first(where: { $0.value.node == focused })?.key, let index = result.elements.firstIndex(where: { $0.id == id }) {
                let frame = result.elements[index].frame
                result.elements[index] = item.element
                result.elements[index].id = id
                result.elements[index].frame = frame
                result.elements[index].isFocused = true
            } else {
                var element = item.element
                element.id = "live-focus"
                element.isFocused = true
                result.elements.append(element)
            }
        }
        for point in command.points(in: snapshot, space: coordinates) {
            // Spaceleap's own bar and drawings must not hide what a click there would really hit.
            await hooks.stepAside()
            await hooks.makeRoom(point)
            guard let hit = AccessibilityReader.hit(at: point) else { continue }
            var element = hit.element
            element.id = "live-hit"
            // A tiny frame around the point makes this the element any hit test finds first.
            element.frame = CGRect(x: point.x - 0.5, y: point.y - 0.5, width: 1, height: 1)
            result.elements.append(element)
        }
        return result
    }

    private func isHidden(_ owner: Int32) -> Bool {
        !hidden.isEmpty && NSRunningApplication(processIdentifier: owner)?.bundleIdentifier.map(hidden.contains) == true
    }

    /// What else is open, so requests about another window can be understood.
    private func otherWindows(besides front: FrontApp) -> (windows: [String], apps: [String]) {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !hidden.contains($0.bundleIdentifier ?? "")
        }
        let names = Dictionary(apps.map { ($0.processIdentifier, $0.localizedName ?? "") }, uniquingKeysWith: { first, _ in first })
        var windows: [String] = [], shown: Set<pid_t> = [front.processID]
        var isFrontWindow = true
        for window in list where window[kCGWindowLayer] as? Int == 0 {
            guard let pid = window[kCGWindowOwnerPID] as? pid_t, let name = names[pid], let title = window[kCGWindowName] as? String, !title.isEmpty else { continue }
            // Windows are listed front to back, and the first of the front app is already described in full.
            if pid == front.processID, isFrontWindow { isFrontWindow = false; continue }
            shown.insert(pid)
            if windows.count < 12 { windows.append("\(name): \(title)") }
        }
        return (windows, apps.filter { !shown.contains($0.processIdentifier) }.compactMap(\.localizedName).prefix(15).map { $0 })
    }

    func holds(_ kind: ExpectKind, _ text: String) async -> Bool {
        guard let app = FrontApp.current() else { return false }
        if kind == .window {
            let titles = app.node.nodes(kAXWindowsAttribute).map { $0.string(kAXTitleAttribute) } + [app.name]
            return titles.contains { $0.localizedCaseInsensitiveContains(text) }
        }
        let items = AccessibilityReader.read(app)
        var found = items.contains { $0.element.label.localizedCaseInsensitiveContains(text) || $0.element.value.localizedCaseInsensitiveContains(text) }
        if !found, items.filter({ $0.element.role != "menu" }).count < 8, let frame = try? await capture.frame() {
            let area = app.window.flatMap(AccessibilityReader.frame) ?? frame.region
            if let image = capture.crop(frame, area: area) {
                found = TextReader.read(image, region: area).contains { $0.label.localizedCaseInsensitiveContains(text) }
            }
        }
        return kind == .text ? found : !found
    }

    // MARK: Acting

    func perform(_ command: Command, in snapshot: Snapshot) async throws {
        try Task.checkCancellation()
        if case .mark(let mark, let lasts) = command { return try await draw(mark, lasts: lasts, in: snapshot) }
        if case .clearMarks = command { return await hooks.clearDrawings() }
        capture.willAct()
        switch command {
        case .click(let kind, let target):
            try await input.click(kind, at: try await locate(target, in: snapshot))
            try await Task.sleep(for: .milliseconds(40))
        case .hover(let target):
            try await input.move(to: try await locate(target, in: snapshot))
        case .drag(let from, let to):
            let start = try await locate(from, in: snapshot), end = try await locate(to, in: snapshot)
            try await input.drag(from: start, to: end)
        case .scroll(let direction, let amount, let target):
            var point: CGPoint?
            if let target { point = try await locate(target, in: snapshot) }
            else if let frame = FrontApp.current()?.window.flatMap(AccessibilityReader.frame) {
                point = CGPoint(x: frame.midX, y: frame.midY)
                await hooks.makeRoom(point!)
            }
            try await input.scroll(direction, amount: amount, at: point)
        case .type(let text, let id):
            if let id { try await focus(id, in: snapshot) }
            try await checkKeyboard()
            try await input.type(text)
        case .fill(let text, let id):
            try await focus(id, in: snapshot)
            try await checkKeyboard()
            try await input.press(KeyCombo(key: "a", command: true))
            if text.isEmpty { try await input.press(KeyCombo(key: "delete")) } else { try await input.type(text) }
        case .key(let combo):
            try await checkKeyboard()
            try await input.press(combo)
            try await Task.sleep(for: .milliseconds(40))
        case .insert(let picture): try await paste(picture)
        case .open(let name): try await open(name)
        case .url(let address, let browser, let newTab): try await open(address: address, in: browser, newTab: newTab)
        default: break
        }
    }

    func releaseAll() async { await input.releaseAll() }

    /// Every editor takes a pasted picture, whatever its own tools are. What the user had copied is put back afterwards.
    private func paste(_ picture: Artwork) async throws {
        try await checkKeyboard()
        // An address or search field would swallow it. A page of text may well take a picture.
        if let role = FrontApp.current()?.focused?.string(kAXRoleAttribute), [kAXTextFieldRole, kAXComboBoxRole].contains(role) {
            throw CommandError("a text field has the cursor. Click the empty canvas first, then send draw app again")
        }
        guard let png = await InkArtist.png(of: picture) else { throw CommandError("the picture couldn't be made") }
        let before = await Clipboard.lend(png)
        do {
            try await input.press(KeyCombo(key: "v", command: true))
            // The app reads the picture in its own time.
            try await Task.sleep(for: .milliseconds(1500))
        } catch {
            await Clipboard.putBack(before)
            throw error
        }
        await Clipboard.putBack(before)
    }

    private func checkKeyboard() async throws {
        if await hooks.ownsKeyboard() { throw CommandError("the user is typing to \(Brand.name)") }
        // Focus may have moved to a password box since the last check.
        if let focused = FrontApp.current()?.focused, focused.string(kAXSubroleAttribute) == kAXSecureTextFieldSubrole {
            throw CommandError("a password field has the cursor; the user must fill it in")
        }
    }

    private func draw(_ mark: Mark, lasts: Bool, in snapshot: Snapshot) async throws {
        func place(_ point: CGPoint) throws -> CGPoint {
            guard snapshot.overview != nil else { throw CommandError("there was no picture this turn, so use an id, or look first") }
            guard let found = snapshot.screenPoint(fromModel: point, space: coordinates) else { throw CommandError("that point is outside the image. Give positions in \(coordinates.words(for: snapshot.overview?.pixelSize ?? .zero))") }
            return found
        }
        func area(_ rect: CGRect, inCloseUp: Bool = false) throws -> CGRect {
            let corners = [rect.origin, CGPoint(x: rect.maxX, y: rect.maxY)]
            let spots = inCloseUp ? corners.compactMap { snapshot.screenPoint(inCloseUp: $0, space: coordinates) } : try corners.map(place)
            guard spots.count == 2 else { throw CommandError("those edges are outside the close-up") }
            return CGRect(x: spots[0].x, y: spots[0].y, width: spots[1].x - spots[0].x, height: spots[1].y - spots[0].y)
        }
        func kind(_ shape: Mark.Shape) -> InkRequest.Shape { switch shape { case .point: .point; case .circle: .circle; case .box: .box } }
        /// Artwork pixels to points, for text sizes.
        let scale = snapshot.overview.map { $0.region.width / coordinates.extent(of: $0.pixelSize).width } ?? 1

        var request = InkRequest(shape: .point, rect: .zero, label: mark.label, processID: snapshot.processID, lasts: lasts)
        switch mark {
        case .picture(let picture):
            let screen = snapshot.display.isEmpty ? CGDisplayBounds(CGMainDisplayID()) : snapshot.display
            request.shape = .sketch(picture)
            request.rect = screen
            if !picture.isOnScreen {
                let scale = min(screen.width * 0.64 / picture.size.width, screen.height * 0.68 / picture.size.height), size = CGSize(width: picture.size.width * scale, height: picture.size.height * scale)
                request.rect = CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2 - screen.height * 0.03, width: size.width, height: size.height)
            }
            return await hooks.draw(request)
        case .erase(let id):
            guard await hooks.erase(id) else { throw CommandError("there is no drawing called \(id)") }
            return
        case .line(let points, let isArrow, _):
            let spots = try points.map(place), xs = spots.map(\.x), ys = spots.map(\.y)
            request.shape = .line(spots, isArrow: isArrow)
            request.rect = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()! + 1, height: ys.max()! - ys.min()! + 1)
        case .grid(let rect, let columns, let rows):
            request.shape = .grid(columns: columns, rows: rows)
            if let rect { request.rect = try area(rect) } else {
                let screen = (try? await capture.frame().region) ?? CGDisplayBounds(CGMainDisplayID())
                let cell = min(screen.width * 0.6 / CGFloat(columns), screen.height * 0.52 / CGFloat(rows))
                request.rect = CGRect(x: screen.midX - cell * CGFloat(columns) / 2, y: screen.midY - cell * CGFloat(rows) / 2 - screen.height * 0.03, width: cell * CGFloat(columns), height: cell * CGFloat(rows))
            }
        case .write(.cell(let grid, let number), let text, _):
            guard let board = await hooks.drawings().first(where: { $0.id == grid }), let square = board.cell(number) else { throw CommandError("there is no square \(grid).\(number)") }
            if let taken = board.cells[number], !taken.isEmpty { throw CommandError("\(grid).\(number) already has \(taken). Choose an empty square, or erase it first") }
            request.shape = .text(size: min(square.height * 0.72, square.width * 1.1 / max(1, CGFloat(text.count) * 0.62)), cell: "\(grid).\(number)")
            request.rect = square
            request.lasts = true
        case .write(.at(let point), let text, let size):
            let spot = try place(point), height = CGFloat(size ?? 32) * scale
            request.shape = .text(size: height, cell: nil)
            request.rect = CGRect(x: spot.x, y: spot.y, width: max(20, height * 0.6 * CGFloat(text.count)), height: height * 1.25)
        case .region(let shape, let rect, _, let inCloseUp):
            request.shape = kind(shape)
            request.rect = try area(rect, inCloseUp: inCloseUp)
        case .around(let shape, let target, _):
            request.shape = kind(shape)
            switch target {
            case .element(let id):
                guard let element = snapshot.element(id) else { throw CommandError("\(id) is not on the current list") }
                request.node = nodes[id]?.node
                request.processID = element.owner ?? snapshot.processID
                let now = request.node.flatMap(AccessibilityReader.frame) ?? element.frame
                // Only the part that can be seen. A long paragraph may run far beyond its window.
                let seen = now.intersection(element.frame)
                request.rect = seen.isNull || seen.width < 4 ? now : seen
                guard request.rect.width >= 4, request.rect.height >= 4 else { throw CommandError("\(id) is no longer on screen") }
            case .point(let point, let name):
                let spot = try place(point)
                request.rect = CGRect(x: spot.x - 18, y: spot.y - 18, width: 36, height: 36)
                // Hold on to the control there, but only if it is what was meant.
                if let hit = AccessibilityReader.hit(at: spot), hit.element.frame.width < 400, hit.element.frame.height < 120, hit.element.frame.contains(spot), !Showing.differs(name, hit.element) {
                    request.node = hit.node
                    request.rect = hit.element.frame
                    request.processID = hit.node.processID
                }
            }
        }
        if case .line = mark {} else { await hooks.makeRoom(CGPoint(x: request.rect.midX, y: request.rect.midY)) }
        await hooks.draw(request)
    }

    private func open(_ name: String) async throws {
        guard let url = AppIndex.find(name) else { throw CommandError("no app named \(name) was found") }
        let settings = NSWorkspace.OpenConfiguration()
        settings.activates = true
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: settings)
        for _ in 0..<200 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CommandError("\(name) did not come to the front")
    }

    private func open(address: String, in browser: String?, newTab: Bool) async throws {
        guard let url = URL(string: address) else { throw CommandError("the link is not valid") }
        let app: URL
        if let browser {
            guard let found = AppIndex.find(browser) else { throw CommandError("no app named \(browser) was found") }
            app = found
        } else if let front = NSWorkspace.shared.frontmostApplication, let place = front.bundleURL, NSWorkspace.shared.urlsForApplications(toOpen: url).contains(place) {
            // Already in a browser, so stay in it.
            app = place
        } else if !usualBrowser.isEmpty, let usual = AppIndex.find(usualBrowser) {
            app = usual
        } else {
            guard let standard = NSWorkspace.shared.urlForApplication(toOpen: url) else { throw CommandError("no browser is set up") }
            app = standard
        }
        if !newTab, try await navigate(to: url, in: app) { return }
        let settings = NSWorkspace.OpenConfiguration()
        settings.activates = true
        let running = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: settings)
        for _ in 0..<100 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == running.processIdentifier { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw CommandError("the browser did not come to the front")
    }

    /// Goes to an address in the current tab when that tab already shows the same site or is empty.
    /// Returns false, having changed nothing, when a new tab is the right thing.
    private func navigate(to url: URL, in browser: URL) async throws -> Bool {
        let bundle = Bundle(url: browser)?.bundleIdentifier
        guard let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundle && bundle != nil }) else { return false }
        let app = FrontApp(running)
        guard let window = app.window, let page = AccessibilityReader.page(in: window) else { return false }
        let isEmpty = page.absoluteString == "about:blank" || page.absoluteString.contains("newtab") || page.absoluteString.contains("new-tab")
        guard isEmpty || (Site.name(page) != nil && Site.name(page) == Site.name(url)) else { return false }

        if NSWorkspace.shared.frontmostApplication?.processIdentifier != running.processIdentifier {
            let settings = NSWorkspace.OpenConfiguration()
            settings.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: browser, configuration: settings)
            for _ in 0..<60 where NSWorkspace.shared.frontmostApplication?.processIdentifier != running.processIdentifier { try await Task.sleep(for: .milliseconds(20)) }
        }
        try await checkKeyboard()
        try await input.press(KeyCombo(key: "l", command: true))
        // Type only once the address bar really has the cursor.
        var isReady = false
        for _ in 0..<20 where !isReady {
            try await Task.sleep(for: .milliseconds(15))
            if let focused = FrontApp.current(), focused.processID == running.processIdentifier {
                isReady = focused.focused?.string(kAXRoleAttribute) == kAXTextFieldRole
            }
        }
        guard isReady else { return false }
        try await input.type(url.absoluteString)
        // Browsers add a suggested ending while typing. Remove it so the address stays exact.
        try await input.press(KeyCombo(key: "forwarddelete"))
        try await input.press(KeyCombo(key: "return"))
        return true
    }

    private func focus(_ id: String, in snapshot: Snapshot) async throws {
        if let item = nodes[id] {
            AXUIElementSetAttributeValue(item.node.ref, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            try await Task.sleep(for: .milliseconds(20))
            if FrontApp.current()?.focused == item.node { return }
        }
        try await input.click(.click, at: try await locate(.element(id), in: snapshot))
        try await Task.sleep(for: .milliseconds(60))
    }

    /// Where the target is right now. Throws instead of falling back to an old position.
    private func locate(_ target: Target, in snapshot: Snapshot) async throws -> CGPoint {
        let point: CGPoint
        switch target {
        case .point(let position, _):
            guard snapshot.overview != nil else { throw CommandError("there was no picture this turn, so use an id, or look first") }
            guard let mapped = snapshot.screenPoint(fromModel: position, space: coordinates) else { throw CommandError("that point is outside the image") }
            point = mapped
        case .element(let id):
            guard let element = snapshot.element(id) else { throw CommandError("\(id) is not on the current list") }
            point = element.source == .text ? try await locateText(element) : try await locateNode(id, element)
        }

        await hooks.stepAside()
        await hooks.makeRoom(point)
        // A button in a system message belongs to that message's own process.
        var owner = snapshot.processID
        if case .element(let id) = target, let other = snapshot.element(id)?.owner { owner = other }
        if let hit = AccessibilityReader.hit(at: point), hit.node.processID != owner,
           let other = NSRunningApplication(processIdentifier: hit.node.processID), other.activationPolicy == .regular {
            throw CommandError("\(other.localizedName ?? "another app") is covering it")
        }
        return point
    }

    private func locateNode(_ id: String, _ element: ScreenElement) async throws -> CGPoint {
        guard let item = nodes[id] else { throw CommandError("\(id) is no longer on screen") }
        var previous = element.frame
        for attempt in 0..<8 {
            guard let live = AccessibilityReader.describe(item.node), live.axRole == item.axRole, !live.element.frame.isEmpty else {
                throw CommandError("\(id) is no longer on screen")
            }
            guard live.element.isEnabled else { throw CommandError("\(id) is disabled") }
            let known = item.element.label, now = live.element.label
            guard now.isEmpty || known.isEmpty || known == now || element.isTextInput else { throw CommandError("\(id) now says “\(now.prefix(40))”") }
            let frame = live.element.frame
            // The stored frame is clipped to what is visible, so compare against that part.
            let visible = frame.intersection(element.frame)
            if attempt == 0, !visible.isEmpty, abs(visible.midX - element.frame.midX) < 8, abs(visible.midY - element.frame.midY) < 8 {
                return CGPoint(x: visible.midX, y: visible.midY)
            }
            if attempt > 0, abs(frame.midX - previous.midX) < 1, abs(frame.midY - previous.midY) < 1 {
                let point = CGPoint(x: frame.midX, y: frame.midY)
                await hooks.makeRoom(point)
                // It moved, possibly out of view, so make sure it is really what sits at the new place.
                guard AccessibilityReader.isVisible(item.node, at: point) else { throw CommandError("\(id) moved out of view") }
                return point
            }
            previous = frame
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CommandError("\(id) keeps moving")
    }

    private func locateText(_ element: ScreenElement) async throws -> CGPoint {
        let frame = try await capture.frame()
        let isPicture = element.role == "picture"
        let area = element.frame.insetBy(dx: isPicture ? -element.frame.width : -40, dy: isPicture ? -element.frame.height : -24).intersection(frame.region)
        guard let image = capture.crop(frame, area: area) else { throw CommandError("\(element.id) is no longer on screen") }
        // A face or an animal has no words to look for, so recognise it again.
        if isPicture {
            guard let match = Scene.recognise(image, region: area).first(where: { $0.label == element.label && $0.frame.intersects(element.frame) }) else {
                throw CommandError("\(element.id) is no longer on screen")
            }
            return match.center
        }
        let match = TextReader.read(image, region: area).first {
            $0.label.localizedCaseInsensitiveContains(element.label) || element.label.localizedCaseInsensitiveContains($0.label)
        }
        guard let match else { throw CommandError("\(element.id) is no longer on screen") }
        return match.center
    }

    private var coordinates: CoordinateSpace = .pixels
    func set(coordinates: CoordinateSpace) { self.coordinates = coordinates }

    private func windowCenter(_ app: FrontApp?) -> CGPoint? {
        app?.window.flatMap(AccessibilityReader.frame).map { CGPoint(x: $0.midX, y: $0.midY) }
    }
}

extension Command {
    /// Screen points for coordinate targets, so what is really there can be checked.
    func points(in snapshot: Snapshot, space: CoordinateSpace) -> [CGPoint] {
        let targets: [Target] = switch self {
        case .click(_, let target), .hover(let target): [target]
        case .drag(let from, let to): [from, to]
        default: []
        }
        return targets.compactMap { target in
            guard case .point(let point, _) = target else { return nil }
            return snapshot.screenPoint(fromModel: point, space: space)
        }
    }
}

/// Uses the clipboard for a moment and leaves it as it was.
@MainActor private enum Clipboard {
    struct Before: Sendable {
        var items: [[NSPasteboard.PasteboardType: Data]]
        var count: Int
    }

    static func lend(_ png: Data) -> Before {
        let board = NSPasteboard.general
        let items = (board.pasteboardItems ?? []).map { item in
            Dictionary(item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }, uniquingKeysWith: { first, _ in first })
        }
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        // Asks clipboard managers not to keep it.
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        board.clearContents()
        board.writeObjects([item])
        return Before(items: items, count: board.changeCount)
    }

    static func putBack(_ before: Before) {
        let board = NSPasteboard.general
        // Unless the user copied something in the meantime.
        guard board.changeCount == before.count else { return }
        board.clearContents()
        guard !before.items.isEmpty else { return }
        board.writeObjects(before.items.map { kinds in
            let item = NSPasteboardItem()
            for (type, data) in kinds { item.setData(data, forType: type) }
            return item
        })
    }
}

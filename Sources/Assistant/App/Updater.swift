import AppKit
import AssistantCore
import CryptoKit
import Observation
import Security

struct UpdateSettings: Codable, Equatable {
    var checks = true
    /// Installs a new version by itself, once nothing is going on.
    var installs = false
    /// The version the user doesn't want to hear about again.
    var skipped = ""
}

/// Finds, checks and installs new versions.
///
/// A download is used only if its checksum matches and it carries the same signature as the running app, which nobody else can
/// make. That signature is also what lets macOS keep the permissions the user has given.
@MainActor @Observable final class Updater {
    enum State: Equatable {
        case idle, checking, current
        case available(Release)
        case downloading(Release, Double)
        case installing(Release)
        /// In place, and about to restart once the running task is done.
        case waiting(Release)
        case failed(String)
    }

    static let current = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(Version.init)

    private(set) var state = State.idle
    @ObservationIgnored var settings: () -> UpdateSettings = { UpdateSettings() }
    /// Shows the question whether to install.
    @ObservationIgnored var onFound: () -> Void = {}
    @ObservationIgnored var activity: () -> Activity = { Activity() }
    @ObservationIgnored private var restartsNow = false
    @ObservationIgnored private let feed: URL?
    @ObservationIgnored private let trusts: @Sendable (URL) -> Bool
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var rounds: Task<Void, Never>?

    /// The address comes from Info.plist, so a build published elsewhere can have its own, or none.
    init(feed: URL? = (Bundle.main.infoDictionary?["UpdateFeed"] as? String).flatMap(URL.init(string:)),
         trusts: @escaping @Sendable (URL) -> Bool = { $0.scheme == "https" && ["github.com", "api.github.com"].contains($0.host()) }) {
        self.feed = feed
        self.trusts = trusts
    }

    var isAvailable: Bool { feed != nil }

    /// Seconds to wait after the first look without an answer, the second, and so on.
    private static let retries = [10, 30, 120, 600, 3600]

    /// Looks shortly after opening, and then once a day. Right after the Mac starts there is often no connection yet, so a look that
    /// got no answer is repeated soon instead of the next day. Only a new version is ever shown.
    func start() {
        guard isAvailable else { return }
        rounds = Task {
            try? await Task.sleep(for: .seconds(4))
            var misses = 0
            while !Task.isCancelled {
                if settings().checks {
                    check(byHand: false)
                    await work?.value
                }
                misses = state == .idle && settings().checks ? misses + 1 : 0
                let pause = misses == 0 ? 24 * 3600 : Self.retries[min(misses, Self.retries.count) - 1]
                try? await Task.sleep(for: .seconds(pause))
            }
        }
    }

    /// `byHand` shows the outcome whatever it is, and forgets that a version was skipped.
    func check(byHand: Bool) {
        switch state {
        case .checking, .downloading, .installing, .waiting: if byHand { onFound() }; return
        default: break
        }
        guard let feed, trusts(feed) else { state = .failed("This copy doesn’t update itself."); if byHand { onFound() }; return }
        state = .checking
        if byHand { onFound() }
        work = Task {
            do {
                var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode ?? 200 == 200, let release = Release(json: data), trusts(release.download) else {
                    throw CommandError("The latest version couldn’t be looked up. Please try again later.")
                }
                guard let current = Self.current, release.version > current else { state = .current; return }
                state = .available(release)
                if byHand { return }
                if settings().installs {
                    let began = ContinuousClock.now
                    while !UpdateWait.mayRestart(activity(), byHand: false, waited: began.duration(to: .now)) {
                        if UpdateWait.shouldAsk(byHand: false, waited: began.duration(to: .now)) { return onFound() }
                        try await Task.sleep(for: .seconds(20))
                    }
                    install(byHand: false)
                } else if settings().skipped != release.version.description { onFound() }
            } catch is CancellationError { state = .idle }
            // Nobody asked, so being offline is nothing to report.
            catch { state = byHand ? .failed((error as? CommandError)?.description ?? error.localizedDescription) : .idle }
        }
    }

    func install(byHand: Bool = true) {
        guard case .available(let release) = state else { return }
        state = .downloading(release, 0)
        restartsNow = false
        work = Task {
            do {
                let app = Bundle.main.bundleURL
                try Self.checkPlace(app)
                let image = try await download(release)
                defer { try? FileManager.default.removeItem(at: image.deletingLastPathComponent()) }
                state = .installing(release)
                try await Task.detached { try Self.replace(app, from: image, version: release.version) }.value
                try await waitForTurn(release, byHand: byHand)
                try? FileManager.default.removeItem(at: image.deletingLastPathComponent())
                Self.reopen(app)
            } catch is CancellationError { state = .available(release) }
            catch { state = .failed((error as? CommandError)?.description ?? error.localizedDescription) }
        }
    }

    func cancel() { work?.cancel() }

    /// Doesn't wait for the running task any longer.
    func restartNow() { restartsNow = true }

    /// The new version is in place by now. This always ends, or shows the user a button that ends it.
    private func waitForTurn(_ release: Release, byHand: Bool) async throws {
        let began = ContinuousClock.now
        var hasAsked = false
        while !restartsNow, !UpdateWait.mayRestart(activity(), byHand: byHand, waited: began.duration(to: .now)) {
            if state != .waiting(release) { state = .waiting(release) }
            if !hasAsked, UpdateWait.shouldAsk(byHand: byHand, waited: began.duration(to: .now)) {
                hasAsked = true
                onFound()
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        state = .installing(release)
    }

    // MARK: Steps

    private func download(_ release: Release) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SpaceleapUpdate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appending(path: "update.dmg")
        do {
            let (bytes, response) = try await URLSession.shared.bytes(from: release.download)
            guard (response as? HTTPURLResponse)?.statusCode ?? 200 == 200 else { throw CommandError("The download isn’t available right now.") }
            FileManager.default.createFile(atPath: file.path, contents: nil)
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            let sum = try await Self.save(bytes, to: output, limit: release.bytes) { [weak self] done in
                Task { @MainActor in if case .downloading = self?.state { self?.state = .downloading(release, Double(done) / Double(max(1, release.bytes))) } }
            }
            guard sum == release.sha256 else { throw CommandError("The download was damaged. Please try again.") }
            return file
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    nonisolated private static func save(_ bytes: URLSession.AsyncBytes, to output: FileHandle, limit: Int64, progress: @Sendable (Int64) -> Void) async throws -> String {
        var sum = SHA256(), part = Data(), done: Int64 = 0
        part.reserveCapacity(1 << 18)
        func flush() throws {
            sum.update(data: part)
            try output.write(contentsOf: part)
            done += Int64(part.count)
            part.removeAll(keepingCapacity: true)
            progress(done)
        }
        for try await byte in bytes {
            part.append(byte)
            if part.count == 1 << 18 {
                try flush()
                if done > limit { throw CommandError("The download was damaged. Please try again.") }
            }
        }
        try flush()
        return sum.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Whether the app can be replaced where it is.
    nonisolated private static func checkPlace(_ app: URL) throws {
        let folder = app.deletingLastPathComponent()
        // macOS runs a freshly downloaded app from a hidden, read-only copy until it is moved.
        guard app.pathExtension == "app", !app.path.contains("/AppTranslocation/"), FileManager.default.isWritableFile(atPath: folder.path) else {
            throw CommandError("Move \(Brand.name) to your Applications folder first, then try again.")
        }
    }

    /// Checks the new version and puts it in the place of the old one, in a single step, so there is always a whole app there.
    nonisolated private static func replace(_ app: URL, from image: URL, version: Version) throws {
        let files = FileManager.default, mount = image.deletingLastPathComponent().appending(path: "volume")
        try files.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", image.path, "-nobrowse", "-readonly", "-noautoopen", "-quiet", "-mountpoint", mount.path])
        defer { try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force", "-quiet"]) }
        guard let found = try files.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }) else {
            throw CommandError("The download has no app in it.")
        }
        let staged = app.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).app")
        defer { try? files.removeItem(at: staged) }
        try files.copyItem(at: found, to: staged)
        // The copy is what gets checked, since it is what will run.
        try checkSignature(of: staged)
        guard let new = (NSDictionary(contentsOf: staged.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String).flatMap(Version.init), new == version else {
            throw CommandError("The download isn’t the version it should be.")
        }
        _ = try files.replaceItemAt(app, withItemAt: staged)
    }

    nonisolated private static func checkSignature(of app: URL) throws {
        var me: SecCode?, mine: SecStaticCode?, rule: SecRequirement?, new: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
              SecCodeCopyDesignatedRequirement(mine, [], &rule) == errSecSuccess, let rule, SecStaticCodeCreateWithPath(app as CFURL, [], &new) == errSecSuccess, let new,
              SecStaticCodeCheckValidity(new, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode), rule) == errSecSuccess else {
            throw CommandError("The download isn’t signed by the maker of this copy, so it wasn’t installed.")
        }
    }

    nonisolated private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CommandError("The download couldn’t be opened.") }
    }

    /// A small helper waits until this copy has quit, then opens the new one.
    private static func reopen(_ app: URL) {
        let helper = Process()
        helper.executableURL = URL(filePath: "/bin/sh")
        helper.arguments = ["-c", "for i in $(seq 100); do kill -0 \"$1\" 2>/dev/null || break; sleep 0.2; done; /usr/bin/open \"$2\"", "sh", "\(ProcessInfo.processInfo.processIdentifier)", app.path]
        try? helper.run()
        // Quitting saves the memory and tidies up in browsers. If any of that gets stuck, the update must not. Off the main thread, which may be what is stuck.
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) { _exit(0) }
        // Not from in here: quitting waits for work on the main actor, and that can't start until this has returned.
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    }
}

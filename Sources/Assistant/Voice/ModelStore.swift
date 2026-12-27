import AssistantCore
import CryptoKit
import Foundation
import Observation

/// One recognition model, in the size that suits this Mac. A copy another app downloaded is used where it is. Otherwise it can be
/// downloaded, and a download that was cut off goes on where it stopped, also after a restart.
@MainActor @Observable final class ModelStore {
    enum State: Equatable {
        case missing
        case downloading(Double), paused(Double)
        case checking
        case ready
        case failed(String)
    }

    private(set) var state = State.missing
    private(set) var model: SpeechModel
    /// Set when the file belongs to another app. It is then never removed from here.
    private(set) var shared: URL?
    @ObservationIgnored private let sizes: [SpeechModel]
    @ObservationIgnored var onReady: () -> Void = {}
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var work: Task<Void, Never>?

    /// The sizes that suit this Mac, the preferred one first.
    init(_ sizes: [SpeechModel], folder: URL? = nil) {
        self.sizes = sizes
        model = sizes[0]
        self.folder = folder ?? URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "app.spaceleap.Spaceleap").appending(path: "Models")
        refresh()
    }

    /// Looks at what is on this Mac now. Any fitting size that is already here is better than another download.
    func refresh() {
        guard work == nil else { return }
        let own = sizes.first { Self.bytes(of: place(of: $0)) == $0.bytes }
        let copy = own == nil ? sizes.lazy.compactMap { size in SharedModels.copy(of: size).map { (size, $0) } }.first : nil
        shared = copy?.1
        model = own ?? copy?.0 ?? sizes.first { Self.bytes(of: place(of: $0).appendingPathExtension("partial")) > 0 } ?? sizes[0]
        if case .failed = state, own == nil, copy == nil { return }
        state = resting
    }

    private func place(of model: SpeechModel) -> URL { folder.appending(path: model.file) }
    private var whole: URL { place(of: model) }
    private var partial: URL { whole.appendingPathExtension("partial") }

    /// The model, once it is complete and checked.
    var file: URL? { state == .ready ? shared ?? whole : nil }
    var size: String { model.bytes.formatted(.byteCount(style: .file)) }

    private static func bytes(of file: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
    }

    private var resting: State {
        if shared != nil || Self.bytes(of: whole) == model.bytes { return .ready }
        let part = Self.bytes(of: partial)
        return part > 0 ? .paused(Double(part) / Double(model.bytes)) : .missing
    }

    func download() {
        guard work == nil, state != .ready else { return }
        state = .downloading(Double(Self.bytes(of: partial)) / Double(model.bytes))
        work = Task {
            // Keeps the Mac awake until it is done.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Downloading the speech model")
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                work = nil
            }
            do {
                try makeRoom()
                try await fetch()
                state = .checking
                try await check()
                state = .ready
                onReady()
            } catch {
                state = Task.isCancelled ? resting : .failed((error as? CommandError)?.description ?? error.localizedDescription)
            }
        }
    }

    func pause() { work?.cancel() }

    /// Removes what was downloaded here.
    func remove() {
        work?.cancel()
        let running = work
        Task {
            await running?.value
            await Transcriber.shared.unload()
            for size in sizes {
                try? FileManager.default.removeItem(at: place(of: size))
                try? FileManager.default.removeItem(at: place(of: size).appendingPathExtension("partial"))
            }
            refresh()
        }
    }

    private func makeRoom() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var place = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? place.setResourceValues(values)
        let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        let needed = model.bytes - Self.bytes(of: partial) + 500_000_000
        if let free, free < needed { throw CommandError("This Mac needs \(needed.formatted(.byteCount(style: .file))) of free space.") }
    }

    private func fetch() async throws {
        var failures = 0
        while Self.bytes(of: partial) < model.bytes {
            let before = Self.bytes(of: partial)
            do {
                try await ModelDownload.run(model.address, to: partial, total: model.bytes) { [weak self] share in
                    Task { @MainActor in
                        guard let self, case .downloading = self.state else { return }
                        self.state = .downloading(share)
                    }
                }
            } catch let error as URLError where error.code != .cancelled {
                // A short break in the connection shouldn't need the user.
                failures = Self.bytes(of: partial) > before ? 1 : failures + 1
                guard failures < 4 else { throw CommandError("The connection was lost. What is downloaded so far is kept.") }
                try await Task.sleep(for: .seconds(failures * 2))
            }
            try Task.checkCancellation()
        }
    }

    private func check() async throws {
        let part = partial, expected = model.sha256
        let found = try await Task.detached(priority: .userInitiated) {
            let file = try FileHandle(forReadingFrom: part)
            defer { try? file.close() }
            var hash = SHA256()
            while try autoreleasepool(invoking: {
                guard let data = try file.read(upToCount: 8 << 20), !data.isEmpty else { return false }
                hash.update(data: data)
                return true
            }) {}
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
        guard found == expected else {
            try? FileManager.default.removeItem(at: partial)
            throw CommandError("The download was damaged. Please try again.")
        }
        try? FileManager.default.removeItem(at: whole)
        try FileManager.default.moveItem(at: partial, to: whole)
    }
}

/// One connection that adds to a partly downloaded file.
private final class ModelDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // Used only on the session's own queue, which runs one call at a time.
    private let file: FileHandle
    private let total: Int64
    private let onProgress: @Sendable (Double) -> Void
    private var done: Int64
    private var shown = ContinuousClock.now
    private var problem: (any Error)?
    private var result: CheckedContinuation<Void, any Error>?

    static func run(_ address: URL, to place: URL, total: Int64, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        if !FileManager.default.fileExists(atPath: place.path) { FileManager.default.createFile(atPath: place.path, contents: nil) }
        let file = try FileHandle(forWritingTo: place), start = Int64(try file.seekToEnd())
        let download = ModelDownload(file, done: start, total: total, onProgress)
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: settings, delegate: download, delegateQueue: nil)
        var request = URLRequest(url: address)
        if start > 0 { request.setValue("bytes=\(start)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        defer {
            session.finishTasksAndInvalidate()
            try? file.close()
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                download.result = $0
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    private init(_ file: FileHandle, done: Int64, total: Int64, _ onProgress: @escaping @Sendable (Double) -> Void) {
        self.file = file
        self.done = done
        self.total = total
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        switch (response as? HTTPURLResponse)?.statusCode {
        case 206: completionHandler(.allow)
        case 200:
            // The server sends everything again.
            do {
                try file.truncate(atOffset: 0)
                done = 0
                completionHandler(.allow)
            } catch {
                problem = error
                completionHandler(.cancel)
            }
        case let code:
            problem = CommandError("The download isn't available right now (\(code ?? 0)).")
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard problem == nil else { return }
        do {
            guard done + Int64(data.count) <= total else { throw CommandError("The download isn't what was expected.") }
            try file.write(contentsOf: data)
        } catch {
            problem = error
            return dataTask.cancel()
        }
        done += Int64(data.count)
        guard ContinuousClock.now - shown > .milliseconds(200) else { return }
        shown = .now
        onProgress(Double(done) / Double(total))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error = problem ?? error { result?.resume(throwing: error) } else { result?.resume() }
        result = nil
    }
}

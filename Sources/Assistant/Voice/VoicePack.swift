import AssistantCore
import CryptoKit
import Foundation
import Observation

/// The files of the natural voices: 45 small and large ones, each pinned by its checksum. Downloaded only when asked for.
@MainActor @Observable final class VoicePack {
    struct List: Decodable, Sendable {
        struct File: Decodable, Sendable { var path: String, bytes: Int64, sha256: String }
        var source: String, revision: String, folder: String, files: [File]
        var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

        func address(of file: File) -> URL { URL(string: "https://huggingface.co/\(source)/resolve/\(revision)")!.appending(path: folder).appending(path: file.path) }
    }

    private(set) var state = ModelStore.State.missing
    @ObservationIgnored var onRemove: () -> Void = {}
    @ObservationIgnored private let list: List?
    @ObservationIgnored private let place: URL
    @ObservationIgnored private var work: Task<Void, Never>?

    init(list file: URL? = Bundle.main.url(forResource: "phonon", withExtension: "json", subdirectory: "Speech"), place: URL? = nil) {
        list = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(List.self, from: $0) }
        self.place = place ?? URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "app.spaceleap.Spaceleap").appending(path: "Voices/phonon")
        state = resting
        addOwn()
    }

    /// Voices that come with the app, because the download doesn't have them. The model looks for all of them in one folder.
    private func addOwn() {
        guard state == .ready else { return }
        for file in Bundle.main.urls(forResourcesWithExtension: "safetensors", subdirectory: "Speech/voices") ?? [] {
            let copy = place.appending(path: "voices").appending(path: file.lastPathComponent)
            guard Self.bytes(of: copy) != Self.bytes(of: file) else { continue }
            try? FileManager.default.removeItem(at: copy)
            try? FileManager.default.copyItem(at: file, to: copy)
        }
    }

    var folder: URL? { state == .ready ? place : nil }
    var bytes: Int64 { list?.bytes ?? 0 }
    var size: String { bytes.formatted(.byteCount(style: .file)) }

    private func isThere(_ file: List.File) -> Bool { Self.bytes(of: place.appending(path: file.path)) == file.bytes }
    private static func bytes(of file: URL) -> Int64 { (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0 }

    private var resting: ModelStore.State {
        guard let list else { return .failed("This copy of \(Brand.name) is missing a file.") }
        let done = list.files.filter(isThere).reduce(0) { $0 + $1.bytes }
        return done == list.bytes ? .ready : done > 0 ? .paused(Double(done) / Double(list.bytes)) : .missing
    }

    func download() {
        guard work == nil, state != .ready, let list else { return }
        state = .downloading(0)
        work = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Downloading voices")
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                work = nil
            }
            do {
                let free = try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
                if let free, free < list.bytes + 500_000_000 { throw CommandError("This Mac needs \((list.bytes + 500_000_000).formatted(.byteCount(style: .file))) of free space.") }
                for file in list.files where !isThere(file) { try await fetch(file, of: list) }
                state = resting
                addOwn()
            } catch {
                state = Task.isCancelled ? resting : .failed((error as? CommandError)?.description ?? error.localizedDescription)
            }
        }
    }

    func pause() { work?.cancel() }

    func remove() {
        work?.cancel()
        let running = work
        onRemove()
        Task {
            await running?.value
            try? FileManager.default.removeItem(at: place)
            state = resting
        }
    }

    private func fetch(_ file: List.File, of list: List) async throws {
        let whole = place.appending(path: file.path), part = whole.appendingPathExtension("partial")
        try FileManager.default.createDirectory(at: whole.deletingLastPathComponent(), withIntermediateDirectories: true)
        let before = list.files.filter(isThere).reduce(0) { $0 + $1.bytes }, address = list.address(of: file)
        var failures = 0
        while Self.bytes(of: part) < file.bytes {
            do {
                try await ModelDownload.run(address, to: part, total: file.bytes) { [weak self] share in
                    Task { @MainActor in if let self, case .downloading = self.state { self.show(before, share, of: file) } }
                }
            } catch let error as URLError where error.code != .cancelled {
                failures += 1
                guard failures < 4 else { throw CommandError("The connection was lost. What is downloaded so far is kept.") }
                try await Task.sleep(for: .seconds(failures * 2))
            }
            try Task.checkCancellation()
        }
        let found = try await Task.detached(priority: .userInitiated) {
            SHA256.hash(data: try Data(contentsOf: part, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        }.value
        guard found == file.sha256 else {
            try? FileManager.default.removeItem(at: part)
            throw CommandError("The download was damaged. Please try again.")
        }
        try? FileManager.default.removeItem(at: whole)
        try FileManager.default.moveItem(at: part, to: whole)
        show(before, 1, of: file)
    }

    private func show(_ before: Int64, _ share: Double, of file: List.File) {
        state = .downloading((Double(before) + share * Double(file.bytes)) / Double(max(bytes, 1)))
    }
}

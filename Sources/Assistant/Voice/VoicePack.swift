import AssistantCore
import CryptoKit
import Foundation
import Observation

/// The files of one download of natural voices, each pinned by its checksum. Downloaded only when asked for.
@MainActor @Observable final class VoicePack {
    struct List: Decodable, Sendable {
        struct File: Decodable, Sendable {
            var path: String, bytes: Int64, sha256: String
            /// Where it goes, if not to the same path. Files that several downloads share go to the folder around them.
            var to: String?
            /// Where it comes from, if not from the same place as the rest: owner, name and version.
            var source: String?, revision: String?
            var isShared: Bool { to?.hasPrefix("../") == true }
        }
        var source: String, revision: String, folder: String, files: [File]
        var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

        func address(of file: File) -> URL { URL(string: "https://huggingface.co/\(file.source ?? source)/resolve/\(file.revision ?? revision)")!.appending(path: folder.isEmpty ? file.path : folder + "/" + file.path) }
    }

    private(set) var state = ModelStore.State.missing
    @ObservationIgnored var onRemove: () -> Void = {}
    @ObservationIgnored var onReady: () -> Void = {}
    /// Whether no other download needs the files it shares.
    @ObservationIgnored var mayRemoveShared: () -> Bool = { true }
    @ObservationIgnored private let list: List?
    @ObservationIgnored private let place: URL
    @ObservationIgnored private var work: Task<Void, Never>?

    @ObservationIgnored private let own: [URL]

    /// `folder` is its place among the voices. `own` are voices that come with the app.
    init(_ list: List?, folder: String, own: [URL] = []) {
        self.list = list
        self.own = own
        place = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "app.spaceleap.Spaceleap").appending(path: "Voices").appending(path: folder)
        state = resting
        addOwn()
    }

    /// Voices that come with the app, because the download doesn't have them. The model looks for all of them in one folder.
    private func addOwn() {
        guard state == .ready else { return }
        for file in own {
            let copy = place.appending(path: "voices").appending(path: file.lastPathComponent)
            guard Self.bytes(of: copy) != Self.bytes(of: file) else { continue }
            try? FileManager.default.removeItem(at: copy)
            try? FileManager.default.copyItem(at: file, to: copy)
        }
    }

    var folder: URL? { state == .ready ? place : nil }
    var bytes: Int64 { list?.bytes ?? 0 }
    /// What still has to be fetched. Shared files may be here already.
    var missing: String { ((list?.files.filter { !isThere($0) }.reduce(0) { $0 + $1.bytes }) ?? 0).formatted(.byteCount(style: .file)) }
    var size: String { bytes.formatted(.byteCount(style: .file)) }

    private func whole(_ file: List.File) -> URL { place.appending(path: file.to ?? file.path).standardizedFileURL }
    private func isThere(_ file: List.File) -> Bool { Self.bytes(of: whole(file)) == file.bytes }
    private static func bytes(of file: URL) -> Int64 { (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0 }

    private var resting: ModelStore.State {
        guard let list else { return .failed("This copy of \(Brand.name) is missing a file.") }
        let done = list.files.filter(isThere).reduce(0) { $0 + $1.bytes }
        return done == list.bytes ? .ready : list.files.contains { !$0.isShared && isThere($0) } ? .paused(Double(done) / Double(list.bytes)) : .missing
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
                if state == .ready { onReady() }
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
            if mayRemoveShared() { for file in list?.files ?? [] where file.isShared { try? FileManager.default.removeItem(at: whole(file)) } }
            state = resting
        }
    }

    private func fetch(_ file: List.File, of list: List) async throws {
        // Two downloads may fetch the same shared file at once, so each puts it together in its own folder.
        let whole = whole(file), part = place.appending(path: file.path).appendingPathExtension("partial")
        for folder in [whole, part] { try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true) }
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

/// Everything that can be downloaded to speak naturally: English, voices for Indian languages, and one model for many others.
@MainActor final class VoiceLibrary {
    let english: VoicePack
    let wide: VoicePack
    /// The Indian languages with a voice each.
    let single: [(language: String, pack: VoicePack)]
    /// The other Indian languages, in one.
    let moody: VoicePack
    /// The best voices for nearly all of these.
    let expressive: VoicePack

    init() {
        func read<T: Decodable>(_ name: String, as type: T.Type) -> T? {
            Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "Speech").flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        english = VoicePack(read("phonon", as: VoicePack.List.self), folder: "phonon", own: Bundle.main.urls(forResourcesWithExtension: "safetensors", subdirectory: "Speech/voices") ?? [])
        // FluidAudio looks for a folder of exactly this name, and would fetch files of its own, unchecked, if it found none.
        wide = VoicePack(read("supertonic", as: VoicePack.List.self), folder: "supertonic-3")
        let lists = read("indic", as: [String: VoicePack.List].self)
        single = SpokenLanguage.single.map { ($0, VoicePack(lists?[$0], folder: "indic/" + $0)) }
        moody = VoicePack(lists?["moody"], folder: "indic/moody")
        expressive = VoicePack(read("zonos", as: VoicePack.List.self), folder: "zonos")
        for (language, pack) in single { pack.mayRemoveShared = { [weak self] in self?.single.allSatisfy { $0.language == language || $0.pack.state == .missing } ?? false } }
    }

    var all: [(engine: SpokenLanguage.Engine, pack: VoicePack)] { [(.phonon, english), (.supertonic, wide), (.zonos, expressive), (.indic, moody)] + single.map { (.indic, $0.pack) } }

    func pack(for language: String) -> VoicePack? {
        switch SpokenLanguage.engine(for: language) {
        case .phonon: english
        case .supertonic: wide
        case .zonos: expressive
        case .indic: single.first { $0.language == language }?.pack ?? moody
        case nil: nil
        }
    }

    /// The best voice that is here for a language: which engine speaks it, and from which folder.
    func best(for language: String) -> (engine: SpokenLanguage.Engine, folder: URL)? {
        if SpokenLanguage.expressive.contains(language), let folder = expressive.folder { return (.zonos, folder) }
        guard let engine = SpokenLanguage.engine(for: language), let folder = folder(for: language) else { return nil }
        return (engine, folder)
    }

    /// What the helper is given. The Indian languages lie next to each other in one folder.
    private func folder(for language: String) -> URL? {
        let folder = pack(for: language)?.folder
        return SpokenLanguage.engine(for: language) == .indic ? folder?.deletingLastPathComponent() : folder
    }
}

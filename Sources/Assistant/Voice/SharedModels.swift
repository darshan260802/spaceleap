import AssistantCore
import Foundation

/// A speech model another app downloaded.
struct FoundModel: Sendable, Equatable, Identifiable {
    let file: URL
    let name: String
    let bytes: Int64
    var id: String { file.path }
}

/// The folder where Hugging Face tools, and many apps, keep what they download. Files in it belong to those apps, so they are
/// used where they are and never changed or removed.
enum SharedModels {
    static let folder: URL = {
        let set = ProcessInfo.processInfo.environment
        if let hub = set["HF_HUB_CACHE"], !hub.isEmpty { return URL(fileURLWithPath: hub) }
        if let home = set["HF_HOME"], !home.isEmpty { return URL(fileURLWithPath: home).appending(path: "hub") }
        return URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".cache/huggingface/hub")
    }()

    /// A complete copy of exactly this model, if there is one.
    static func copy(of model: SpeechModel) -> URL? {
        let place = folder.appending(path: "models--" + model.source.replacingOccurrences(of: "/", with: "--"))
        return versions(in: place).map { $0.appending(path: model.file) }.first { isWhole($0, model) }
    }

    /// Finished files are links to a file named after its checksum, so there is no need to read gigabytes to be sure.
    private static func isWhole(_ file: URL, _ model: SpeechModel) -> Bool {
        let real = file.resolvingSymlinksInPath()
        return real.lastPathComponent == model.sha256 && size(of: real) == model.bytes
    }

    /// Other speech models there that the engine can run and that know English. Takes a moment, because each file's description is read.
    static func others(besides known: [SpeechModel]) async -> [FoundModel] {
        let places = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var files: [URL] = [], seen = Set(known.map(\.sha256))
        for place in places where place.lastPathComponent.hasPrefix("models--") {
            for version in versions(in: place) {
                for file in (try? FileManager.default.contentsOfDirectory(at: version, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "gguf" {
                    // Several versions may link to the same file.
                    if seen.insert(file.resolvingSymlinksInPath().lastPathComponent).inserted { files.append(file) }
                }
            }
        }
        guard !files.isEmpty else { return [] }
        let names = await TranscriberProcess.names(of: files)
        return names.map { FoundModel(file: $0.key, name: $0.value, bytes: size(of: $0.key.resolvingSymlinksInPath())) }.sorted { $0.name < $1.name }
    }

    static func size(of file: URL) -> Int64 { (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0 }

    private static func versions(in place: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: place.appending(path: "snapshots"), includingPropertiesForKeys: nil)) ?? []
    }
}

/// Everything that can understand speech besides Apple's recogniser: two models to download, and those already on this Mac.
@MainActor @Observable final class SpeechLibrary {
    let cohere: ModelStore
    let nano: ModelStore
    private(set) var found: [FoundModel] = []
    @ObservationIgnored var onReady: () -> Void = {} { didSet { for store in [cohere, nano] { store.onReady = onReady } } }

    init() {
        cohere = ModelStore(SpeechModel.fitting())
        nano = ModelStore([.nano])
    }

    /// Other apps may have added or removed models.
    func refresh() {
        cohere.refresh()
        nano.refresh()
    }

    func scan() async {
        refresh()
        found = await SharedModels.others(besides: [.full, .small, .nano])
    }

    func store(for choice: VoiceSettings.Recogniser) -> ModelStore? {
        switch choice {
        case .cohere: cohere
        case .nano: nano
        case .apple, .found: nil
        }
    }

    func file(for choice: VoiceSettings.Recogniser) -> URL? {
        if case .found(let path) = choice { return FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil }
        return store(for: choice)?.file
    }
}

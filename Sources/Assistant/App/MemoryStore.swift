import AssistantCore
import Foundation
import Observation
import os

/// Does all the work of the memory away from the interface: reading, finding, learning.
///
/// Nothing here runs on the main thread, and saving doesn't even hold up the next search.
actor MemoryKeeper {
    struct View: Sendable {
        var memory = Memory()
        var details: [PersonalDetail] = []
        /// Requests the user taught a way for.
        var taught: Set<String> = []
        var problem: String?
    }

    /// Each change, the newest one only when several come at once.
    nonisolated let views: AsyncStream<View>
    private let show: AsyncStream<View>.Continuation
    private var memory = Memory()
    private var details: [PersonalDetail] = []
    private var isLoaded = false
    private var saving: Task<Void, Never>?
    private var hasMoreToSave = false
    private var problem: String?

    private static let secret = "personal-details"
    private static let file = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "app.spaceleap.Spaceleap").appending(path: "memory.json")
    private static let log = Logger(subsystem: "app.spaceleap", category: "memory")

    init() { (views, show) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1)) }

    /// Everything else calls this first, so a task that comes right after opening finds the memory too.
    func load() {
        guard !isLoaded else { return }
        isLoaded = true
        let start = ContinuousClock.now
        if let data = try? Data(contentsOf: Self.file) {
            if let saved = try? JSONDecoder().decode(Memory.self, from: data) { memory = saved }
            else {
                // Set aside instead of written over, so nothing learned is lost for good.
                let aside = Self.file.deletingLastPathComponent().appending(path: "memory-damaged-\(Int(Date.now.timeIntervalSince1970)).json")
                try? FileManager.default.moveItem(at: Self.file, to: aside)
            }
        }
        // Without the model, entries are still found by their words.
        let meaning = Bundle.main.url(forResource: "Memory", withExtension: nil).flatMap { try? Meaning(folder: $0) }
        memory.index(with: meaning)
        details = Secrets.read(Self.secret).flatMap { try? JSONDecoder().decode([PersonalDetail].self, from: $0) } ?? []
        Self.log.notice("Read \(self.memory.facts.count) facts in \(start.duration(to: .now) / .milliseconds(1), format: .fixed(precision: 1)) ms, by meaning: \(meaning != nil)")
        publish()
    }

    // MARK: Finding

    /// `recent` is when the first request the task already knows about was made.
    func notes(for task: String, recent: Date) -> Notes {
        load()
        let start = ContinuousClock.now
        var notes = memory.notes(for: task, recent: recent)
        notes.details = details.map(\.label)
        Self.log.info("Searched in \(start.duration(to: .now) / .milliseconds(1), format: .fixed(precision: 2)) ms")
        return notes
    }

    func search(_ words: String) -> Notes {
        load()
        return memory.search(words)
    }

    func savedDetails() -> [PersonalDetail] {
        load()
        return details
    }

    // MARK: Changing

    /// Returns what went wrong, in words for the model, or nil.
    func perform(_ action: MemoryAction) -> String? {
        load()
        do {
            switch action {
            case .remember(let text, let topics): try memory.remember(text, topics: topics)
            case .learn(let task, let steps): try memory.learn(task, steps: steps)
            case .forget(let words):
                let label = words.lowercased()
                if details.contains(where: { $0.label == label }) { try forget(detail: label) } else { try memory.forget(words) }
            }
            changed()
            return nil
        } catch { return (error as? CommandError)?.description ?? error.localizedDescription }
    }

    /// Only call this once the user has said yes. Unlike the rest it is written before this returns, since the user is told it was saved.
    func save(_ new: [PersonalDetail]) throws {
        load()
        try write(details.filter { old in !new.contains { $0.label == old.label } } + new)
    }

    func forget(detail label: String) throws {
        load()
        try write(details.filter { $0.label != label })
    }

    /// Notes a finished request, and which entries it could use.
    func finished(_ request: String, worked: Bool, used: Set<UUID>) {
        load()
        memory.note(request, worked: worked)
        memory.touch(used)
        changed()
    }

    func remove(_ id: UUID) {
        memory.remove(id)
        changed()
    }

    func edit(_ id: UUID, to text: String) -> Bool {
        defer { changed() }
        return memory.change(id, to: text)
    }

    func clearDiary() {
        memory.clearDiary()
        changed()
    }

    func forgetEverything() {
        load()
        memory.removeAll()
        try? write([])
        changed()
    }

    // MARK: Files

    /// Returns once everything is in the file.
    func flush() async { while let saving { await saving.value } }

    private func publish() { show.yield(View(memory: memory, details: details, taught: memory.taught, problem: problem)) }

    /// Changes that come while the file is being written go into the next one together.
    private func changed() {
        publish()
        hasMoreToSave = true
        guard saving == nil else { return }
        saving = Task {
            while hasMoreToSave {
                hasMoreToSave = false
                let memory = memory
                let failure = await Task.detached(priority: .utility) { () -> String? in
                    do { try Self.write(memory); return nil } catch { return error.localizedDescription }
                }.value
                if failure != problem {
                    problem = failure
                    publish()
                }
            }
            saving = nil
        }
    }

    private static func write(_ memory: Memory) throws {
        let files = FileManager.default
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(memory).write(to: file, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func write(_ new: [PersonalDetail]) throws {
        try Secrets.write(new.isEmpty ? nil : JSONEncoder().encode(new), Self.secret)
        details = new
        publish()
    }
}

/// What the interface shows of the memory. The work is done by the keeper.
@MainActor @Observable final class MemoryStore {
    private(set) var view = MemoryKeeper.View()
    @ObservationIgnored let keeper = MemoryKeeper()

    func load() {
        Task { [weak self, views = keeper.views] in for await view in views { self?.view = view } }
        Task.detached(priority: .utility) { [keeper] in await keeper.load() }
    }

    /// The user taught a way of their own for exactly this request.
    func hasWay(for request: String) -> Bool { !view.taught.isEmpty && view.taught.contains(Memory.plain(request)) }
}

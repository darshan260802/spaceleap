import AssistantCore
import Foundation
import Observation

/// Keeps what Spaceleap has learned about the user in one private file on this Mac. Personal details are sealed with the keys instead.
@MainActor @Observable final class MemoryStore {
    private(set) var memory = Memory()
    private(set) var details: [PersonalDetail] = []
    @ObservationIgnored private let file = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "app.spaceleap.Spaceleap").appending(path: "memory.json")
    private static let secret = "personal-details"

    func load() {
        if let data = try? Data(contentsOf: file) {
            if let saved = try? JSONDecoder().decode(Memory.self, from: data) { memory = saved }
            else {
                // Set aside instead of written over, so nothing learned is lost for good.
                let aside = file.deletingLastPathComponent().appending(path: "memory-damaged-\(Int(Date.now.timeIntervalSince1970)).json")
                try? FileManager.default.moveItem(at: file, to: aside)
            }
        }
        details = Secrets.read(Self.secret).flatMap { try? JSONDecoder().decode([PersonalDetail].self, from: $0) } ?? []
    }

    /// `recent` is when the first request the task already knows about was made.
    func notes(for task: String, recent: Date) -> Notes {
        var notes = memory.notes(for: task, recent: recent)
        notes.details = details.map(\.label)
        return notes
    }

    /// Returns what went wrong, in words for the model, or nil.
    func perform(_ action: MemoryAction) -> String? {
        do {
            switch action {
            case .remember(let text): try change { try $0.remember(text) }
            case .learn(let task, let steps): try change { try $0.learn(task, steps: steps) }
            case .forget(let words):
                let label = words.lowercased()
                if details.contains(where: { $0.label == label }) { try forget(detail: label) } else { try change { try $0.forget(words) } }
            }
            return nil
        } catch { return (error as? CommandError)?.description ?? error.localizedDescription }
    }

    /// Only call this once the user has said yes.
    func save(_ new: [PersonalDetail]) throws {
        try write(details.filter { old in !new.contains { $0.label == old.label } } + new)
    }

    func forget(detail label: String) throws { try write(details.filter { $0.label != label }) }

    /// Notes a finished request, and which entries it could use.
    func finished(_ request: String, worked: Bool, used: Set<UUID>) {
        try? change {
            $0.note(request, worked: worked)
            $0.touch(used)
        }
    }

    func remove(_ id: UUID) { try? change { $0.remove(id) } }
    func edit(_ id: UUID, to text: String) -> Bool { (try? change { $0.change(id, to: text) }) ?? false }
    func clearDiary() { try? change { $0.clearDiary() } }

    func forgetEverything() {
        try? change { $0 = Memory() }
        try? write([])
    }

    /// Nothing counts as changed until it is safely in the file.
    @discardableResult private func change<T>(_ action: (inout Memory) throws -> T) throws -> T {
        var new = memory
        let result = try action(&new)
        guard new != memory else { return result }
        let files = FileManager.default
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(new).write(to: file, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        memory = new
        return result
    }

    private func write(_ new: [PersonalDetail]) throws {
        try Secrets.write(new.isEmpty ? nil : JSONEncoder().encode(new), Self.secret)
        details = new
    }
}

import Foundation
import MacBotCore
import Observation

/// Requests MacBot can repeat without the model. Kept in one private file on this Mac.
@MainActor @Observable final class LearnedTasks {
    private(set) var lessons: [Lesson] = []
    @ObservationIgnored private let file: URL

    init() {
        let folder = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "app.macbot.MacBot")
        file = folder.appending(path: "learned.json")
        let saved = (try? JSONDecoder().decode([Lesson].self, from: Data(contentsOf: file))) ?? []
        lessons = saved.filter(\.isSelfContained)
        if lessons.count != saved.count { save() }
    }

    /// Exact requests win over patterns with a changing part.
    func plan(for request: String) -> (plan: LocalPlan, id: String)? {
        for lesson in lessons.sorted(by: { $0.pattern.count > $1.pattern.count }) {
            if let plan = lesson.plan(for: request) { return (plan, lesson.id) }
        }
        return nil
    }

    func add(_ lesson: Lesson) {
        lessons.removeAll { $0.id == lesson.id }
        lessons.append(lesson)
        if lessons.count > 200 { lessons.removeFirst() }
        save()
    }

    func forget(_ id: String) {
        lessons.removeAll { $0.id == id }
        save()
    }

    func forgetAll() {
        lessons = []
        save()
    }

    private func save() {
        let files = FileManager.default
        try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(lessons) else { return }
        try? data.write(to: file, options: .atomic)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

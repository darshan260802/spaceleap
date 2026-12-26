import Foundation
import AssistantCore
import Observation

/// Requests Spaceleap can repeat without the model. Kept in one private file on this Mac.
@MainActor @Observable final class LearnedTasks {
    private(set) var lessons: [Lesson] = []
    /// Why the last task wasn't learned.
    var note: String?

    /// The browser named in the most recent learned task.
    var browser: String? {
        for step in lessons.reversed().flatMap(\.steps) {
            if case .url(_, let name?, _)? = try? CommandParser.parse(step.line) { return name }
        }
        return nil
    }

    @ObservationIgnored private let file: URL

    init() {
        let folder = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "app.spaceleap.Spaceleap")
        file = folder.appending(path: "learned.json")
        let saved = (try? JSONDecoder().decode([Lesson].self, from: Data(contentsOf: file))) ?? []
        lessons = saved.filter(\.isSelfContained)
        if lessons.count != saved.count { save() }
    }

    /// Every lesson that fits, most specific first. Which one suits the screen is decided when the task starts.
    func plans(for request: String) -> [LocalPlan] {
        lessons.sorted { ($0.startSite != nil ? 1 : 0, $0.pattern.count) > ($1.startSite != nil ? 1 : 0, $1.pattern.count) }.compactMap { $0.plan(for: request) }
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

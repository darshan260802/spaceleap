import AppKit
import MacBotCore

/// Finds installed apps by the name a person would use.
enum AppIndex {
    static func find(_ name: String) -> URL? {
        let wanted = normal(name)
        guard !wanted.isEmpty else { return nil }
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular && normal($0.localizedName ?? "") == wanted }) {
            return running.bundleURL
        }
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                       NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"]
        let files = FileManager.default
        let apps = folders.flatMap { folder in
            ((try? files.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }.map { URL(filePath: folder).appending(path: $0) }
        }
        func names(_ url: URL) -> [String] {
            [normal(url.deletingPathExtension().lastPathComponent), normal(files.displayName(atPath: url.path))]
        }
        return apps.first { names($0).contains(wanted) }
            ?? apps.filter { url in names(url).contains { $0.hasPrefix(wanted) || $0.hasSuffix(wanted) } }
                .min { $0.lastPathComponent.count < $1.lastPathComponent.count }
    }

    /// Names worth teaching the speech recogniser.
    static func names() -> [String] {
        let folders = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
        let found = folders.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
        return Array(Set(found.filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) })).sorted()
    }

    private static func normal(_ name: String) -> String {
        var name = name.lowercased()
        if name.hasSuffix(".app") { name.removeLast(4) }
        return name.filter { $0.isLetter || $0.isNumber }
    }
}

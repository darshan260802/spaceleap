import AssistantCore
import Foundation

/// Brings settings, learned tasks and keys over from the app's earlier name. Safe to delete before the first public release.
enum Migration {
    private static let old = "app.macbot.MacBot"

    static func runOnce() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "hasMigrated"), defaults.data(forKey: "settings") == nil else { return }
        defaults.set(true, forKey: "hasMigrated")
        guard let saved = defaults.persistentDomain(forName: old) else { return }
        for key in ["settings", "chatgptHostID"] { if let value = saved[key] { defaults.set(value, forKey: key) } }
        // macOS sees a new app and has to be asked for permissions again, which the welcome window walks through.
        var settings = AppSettings.load()
        settings.hasFinishedWelcome = false
        settings.save()

        let files = FileManager.default, support = URL.applicationSupportDirectory
        let folder = support.appending(path: Bundle.main.bundleIdentifier ?? "app.spaceleap.Spaceleap")
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? files.copyItem(at: support.appending(path: old).appending(path: "learned.json"), to: folder.appending(path: "learned.json"))

        for account in ["chatgpt-plan"] + Connection.allCases.map(\.keychainAccount) {
            if let secret = Keychain.read(account, service: old) { try? Keychain.write(secret, account) }
        }
    }
}

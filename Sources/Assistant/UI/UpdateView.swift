import AssistantCore
import SwiftUI

/// Asks whether to install a new version, and shows how that is going.
struct UpdateView: View {
    @Bindable var model: AppModel
    var close: () -> Void

    private var updater: Updater { model.updater }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            Face(mood: mood, size: 64)
            VStack(alignment: .leading, spacing: 10) {
                switch updater.state {
                case .idle, .checking:
                    title("Looking for a new version")
                    ProgressView().controlSize(.small)
                    buttons { Button("Cancel") { updater.cancel(); close() } }
                case .current:
                    title("You have the newest version")
                    detail("\(Brand.name) \(Updater.current?.description ?? "").")
                    buttons { Button("OK", action: close).keyboardShortcut(.defaultAction) }
                case .available(let release):
                    title("\(Brand.name) \(release.version.description) is available")
                    detail("You have \(Updater.current?.description ?? "an older version"). Would you like to install it? \(Brand.name) reopens by itself, and your settings and permissions stay.")
                    notes(release)
                    Toggle("Install new versions by itself from now on", isOn: $model.settings.updates.installs).toggleStyle(.checkbox)
                    buttons {
                        Button("Skip This Version") { model.settings.updates.skipped = release.version.description; close() }
                        Spacer()
                        Button("Later", action: close).keyboardShortcut(.cancelAction)
                        Button("Install") { updater.install() }.keyboardShortcut(.defaultAction)
                    }
                case .downloading(let release, let share):
                    title("Downloading \(release.version.description)")
                    ProgressView(value: min(1, share)).tint(Theme.accent)
                    detail("\(Int64(Double(release.bytes) * min(1, share)).formatted(.byteCount(style: .file))) of \(release.bytes.formatted(.byteCount(style: .file)))").monospacedDigit()
                    buttons { Button("Cancel") { updater.cancel() } }
                case .installing(let release):
                    title("Installing \(release.version.description)")
                    ProgressView().controlSize(.small)
                    detail("\(Brand.name) reopens in a moment.")
                case .waiting(let release):
                    title("\(release.version.description) is ready")
                    detail("\(Brand.name) reopens as soon as what it is doing is finished. Restarting now stops it.")
                    buttons { Button("Restart Now") { updater.restartNow() }.keyboardShortcut(.defaultAction) }
                case .failed(let problem):
                    title("That didn’t work")
                    detail(problem)
                    buttons {
                        Button("Open the Download Page") { NSWorkspace.shared.open(AppModel.downloads) }
                        Button("OK", action: close).keyboardShortcut(.defaultAction)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.ui(13.5)).tint(Theme.accent)
        .padding(24)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var mood: Mood {
        switch updater.state {
        case .checking, .downloading, .installing, .waiting: .working
        case .current, .available: .happy
        case .failed: .sad
        case .idle: .idle
        }
    }

    private func title(_ text: String) -> some View { Text(text).font(.ui(17, .semibold)) }
    private func detail(_ text: String) -> some View { Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func buttons(@ViewBuilder _ content: () -> some View) -> some View { HStack(spacing: 8, content: content).frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 6) }

    @ViewBuilder private func notes(_ release: Release) -> some View {
        if !release.notes.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(release.notes.components(separatedBy: "\n").filter { !$0.isEmpty }.enumerated()), id: \.offset) { _, line in row(line) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .frame(height: 190)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 10))
        }
    }

    /// Release notes use headings, lists and bold, nothing more.
    @ViewBuilder private func row(_ line: String) -> some View {
        let isHeading = line.hasPrefix("#"), isItem = line.hasPrefix("- "), text = isHeading ? line.drop { "# ".contains($0) } : isItem ? line.dropFirst(2) : line[...]
        let words = (try? AttributedString(markdown: String(text))) ?? AttributedString(String(text))
        if isHeading { Text(words).font(.ui(13.5, .semibold)).padding(.top, 4) }
        else if isItem { HStack(alignment: .firstTextBaseline, spacing: 7) { Text("•").foregroundStyle(.secondary); Text(words).fixedSize(horizontal: false, vertical: true) } }
        else { Text(words).fixedSize(horizontal: false, vertical: true) }
    }
}

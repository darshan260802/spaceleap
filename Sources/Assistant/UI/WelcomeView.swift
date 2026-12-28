import AssistantCore
import SwiftUI

struct WelcomeView: View {
    let model: AppModel
    var openModelSettings: () -> Void
    var finish: () -> Void

    private var hasModel: Bool { !(model.settings.connection == .chatGPT && model.planEmail == nil) && !(model.settings.connection == .claudeCode && model.claude == nil) && !model.settings.provider.model.isEmpty }

    private var isReady: Bool { hasModel && model.permissions.allGranted }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                Face(mood: isReady ? .happy : .idle, size: 132, leaps: isReady ? 1 : 0)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Say it, and I leap").font(.ui(29, .semibold))
                    Text("I’m \(Brand.name). I work in your apps while you watch, and you can stop or redirect me at any time.")
                        .font(.ui(15)).foregroundStyle(.white.opacity(0.75)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, 20).padding(.trailing, 34).padding(.top, 34).padding(.bottom, 26)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { Sky() }
            .environment(\.colorScheme, .dark)
            VStack(alignment: .leading, spacing: 26) {
            VStack(spacing: 0) {
                step("Connect a model", "Use your ChatGPT plan, Claude Code or your own API key.", isDone: hasModel, button: "Connect…", action: openModelSettings)
                Divider()
                step("Screen Recording", "Lets \(Brand.name) see what you're working on.", isDone: model.permissions.screen, button: "Allow…", action: model.permissions.requestScreen)
                Divider()
                step("Accessibility", "Lets \(Brand.name) find buttons, click and type.", isDone: model.permissions.accessibility, button: "Allow…",
                     action: model.permissions.requestAccessibility)
            }
            .padding(.horizontal, 16)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 14))

            HStack {
                Text("Press \(model.settings.shortcut.title) any time to open \(Brand.name).").foregroundStyle(.secondary)
                Spacer()
                Button("Start", action: finish).buttonStyle(LauncherButton(isPrimary: true)).keyboardShortcut(.defaultAction)
                    .disabled(!isReady)
            }
            }
            .padding(32)
        }
        .ignoresSafeArea(edges: .top)
        .font(.ui(14))
        .tint(Theme.accent)
        .frame(width: 580)
        .task {
            // macOS sends no notice when a permission is granted.
            while !Task.isCancelled {
                model.permissions.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func step(_ title: String, _ detail: String, isDone: Bool, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.ui(14.5, .medium))
                Text(detail).font(.ui(13)).foregroundStyle(.secondary)
            }
            Spacer()
            if isDone { Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(Theme.accent).accessibilityLabel("Done") }
            else { Button(button, action: action) }
        }
        .frame(minHeight: 62)
    }
}

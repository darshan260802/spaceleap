import AssistantCore
import SwiftUI

struct WelcomeView: View {
    let model: AppModel
    var openModelSettings: () -> Void
    var finish: () -> Void

    private var hasModel: Bool { !(model.settings.connection == .chatGPT && model.planEmail == nil) && !model.settings.provider.model.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 14) {
                Face(mood: hasModel && model.permissions.allGranted ? .happy : .idle, size: 92).padding(.leading, -12)
                Text("Your Mac, on request").font(.ui(30, .semibold))
                Text("Tell \(Brand.name) what you need. It works in your apps while you watch, and you can stop or redirect it at any time.")
                    .font(.ui(15)).foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 0) {
                step("Connect a model", "Use your ChatGPT plan or your own API key.", isDone: hasModel, button: "Connect…", action: openModelSettings)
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
                Button("Start", action: finish).buttonStyle(.glassProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                    .disabled(!(hasModel && model.permissions.allGranted))
            }
        }
        .font(.ui(14))
        .tint(Theme.accent)
        .padding(36)
        .frame(width: 560)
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
            if isDone { Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(.green).accessibilityLabel("Done") }
            else { Button(button, action: action) }
        }
        .frame(minHeight: 62)
    }
}

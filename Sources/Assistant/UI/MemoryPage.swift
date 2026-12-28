import AssistantCore
import SwiftUI

/// Everything that is remembered, open to the user to read, correct and forget.
struct MemoryPage: View {
    @Bindable var model: AppModel
    @LocalState private var isForgetting = false

    private var store: MemoryStore { model.memory }

    var body: some View {
        Section {
            Toggle(isOn: $model.settings.remembers) {
                Text("Get to know me")
                Note("Learns what you like and how you want things done while you work together. Nothing is watched in between.")
            }
            .tint(Theme.track)
        }

        Section {
            if store.details.isEmpty { Note("Nothing saved. When a task needs your name or email, \(Brand.name) asks you, and then asks whether to keep it.") }
            ForEach(store.details) { detail in
                LabeledContent(detail.label.prefix(1).uppercased() + detail.label.dropFirst()) {
                    HStack {
                        Text(detail.value).textSelection(.enabled)
                        ForgetButton(name: detail.label) { try? store.forget(detail: detail.label) }
                    }
                }
            }
        } header: { Text("Your details").font(.ui(13, .semibold)) } footer: { Note("Sealed by this Mac’s security chip. Your AI model gets them only when a task needs them.") }

        Section {
            if store.memory.facts.isEmpty { Note("Nothing yet. You can also just say it: “Remember that I prefer window seats.”") }
            ForEach(store.memory.facts.reversed()) { FactRow(store: store, fact: $0) }
        } header: { Text("About you").font(.ui(13, .semibold)) }

        Section {
            if store.memory.ways.isEmpty { Note("Nothing yet. When a task goes wrong, tell \(Brand.name) the steps. It does it that way the next time.") }
            ForEach(store.memory.ways.reversed()) { way in
                DisclosureGroup {
                    ForEach(Array(way.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1)").font(.code(12)).foregroundStyle(.secondary).frame(width: 18, alignment: .trailing)
                            Text(step).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } label: {
                    HStack {
                        Text(way.task.prefix(1).uppercased() + way.task.dropFirst())
                        Spacer()
                        ForgetButton(name: way.task) { store.remove(way.id) }
                    }
                }
            }
        } header: { Text("How you want things done").font(.ui(13, .semibold)) }

        Section {
            Toggle("Repeat familiar tasks at once", isOn: $model.settings.learnsTasks).tint(Theme.track)
            if let note = model.learned.note { Note(note) }
            if !model.learned.lessons.isEmpty {
                DisclosureGroup("\(model.learned.lessons.count) learned") {
                    ForEach(model.learned.lessons.reversed()) { lesson in
                        LabeledContent(lesson.title) { ForgetButton(name: lesson.title) { model.learned.forget(lesson.id) } }
                    }
                    Button("Forget All") { model.learned.forgetAll() }
                }
            }
        } header: { Text("Shortcuts it found").font(.ui(13, .semibold)) } footer: {
            Note("Repeats a request that worked without waiting for the model. Your request and the steps are kept on this Mac. Text you didn’t say isn’t.")
        }

        Section {
            LabeledContent {
                Button("Clear") { store.clearDiary() }.disabled(store.memory.diary.isEmpty)
            } label: {
                Text("Past requests")
                Note(store.memory.diary.isEmpty ? "None kept." : "\(store.memory.diary.count) kept, without their results, so “like last week” makes sense.")
            }
            Button("Forget Everything…", role: .destructive) { isForgetting = true }
                .disabled(store.memory.isEmpty && store.details.isEmpty && model.learned.lessons.isEmpty)
        }
        .confirmationDialog("Forget everything \(Brand.name) knows about you?", isPresented: $isForgetting) {
            Button("Forget Everything", role: .destructive) { model.forgetEverything() }
        } message: { Text("Your details, what it learned about you, how you want things done and its shortcuts are removed. This can’t be undone.") }
    }
}

private struct ForgetButton: View {
    let name: String
    let action: () -> Void

    var body: some View {
        Button("Forget \(name)", systemImage: "minus.circle", action: action)
            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Forget")
    }
}

/// One fact, corrected in place. It is kept on Return or when the cursor leaves.
private struct FactRow: View {
    let store: MemoryStore
    let fact: Memory.Fact
    @LocalState private var text: String
    @FocusState private var isFocused: Bool

    init(store: MemoryStore, fact: Memory.Fact) {
        self.store = store
        self.fact = fact
        _text = LocalState(initialValue: fact.text)
    }

    var body: some View {
        HStack {
            TextField("Fact", text: $text, axis: .vertical).labelsHidden().textFieldStyle(.plain).focused($isFocused).onSubmit(keep)
            ForgetButton(name: fact.text) { store.remove(fact.id) }
        }
        .onChange(of: isFocused) { _, value in if !value { keep() } }
        .onChange(of: fact.text) { _, value in text = value }
    }

    private func keep() {
        guard text != fact.text else { return }
        // A password or a phone number doesn't belong here, so the old words come back.
        if !store.edit(fact.id, to: text) { text = fact.text }
    }
}

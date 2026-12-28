import AssistantCore
import SwiftUI

/// Everything that is remembered, open to the user to read, correct and forget.
struct MemoryPage: View {
    @Bindable var model: AppModel
    @LocalState private var isForgetting = false
    @LocalState private var search = ""
    /// Thousands of rows at once would make the window slow to open.
    @LocalState private var shown = Self.step
    private static let step = 40

    private var keeper: MemoryKeeper { model.memory.keeper }
    private var memory: Memory { model.memory.view.memory }
    private var details: [PersonalDetail] { model.memory.view.details }

    private func act(_ action: @escaping @Sendable (MemoryKeeper) async -> Void) { Task { [keeper] in await action(keeper) } }

    var body: some View {
        Section {
            Toggle(isOn: $model.settings.remembers) {
                Text("Get to know me")
                Note("Learns what you like and how you want things done while you work together. Nothing is watched in between.")
            }
            .tint(Theme.track)
            if let problem = model.memory.view.problem { Text("New things couldn’t be saved: \(problem)").font(.ui(12)).foregroundStyle(Theme.warning) }
        }

        Section {
            if details.isEmpty { Note("Nothing saved. When a task needs your name or email, \(Brand.name) asks you, and then asks whether to keep it.") }
            ForEach(details) { detail in
                LabeledContent(detail.label.prefix(1).uppercased() + detail.label.dropFirst()) {
                    HStack {
                        Text(detail.value).textSelection(.enabled)
                        ForgetButton(name: detail.label) { act { try? await $0.forget(detail: detail.label) } }
                    }
                }
            }
        } header: { Text("Your details").font(.ui(13, .semibold)) } footer: { Note("Sealed by this Mac’s security chip. Your AI model gets them only when a task needs them.") }

        Section {
            if memory.facts.isEmpty { Note("Nothing yet. You can also just say it: “Remember that I prefer window seats.”") }
            if memory.facts.count > Self.step {
                TextField("Search", text: $search, prompt: Text("Search \(memory.facts.count) facts")).labelsHidden()
                    .onChange(of: search) { shown = Self.step }
            }
            let found = facts
            ForEach(found.prefix(shown)) { FactRow(keeper: keeper, fact: $0) }
            if found.count > shown { Button("Show More") { shown += Self.step * 2 } }
        } header: { Text("About you").font(.ui(13, .semibold)) }

        Section {
            if memory.ways.isEmpty { Note("Nothing yet. When a task goes wrong, tell \(Brand.name) the steps. It does it that way the next time.") }
            ForEach(memory.ways.reversed().prefix(shown)) { way in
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
                        ForgetButton(name: way.task) { act { await $0.remove(way.id) } }
                    }
                }
            }
            if memory.ways.count > shown { Button("Show More") { shown += Self.step * 2 } }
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
                Button("Clear") { act { await $0.clearDiary() } }.disabled(memory.diary.isEmpty)
            } label: {
                Text("Past requests")
                Note(memory.diary.isEmpty ? "None kept." : "\(memory.diary.count) kept, without their results, so “like last week” makes sense.")
            }
            Button("Forget Everything…", role: .destructive) { isForgetting = true }
                .disabled(memory.isEmpty && details.isEmpty && model.learned.lessons.isEmpty)
        }
        .confirmationDialog("Forget everything \(Brand.name) knows about you?", isPresented: $isForgetting) {
            Button("Forget Everything", role: .destructive) { model.forgetEverything() }
        } message: { Text("Your details, what it learned about you, how you want things done and its shortcuts are removed. This can’t be undone.") }
    }

    /// Newest first.
    private var facts: [Memory.Fact] {
        let wanted = search.trimmingCharacters(in: .whitespaces)
        return wanted.isEmpty ? memory.facts.reversed() : memory.facts.reversed().filter { $0.text.localizedCaseInsensitiveContains(wanted) }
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
    let keeper: MemoryKeeper
    let fact: Memory.Fact
    @LocalState private var text: String
    @FocusState private var isFocused: Bool

    init(keeper: MemoryKeeper, fact: Memory.Fact) {
        self.keeper = keeper
        self.fact = fact
        _text = LocalState(initialValue: fact.text)
    }

    var body: some View {
        HStack {
            TextField("Fact", text: $text, axis: .vertical).labelsHidden().textFieldStyle(.plain).focused($isFocused).onSubmit(keep)
            ForgetButton(name: fact.text) { Task { [keeper] in await keeper.remove(fact.id) } }
        }
        .onChange(of: isFocused) { _, value in if !value { keep() } }
        .onChange(of: fact.text) { _, value in text = value }
    }

    private func keep() {
        guard text != fact.text else { return }
        // A password or a phone number doesn't belong here, so the old words come back.
        Task { if !(await keeper.edit(fact.id, to: text)) { text = fact.text } }
    }
}

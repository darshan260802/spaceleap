import AssistantCore
import SwiftUI

/// Settings > Voice: whether and how replies are read aloud.
struct ReplySection: View {
    @Bindable var model: AppModel

    private var reply: ReplySpeech { model.settings.voice.reply }
    private var pack: VoicePack { model.speaker.library.english }

    var body: some View {
        Section {
            Toggle("Speak replies", isOn: $model.settings.voice.speaksReplies).tint(Theme.track)
            Toggle(isOn: $model.settings.voice.speaksWhenOff) {
                Text("Speak when the mic is off")
                Note("Otherwise switching the microphone off silences replies too. With push to talk they are always spoken.")
            }
            .tint(Theme.track)
            .disabled(!model.settings.voice.speaksReplies)
            Picker("Voices", selection: $model.settings.voice.reply.engine) {
                Text("Natural").tag(ReplySpeech.Engine.natural)
                Text("Apple").tag(ReplySpeech.Engine.apple)
            }
            if reply.engine == .natural { PackRow(pack: pack, title: "Natural voices", missing: "\(pack.size) download, free. Until then, Apple’s basic voice speaks.") {} }
            Picker("Gender", selection: $model.settings.voice.reply.gender) {
                Text("Female").tag(ReplyVoice.Gender.female)
                Text("Male").tag(ReplyVoice.Gender.male)
            }
            .pickerStyle(.segmented)
            if reply.engine == .natural {
                Picker("Sounds", selection: $model.settings.voice.reply.age) {
                    Text("Young").tag(ReplyVoice.Age.young)
                    Text("Adult").tag(ReplyVoice.Age.adult)
                    Text("Middle-aged").tag(ReplyVoice.Age.middle)
                }
                Picker("Voice", selection: Binding(get: { reply.voice.id }, set: { model.settings.voice.reply.voiceID = $0 })) {
                    ForEach(ReplyVoice.group(reply.gender, reply.age)) { Text("\($0.name), \($0.accent == .american ? "American" : "British")").tag($0.id) }
                }
            }
            LabeledContent("Speed") {
                HStack {
                    Slider(value: $model.settings.voice.reply.speed, in: ReplySpeech.speeds, step: 0.05).labelsHidden().tint(Theme.accent).frame(maxWidth: 200)
                    Text("\(reply.speed, format: .number.precision(.fractionLength(2)))×").monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                }
            }
            LabeledContent {
                Button(model.speaker.isPreviewing ? "Stop" : "Play", systemImage: model.speaker.isPreviewing ? "stop.fill" : "play.fill") {
                    model.speaker.isPreviewing ? model.speaker.stop() : model.speaker.preview(reply, locale: model.settings.voice.locale)
                }
            } label: {
                Text("Preview")
                Note(previewNote)
            }
        } header: { Text("Spoken replies").font(.ui(13, .semibold)) } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if reply.engine == .natural {
                    Note("Made on this Mac by Phonon, for replies in English. Your replies are never uploaded. “Sounds” is how the maker describes each voice, not anyone’s real age. Other languages are below.")
                } else {
                    Note("The voices that come with macOS sound basic. If you add an enhanced or premium one in System Settings, under Accessibility, it is used by itself.")
                }
            }
        }
        // Another voice was chosen, so the old one shouldn't go on.
        .onChange(of: reply) { if model.speaker.isPreviewing { model.speaker.stop() } }
        .onDisappear { if model.speaker.isPreviewing { model.speaker.stop() } }
    }

    private var previewNote: String {
        if let problem = model.speaker.problem { return problem }
        switch model.speaker.source {
        case .apple(let name) where model.speaker.isSpeaking: return "Speaking with \(name), an Apple voice"
        case .natural(let name) where model.speaker.isSpeaking: return "Speaking with \(name)"
        default: return reply.engine == .natural && pack.state != .ready ? "Uses Apple’s basic voice until the download is ready" : "The first time can take up to a minute"
        }
    }
}

/// Settings > Voice: natural voices for other languages, each a download of its own.
struct ReplyLanguagesSection: View {
    let model: AppModel

    private var library: VoiceLibrary { model.speaker.library }
    private var hasBest: Bool { library.expressive.state == .ready }

    var body: some View { if model.settings.voice.reply.engine == .natural { section } }

    private var section: some View {
        Section {
            row(sample(of: SpokenLanguage.expressive), library.expressive, title: "Hindi, Gujarati and \(SpokenLanguage.expressive.count - 2) more Indian languages, best voices")
            // The small ones aren't needed next to it, but stay in sight while they take up room.
            ForEach(library.single.filter { !hasBest || $0.pack.state != .missing }, id: \.language) { row($0.language, $0.pack, title: "\(Speaker.name(of: $0.language)), small voice") }
            if !hasBest || library.moody.state != .missing {
                row(sample(of: SpokenLanguage.moody), library.moody, title: SpokenLanguage.moody.map(Speaker.name).formatted(.list(type: .and).locale(Locale(identifier: "en"))) + ", small voices")
            }
            row(sample(of: SpokenLanguage.wide), library.wide, title: "Spanish, French, German, Japanese and \(SpokenLanguage.wide.count - 4) more")
        } header: { Text("Spoken replies in other languages").font(.ui(13, .semibold)) } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Note("I answer in the language you use, and pick the voice for it by myself. All of these are made on this Mac. Without a download, Apple’s voice speaks where macOS has one. ")
                Note("The best Indian voices need about 1.3 GB of memory while they speak, so a Mac with 8 GB is better off with the small ones.")
                Note("The last one is Supertonic 3. Its licence forbids harmful uses, such as passing its voice off as a real person’s.")
                Link("Read the licence", destination: URL(string: "https://huggingface.co/FluidInference/supertonic-3-coreml/blob/main/LICENSE")!).font(.ui(12))
            }
        }
    }

    /// The user's own language if it is among them.
    private func sample(of languages: [String]) -> String { Locale.preferredLanguages.map { String($0.prefix(2)) }.first(where: languages.contains) ?? languages[0] }

    private func row(_ language: String, _ pack: VoicePack, title: String? = nil) -> some View {
        PackRow(pack: pack, title: title ?? Speaker.name(of: language), missing: "\(pack.missing) download, free") {
            Button(model.speaker.isPreviewing ? "Stop" : "Play", systemImage: model.speaker.isPreviewing ? "stop.fill" : "play.fill") {
                model.speaker.isPreviewing ? model.speaker.stop() : model.speaker.preview(model.settings.voice.reply, locale: model.settings.voice.locale, language: language)
            }
        }
    }
}

/// One download of voices: how far it is, and what can be done with it. `extra` is shown once it is ready.
private struct PackRow<Extra: View>: View {
    let pack: VoicePack
    let title: String
    let missing: String
    @ViewBuilder let extra: Extra

    var body: some View {
        LabeledContent {
            HStack {
                switch pack.state {
                case .missing: Button("Download") { pack.download() }
                case .downloading, .checking: Button("Pause") { pack.pause() }
                case .paused:
                    Button("Remove") { pack.remove() }
                    Button("Resume") { pack.download() }
                case .ready:
                    extra
                    Button("Remove") { pack.remove() }
                case .failed: Button("Try Again") { pack.download() }
                }
            }
        } label: {
            Text(title)
            switch pack.state {
            case .missing: Note(missing)
            case .downloading(let share):
                ProgressView(value: share).tint(Theme.accent).frame(maxWidth: 260)
                Note("\(Int64(Double(pack.bytes) * share).formatted(.byteCount(style: .file))) of \(pack.size)").monospacedDigit()
            case .paused: Note("Paused")
            case .checking: Note("Checking the download")
            case .ready: Note("Ready, \(pack.size)")
            case .failed(let problem): Text(problem).font(.ui(12)).foregroundStyle(Theme.warning)
            }
        }
    }
}

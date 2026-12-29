import AssistantCore
import SwiftUI

/// Settings > Voice: whether and how replies are read aloud.
struct ReplySection: View {
    @Bindable var model: AppModel

    private var reply: ReplySpeech { model.settings.voice.reply }
    private var pack: VoicePack { model.speaker.pack }
    private var isEnglish: Bool { SpeechModel.knows(model.settings.voice.locale) }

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
            if reply.engine == .natural { download }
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
                    Note("Made on this Mac by Phonon, in English only. Your replies are never uploaded. “Sounds” is how the maker describes each voice, not anyone’s real age.")
                    if !isEnglish { Text("Your language is spoken with Apple’s voice.").font(.ui(12)).foregroundStyle(Theme.warning) }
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
        if let problem = model.speaker.problem { return problem + " Apple’s voice was used instead." }
        switch model.speaker.source {
        case .apple(let name) where model.speaker.isSpeaking: return "Speaking with \(name), an Apple voice"
        case .natural(let name) where model.speaker.isSpeaking: return "Speaking with \(name)"
        default: return reply.engine == .natural && pack.state != .ready ? "Uses Apple’s basic voice until the download is ready" : "The first time can take up to a minute"
        }
    }

    private var download: some View {
        LabeledContent {
            HStack {
                switch pack.state {
                case .missing: Button("Download") { pack.download() }
                case .downloading, .checking: Button("Pause") { pack.pause() }
                case .paused:
                    Button("Remove") { pack.remove() }
                    Button("Resume") { pack.download() }
                case .ready: Button("Remove") { pack.remove() }
                case .failed: Button("Try Again") { pack.download() }
                }
            }
        } label: {
            Text("Natural voices")
            switch pack.state {
            case .missing: Note("\(pack.size) download, free. Until then, Apple’s basic voice speaks.")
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

import AssistantCore
import Foundation

/// Lets requests such as "switch to push to talk" reach Spaceleap's own settings.
///
/// The connection, its keys and the list of blocked apps are left out on purpose. Those are only for the user's own hands.
extension AppModel {
    var ownSettings: OwnSettings {
        func onOff(_ name: String, _ about: String, _ value: Bool, guarded: Set<String> = []) -> OwnSettings.Setting { .init(name, about, value ? "on" : "off", ["on", "off"], guarded: guarded) }
        let voice = settings.voice
        var list: [OwnSettings.Setting] = [
            .init("opening", "What happens when it opens: listen is live voice, push-to-talk keeps the microphone off until the talk key is held", voice.opening.word, VoiceSettings.Opening.allCases.map(\.word)),
            .init("talk-key", "Key held to talk", voice.talkKey.word, TalkKeyChoice.allCases.map(\.word)),
            .init("pace", "How long it waits for the user to go on after a pause", voice.pace.rawValue, Patience.allCases.map(\.rawValue)),
            .init("meant-for-me", "How sure it must be that words are for it and not for other people", voice.care.rawValue, Addressed.Care.allCases.map(\.rawValue)),
            onOff("wake", "Open when the wake phrase is said", voice.wakes),
            .init("wake-phrase", "Wake phrase", voice.wakePhrase, []),
            onOff("speak-replies", "Read replies aloud", voice.speaksReplies),
            onOff("speak-when-mic-off", "Read replies aloud even while the microphone is switched off", voice.speaksWhenOff),
            onOff("approve-by-voice", "Approve steps by voice", voice.approvesByVoice, guarded: ["on"]),
            .init("pointer", "Its own pointer or the user's", settings.usesOwnPointer ? "own" : "mine", ["own", "mine"]),
            .init("pointer-speed", "Pointer speed", settings.pointerSpeed.rawValue, PointerSpeed.allCases.map(\.rawValue)),
            .init("thinking", "How long the AI model thinks", settings.provider.thinking.rawValue, thinkingChoices.map(\.rawValue)),
            .init("thinking-limit", "Minutes the AI model may think before it is stopped", settings.thinkingLimit == 0 ? "off" : "\(settings.thinkingLimit)", ["off", "1", "2", "5", "10"]),
            onOff("remember-tasks", "Remember how tasks were done", settings.learnsTasks),
            onOff("memory", "Learn about the user and how they want things done", settings.remembers),
            onOff("check-updates", "Look for new versions", settings.updates.checks),
            onOff("install-updates", "Install new versions by itself", settings.updates.installs),
        ]
        if voiceProfile != nil {
            list.append(onOff("only-my-voice", "Only listen to the user's voice", voice.onlyMe, guarded: ["off"]))
            list.append(.init("voice-match", "How closely a voice must match", voice.strictness.rawValue, SpeakerCheck.Strictness.allCases.map(\.rawValue)))
        }
        return OwnSettings(settings: list, facts: [
            "Version \(Updater.current?.description ?? "unknown"). Opens with \(settings.shortcut.title). AI model: \(settings.provider.model). Speech is understood with \(voice.usesModel ? "Cohere or another downloaded model" : "Apple's recogniser").",
        ])
    }

    /// Does what was asked about Spaceleap itself. Returns what went wrong, or nil.
    func perform(_ action: OwnAction) -> String? {
        switch action {
        case .open(let page): showSettingsPage(SettingsPage.allCases.first { $0.rawValue.lowercased() == page } ?? .general)
        case .update: updater.check(byHand: true)
        case .set(let name, let value):
            let isOn = value == "on"
            var new = settings
            switch name {
            case "opening": new.voice.opening = VoiceSettings.Opening.allCases.first { $0.word == value } ?? new.voice.opening
            case "talk-key":
                let key = TalkKeyChoice.allCases.first { $0.word == value } ?? new.voice.talkKey
                if key == .off, new.voice.opening == .waitsForKey { return "push-to-talk needs a key. Change opening first" }
                new.voice.talkKey = key
            case "pace": new.voice.pace = Patience(rawValue: value) ?? new.voice.pace
            case "meant-for-me": new.voice.care = Addressed.Care(rawValue: value) ?? new.voice.care
            case "wake": new.voice.wakes = isOn
            case "wake-phrase":
                if let problem = WakePhrase.problem(with: value) { return problem }
                new.voice.wakePhrase = value
                new.voice.wakeHeard = []
            case "speak-replies": new.voice.speaksReplies = isOn
            case "speak-when-mic-off": new.voice.speaksWhenOff = isOn
            case "approve-by-voice": new.voice.approvesByVoice = isOn
            case "only-my-voice": new.voice.onlyMe = isOn
            case "voice-match": new.voice.strictness = SpeakerCheck.Strictness(rawValue: value) ?? new.voice.strictness
            case "pointer": new.usesOwnPointer = value == "own"
            case "pointer-speed": new.pointerSpeed = PointerSpeed(rawValue: value) ?? new.pointerSpeed
            case "thinking": new.provider.thinking = Thinking(rawValue: value) ?? new.provider.thinking
            case "thinking-limit": new.thinkingLimit = Int(value) ?? 0
            case "remember-tasks": new.learnsTasks = isOn
            case "memory": new.remembers = isOn
            case "check-updates": new.updates.checks = isOn
            case "install-updates": new.updates.installs = isOn
            default: return "\(name) can't be changed by asking"
            }
            settings = new
        }
        return nil
    }
}

extension VoiceSettings.Opening {
    var word: String {
        switch self {
        case .listens: "listen"
        case .waitsForKey: "push-to-talk"
        case .types: "type"
        }
    }
}

extension TalkKeyChoice {
    var word: String {
        switch self {
        case .rightCommand: "right-command"
        case .command: "either-command"
        case .rightOption: "right-option"
        case .off: "off"
        }
    }
}

import Carbon.HIToolbox
import Foundation
import AssistantCore

enum Connection: String, Codable, CaseIterable, Identifiable {
    case chatGPT, claudeCode, openAI, anthropic
    var id: String { rawValue }

    var title: String {
        switch self {
        case .chatGPT: "ChatGPT plan"
        case .claudeCode: "Claude Code"
        case .openAI: "OpenAI compatible"
        case .anthropic: "Anthropic compatible"
        }
    }

    /// The others have a sign-in of their own.
    var usesKey: Bool { self == .openAI || self == .anthropic }

    var secretName: String { "api-key-\(rawValue)" }
}

enum Shortcut: String, Codable, CaseIterable, Identifiable {
    case controlSpace, optionSpace, controlOptionSpace, commandShiftSpace
    var id: String { rawValue }

    var title: String {
        switch self {
        case .controlSpace: "⌃ Space"
        case .optionSpace: "⌥ Space"
        case .controlOptionSpace: "⌃ ⌥ Space"
        case .commandShiftSpace: "⇧ ⌘ Space"
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .controlSpace: UInt32(controlKey)
        case .optionSpace: UInt32(optionKey)
        case .controlOptionSpace: UInt32(controlKey | optionKey)
        case .commandShiftSpace: UInt32(cmdKey | shiftKey)
        }
    }
}

struct BlockedApp: Codable, Hashable, Identifiable {
    var id: String
    var name: String
}

struct VoiceSettings: Codable, Equatable {
    var startsListening = true
    /// The microphone stays off until the talk key is held.
    var pushToTalk = false
    /// Holding this key talks from anywhere, whatever the bar does when it opens.
    var talkKey = TalkKeyChoice.rightCommand
    /// Pressing the talk key twice switches between live voice and holding the key.
    var switchesByKey = true
    /// Listen for a phrase that opens Spaceleap.
    var wakes = false
    var wakePhrase = "Hey buddy"
    /// How the recogniser wrote the phrase when it was recorded.
    var wakeHeard: [String] = []
    /// Empty follows the Mac's language.
    var language = ""
    var approvesByVoice = false
    var speaksReplies = false
    /// Also while the user has the microphone off.
    var speaksWhenOff = false
    var reply = ReplySpeech()
    /// Listen only to the voice that was learned.
    var onlyMe = false
    /// How closely a voice has to match the learned one.
    var strictness = SpeakerCheck.Strictness.balanced
    /// How sure it must be that words were meant for it and not for somebody in the room.
    var care = Addressed.Care.balanced
    /// How long to wait after the user goes quiet.
    var pace = Patience.natural
    var recogniser = Recogniser.apple

    /// Another language to listen for names in. Empty for none.
    var namesLanguage = SpeechModel.usualSecond()

    enum Recogniser: Hashable, RawRepresentable, Codable {
        case apple, cohere, nano
        /// A model another app downloaded, by its path.
        case found(String)

        var rawValue: String {
            switch self {
            case .apple: "apple"
            case .cohere: "cohere"
            case .nano: "nano"
            case .found(let path): "found:" + path
            }
        }

        init?(rawValue: String) {
            switch rawValue {
            case "apple": self = .apple
            case "cohere": self = .cohere
            case "nano": self = .nano
            case _ where rawValue.hasPrefix("found:"): self = .found(String(rawValue.dropFirst(6)))
            default: return nil
            }
        }
    }

    /// The models are used for English only. Other languages stay with Apple's recogniser.
    var usesModel: Bool { recogniser != .apple && SpeechModel.knows(locale) }
    /// Names from another language are only put into English.
    var namesLocale: Locale? { namesLanguage.isEmpty || !SpeechModel.knows(locale) ? nil : Locale(identifier: namesLanguage) }

    init() {}

    init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        startsListening = (try? saved.decode(Bool.self, forKey: .startsListening)) ?? true
        pushToTalk = (try? saved.decode(Bool.self, forKey: .pushToTalk)) ?? false
        talkKey = (try? saved.decode(TalkKeyChoice.self, forKey: .talkKey)) ?? .rightCommand
        switchesByKey = (try? saved.decode(Bool.self, forKey: .switchesByKey)) ?? true
        wakes = (try? saved.decode(Bool.self, forKey: .wakes)) ?? false
        wakePhrase = (try? saved.decode(String.self, forKey: .wakePhrase)) ?? "Hey buddy"
        wakeHeard = (try? saved.decode([String].self, forKey: .wakeHeard)) ?? []
        language = (try? saved.decode(String.self, forKey: .language)) ?? ""
        approvesByVoice = (try? saved.decode(Bool.self, forKey: .approvesByVoice)) ?? false
        speaksReplies = (try? saved.decode(Bool.self, forKey: .speaksReplies)) ?? false
        speaksWhenOff = (try? saved.decode(Bool.self, forKey: .speaksWhenOff)) ?? false
        reply = (try? saved.decode(ReplySpeech.self, forKey: .reply)) ?? ReplySpeech()
        onlyMe = (try? saved.decode(Bool.self, forKey: .onlyMe)) ?? false
        strictness = (try? saved.decode(SpeakerCheck.Strictness.self, forKey: .strictness)) ?? .balanced
        care = (try? saved.decode(Addressed.Care.self, forKey: .care)) ?? .balanced
        pace = (try? saved.decode(Patience.self, forKey: .pace)) ?? .natural
        recogniser = (try? saved.decode(Recogniser.self, forKey: .recogniser)) ?? .apple
        namesLanguage = (try? saved.decode(String.self, forKey: .namesLanguage)) ?? SpeechModel.usualSecond()
    }

    enum Opening: Hashable, CaseIterable { case listens, waitsForKey, types }
    /// What the bar does when it opens, as one choice.
    var opening: Opening {
        get { !startsListening ? .types : pushToTalk ? .waitsForKey : .listens }
        set {
            startsListening = newValue != .types
            pushToTalk = newValue == .waitsForKey
            // Without a key there would be no way to talk.
            if pushToTalk, talkKey == .off { talkKey = .rightCommand }
        }
    }
    var wakePhrases: [String] { WakePhrase.problem(with: wakePhrase) == nil ? [wakePhrase] + wakeHeard : [] }

    var locale: Locale { language.isEmpty ? .current : Locale(identifier: language) }
}

struct AppSettings: Codable, Equatable {
    var voice = VoiceSettings()
    var connection = Connection.chatGPT
    var chatGPT = ProviderConfig(kind: .chatGPT)
    var claudeCode = ProviderConfig(kind: .claudeCode, model: "sonnet")
    var openAI = ProviderConfig(kind: .responses)
    var anthropic = ProviderConfig(kind: .anthropic)
    /// Thinking levels each connection accepted when last tested.
    var testedThinking: [String: [Thinking]] = [:]
    /// How each model names places in a picture. Kept per model, since the next one may do it differently.
    struct PointingStyle: Codable, Equatable {
        var space = CoordinateSpace.pixels
        /// Nil when it was chosen by hand.
        var isExact: Bool?
    }
    var pointing: [String: PointingStyle] = [:]
    var shortcut = Shortcut.controlSpace
    var pointerSpeed = PointerSpeed.fast
    /// Where the user put the bar: its middle, as shares of the screen counted from the bottom left. Nil for the usual place.
    var barPlace: CGPoint?
    /// Spaceleap shows a pointer of its own and leaves the user's where it is.
    var usesOwnPointer = true
    /// Minutes the model may think before its first word. 0 for as long as it likes.
    var thinkingLimit = 0
    /// Never asks before sending, buying or deleting. Only the user's own hand can set it, never a request.
    var allowsEverything = false
    var customInstructions = ""
    var learnsTasks = true
    /// Learns about the user and how they want things done.
    var remembers = true
    var stopKey = StopKey()
    /// The browser for new pages. Empty uses the Mac's default.
    var browser = ""
    /// Only read by versions up to 1.10.0. Kept so that going back to one of them doesn't show its welcome window again.
    var hasFinishedWelcome = false
    var setup = SetupProgress()
    var updates = UpdateSettings()
    /// The model writes positions itself instead of choosing from what the app found.
    var drawsByPosition = false
    var blockedApps = [
        BlockedApp(id: "com.apple.Passwords", name: "Passwords"),
        BlockedApp(id: "com.apple.keychainaccess", name: "Keychain Access"),
        BlockedApp(id: "com.1password.1password", name: "1Password"),
        BlockedApp(id: "com.bitwarden.desktop", name: "Bitwarden"),
        BlockedApp(id: "com.dashlane.dashlanephonefinal", name: "Dashlane"),
    ]

    init() {}

    /// Reads each value on its own, so adding an option later never loses the ones already saved.
    init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, into value: inout T) { if let found = try? saved.decode(T.self, forKey: key) { value = found } }
        read(.voice, into: &voice)
        read(.connection, into: &connection)
        read(.chatGPT, into: &chatGPT)
        read(.claudeCode, into: &claudeCode)
        read(.openAI, into: &openAI)
        read(.anthropic, into: &anthropic)
        read(.testedThinking, into: &testedThinking)
        read(.pointing, into: &pointing)
        read(.shortcut, into: &shortcut)
        read(.pointerSpeed, into: &pointerSpeed)
        read(.usesOwnPointer, into: &usesOwnPointer)
        read(.barPlace, into: &barPlace)
        read(.thinkingLimit, into: &thinkingLimit)
        read(.allowsEverything, into: &allowsEverything)
        read(.customInstructions, into: &customInstructions)
        read(.learnsTasks, into: &learnsTasks)
        read(.remembers, into: &remembers)
        read(.stopKey, into: &stopKey)
        read(.browser, into: &browser)
        read(.hasFinishedWelcome, into: &hasFinishedWelcome)
        read(.setup, into: &setup)
        read(.updates, into: &updates)
        read(.drawsByPosition, into: &drawsByPosition)
        read(.blockedApps, into: &blockedApps)
    }

    var provider: ProviderConfig {
        get {
            switch connection {
            case .chatGPT: chatGPT
            case .claudeCode: claudeCode
            case .openAI: openAI
            case .anthropic: anthropic
            }
        }
        set {
            switch connection {
            case .chatGPT: chatGPT = newValue
            case .claudeCode: claudeCode = newValue
            case .openAI: openAI = newValue
            case .anthropic: anthropic = newValue
            }
        }
    }

    /// The talk key pressed twice already switches how it listens, so stopping with the same key takes three.
    var stopNeedsThree: Bool { voice.switchesByKey && voice.talkKey.codes.contains(stopKey.key.code) }
    var stopsWith: StopKey { StopKey(key: stopKey.key, presses: stopNeedsThree ? 3 : stopKey.presses) }

    /// The current model's own way of naming places.
    var coordinates: CoordinateSpace {
        get { pointing[testKey]?.space ?? .pixels }
        set { pointing[testKey] = PointingStyle(space: newValue) }
    }

    /// A test result only applies to the exact address and model it was run on.
    var testKey: String { "\(connection.rawValue)|\(provider.kind.rawValue)|\(provider.baseURL)|\(provider.model)" }

    static func load() -> AppSettings {
        UserDefaults.standard.data(forKey: "settings").flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) } ?? AppSettings()
    }

    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "settings") }
}

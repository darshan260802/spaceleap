import AVFoundation
import AssistantCore
import Foundation
import Observation

/// Reads replies aloud: with the downloaded voice when it can, otherwise with the best of Apple's voices.
@MainActor @Observable final class Speaker {
    enum Source: Equatable { case natural(String), apple(String) }

    let pack = VoicePack()
    private(set) var isSpeaking = false
    private(set) var isPreviewing = false
    /// What is being read, or was last. The microphone may pick it up.
    @ObservationIgnored private(set) var saying = ""
    /// What was used last, so Settings can say so.
    private(set) var source: Source?
    /// Why the chosen voice wasn't used last time, if it should have been.
    private(set) var problem: String?

    @ObservationIgnored private var line = SpeechLine()
    @ObservationIgnored private var queue = SpokenQueue()
    @ObservationIgnored private var helper: SpeechHelper?
    @ObservationIgnored private var isReady = false
    @ObservationIgnored private let player = ReplyPlayer()
    @ObservationIgnored private let apple = AppleVoice()
    @ObservationIgnored private var speech = ReplySpeech()
    @ObservationIgnored private var locale = Locale.current
    /// Phrases waiting for the helper to be ready.
    @ObservationIgnored private var unsent: [(id: UInt32, phrase: SpokenPhrase)] = []
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var idle: Task<Void, Never>?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var failures = 0

    static let sample = "Yes! I found it! The cheapest flight to Lisbon leaves on Friday at 9:40. Oh no... that one just sold out, I’m so sorry. But don’t worry, there’s another one at noon, and it’s only $128!"

    init() {
        apple.onEnd = { [weak self] in self?.ended() }
        pack.onRemove = { [weak self] in self?.stop(); self?.closeHelper() }
    }

    /// Loads the voice ahead of the first reply. The very first time takes up to a minute, while macOS fits the model to this Mac.
    func prepare(_ speech: ReplySpeech, locale: Locale) {
        guard speech.engine == .natural, SpeechModel.knows(locale), let folder = pack.folder else { return }
        rest()
        guard helper == nil, failures < 3 else { return }
        var mine: SpeechHelper?
        let new = try? SpeechHelper(folder: folder) { [weak self] answer in
            guard let self, let mine, self.helper === mine else { return }
            self.heard(answer)
        }
        mine = new
        helper = new
        isReady = false
        if new == nil { failures += 1 }
    }

    func preview(_ speech: ReplySpeech, locale: Locale) {
        failures = 0
        // Loading for the first time is slow, and a preview should let the chosen voice be heard rather than another one.
        stop()
        say(Self.sample, speech, locale: locale, patience: 90)
        isPreviewing = isSpeaking
    }

    /// A reply takes the place of the one being said. An update waits its turn.
    func say(_ text: String, _ speech: ReplySpeech, locale: Locale, patience: Double = 1.5, as kind: SpokenQueue.Kind = .reply) {
        self.speech = speech
        self.locale = locale
        if queue.add(text, kind) == .now { begin(text, patience: patience) }
    }

    private func begin(_ text: String, patience: Double = 1.5) {
        silence()
        let phrases = ReplyPhrases.flowing(text)
        guard !phrases.isEmpty else { return ended() }
        saying = text
        isSpeaking = true
        problem = nil
        let numbered = line.begin(phrases)
        guard speech.engine == .natural, SpeechModel.knows(locale), phrases.allSatisfy({ SpokenText.isLatin($0.text) }), pack.folder != nil else { return fallBack(nil) }
        prepare(speech, locale: locale)
        guard helper != nil else { return fallBack("The natural voice couldn’t be started.") }
        source = .natural(speech.voice.name)
        let turn = turn
        player.begin(speed: speech.speed) { [weak self] in Task { @MainActor in if self?.turn == turn { self?.ended() } } }
        unsent = numbered
        if isReady { send() } else { expect(within: patience, "The natural voice is still getting ready.", closes: false) }
    }

    func stop() {
        queue.clear()
        silence()
    }

    /// Quieter while it is being found out whether the user is talking to it. Only the natural voice can do that.
    func soften(_ value: Bool) { if isSpeaking { player.soften(value) } }

    private func silence() {
        turn += 1
        watch?.cancel()
        unsent = []
        let last = line.cancel()
        if isSpeaking { helper?.drop(upTo: last) }
        player.stop()
        apple.stop()
        isSpeaking = false
        isPreviewing = false
    }

    private func send() {
        for (id, phrase) in unsent { helper?.say(id, phrase.text, voice: speech.voice.id) }
        unsent = []
        expect(within: 3, "The natural voice stopped answering.", closes: true)
    }

    /// Goes on with Apple's voice if nothing is heard from the helper in time.
    private func expect(within seconds: Double, _ reason: String, closes: Bool) {
        watch?.cancel()
        watch = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            if closes { failures += 1; closeHelper() }
            fallBack(reason)
        }
    }

    private func heard(_ answer: SpeechWire.Answer?) {
        guard let answer, answer.kind != .failed else {
            // One that is gone, or can't read a phrase, is started again for the next reply.
            failures += 1
            closeHelper()
            if isSpeaking, !line.isDone { fallBack("The natural voice stopped working.") }
            return
        }
        switch answer.kind {
        case .ready:
            isReady = true
            if !unsent.isEmpty { send() }
        case .sound: player.add(line.sound(answer.samples, for: answer.id)); awaitMore()
        case .ended:
            guard !line.isDone else { return }
            player.add(line.ended(answer.id))
            awaitMore()
            if line.isDone { failures = 0; player.end() }
        case .failed: break
        }
    }

    private func awaitMore() {
        if line.isDone { watch?.cancel() } else { expect(within: 3, "The natural voice stopped answering.", closes: true) }
    }

    /// Apple's voice says what the other one hadn't finished. A phrase that was cut off is begun again.
    private func fallBack(_ reason: String?) {
        watch?.cancel()
        problem = reason
        let rest = line.unspoken, turn = turn
        helper?.drop(upTo: line.cancel())
        unsent = []
        guard !rest.isEmpty else { return player.end() }
        let voice = AppleVoice.best(for: rest.map(\.text).joined(separator: " "), locale: locale, gender: speech.gender)
        // What was already made is heard first.
        player.begin(speed: speech.speed, after: true) { [weak self] in
            Task { @MainActor in
                guard let self, self.turn == turn else { return }
                self.source = .apple(voice?.name ?? "the system voice")
                self.apple.say(rest, voice: voice, speed: self.speech.speed)
            }
        }
        player.end()
    }

    private func ended() {
        isSpeaking = false
        isPreviewing = false
        if let next = queue.ended() { return begin(next) }
        rest()
    }

    private func closeHelper() {
        helper?.close()
        helper = nil
        isReady = false
    }

    /// Gives the memory back after five quiet minutes.
    private func rest() {
        idle?.cancel()
        idle = Task {
            try? await Task.sleep(for: .seconds(300))
            if !Task.isCancelled, !isSpeaking { closeHelper() }
        }
    }
}

/// Apple's own speech. The voices that come with macOS sound basic; better ones can be added in System Settings.
@MainActor final class AppleVoice: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var last: AVSpeechUtterance?
    var onEnd: () -> Void = {}

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func say(_ phrases: [SpokenPhrase], voice: AVSpeechSynthesisVoice?, speed: Double) {
        for phrase in phrases {
            let speech = AVSpeechUtterance(string: phrase.text)
            speech.voice = voice
            speech.rate = min(max(AVSpeechUtteranceDefaultSpeechRate * Float(speed), AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
            speech.preUtteranceDelay = phrase.pause
            last = speech
            synthesizer.speak(speech)
        }
    }

    func stop() {
        last = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let last, ObjectIdentifier(last) == id else { return }
            self.last = nil
            onEnd()
        }
    }

    /// The best installed one: quality first, then the gender asked for, then the user's own accent.
    static func best(for text: String, locale: Locale, gender: ReplyVoice.Gender) -> AVSpeechSynthesisVoice? {
        var language = locale.language.languageCode?.identifier ?? "en"
        if !SpokenText.isLatin(text), let found = NSLinguisticTagger.dominantLanguage(for: text) { language = found }
        let wanted: AVSpeechSynthesisVoiceGender = gender == .female ? .female : .male, own = locale.identifier(.bcp47)
        func rank(_ voice: AVSpeechSynthesisVoice) -> (Int, Int, Int) {
            (voice.quality.rawValue, voice.gender == wanted ? 1 : 0, voice.language == own ? 1 : 0)
        }
        return AVSpeechSynthesisVoice.speechVoices()
            // The joke voices and the ones made for screen readers sound the most mechanical of all.
            .filter { $0.language.hasPrefix(language) && $0.voiceTraits.isEmpty && !$0.identifier.contains("eloquence") && !$0.identifier.contains("speech.synthesis.voice") }
            .max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: own)
    }
}

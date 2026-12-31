import AVFoundation
import AssistantCore
import Foundation
import Observation

/// Reads replies aloud, each language with its own voice: a downloaded one when it can, otherwise the best of Apple's.
@MainActor @Observable final class Speaker {
    enum Source: Equatable { case natural(String), apple(String) }

    private typealias Engine = SpokenLanguage.Engine
    private struct Helper {
        let process: SpeechHelper
        var isReady = false
    }

    let library = VoiceLibrary()
    private(set) var isSpeaking = false
    private(set) var isPreviewing = false
    /// Silent while the user talks, and ready to go on.
    private(set) var isPaused = false
    /// What is being read, or was last. The microphone may pick it up.
    @ObservationIgnored private(set) var saying = ""
    /// What was used last, so Settings can say so.
    private(set) var source: Source?
    /// Why the natural voice wasn't used last time, and what was instead.
    private(set) var problem: String?

    /// Asked before every reply, also one that waited behind another, so that somebody listens for the user while it is read. The first sound waits for what it returns.
    @ObservationIgnored var onBegin: () -> Task<Void, Never>? = { nil }
    @ObservationIgnored private var line = SpeechLine()
    @ObservationIgnored private var queue = SpokenQueue()
    @ObservationIgnored private var helpers: [Engine: Helper] = [:]
    /// The one whose turn it is.
    @ObservationIgnored private var current: Engine?
    @ObservationIgnored private let player = ReplyPlayer()
    @ObservationIgnored private let apple = AppleVoice()
    @ObservationIgnored private var speech = ReplySpeech()
    @ObservationIgnored private var locale = Locale.current
    /// Phrases no helper has been given yet.
    @ObservationIgnored private var unsent: [(id: UInt32, phrase: SpokenPhrase)] = []
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var idle: [Engine: Task<Void, Never>] = [:]
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var failures: [Engine: Int] = [:]

    static let sample = "Yes! I found it! The cheapest flight to Lisbon leaves on Friday at 9:40. Oh no... that one just sold out, I’m so sorry. But don’t worry, there’s another one at noon, and it’s only $128!"

    init() {
        apple.onEnd = { [weak self] in self?.ended() }
        for (engine, pack) in library.all { pack.onRemove = { [weak self] in self?.stop(); self?.close(engine) } }
        // So that it is ready for the first reply.
        library.wide.onReady = { [weak self] in self?.start(for: "es") }
        library.expressive.onReady = { [weak self] in self?.start(for: "hi") }
    }

    private var usual: String { locale.language.languageCode?.identifier ?? "en" }

    /// Loads the voice ahead of the first reply. The very first time takes up to a minute, while macOS fits the model to this Mac.
    func prepare(_ speech: ReplySpeech, locale: Locale) {
        guard speech.engine == .natural else { return }
        // macOS fits these two to this Mac once for every version of the app, which takes ten seconds or more. Better now than during a reply.
        for (engine, language) in [(Engine.supertonic, "es"), (.zonos, "hi")] where UserDefaults.standard.string(forKey: Self.fitted(engine)) != Self.version {
            if library.best(for: language)?.engine == engine { start(for: language) }
        }
        if SpeechModel.knows(locale) { start(for: "en") }
    }

    private static func fitted(_ engine: Engine) -> String { "voicesFittedFor." + engine.rawValue }
    private static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    private func start(for language: String) {
        guard let (engine, folder) = library.best(for: language) else { return }
        rest(engine)
        guard helpers[engine] == nil, failures[engine, default: 0] < 3 else { return }
        var mine: SpeechHelper?
        let new = try? SpeechHelper(engine, folder: folder) { [weak self] answer in
            guard let self, let mine, self.helpers[engine]?.process === mine else { return }
            self.heard(answer, from: engine)
        }
        mine = new
        helpers[engine] = new.map { Helper(process: $0) }
        if new == nil { failures[engine, default: 0] += 1 }
    }

    func preview(_ speech: ReplySpeech, locale: Locale, language: String = "en") {
        failures = [:]
        // Loading for the first time is slow, and a preview should let the chosen voice be heard rather than another one.
        stop()
        say(language == "en" ? Self.sample : SpokenLanguage.sample(language), speech, locale: locale, patience: 90)
        isPreviewing = isSpeaking
    }

    /// A reply takes the place of the one being said. An update waits its turn.
    func say(_ text: String, _ speech: ReplySpeech, locale: Locale, patience: Double = 1.5, as kind: SpokenQueue.Kind = .reply) {
        self.speech = speech
        self.locale = locale
        if queue.add(text, kind) == .now { begin(text, patience: patience) }
    }

    private func begin(_ text: String, patience: Double = 1.5) {
        let waits = isPaused
        silence()
        // A preview in Settings, which waits longer for its voice, is nothing to talk over.
        let ready = patience > 10 ? nil : onBegin()
        let expressive = Set(SpokenLanguage.expressive.filter { speech.engine == .natural && library.best(for: $0)?.engine == .zonos })
        let phrases = ReplyPhrases.whole(ReplyPhrases.flowing(text, usual: usual), in: expressive)
        guard !phrases.isEmpty else { return ended() }
        saying = text
        isSpeaking = true
        if waits { pause() }
        problem = nil
        let numbered = line.begin(phrases)
        unsent = numbered
        // Before anything is handed to the player, which may begin at once.
        if let ready { wait(for: ready) }
        goOn(patience: patience, isFirst: true)
    }

    /// The natural voice for a language, if it is here. Hindi stands in for its closest relatives.
    private func natural(_ language: String) -> (engine: Engine, language: String)? {
        for own in SpokenLanguage.hasHindiSounds(language) ? [language, "hi"] : [language] {
            if let best = library.best(for: own) { return (best.engine, own) }
        }
        return nil
    }

    /// Gives the next phrases to the voice for their language.
    private func goOn(patience: Double = 1.5, isFirst: Bool = false) {
        guard let language = unsent.first?.phrase.language else { return }
        guard speech.engine == .natural else { return fallBack(nil) }
        guard let (engine, own) = natural(language) else {
            return fallBack(SpokenLanguage.engine(for: language) == nil || language == "en" ? nil : "The natural voice for \(Self.name(of: language)) isn’t downloaded yet.")
        }
        start(for: own)
        guard let helper = helpers[engine] else { return fallBack("The natural voice couldn’t be started.") }
        current = engine
        source = .natural(engine == .phonon ? speech.voice.name : "the natural voice for \(Self.name(of: own))")
        if isFirst {
            let turn = turn
            player.begin(speed: speech.speed) { [weak self] in Task { @MainActor in if self?.turn == turn { self?.ended() } } }
        }
        if helper.isReady { send() } else { expect(within: patience, "The natural voice is still getting ready.", closes: false) }
    }

    static func name(of language: String) -> String { Locale(identifier: "en").localizedString(forLanguageCode: language) ?? language }

    func stop() {
        queue.clear()
        silence()
    }

    /// What was said for the last request may be said again.
    func newRequest() { queue.newRequest() }

    /// Silent at once. A reply that comes meanwhile waits too.
    func pause() {
        guard isSpeaking, !isPaused else { return }
        isPaused = true
        player.pause()
        apple.pause()
    }

    /// Makes the voice already, but isn't heard before the microphone is open, which can make the output start anew. The reply matters more than
    /// being able to talk over it, so it doesn't wait long.
    private func wait(for ready: Task<Void, Never>) {
        let turn = turn
        player.wait()
        func go() { if turn == self.turn { player.go() } }
        Task { await ready.value; go() }
        Task { try? await Task.sleep(for: .milliseconds(700)); go() }
    }

    /// Goes on where it went silent.
    func resume() {
        guard isPaused else { return }
        isPaused = false
        player.resume()
        apple.resume()
    }

    private func silence() {
        turn += 1
        watch?.cancel()
        unsent = []
        let last = line.cancel()
        if isSpeaking { drop(upTo: last) }
        player.stop()
        apple.stop()
        isSpeaking = false
        isPreviewing = false
        isPaused = false
    }

    private func send() {
        guard let current, let helper = helpers[current] else { return }
        while let (id, phrase) = unsent.first, let next = natural(phrase.language), next.engine == current {
            helper.process.say(id, phrase.text, voice: voice(for: next.language, from: current))
            unsent.removeFirst()
        }
        // The Indian languages are loaded with their first sentence, which a slower Mac needs a moment for.
        expect(within: current == .indic ? 8 : current == .zonos ? 5 : 3, "The natural voice stopped answering.", closes: true)
    }

    private func voice(for language: String, from engine: Engine) -> String {
        switch engine {
        case .phonon: speech.voice.id
        case .zonos: SpokenVoice(language, speech.gender).expressive
        case .indic, .supertonic: SpokenVoice(language, speech.gender).id
        }
    }

    /// Goes on with Apple's voice if nothing is heard from the helper in time.
    private func expect(within seconds: Double, _ reason: String, closes: Bool) {
        watch?.cancel()
        watch = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            if closes, let current { failures[current, default: 0] += 1; close(current) }
            fallBack(reason)
        }
    }

    private func heard(_ answer: SpeechWire.Answer?, from engine: Engine) {
        guard let answer, answer.kind != .failed else {
            // One that is gone, or can't read a phrase, is started again for the next reply.
            failures[engine, default: 0] += 1
            close(engine)
            if isSpeaking, !line.isDone, engine == current { fallBack("The natural voice stopped working.") }
            return
        }
        switch answer.kind {
        case .ready:
            helpers[engine]?.isReady = true
            if engine == .supertonic || engine == .zonos { UserDefaults.standard.set(Self.version, forKey: Self.fitted(engine)) }
            // It was only started to get ready.
            if !isSpeaking { rest(engine) }
            if !unsent.isEmpty, engine == current { send() }
        case .sound: player.add(line.sound(answer.samples, for: answer.id)); awaitMore()
        case .ended:
            guard !line.isDone else { return }
            player.add(line.ended(answer.id))
            if line.isDone { failures[engine] = 0; watch?.cancel(); player.end() }
            // What is left is in a language another voice speaks.
            else if line.unspoken.count == unsent.count { goOn() }
            else { awaitMore() }
        case .failed: break
        }
    }

    private func awaitMore() {
        if line.isDone { watch?.cancel() } else { expect(within: 3, "The natural voice stopped answering.", closes: true) }
    }

    /// Apple's voice says what the other one hadn't finished. A phrase that was cut off is begun again.
    private func fallBack(_ reason: String?) {
        watch?.cancel()
        let turn = turn, all = line.unspoken
        let rest = all.compactMap { AppleVoice.reading($0, locale: locale, gender: speech.gender) }
        let isSilent = rest.isEmpty && !all.isEmpty
        problem = isSilent ? "This Mac has no voice for \(Self.name(of: all[0].language)), so the reply wasn’t read aloud." : reason.map { $0 + " Apple’s voice was used instead." }
        drop(upTo: line.cancel())
        unsent = []
        current = nil
        // What was already made is heard first.
        player.begin(speed: speech.speed, after: true) { [weak self] in
            Task { @MainActor in
                guard let self, self.turn == turn else { return }
                guard let first = rest.first else { return self.ended() }
                self.source = .apple(first.voice.name)
                self.apple.say(rest, speed: self.speech.speed)
            }
        }
        player.end()
    }

    private func ended() {
        isSpeaking = false
        isPreviewing = false
        if let next = queue.ended() { return begin(next) }
        resume()
        for engine in helpers.keys { if engine == current || idle[engine] == nil { rest(engine) } }
    }

    private func drop(upTo last: UInt32) { for helper in helpers.values { helper.process.drop(upTo: last) } }

    private func close(_ engine: Engine) { helpers.removeValue(forKey: engine)?.process.close() }

    /// Gives the memory of a voice back after five minutes without it, and that of the largest, which is ready again in a moment, after one and a half.
    private func rest(_ engine: Engine) {
        idle[engine]?.cancel()
        idle[engine] = Task {
            repeat {
                try? await Task.sleep(for: .seconds(engine == .zonos ? 90 : 300))
                if Task.isCancelled { return }
            } while isSpeaking && engine == current
            idle[engine] = nil
            close(engine)
        }
    }
}

/// Apple's own speech. The voices that come with macOS sound basic; better ones can be added in System Settings.
@MainActor final class AppleVoice: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var last: AVSpeechUtterance?
    var onEnd: () -> Void = {}
    /// What came while it was paused, for later.
    private var isPaused = false
    private var waiting: [AVSpeechUtterance] = []

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func say(_ phrases: [(phrase: SpokenPhrase, voice: AVSpeechSynthesisVoice)], speed: Double) {
        for (phrase, voice) in phrases {
            let speech = AVSpeechUtterance(string: phrase.text)
            speech.voice = voice
            speech.rate = min(max(AVSpeechUtteranceDefaultSpeechRate * Float(speed), AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
            speech.preUtteranceDelay = phrase.pause
            last = speech
            if isPaused { waiting.append(speech) } else { synthesizer.speak(speech) }
        }
    }

    func pause() {
        isPaused = true
        if synthesizer.isSpeaking { synthesizer.pauseSpeaking(at: .immediate) }
    }

    func resume() {
        isPaused = false
        if synthesizer.isPaused { synthesizer.continueSpeaking() }
        waiting.forEach(synthesizer.speak)
        waiting = []
    }

    func stop() {
        last = nil
        isPaused = false
        waiting = []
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

    /// The phrase and who can read it. Without a voice for the language it is written for a Hindi one, if that reads it right. Nil when nobody can.
    static func reading(_ phrase: SpokenPhrase, locale: Locale, gender: ReplyVoice.Gender) -> (phrase: SpokenPhrase, voice: AVSpeechSynthesisVoice)? {
        if let voice = best(for: phrase.language, locale: locale, gender: gender) { return (phrase, voice) }
        guard SpokenLanguage.hasHindiSounds(phrase.language), let voice = best(for: "hi", locale: locale, gender: gender) else { return nil }
        return (SpokenPhrase(SpokenLanguage.written(phrase.text, for: "hi"), pause: phrase.pause, language: "hi"), voice)
    }

    /// The best installed one: quality first, then the gender asked for, then the user's own accent.
    private static func best(for language: String, locale: Locale, gender: ReplyVoice.Gender) -> AVSpeechSynthesisVoice? {
        let wanted: AVSpeechSynthesisVoiceGender = gender == .female ? .female : .male, own = locale.identifier(.bcp47)
        func rank(_ voice: AVSpeechSynthesisVoice) -> (Int, Int, Int) {
            (voice.quality.rawValue, voice.gender == wanted ? 1 : 0, voice.language == own ? 1 : 0)
        }
        return AVSpeechSynthesisVoice.speechVoices()
            // The joke voices and the ones made for screen readers sound the most mechanical of all.
            .filter { $0.language.split(separator: "-").first.map(String.init) == language && $0.voiceTraits.isEmpty && !$0.identifier.contains("eloquence") && !$0.identifier.contains("speech.synthesis.voice") }
            .max { rank($0) < rank($1) } ?? (language == locale.language.languageCode?.identifier ? AVSpeechSynthesisVoice(language: own) : nil)
    }
}

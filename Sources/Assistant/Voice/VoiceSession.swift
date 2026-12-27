import AVFoundation
import AssistantCore
import Observation

enum ListeningState: Equatable {
    case off, starting, on
    case downloading
    case failed(String)

    var isActive: Bool { self == .starting || self == .on || self == .downloading }
}

/// Owns the microphone and recogniser for as long as Spaceleap is listening.
@MainActor @Observable final class VoiceSession {
    private(set) var state = ListeningState.off
    private(set) var words = ""
    private(set) var level: Float = 0

    @ObservationIgnored var onBegan: () -> Void = {}
    /// The words so far, while they are being said.
    @ObservationIgnored var onWords: (String) -> Void = { _ in }
    @ObservationIgnored var onTurn: (SpokenWords) -> Void = { _ in }
    /// Puts the names from a second language into the English words.
    @ObservationIgnored var mix: (String, String) -> String = { first, _ in first }
    /// Whether words said now would still belong to the request before them.
    @ObservationIgnored var continues: () -> Bool = { false }
    @ObservationIgnored private let microphone = Microphone()
    @ObservationIgnored private var engine: SpeechEngine?
    /// Sound on its way to the engine, in order.
    @ObservationIgnored private var feed: AsyncStream<[Int16]>.Continuation?
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var lastLevel = ContinuousClock.now

    /// With a profile, only that voice is listened to. With `usesModel`, the downloaded model is used once it is ready.
    func start(locale: Locale, vocabulary: [String], profile: VoiceProfile?, strictness: SpeakerCheck.Strictness = .balanced, usesModel: Bool, second: Locale?) {
        guard !state.isActive else { return }
        session += 1
        let id = session
        state = .starting
        words = ""
        starting = Task {
            do { try await open(id, locale: locale, vocabulary: vocabulary, profile: profile, strictness: strictness, usesModel: usesModel, second: second) }
            catch {
                guard id == session else { return }
                stop()
                state = .failed((error as? CommandError)?.description ?? error.localizedDescription)
            }
        }
    }

    /// Ends the phrase being said, for when the talk key is let go. With `closes` the microphone goes off first.
    /// False when no words are on their way.
    func flush(closes: Bool) async -> Bool {
        let id = session
        if closes { microphone.stop() }
        level = 0
        await starting?.value
        guard id == session, let engine else { return false }
        if closes {
            feed?.finish()
            await pump?.value
        }
        guard id == session else { return false }
        return await engine.flush()
    }

    func stop() {
        session += 1
        starting?.cancel()
        microphone.stop()
        feed?.finish()
        feed = nil
        pump = nil
        let old = engine
        engine = nil
        Task { await old?.stop() }
        state = .off
        words = ""
        level = 0
    }

    private func open(_ id: Int, locale: Locale, vocabulary: [String], profile: VoiceProfile?, strictness: SpeakerCheck.Strictness = .balanced, usesModel: Bool, second: Locale?) async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw CommandError("\(Brand.name) can't use the microphone. Allow it in System Settings > Privacy & Security.")
        }
        guard id == session else { return }
        // Recording starts before the recogniser is ready, so what is said in the first moment isn't lost.
        let (buffers, feed) = AsyncStream<[Int16]>.makeStream()
        self.feed = feed
        func listen(at rate: Double) async throws {
            try await microphone.start(rate: rate) { [weak self] samples, level in
                feed.yield(samples)
                Task { @MainActor in self?.show(level, id) }
            }
        }
        try await listen(at: SpeechDetector.rate)
        guard id == session else { return }
        let voice = profile == nil ? nil : try await Task.detached { try VoiceGuard(profile: profile, strictness: strictness) }.value
        guard id == session else { return }
        let engine = SpeechEngine(locale: locale, vocabulary: vocabulary, voice: voice, usesModel: usesModel, second: second,
                                  mix: { @MainActor [weak self] in self?.mix($0, $1) ?? $0 }, continues: { @MainActor [weak self] in self?.continues() ?? false }) { [weak self] signal in
            Task { @MainActor in self?.receive(signal, id) }
        }
        self.engine = engine
        let rate = try await engine.start { [weak self] in await self?.showDownload(id) }
        guard id == session else { return await engine.stop() }
        if rate != SpeechDetector.rate { try await listen(at: rate) }
        pump = Task { for await samples in buffers { await engine.feed(samples) } }
        state = .on
    }

    private func showDownload(_ id: Int) { if id == session { state = .downloading } }

    private func show(_ new: Float, _ id: Int) {
        guard id == session else { return }
        // Sound arrives 50 times a second. The eye needs far fewer updates, and each one redraws the pill.
        guard ContinuousClock.now - lastLevel > .milliseconds(66) else { return }
        lastLevel = .now
        // Rise at once, fall gently.
        level = new > level ? new : level * 0.5 + new * 0.5
    }

    private func receive(_ signal: SpeechSignal, _ id: Int) {
        guard id == session else { return }
        switch signal {
        case .began: onBegan()
        case .words(let text):
            words = text
            onWords(text)
        case .turn(let spoken):
            words = ""
            onTurn(spoken)
        case .failed(let message):
            stop()
            state = .failed(message)
        }
    }
}

/// Optional spoken replies.
@MainActor final class Speaker {
    private let synthesizer = AVSpeechSynthesizer()
    var isSpeaking: Bool { synthesizer.isSpeaking }

    func say(_ text: String, locale: Locale) {
        synthesizer.stopSpeaking(at: .immediate)
        let speech = AVSpeechUtterance(string: text)
        speech.voice = AVSpeechSynthesisVoice(language: locale.identifier(.bcp47))
        synthesizer.speak(speech)
    }

    func stop() { synthesizer.stopSpeaking(at: .immediate) }
}

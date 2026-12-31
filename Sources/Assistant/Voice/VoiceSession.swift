import AVFoundation
import AssistantCore
import Observation
import os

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
    /// Somebody else is speaking, and the user isn't.
    private(set) var hearsOther = false
    /// The same, but as it comes in and without telling anybody, for what is drawn every frame.
    @ObservationIgnored private(set) var loudness: Float = 0

    @ObservationIgnored var onBegan: () -> Void = {}
    /// The words so far, while they are being said.
    @ObservationIgnored var onWords: (String) -> Void = { _ in }
    @ObservationIgnored var onTurn: (SpokenWords) -> Void = { _ in }
    /// Whose voice it sounds like, while the words are being said. Only with a learned voice.
    @ObservationIgnored var onVoice: (SpeakerCheck.Verdict) -> Void = { _ in }
    /// Somebody speaks close to the microphone who is the user as far as that can be told. False when it wasn't them after all.
    @ObservationIgnored var onClose: (Bool) -> Void = { _ in }
    /// Somebody else is speaking now.
    @ObservationIgnored var onOther: () -> Void = {}
    /// Puts the names from a second language into the English words.
    @ObservationIgnored var mix: (String, String) -> String = { first, _ in first }
    /// Whether words said now would still belong to the request before them.
    @ObservationIgnored var continues: () -> Bool = { false }
    @ObservationIgnored private var microphone = Microphone() { didSet { ear.withLock { [microphone] in $0 = microphone } } }
    /// The microphone in use, for the check of whose voice it is, which runs elsewhere.
    @ObservationIgnored private let ear = OSAllocatedUnfairLock(initialState: Microphone())
    @ObservationIgnored private var engine: SpeechEngine?
    /// Sound on its way to the engine, in order.
    @ObservationIgnored private var feed: AsyncStream<[Int16]>.Continuation?
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var lastLevel = ContinuousClock.now

    /// Everything that decides how speech is understood.
    struct Setup: Equatable {
        var locale: Locale
        var vocabulary: [String] = []
        /// What it is called.
        var names: [String] = []
        /// With a profile, only that voice is listened to.
        var profile: VoiceProfile?
        var strictness = SpeakerCheck.Strictness.balanced
        /// Use the downloaded model once it is ready.
        var usesModel = false
        var second: Locale?
        /// For the talk key: no echo cancellation, and kept ready for the next press.
        var isPlain = false
        /// What is heard begins with one of these. Empty unless a wake phrase started it.
        var wakePhrases: [String] = []
    }

    /// Started by the wake phrase, with the microphone that heard it.
    var isWoken: Bool { using?.wakePhrases.isEmpty == false }
    /// The words with the wake phrase in them haven't come yet.
    @ObservationIgnored private var expectsPhrase = false

    /// An engine that waits for the next press of the talk key. Making one takes about half a second.
    @ObservationIgnored private var spare: (setup: Setup, engine: SpeechEngine, made: ContinuousClock.Instant)?
    @ObservationIgnored private var using: Setup?
    @ObservationIgnored private var made = ContinuousClock.now

    /// `open` is a microphone that is on already, along with what it has heard.
    func start(_ setup: Setup, with open: Handover? = nil) {
        guard !state.isActive else {
            open?.microphone.stop()
            return
        }
        session += 1
        let id = session
        state = .starting
        words = ""
        using = setup
        expectsPhrase = !setup.wakePhrases.isEmpty
        if let open { microphone = open.microphone }
        starting = Task {
            do { try await self.open(id, setup, open) }
            catch {
                guard id == session else { return }
                using = nil
                stop()
                state = .failed((error as? CommandError)?.description ?? error.localizedDescription)
            }
        }
    }

    /// Makes an engine ahead of time. Doesn't touch the microphone.
    func prepare(_ setup: Setup) {
        guard !state.isActive, spare?.setup != setup else { return }
        Task {
            guard let new = try? await make(setup, onDownload: {}), new.rate == SpeechDetector.rate else { return }
            guard spare?.setup != setup, using == nil else { return await new.engine.stop() }
            let old = spare?.engine
            spare = (setup, new.engine, .now)
            await old?.stop()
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

    /// From here on it is an ordinary session: what is said counts only when it is meant for Spaceleap.
    func settle() {
        using?.wakePhrases = []
        expectsPhrase = false
    }

    var isClean: Bool { microphone.isClean }

    /// Goes on listening through echo cancellation if it isn't yet, without a gap and without losing the phrase being said. Not while something is
    /// being played: opening it can make the output start anew. Returns once that is done, or can't be.
    func cancelEcho() async {
        // Whoever asks meanwhile waits for the same opening.
        if cleaning == nil { cleaning = Task { await openCleanly(); cleaning = nil } }
        await cleaning?.value
    }
    @ObservationIgnored private var cleaning: Task<Void, Never>?

    private func openCleanly() async {
        await starting?.value
        guard state == .on, let feed, using?.isPlain == false, !microphone.isClean, !Microphone.mustStayPlain else { return }
        let id = session, old = microphone, new = Microphone(), hasTakenOver = OSAllocatedUnfairLock(initialState: false)
        do {
            try await new.start(rate: SpeechDetector.rate) { [weak self] samples, level in
                // The old one is heard until this one has something to say, and never both.
                if hasTakenOver.withLock({ let first = !$0; $0 = true; return first }) { old.stop() }
                feed.yield(samples)
                Task { @MainActor in self?.show(level, id) }
            }
        } catch { return }
        guard id == session else { return new.stop() }
        microphone = new
    }

    func stop() {
        session += 1
        starting?.cancel()
        microphone.stop()
        feed?.finish()
        feed = nil
        let last = pump
        pump = nil
        if let old = engine {
            engine = nil
            if let using, using.isPlain, spare == nil {
                spare = (using, old, made)
                Task {
                    await last?.value
                    await old.rest()
                }
            } else { Task { await old.stop() } }
        }
        using = nil
        hearsOther = false
        state = .off
        words = ""
        level = 0
        loudness = 0
    }

    private func make(_ setup: Setup, onDownload: @escaping @Sendable () async -> Void) async throws -> (engine: SpeechEngine, rate: Double) {
        let ear = ear
        let voice = setup.profile == nil ? nil : try await Task.detached { 
            // Without echo cancellation the user sounds different from when the voice was learned. That may change while it listens.
            try VoiceGuard(profile: setup.profile, strictness: setup.strictness, device: { ear.withLock { $0 }.isClean ? Microphone.device.id : "background" })
        }.value
        let source = SignalSource()
        let engine = SpeechEngine(locale: setup.locale, vocabulary: setup.vocabulary, names: setup.names, voice: voice, turns: setup.isPlain ? nil : TurnDetector.shared, usesModel: setup.usesModel, waitsForModel: setup.wakePhrases.isEmpty, second: setup.second,
                                  mix: { @MainActor [weak self] in self?.mix($0, $1) ?? $0 }, continues: { @MainActor [weak self] in self?.continues() ?? false }) { [weak self] signal in
            Task { @MainActor in self?.receive(signal, from: source.engine) }
        }
        source.engine = engine
        return (engine, try await engine.start(onDownload: onDownload))
    }

    private func open(_ id: Int, _ setup: Setup, _ open: Handover?) async throws {
        if open == nil {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw CommandError("\(Brand.name) can't use the microphone. Allow it in System Settings > Privacy & Security.")
            }
        }
        guard id == session else { return }
        // Recording starts before the recogniser is ready, so what is said in the first moment isn't lost.
        let (buffers, feed) = AsyncStream<[Int16]>.makeStream()
        self.feed = feed
        ear.withLock { [microphone] in $0 = microphone }
        let onSamples: Microphone.OnSamples = { [weak self] samples, level in
            feed.yield(samples)
            Task { @MainActor in self?.show(level, id) }
        }
        func listen(at rate: Double) async throws { try await microphone.start(rate: rate, isPlain: setup.isPlain, onSamples: onSamples) }
        if let open { open.trail.follow(from: open.start, onSamples) } else { try await listen(at: SpeechDetector.rate) }
        guard id == session else { return }
        // Whatever is said from here on is heard, even if the words take a moment to appear.
        state = .on
        let engine: SpeechEngine, rate: Double
        // After a long time, or a night asleep, what was prepared may no longer work.
        if let ready = spare, ready.setup == setup, ready.made.duration(to: .now) < .seconds(1800) {
            spare = nil
            (engine, rate, made) = (ready.engine, SpeechDetector.rate, ready.made)
        } else {
            if setup.isPlain, let old = spare?.engine {
                spare = nil
                Task { await old.stop() }
            }
            (engine, rate) = try await make(setup) { [weak self] in await self?.showDownload(id) }
            made = .now
        }
        guard id == session else { return await engine.stop() }
        self.engine = engine
        if rate != SpeechDetector.rate { try await listen(at: rate) }
        pump = Task { for await samples in buffers { await engine.feed(samples) } }
        state = .on
    }

    private func showDownload(_ id: Int) { if id == session { state = .downloading } }

    private func show(_ new: Float, _ id: Int) {
        guard id == session else { return }
        loudness = new
        // Sound arrives 50 times a second. The eye needs far fewer updates, and each one redraws the pill.
        guard ContinuousClock.now - lastLevel > .milliseconds(66) else { return }
        lastLevel = .now
        // Rise at once, fall gently.
        level = new > level ? new : level * 0.5 + new * 0.5
    }

    /// The first words begin with the phrase for certain. Later it is only left out when it is clearly there, as in a second "Jarvis".
    private func withoutPhrase(_ text: String) -> String {
        guard let phrases = using?.wakePhrases, !phrases.isEmpty else { return text }
        return expectsPhrase ? WakePhrase.request(in: text, after: phrases) : WakePhrase.rest(of: text, after: phrases) ?? text
    }

    private func receive(_ signal: SpeechSignal, from source: SpeechEngine?) {
        guard let source, source === engine else { return }
        switch signal {
        case .began:
            hearsOther = false
            onBegan()
        case .words(let text):
            words = withoutPhrase(text)
            onWords(words)
        case .turn(var spoken):
            words = ""
            let hasWords = !spoken.text.isEmpty
            spoken.text = withoutPhrase(spoken.text)
            // Read again in one piece, it begins with the phrase again.
            if let using, !using.wakePhrases.isEmpty { spoken.whole = spoken.whole.map { WakePhrase.request(in: $0, after: using.wakePhrases) } }
            if hasWords { expectsPhrase = false }
            onTurn(spoken)
        case .voice(let verdict): onVoice(verdict)
        case .close(let isUser): onClose(isUser)
        case .other:
            hearsOther = true
            onOther()
        case .failed(let message):
            stop()
            state = .failed(message)
        }
    }
}

/// Which engine a signal comes from. One that is resting has nothing to say any more.
@MainActor private final class SignalSource { weak var engine: SpeechEngine? }

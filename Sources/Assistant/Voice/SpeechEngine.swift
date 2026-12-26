import AVFoundation
import AssistantCore
import os
import Speech

enum SpeechSignal: Sendable {
    case began
    /// Everything heard so far in this turn.
    case words(String)
    /// The speaker has finished, with the moment they went quiet. Empty when nothing was understood.
    case turn(String, ContinuousClock.Instant, SpeakerCheck.Verdict)
    case failed(String)
}

/// One recogniser, used for one phrase.
///
/// Telling a recogniser to finish early gives the words within about 0.05 seconds instead of 1.5, but after that it
/// hears later speech as "...". So each phrase gets a new one.
private final class PhraseRecogniser: Sendable {
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let reader: Task<Void, any Error>

    init(locale: Locale, format: AVAudioFormat, context: AnalysisContext, onWords: @escaping @Sendable (String, Bool) async -> Void) async throws {
        let transcriber = Self.transcriber(locale)
        // Keeping the model loaded makes a new recogniser almost free.
        analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        input = continuation
        reader = Task {
            for try await result in transcriber.results { await onWords(String(result.text.characters), result.isFinal) }
        }
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: format)
        try await analyzer.start(inputSequence: stream)
    }

    static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    func send(_ samples: [Int16], _ format: AVAudioFormat) {
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.int16ChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        input.yield(AnalyzerInput(buffer: buffer))
    }

    /// Returns once every word has been passed to `onWords`.
    func finish() async throws {
        input.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        try await reader.value
    }

    func cancel() {
        input.finish()
        reader.cancel()
        Task { await analyzer.cancelAndFinishNow() }
    }
}

/// Turns audio into requests using Apple's on-device recogniser.
actor SpeechEngine {
    private static let frame = 0.02
    private static let pause = 0.28

    private let locale: Locale
    private let vocabulary: [String]
    private let onSignal: @Sendable (SpeechSignal) -> Void

    private var setup: (locale: Locale, format: AVAudioFormat, context: AnalysisContext)?
    private var gate = VoiceGate(pause: SpeechEngine.pause)
    private var turn = PhraseBook()
    private let voice: VoiceGuard?
    /// The spoken parts of the current phrase, for telling who is speaking.
    private var sound: [Float] = []
    /// A phrase that is clearly somebody else's, so its words aren't shown.
    private var muted = 0
    private var isSure = true
    private var pending: [Int16] = []
    /// The start of a word is quieter than the gate's threshold, so a little earlier audio is kept.
    private var lead: [Int16] = []
    private var current: PhraseRecogniser?
    /// Prepared ahead of time, so the first word of a phrase never waits.
    private var spare: Task<PhraseRecogniser, any Error>?
    private var phrase = 0

    init(locale: Locale, vocabulary: [String], voice: VoiceGuard? = nil, onSignal: @escaping @Sendable (SpeechSignal) -> Void) {
        self.locale = locale
        self.vocabulary = vocabulary
        self.voice = voice
        self.onSignal = onSignal
    }

    static func languages() async -> [Locale] {
        await SpeechTranscriber.supportedLocales.sorted { name(of: $0) < name(of: $1) }
    }

    static func name(of locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    /// Returns the sample rate audio must arrive in. `onDownload` runs if the language has to be fetched first.
    func start(onDownload: @Sendable () async -> Void) async throws -> Double {
        guard SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw CommandError("This Mac can't recognise that language. Choose another in Settings.")
        }
        let sample = PhraseRecogniser.transcriber(locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [sample]) {
            await onDownload()
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [sample]), format.commonFormat == .pcmFormatInt16 else {
            throw CommandError("Speech recognition isn't ready on this Mac.")
        }
        let context = AnalysisContext()
        context.contextualStrings[.general] = vocabulary
        setup = (locale, format, context)
        prepareSpare()
        _ = try await spare?.value
        return format.sampleRate
    }

    func stop() {
        setup = nil
        phrase += 1
        current?.cancel()
        current = nil
        let unused = spare
        spare = nil
        Task { try? await unused?.value.cancel() }
    }

    private func prepareSpare() {
        guard let setup else { return }
        let id = phrase + 1
        let onWords: @Sendable (String, Bool) async -> Void = { [weak self] words, isFinal in
            await self?.heard(words, isFinal: isFinal, phrase: id)
        }
        spare = Task { try await PhraseRecogniser(locale: setup.locale, format: setup.format, context: setup.context, onWords: onWords) }
    }

    // MARK: Audio in

    func feed(_ samples: [Int16]) async {
        guard let format = setup?.format else { return }
        pending += samples
        let size = Int(format.sampleRate * Self.frame)
        // Waiting for a recogniser lets more audio in, so always work from the front of what is pending.
        while pending.count >= size, setup != nil {
            let next = Array(pending.prefix(size))
            pending.removeFirst(size)
            await step(next, format)
        }
    }

    private func step(_ samples: [Int16], _ format: AVAudioFormat) async {
        let energy = samples.reduce(0.0) { $0 + pow(Double($1) / 32768, 2) } / Double(samples.count)
        let event = gate.hear(level: energy.squareRoot(), seconds: Self.frame)
        if event == .began {
            let ready = spare
            phrase += 1
            prepareSpare()
            onSignal(.began)
            do { current = try await ready?.value }
            catch { onSignal(.failed(error.localizedDescription)) }
            current?.send(lead, format)
            lead = []
            sound = []
        }
        if voice != nil, gate.isOpen, energy.squareRoot() > gate.quietLevel, sound.count < 80_000 {
            sound += samples.map { Float($0) / 32768 }
            // An early look, so a stranger's words disappear from the pill while they are still talking.
            if sound.count / 320 == 70, voice?.judge(sound) == .stranger { muted = phrase }
        }
        if gate.isOpen || event == .ended {
            current?.send(samples, format)
        } else {
            lead += samples
            let keep = Int(format.sampleRate * 0.3)
            if lead.count > keep { lead.removeFirst(lead.count - keep) }
        }
        if event == .ended { finishPhrase() }
    }

    // MARK: Words out

    private func heard(_ words: String, isFinal: Bool, phrase id: Int) {
        guard setup != nil else { return }
        // A late result from the last phrase must not overwrite what is being said now.
        guard isFinal || id == phrase else { return }
        turn.update(words, isFinal: isFinal, phrase: id)
        if id != muted { onSignal(.words(turn.text)) }
    }

    private func finishPhrase() {
        guard let finished = current else { return }
        current = nil
        let id = phrase, quietSince = ContinuousClock.now - .seconds(Self.pause), heard = sound
        sound = []
        Task {
            try? await finished.finish()
            let verdict = voice?.judge(heard) ?? .sure
            // "Stop" works for anyone. Somebody else may be the one who sees that it is needed.
            if verdict == .stranger, VoiceIntent.read(turn.words(of: id), in: .working) != .stop { turn.remove(id) }
            if verdict != .sure { isSure = false }
            // Speech that resumed in the meantime joins the same request.
            guard id == phrase, setup != nil else { return }
            let patience = turn.patience
            if patience > 0 { try? await Task.sleep(for: .seconds(patience)) }
            guard id == phrase, setup != nil else { return }
            let text = turn.take()
            onSignal(.turn(text, quietSince, text.isEmpty && verdict == .stranger ? .stranger : isSure ? .sure : .user))
            isSure = true
        }
    }
}

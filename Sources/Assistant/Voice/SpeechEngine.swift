import AVFoundation
import AssistantCore
import Speech

/// What was said up to a pause long enough to act on.
struct SpokenWords: Sendable {
    /// Empty when nothing was understood.
    var text: String
    /// The whole request so far, read again in one piece. Only when these words may belong to an earlier request.
    var whole: String?
    /// The moment the speaker went quiet.
    var quietSince: ContinuousClock.Instant
    var verdict: SpeakerCheck.Verdict
}

enum SpeechSignal: Sendable {
    case began
    /// Everything heard so far in this turn.
    case words(String)
    case turn(SpokenWords)
    case failed(String)
}

/// Turns audio into requests, on this Mac. Each phrase is read by the downloaded model when it is in use and ready, and
/// otherwise by Apple's recogniser.
actor SpeechEngine {
    private static let pause = 0.28
    /// Quiet this long starts the final reading. If speech resumes, that reading is dropped.
    private static let settling = 0.09

    private let locale: Locale
    private let vocabulary: [String]
    private let usesCohere: Bool
    private let continues: @Sendable () async -> Bool
    private let onSignal: @Sendable (SpeechSignal) -> Void

    private var setup: ApplePhrase.Setup?
    /// Nil when it can't be used. Loudness then decides what is speech.
    private var detector: SpeechDetector?
    private var gate = SpeechGate(pause: SpeechEngine.pause)
    private var loudness = VoiceGate(pause: SpeechEngine.pause)
    private var isOpen = false
    private var turn = PhraseBook()
    private let voice: VoiceGuard?
    /// The spoken parts of the current phrase, for telling who is speaking.
    private var sound: [Float] = []
    /// A phrase that is clearly somebody else's, so its words aren't shown.
    private var muted = 0
    private var isSure = true
    private var pending: [Int16] = []
    /// The start of a word is too quiet to notice, so a little earlier audio is kept.
    private var lead: [Int16] = []
    /// The audio of the request so far, to read it in one piece when the speaker carries on after a pause.
    private var carried: [Int16] = []
    /// False when a part of the request is missing from `carried`, such as one Apple's recogniser heard.
    private var carriesAll = false
    private var current: (any PhraseReader)?
    /// Prepared ahead of time, so the first word of a phrase never waits.
    private var spare: Task<ApplePhrase, any Error>?
    private var phrase = 0

    /// `continues` tells whether words said now would still belong to the request before them.
    init(locale: Locale, vocabulary: [String], voice: VoiceGuard? = nil, usesCohere: Bool = false,
         continues: @escaping @Sendable () async -> Bool = { false }, onSignal: @escaping @Sendable (SpeechSignal) -> Void) {
        self.locale = locale
        self.vocabulary = vocabulary
        self.voice = voice
        self.usesCohere = usesCohere
        self.continues = continues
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
        let sample = ApplePhrase.transcriber(locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [sample]) {
            await onDownload()
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [sample]), format.commonFormat == .pcmFormatInt16 else {
            throw CommandError("Speech recognition isn't ready on this Mac.")
        }
        let context = AnalysisContext()
        context.contextualStrings[.general] = vocabulary
        setup = ApplePhrase.Setup(locale: locale, format: format, context: context)
        if format.sampleRate == SpeechDetector.rate { detector = SpeechDetector() }
        prepareSpare()
        _ = try await spare?.value
        return format.sampleRate
    }

    func stop() {
        setup = nil
        detector = nil
        phrase += 1
        current?.cancel()
        current = nil
        let unused = spare
        spare = nil
        Task { try? await unused?.value.cancel() }
    }

    private var onWords: PhraseReader.OnWords {
        { [weak self] words, isFinal, id in await self?.heard(words, isFinal: isFinal, phrase: id) }
    }

    private func prepareSpare() {
        guard let setup else { return }
        let onWords = onWords
        spare = Task { try await ApplePhrase(setup, onWords: onWords) }
    }

    /// The downloaded model for this phrase, or Apple's recogniser while that isn't ready.
    private func reader(for id: Int) async throws -> (any PhraseReader)? {
        if usesCohere, setup?.format.sampleRate == 16_000, await Transcriber.shared.isReady { return CoherePhrase(phrase: id, onWords: onWords) }
        let ready = spare
        prepareSpare()
        let apple = try await ready?.value
        apple?.phrase.withLock { $0 = id }
        return apple
    }

    // MARK: Audio in

    func feed(_ samples: [Int16]) async {
        guard let rate = setup?.format.sampleRate else { return }
        pending += samples
        // Waiting for a recogniser lets more audio in, so always work from the front of what is pending.
        while setup != nil {
            let size = detector == nil ? Int(rate * 0.02) : SpeechDetector.frame
            guard pending.count >= size else { return }
            let next = Array(pending.prefix(size))
            pending.removeFirst(size)
            await step(next, rate)
        }
    }

    private func step(_ samples: [Int16], _ rate: Double) async {
        let heard = CoherePhrase.sound(samples), seconds = Double(samples.count) / rate
        let (event, isSpeech, quietFor) = judge(heard, seconds)
        if event == .began {
            isOpen = true
            phrase += 1
            onSignal(.began)
            do { current = try await reader(for: phrase) }
            catch { onSignal(.failed(error.localizedDescription)) }
            await current?.send(lead, isSpeech: true)
            lead = []
            sound = []
        }
        if voice != nil, isOpen, isSpeech, sound.count < 80_000 {
            let early = 22_400, before = sound.count
            sound += heard
            // An early look, so a stranger's words disappear from the pill while they are still talking.
            if before < early, sound.count >= early, voice?.judge(sound) == .stranger { muted = phrase }
        }
        if isOpen {
            await current?.send(samples, isSpeech: quietFor == 0)
            if quietFor >= Self.settling { await current?.settle() }
        } else {
            lead += samples
            let keep = Int(rate * 0.45)
            if lead.count > keep { lead.removeFirst(lead.count - keep) }
        }
        if event == .ended {
            isOpen = false
            finishPhrase()
        }
    }

    private func judge(_ heard: [Float], _ seconds: Double) -> (event: VoiceGate.Event?, isSpeech: Bool, quietFor: Double) {
        if let detector {
            if let probability = detector.listen(heard) {
                let event = gate.hear(probability: probability, seconds: seconds)
                return (event, SpeechGate.isSpeech(probability), gate.quietFor)
            }
            // It stopped working. End what is open and go on by loudness.
            self.detector = nil
            if isOpen { return (.ended, false, Self.pause) }
        }
        let level = Double((heard.reduce(0) { $0 + $1 * $1 } / Float(heard.count)).squareRoot())
        let event = loudness.hear(level: level, seconds: seconds)
        let isSpeech = level > loudness.quietLevel
        return (event, isSpeech, isSpeech ? 0 : 0.02)
    }

    // MARK: Words out

    private func heard(_ words: String, isFinal: Bool, phrase id: Int) {
        guard setup != nil else { return }
        // A late result from the last phrase must not overwrite what is being said now.
        guard isFinal || id == phrase else { return }
        turn.update(words, isFinal: isFinal, phrase: id)
        if id != muted { onSignal(.words(Self.presentable(turn.text))) }
    }

    private static func presentable(_ text: String) -> String { SpokenTidy.wantsExactWords(text) ? text : SpokenTidy.tidy(text) }

    private func finishPhrase() {
        guard let finished = current else { return }
        current = nil
        let id = phrase, quietSince = ContinuousClock.now - .seconds(Self.pause), spoken = sound
        sound = []
        Task {
            await finish(finished, id)
            let verdict = voice?.judge(spoken) ?? .sure
            let isStop = VoiceIntent.read(turn.words(of: id), in: .working) == .stop
            // "Stop" works for anyone. Somebody else may be the one who sees that it is needed.
            if verdict == .stranger, !isStop { turn.remove(id) }
            if verdict != .sure { isSure = false }
            let joins = await continues()
            let whole = isStop ? nil : await wholeRequest(with: finished, id, joins: joins)
            // Speech that resumed in the meantime joins the same request.
            guard id == phrase, setup != nil else { return }
            let patience = turn.patience
            if patience > 0 { try? await Task.sleep(for: .seconds(patience)) }
            guard id == phrase, setup != nil else { return }
            var text = Self.presentable(turn.take())
            if !joins, let whole { text = whole }
            onSignal(.turn(SpokenWords(text: text, whole: joins ? whole : nil, quietSince: quietSince,
                                       verdict: text.isEmpty && verdict == .stranger ? .stranger : isSure ? .sure : .user)))
            isSure = true
        }
    }

    /// If the downloaded model fails, Apple's recogniser hears the same audio, so nothing said is lost.
    private func finish(_ reader: any PhraseReader, _ id: Int) async {
        do { try await reader.finish() } catch {
            guard let cohere = reader as? CoherePhrase, let setup, let apple = try? await ApplePhrase(setup, onWords: onWords) else { return }
            apple.phrase.withLock { $0 = id }
            apple.send(await cohere.samples, isSpeech: true)
            try? await apple.finish()
        }
    }

    /// Pieces of a sentence are understood better together, so what came before a pause is read again with what came after.
    private func wholeRequest(with reader: any PhraseReader, _ id: Int, joins: Bool) async -> String? {
        let words = turn.words(of: id)
        // Nothing of it belongs to the request: noise, or somebody else.
        guard !words.isEmpty else { return nil }
        guard let cohere = reader as? CoherePhrase else {
            carried = []
            carriesAll = false
            return nil
        }
        let audio = await cohere.samples, startsRequest = turn.text == words && !joins
        if startsRequest {
            carried = []
            carriesAll = true
        } else if carried.isEmpty { carriesAll = false }
        carried += audio
        guard !startsRequest, carriesAll, carried.count <= Transcriber.longest else { return nil }
        return try? await Transcriber.shared.request(CoherePhrase.sound(carried))
    }
}

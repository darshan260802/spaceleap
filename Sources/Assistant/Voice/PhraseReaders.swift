import AVFoundation
import AssistantCore
import os
import Speech

/// Hears one phrase and turns it into words. `onWords` gets the words so far, whether they are final, and the phrase's number.
protocol PhraseReader: Sendable {
    typealias OnWords = @Sendable (String, Bool, Int) async -> Void
    func send(_ samples: [Int16], isSpeech: Bool) async
    /// The speaker went quiet, perhaps for good.
    func settle() async
    /// Returns once every word has been passed on.
    func finish() async throws
    func cancel()
}

/// Apple's recogniser, used for one phrase.
///
/// Telling a recogniser to finish early gives the words within about 0.05 seconds instead of 1.5, but after that it
/// hears later speech as "...". So each phrase gets a new one.
final class ApplePhrase: PhraseReader {
    struct Setup: @unchecked Sendable {
        let locale: Locale
        let format: AVAudioFormat
        let context: AnalysisContext
    }

    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let reader: Task<Void, any Error>
    private let format: AVAudioFormat
    /// A recogniser is prepared before it is known which phrase it will hear.
    let phrase = OSAllocatedUnfairLock(initialState: 0)

    /// What is needed to listen in a language, fetched from Apple first if it isn't on this Mac. Nil when it isn't available.
    static func setup(for locale: Locale, names: [String] = [], onDownload: @Sendable () async -> Void = {}) async throws -> Setup? {
        guard SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return nil }
        let sample = transcriber(locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [sample]) {
            await onDownload()
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [sample]), format.commonFormat == .pcmFormatInt16 else {
            throw CommandError("Speech recognition isn't ready on this Mac.")
        }
        let context = AnalysisContext()
        context.contextualStrings[.general] = names
        return Setup(locale: locale, format: format, context: context)
    }

    init(_ setup: Setup, onWords: @escaping OnWords) async throws {
        let transcriber = Self.transcriber(setup.locale), phrase = phrase
        // Keeping the model loaded makes a new recogniser almost free.
        analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        format = setup.format
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        input = continuation
        reader = Task {
            for try await result in transcriber.results { await onWords(String(result.text.characters), result.isFinal, phrase.withLock { $0 }) }
        }
        try await analyzer.setContext(setup.context)
        try await analyzer.prepareToAnalyze(in: setup.format)
        try await analyzer.start(inputSequence: stream)
    }

    static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    func send(_ samples: [Int16], isSpeech: Bool) {
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.int16ChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        input.yield(AnalyzerInput(buffer: buffer))
    }

    func settle() {}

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

/// The downloaded model. It can't listen as a stream, but it is quick enough to read the phrase again while it is being spoken.
actor ModelPhrase: PhraseReader {
    private(set) var samples: [Int16] = []
    private let phrase: Int
    private let onWords: OnWords
    private var isReading = false
    private var isFinished = false
    /// The first 0.45 seconds are from before the first word. With less than a word or two after that, it only guesses.
    private var nextReading = 14_000
    /// The final reading, started as soon as it goes quiet, so it is usually done when the pause is long enough.
    private var early: Task<String, any Error>?

    init(phrase: Int, onWords: @escaping OnWords) {
        self.phrase = phrase
        self.onWords = onWords
    }

    static func sound(_ samples: [Int16]) -> [Float] { samples.map { Float($0) / 32768 } }

    func send(_ new: [Int16], isSpeech: Bool) {
        samples += new
        if isSpeech { early = nil }
        guard !isReading, !isFinished, early == nil, samples.count >= nextReading else { return }
        isReading = true
        let sound = Self.sound(samples)
        Task {
            let started = ContinuousClock.now
            let words = try? await Transcriber.shared.read(sound)
            let took = (ContinuousClock.now - started) / .seconds(1)
            isReading = false
            // Long phrases take longer to read, so they are read less often. This leaves the graphics chip mostly free.
            nextReading = samples.count + Int(max(0.3, took * 2) * 16_000)
            guard var words, !isFinished else { return }
            // It ends every reading like a sentence, which would flicker while somebody is still talking.
            while let last = words.last, ".?!…".contains(last) { words.removeLast() }
            if !words.isEmpty { await onWords(words, false, phrase) }
        }
    }

    func settle() {
        guard early == nil, !isFinished else { return }
        let sound = Self.sound(samples)
        early = Task { try await Transcriber.shared.request(sound) }
    }

    func finish() async throws {
        isFinished = true
        settleForGood()
        await onWords(try await early!.value, true, phrase)
    }

    private func settleForGood() {
        if early == nil {
            let sound = Self.sound(samples)
            early = Task { try await Transcriber.shared.request(sound) }
        }
    }

    nonisolated func cancel() { Task { await stop() } }

    private func stop() {
        isFinished = true
        early?.cancel()
    }
}

/// Hears every phrase a second time in another language, for the names in it.
actor SecondReader {
    private let setup: ApplePhrase.Setup
    private var words: [Int: SpokenTurn] = [:]
    private var current: ApplePhrase?
    private var spare: Task<ApplePhrase, any Error>?

    var rate: Double { setup.format.sampleRate }

    init(_ setup: ApplePhrase.Setup) { self.setup = setup }

    func prepare() {
        spare = Task { [setup] in try await ApplePhrase(setup) { [weak self] in await self?.heard($0, $1, $2) } }
    }

    func begin(_ phrase: Int) async {
        let ready = spare
        prepare()
        current = try? await ready?.value
        current?.phrase.withLock { $0 = phrase }
    }

    func send(_ samples: [Int16]) { current?.send(samples, isSpeech: true) }

    /// The words are ready a moment after this returns.
    func end(_ phrase: Int) -> Task<String, Never> {
        let finished = current
        current = nil
        return Task {
            try? await finished?.finish()
            return words.removeValue(forKey: phrase)?.text ?? ""
        }
    }

    func stop() {
        current?.cancel()
        current = nil
        let unused = spare
        spare = nil
        Task { try? await unused?.value.cancel() }
    }

    private func heard(_ text: String, _ isFinal: Bool, _ phrase: Int) { words[phrase, default: SpokenTurn()].update(text, isFinal: isFinal) }
}

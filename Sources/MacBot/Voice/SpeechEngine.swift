import AVFoundation
import MacBotCore
import os
import Speech

enum SpeechSignal: Sendable {
    case began
    /// Everything heard so far in this turn.
    case words(String)
    /// The speaker has finished, with the moment they went quiet. Empty when nothing was understood.
    case turn(String, ContinuousClock.Instant)
    case failed(String)
}

/// Turns audio into requests using Apple's on-device recogniser.
///
/// Left alone the recogniser delivers words in one-second batches and settles about 1.5 seconds after speech ends.
/// Here the pause is detected locally and the recogniser is told to finish at once, which takes about 0.1 seconds.
actor SpeechEngine {
    private static let frame = 0.02
    private static let pause = 0.28

    private let locale: Locale
    private let vocabulary: [String]
    private let onSignal: @Sendable (SpeechSignal) -> Void

    private var analyzer: SpeechAnalyzer?
    private var format: AVAudioFormat?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var reader: Task<Void, Never>?
    private var gate = VoiceGate(pause: SpeechEngine.pause)
    private var turn = SpokenTurn()
    private var pending: [Int16] = []
    /// The start of a word is quieter than the gate's threshold, so a little earlier audio is kept.
    private var lead: [Int16] = []
    private var sent = 0
    private var ending: Task<Void, Never>?

    init(locale: Locale, vocabulary: [String], onSignal: @escaping @Sendable (SpeechSignal) -> Void) {
        self.locale = locale
        self.vocabulary = vocabulary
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
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            await onDownload()
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]), format.commonFormat == .pcmFormatInt16 else {
            throw CommandError("Speech recognition isn't ready on this Mac.")
        }
        // Keeping the model loaded makes the next start immediate.
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        let context = AnalysisContext()
        context.contextualStrings[.general] = vocabulary
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: format)

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        input = continuation
        self.analyzer = analyzer
        self.format = format
        reader = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    await self?.heard(String(result.text.characters), isFinal: result.isFinal)
                }
            } catch is CancellationError {
            } catch { await self?.fail(error) }
        }
        try await analyzer.start(inputSequence: stream)
        return format.sampleRate
    }

    func stop() async {
        ending?.cancel()
        input?.finish()
        input = nil
        await analyzer?.cancelAndFinishNow()
        reader?.cancel()
        analyzer = nil
    }

    // MARK: Audio in

    func feed(_ samples: [Int16]) {
        guard let format, input != nil else { return }
        pending += samples
        let size = Int(format.sampleRate * Self.frame)
        var start = 0
        while pending.count - start >= size {
            step(Array(pending[start..<(start + size)]), format)
            start += size
        }
        pending.removeFirst(start)
    }

    private func step(_ samples: [Int16], _ format: AVAudioFormat) {
        let energy = samples.reduce(0.0) { $0 + pow(Double($1) / 32768, 2) } / Double(samples.count)
        let event = gate.hear(level: energy.squareRoot(), seconds: Self.frame)
        if event == .began {
            ending?.cancel()
            send(lead, format)
            lead = []
            onSignal(.began)
        }
        if gate.isOpen || event == .ended {
            send(samples, format)
        } else {
            lead += samples
            let keep = Int(format.sampleRate * 0.3)
            if lead.count > keep { lead.removeFirst(lead.count - keep) }
        }
        if event == .ended { finishPhrase(format) }
    }

    private func send(_ samples: [Int16], _ format: AVAudioFormat) {
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.int16ChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        input?.yield(AnalyzerInput(buffer: buffer))
        sent += samples.count
    }

    // MARK: Words out

    private func heard(_ words: String, isFinal: Bool) {
        turn.update(words, isFinal: isFinal)
        onSignal(.words(turn.text))
    }

    private func finishPhrase(_ format: AVAudioFormat) {
        let end = CMTime(value: CMTimeValue(sent), timescale: CMTimeScale(format.sampleRate))
        // The recogniser only finishes once it has audio from beyond the end point.
        send([Int16](repeating: 0, count: Int(format.sampleRate * 0.1)), format)
        let quietSince = ContinuousClock.now - .seconds(Self.pause)
        ending?.cancel()
        ending = Task {
            try? await analyzer?.finalize(through: end)
            // Results arrive on their own stream, so give the last ones a moment to land.
            for _ in 0..<15 where turn.hasLiveWords && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            guard !Task.isCancelled else { return }
            let patience = turn.patience
            if patience > 0 { try? await Task.sleep(for: .seconds(patience)) }
            // Speech that resumed in the meantime cancels this and joins the same request.
            guard !Task.isCancelled else { return }
            onSignal(.turn(turn.take(), quietSince))
        }
    }

    private func fail(_ error: any Error) { onSignal(.failed(error.localizedDescription)) }
}

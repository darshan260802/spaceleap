import AssistantCore
import AVFoundation
import Darwin
import FluidAudio
import Foundation
import os

/// The helper side of `SpeechHelper`: a second copy of the app that holds the voice model, so that a fault in it can't close
/// Spaceleap, and its memory is given back when it leaves. Each kind of voice has a helper of its own. The arguments are the kind and its folder.
enum SpeechProcess {
    static let argument = "--speak"

    static func serve() -> Never {
        signal(SIGPIPE, SIG_IGN)
        guard CommandLine.arguments.count > 3, let engine = SpokenLanguage.Engine(rawValue: CommandLine.arguments[2]) else { _exit(1) }
        // The engine logs what it reads at a lower level.
        AppLogger.minimumLevel = .warning
        AppLogger.mirrorsToConsole = false
        // Nothing but answers may get into the pipe.
        let pipe = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        let folder = URL(fileURLWithPath: CommandLine.arguments[3])
        let dropped = OSAllocatedUnfairLock<UInt32>(initialState: 0)
        let (orders, line) = AsyncStream.makeStream(of: SpeechWire.Order.self)
        Thread.detachNewThread {
            var reader = SpeechWire.Reader()
            while true {
                var bytes = [UInt8](repeating: 0, count: 65_536)
                let count = Darwin.read(STDIN_FILENO, &bytes, bytes.count)
                if count < 0, errno == EINTR { continue }
                // The app closed the pipe or is gone.
                guard count > 0, !reader.isBroken else { _exit(0) }
                for order in reader.orders(Data(bytes[..<count])) {
                    if order.text.isEmpty { dropped.withLock { $0 = max($0, order.id) } } else { line.yield(order) }
                }
            }
        }
        Task.detached(priority: .userInitiated) {
            func send(_ answer: SpeechWire.Answer) {
                SpeechWire.answer(answer).withUnsafeBytes { bytes in
                    var done = 0
                    while done < bytes.count {
                        let count = Darwin.write(pipe, bytes.baseAddress! + done, bytes.count - done)
                        if count < 0, errno == EINTR { continue }
                        guard count > 0 else { _exit(0) }
                        done += count
                    }
                }
            }
            let voices: any SpeechVoices = switch engine {
            case .phonon: PhononVoices()
            case .indic: IndicVoices(folder: folder)
            case .supertonic: SupertonicVoices()
            // A program of its own, Engines/zonos/speak.cpp.
            case .zonos: _exit(1)
            }
            do { try await voices.load(from: folder) } catch {
                send(.init(id: 0, kind: .failed))
                _exit(1)
            }
            send(.init(id: 0, kind: .ready))
            for await order in orders {
                func isDropped() -> Bool { dropped.withLock { $0 >= order.id } }
                if isDropped() { continue }
                do {
                    try await voices.read(order) { samples in
                        if isDropped() { return false }
                        send(.init(id: order.id, kind: .sound, samples: samples))
                        return true
                    }
                    if !isDropped() { send(.init(id: order.id, kind: .ended)) }
                } catch { send(.init(id: order.id, kind: .failed)) }
            }
        }
        while true { pause() }
    }
}

/// A kind of voice, inside the helper.
private protocol SpeechVoices {
    func load(from folder: URL) async throws
    /// Hands over the sound as it is made, at 24,000 samples a second, until `send` says that it is no longer wanted.
    func read(_ order: SpeechWire.Order, _ send: ([Float]) -> Bool) async throws
}

/// The English voices.
private struct PhononVoices: SpeechVoices {
    private let voices = PocketTtsSmallManager(model: .phonon31m)

    func load(from folder: URL) async throws {
        try await voices.load(from: folder)
        // The first words prepare the chip, which would otherwise delay the first reply.
        for try await _ in try await voices.synthesizeStreaming(text: "Ready.") {}
    }

    func read(_ order: SpeechWire.Order, _ send: ([Float]) -> Bool) async throws {
        let session = try await voices.makeSession(voice: order.voice)
        session.enqueue(order.text)
        session.finish()
        for try await frame in session.frames where !send(frame.samples) { return await session.cancel() }
    }
}

/// The voices of Indian languages. A language is loaded when it is first spoken, which takes a fraction of a second.
private final class IndicVoices: SpeechVoices {
    private let folder: URL
    private var loaded: [String: any IndicReader] = [:]
    init(folder: URL) { self.folder = folder }

    func load(from folder: URL) {}

    func read(_ order: SpeechWire.Order, _ send: ([Float]) -> Bool) throws {
        let choice = SpokenVoice(id: order.voice), voice = try loaded[choice.language] ?? load(choice.language)
        loaded[choice.language] = voice
        var pause = 0.0
        for sentence in voice.sentences(order.text) {
            let sound = Delivery.trimmed(try voice.sound(sentence, gender: choice.gender))
            guard send([Float](repeating: 0, count: Int(SpeechLine.rate * pause)) + sound) else { return }
            pause = sentence.pause
        }
    }

    private func load(_ language: String) throws -> any IndicReader {
        guard SpokenLanguage.moody.contains(language) else { return try IndicVoice(language, in: folder.appending(path: language)) }
        return try MoodyVoice(language, in: folder.appending(path: "moody"), shared: loaded.values.lazy.compactMap { ($0 as? MoodyVoice)?.shared }.first)
    }
}

/// One model for many languages. Of its ten voices these two have the liveliest melody.
private final class SupertonicVoices: SpeechVoices {
    private var voices: Supertonic3Manager?
    private var styles: [ReplyVoice.Gender: Supertonic3VoiceStyle] = [:]

    func load(from folder: URL) async throws {
        // It looks for its own folder in the one it is given, and would download what isn't there. Only what the app has checked may be used.
        guard folder.lastPathComponent == "supertonic-3", FileManager.default.fileExists(atPath: folder.appending(path: "Vocoder.mlmodelc/coremldata.bin").path) else { throw CommandError("The voice is missing.") }
        let voices = Supertonic3Manager(directory: folder.deletingLastPathComponent())
        try await voices.initialize()
        for (gender, file) in [(ReplyVoice.Gender.female, "F2"), (.male, "M1")] { styles[gender] = try .load(from: folder.appending(path: "voice_styles/\(file).json")) }
        // It has one part for short sentences and one for long ones. macOS fits both to this Mac the first time, which takes ten seconds or more.
        for speed in [Float(1), 0.15] { _ = try await voices.synthesize(text: "Todo está listo para mañana.", language: "es", style: styles[.female]!, speed: speed) }
        self.voices = voices
    }

    func read(_ order: SpeechWire.Order, _ send: ([Float]) -> Bool) async throws {
        let choice = SpokenVoice(id: order.voice)
        guard let voices, let style = styles[choice.gender] else { throw CommandError("The voice isn’t ready.") }
        var pause = 0.0
        for piece in SpokenSentence.pieces(in: order.text) {
            let made = try await voices.synthesize(text: piece.text, language: choice.language, style: style, speed: Supertonic3Constants.defaultSpeed / piece.mood.length)
            let sound = Delivery.shaped(IndicSound.levelled(try Self.converted(made.samples)), from: SpeechLine.rate, lift: piece.mood.lift)
            guard send([Float](repeating: 0, count: Int(SpeechLine.rate * pause)) + Delivery.trimmed(sound)) else { return }
            pause = piece.pause
        }
    }

    /// It makes 44,100 samples a second.
    private static func converted(_ samples: [Float]) throws -> [Float] {
        let rate = Double(Supertonic3Constants.sampleRate)
        guard !samples.isEmpty else { return [] }
        guard let from = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1), let to = AVAudioFormat(standardFormatWithSampleRate: SpeechLine.rate, channels: 1),
              let converter = AVAudioConverter(from: from, to: to), let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(samples.count)),
              let output = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(Double(samples.count) * SpeechLine.rate / rate) + 1_024) else { throw CommandError("The sound couldn’t be converted.") }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        nonisolated(unsafe) var rest: AVAudioPCMBuffer? = input
        var problem: NSError?
        converter.convert(to: output, error: &problem) { _, status in
            defer { rest = nil }
            status.pointee = rest == nil ? .endOfStream : .haveData
            return rest
        }
        if let problem { throw problem }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}

/// The helper process and the pipes to it. `onAnswer` runs on the main actor; nil means the helper is gone.
final class SpeechHelper: Sendable {
    private let process: Process
    private let input: FileHandle
    private let line = DispatchQueue(label: "app.spaceleap.speech.orders", qos: .userInitiated)

    init(_ engine: SpokenLanguage.Engine, folder: URL, onAnswer: @escaping @MainActor @Sendable (SpeechWire.Answer?) -> Void) throws {
        guard let app = engine == .zonos ? Bundle.main.bundleURL.appending(path: "Contents/Helpers/spaceleap-zonos") : Bundle.main.executableURL else { throw CommandError("The voice can't be started.") }
        let process = Process(), orders = Pipe(), answers = Pipe()
        process.executableURL = app
        process.arguments = engine == .zonos ? [folder.path] : [SpeechProcess.argument, engine.rawValue, folder.path]
        process.environment = [:]
        process.standardInput = orders
        process.standardOutput = answers
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .userInitiated
        _ = fcntl(orders.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        self.process = process
        input = orders.fileHandleForWriting
        let output = answers.fileHandleForReading
        Thread.detachNewThread {
            var reader = SpeechWire.Reader()
            while true {
                let data = output.availableData
                if data.isEmpty || reader.isBroken { break }
                let found = reader.answers(data)
                // The main queue keeps them in order, which separate tasks wouldn't.
                if !found.isEmpty { DispatchQueue.main.async { MainActor.assumeIsolated { for answer in found { onAnswer(answer) } } } }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { onAnswer(nil) } }
        }
    }

    func say(_ id: UInt32, _ text: String, voice: String) { send(SpeechWire.order(id, voice: voice, text: text)) }
    func drop(upTo id: UInt32) { send(SpeechWire.order(id)) }
    private func send(_ data: Data) { line.async { [input] in try? input.write(contentsOf: data) } }

    /// Also ends one that hangs.
    func close() {
        let id = process.processIdentifier, process = process
        line.async { [input] in try? input.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if process.isRunning { kill(id, SIGKILL) } }
    }
}

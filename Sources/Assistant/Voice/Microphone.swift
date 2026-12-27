import Accelerate
import AVFoundation
import AssistantCore
import CoreAudio
import os

/// Captures the microphone. All of it happens on a queue of its own: opening a microphone can take a third of a second, which
/// would freeze every animation if the interface had to wait for it.
final class Microphone: @unchecked Sendable {
    typealias OnSamples = @Sendable ([Int16], Float) -> Void

    private let queue = DispatchQueue(label: "app.spaceleap.microphone", qos: .userInitiated)
    private let isBackground: Bool
    /// Changes with every start and stop, so an opening that was overtaken gives up.
    private let turn = OSAllocatedUnfairLock(initialState: 0)
    private var source: (any SoundSource)?

    /// In the background it waits quietly on the Mac's own microphone.
    init(isBackground: Bool = false) { self.isBackground = isBackground }

    /// `onSamples` receives mono audio at `rate` and a 0-1 loudness for display.
    func start(rate: Double, onSamples: @escaping OnSamples) async throws {
        let mine = turn.withLock { $0 += 1; return $0 }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                source?.stop()
                source = nil
                guard turn.withLock({ $0 }) == mine else { return done.resume() }
                do {
                    let new: any SoundSource = isBackground ? try QuietSource(rate: rate, onSamples: onSamples) : try CleanSource(rate: rate, queue: queue, onSamples: onSamples)
                    source = new
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
        }
    }

    func stop() {
        turn.withLock { $0 += 1 }
        queue.async { [self] in
            source?.stop()
            source = nil
        }
    }

    static func loudness(_ level: Float) -> Float { min(1, max(0, (20 * log10(max(level, 1e-6)) + 52) / 40)) }
}

/// Used only on the microphone's queue.
private protocol SoundSource { func stop() }

/// With Apple's echo cancellation, so a video playing on this Mac isn't taken for the user.
private final class CleanSource: SoundSource, @unchecked Sendable {
    private let rate: Double
    private let queue: DispatchQueue
    private let onSamples: Microphone.OnSamples
    private var engine: AVAudioEngine?
    private var observer: (any NSObjectProtocol)?
    private var usesVoiceProcessing = true
    private var isStopped = false
    /// How often it was opened again lately, so a device that never settles can't keep it busy.
    private var reopenings: [ContinuousClock.Instant] = []

    init(rate: Double, queue: DispatchQueue, onSamples: @escaping Microphone.OnSamples) throws {
        self.rate = rate
        self.queue = queue
        self.onSamples = onSamples
        do { try open() }
        catch {
            // Some audio devices refuse echo cancellation.
            usesVoiceProcessing = false
            try open()
        }
    }

    func stop() {
        isStopped = true
        close()
    }

    private func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private func open() throws {
        close()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if usesVoiceProcessing {
            try input.setVoiceProcessingEnabled(true)
            // Keep the user's music and videos at their normal volume.
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
            _ = engine.mainMixerNode
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let converter = SampleConverter(from: format.sampleRate, to: rate) else {
            throw CommandError("No microphone is available.")
        }
        let heardSomething = OSAllocatedUnfairLock(initialState: false), onSamples = onSamples
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate * 0.02), format: nil) { @Sendable buffer, _ in
            // Echo cancellation can report several channels. The first holds the cleaned voice.
            guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var level: Float = 0
            vDSP_rmsqv(channel, vDSP_Stride(buffer.stride), &level, vDSP_Length(buffer.frameLength))
            if level > 0 { heardSomething.withLock { $0 = true } }
            onSamples(converter.convert(channel, count: Int(buffer.frameLength), stride: buffer.stride), Microphone.loudness(level))
        }
        engine.prepare()
        try engine.start()
        self.engine = engine

        // Plugging in headphones stops the engine, so reopen it on the new device. Opening it can itself be announced as a change,
        // with the engine still running. Answering that by opening it again would go on for ever.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self, queue] _ in
            queue.asyncAfter(deadline: .now() + 0.25) { self?.changed() }
        }
        // Real microphones are never perfectly silent. If this one is, echo cancellation isn't working with it.
        if usesVoiceProcessing {
            queue.asyncAfter(deadline: .now() + 2) { [weak self, weak engine] in
                guard let self, let engine, self.engine === engine, !isStopped, !heardSomething.withLock({ $0 }) else { return }
                usesVoiceProcessing = false
                try? open()
            }
        }
    }

    private func changed() {
        guard !isStopped, let engine, !engine.isRunning else { return }
        reopenings = reopenings.filter { $0.duration(to: .now) < .seconds(10) } + [.now]
        guard reopenings.count <= 5 else { return }
        try? open()
    }
}

/// For waiting in the background: the Mac's own microphone, since opening the one in headphones spoils the sound of what is
/// playing, and no echo cancellation, since that changes other sound on the Mac.
private final class QuietSource: NSObject, SoundSource, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let onSamples: Microphone.OnSamples

    init(rate: Double, onSamples: @escaping Microphone.OnSamples) throws {
        self.onSamples = onSamples
        super.init()
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
        // A Mac mini has none of its own.
        guard let device = found.first(where: { $0.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBuiltIn) }) ?? AVCaptureDevice.default(for: .audio) else {
            throw CommandError("No microphone is available.")
        }
        let input = try AVCaptureDeviceInput(device: device), output = AVCaptureAudioDataOutput()
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        output.setSampleBufferDelegate(self, queue: DispatchQueue(label: "app.spaceleap.microphone.quiet", qos: .userInitiated))
        guard session.canAddInput(input), session.canAddOutput(output) else { throw CommandError("The microphone is in use.") }
        session.addInput(input)
        session.addOutput(output)
        session.startRunning()
    }

    func stop() { session.stopRunning() }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        let size = CMBlockBufferGetDataLength(block)
        var samples = [Int16](repeating: 0, count: size / 2)
        guard !samples.isEmpty, samples.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }) == noErr else { return }
        onSamples(samples, 0)
    }
}

/// Resamples to the recogniser's rate, keeping its state between buffers. Used only from the audio callback.
private final class SampleConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let source: AVAudioFormat
    private let target: AVAudioFormat

    init?(from: Double, to: Double) {
        guard let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: from, channels: 1, interleaved: false),
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: to, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: source, to: target) else { return nil }
        self.source = source
        self.target = target
        self.converter = converter
        // No look-ahead, so nothing is held back at the end of a word.
        converter.primeMethod = .none
    }

    func convert(_ samples: UnsafePointer<Float>, count: Int, stride: Int) -> [Int16] {
        let capacity = AVAudioFrameCount(Double(count) * target.sampleRate / source.sampleRate) + 32
        guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(count)),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return [] }
        input.frameLength = AVAudioFrameCount(count)
        for index in 0..<count { input.floatChannelData![0][index] = samples[index * stride] }
        nonisolated(unsafe) var isUsed = false
        nonisolated(unsafe) let ready = input
        converter.convert(to: output, error: nil) { _, status in
            if isUsed { status.pointee = .noDataNow; return nil }
            isUsed = true
            status.pointee = .haveData
            return ready
        }
        return Array(UnsafeBufferPointer(start: output.int16ChannelData![0], count: Int(output.frameLength)))
    }
}

import Accelerate
import AVFoundation
import AssistantCore
import os

/// Captures the microphone with Apple's echo cancellation, so a video playing on this Mac isn't taken for the user.
@MainActor final class Microphone {
    private var engine: AVAudioEngine?
    private var observer: (any NSObjectProtocol)?
    private var watchdog: Task<Void, Never>?
    private var usesVoiceProcessing = true
    private var rate = 16_000.0
    private var onSamples: (@Sendable ([Int16], Float) -> Void)?

    /// `onSamples` receives mono audio at `rate` and a 0-1 loudness for display.
    func start(rate: Double, onSamples: @escaping @Sendable ([Int16], Float) -> Void) throws {
        self.rate = rate
        self.onSamples = onSamples
        do { try open() }
        catch {
            guard usesVoiceProcessing else { throw error }
            // Some audio devices refuse echo cancellation.
            usesVoiceProcessing = false
            try open()
        }
    }

    func stop() {
        close()
        onSamples = nil
        usesVoiceProcessing = true
    }

    private func close() {
        watchdog?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private func open() throws {
        close()
        guard let onSamples else { return }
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
        let heardSomething = OSAllocatedUnfairLock(initialState: false)
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate * 0.02), format: nil) { @Sendable buffer, _ in
            // Echo cancellation can report several channels. The first holds the cleaned voice.
            guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var level: Float = 0
            vDSP_rmsqv(channel, vDSP_Stride(buffer.stride), &level, vDSP_Length(buffer.frameLength))
            if level > 0 { heardSomething.withLock { $0 = true } }
            let display = min(1, max(0, (20 * log10(max(level, 1e-6)) + 52) / 40))
            onSamples(converter.convert(channel, count: Int(buffer.frameLength), stride: buffer.stride), display)
        }
        engine.prepare()
        try engine.start()
        self.engine = engine

        // Plugging in headphones stops the engine, so reopen it on the new device.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in try? self?.open() }
        }
        // Real microphones are never perfectly silent. If this one is, echo cancellation isn't working with it.
        if usesVoiceProcessing {
            watchdog = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, !heardSomething.withLock({ $0 }) else { return }
                usesVoiceProcessing = false
                try? open()
            }
        }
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

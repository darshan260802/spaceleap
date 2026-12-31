import Accelerate
import AVFoundation
import AssistantCore
import CoreAudio
import os

/// Captures the microphone. All of it happens on queues of their own: opening a microphone can take a third of a second, which
/// would freeze every animation if the interface had to wait for it.
final class Microphone: @unchecked Sendable {
    typealias OnSamples = @Sendable ([Int16], Float) -> Void

    private let queue = DispatchQueue(label: "app.spaceleap.microphone", qos: .userInitiated)
    /// Changes with every start and stop, so an opening that was overtaken gives up.
    private let turn = OSAllocatedUnfairLock(initialState: 0)
    private let plainListener = OSAllocatedUnfairLock<Int?>(initialState: nil)
    private var source: CleanSource?
    /// Whether what it hears has been through echo cancellation. False while another app records, and for the plain microphone.
    var isClean: Bool { clean.withLock { $0 } }
    private let clean = OSAllocatedUnfairLock(initialState: false)
    /// Echo cancellation would end the recording of another app.
    static var mustStayPlain: Bool { OtherApps.areRecording }

    /// `onSamples` receives mono audio at `rate` and a 0-1 loudness for display.
    ///
    /// `isPlain` leaves out echo cancellation. That changes how everything else on this Mac sounds, which is worth it for long
    /// listening next to a video, but not for the few seconds a key is held or for waiting in the background. It also switches the microphone to
    /// another sample rate, at which other apps such as Voice Memos end their recording, so it is left out while one is under way.
    func start(rate: Double, isPlain: Bool = false, onSamples: @escaping OnSamples) async throws {
        stop()
        let mine = turn.withLock { $0 += 1; return $0 }
        let isShared = !isPlain && OtherApps.areRecording
        if isPlain || isShared, rate == PlainMicrophone.rate {
            let listener = try await PlainMicrophone.shared.add(onSamples)
            if turn.withLock({ $0 }) == mine { plainListener.withLock { $0 = listener } } else { PlainMicrophone.shared.remove(listener) }
            return
        }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                guard turn.withLock({ $0 }) == mine else { return done.resume() }
                do {
                    source = try CleanSource(rate: rate, queue: queue, onClean: { [clean] value in clean.withLock { $0 = value } }, onSamples: onSamples)
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
        }
    }

    func stop() {
        turn.withLock { $0 += 1 }
        clean.withLock { $0 = false }
        if let listener = plainListener.withLock({ old in defer { old = nil }; return old }) { PlainMicrophone.shared.remove(listener) }
        queue.async { [self] in
            source?.stopWhenOthersAreDone()
            source = nil
        }
    }

    struct Device: Sendable, Equatable { var id: String; var name: String }

    /// The microphone macOS uses at the moment, such as the one in the headphones just plugged in.
    static var device: Device { AVCaptureDevice.default(for: .audio).map { Device(id: $0.uniqueID, name: $0.localizedName) } ?? Device(id: "none", name: "No microphone") }

    static func loudness(_ level: Float) -> Float { min(1, max(0, (20 * log10(max(level, 1e-6)) + 52) / 40)) }
}

/// Whether another app is recording at the moment.
private enum OtherApps {
    /// Parts of macOS that listen for "Hey Siri". While anything is played, and for a second after, they use the microphone openly, to take
    /// the sound of the speakers out. They aren't recordings that could be cut off, and counting them means no echo cancellation just when it is needed.
    private static let listeners: Set<String> = ["corespeechd", "corespeechd_system", "historicalaudiod"]

    private static func name(_ process: pid_t) -> String {
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(process, &path, UInt32(path.count)) > 0 else { return "" }
        return URL(filePath: String(decoding: path.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)).lastPathComponent
    }

    static var areRecording: Bool {
        let system = AudioObjectID(kAudioObjectSystemObject), own = ProcessInfo.processInfo.processIdentifier
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var apps = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &apps) == noErr else { return false }
        return apps.contains { app in
            guard number(kAudioProcessPropertyIsRunningInput, of: app) == 1, let process = number(kAudioProcessPropertyPID, of: app).map({ Int32(bitPattern: $0) }) else { return false }
            return process != own && !listeners.contains(name(process))
        }
    }

    private static func number(_ property: AudioObjectPropertySelector, of app: AudioObjectID) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: property, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(app, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}

/// With Apple's echo cancellation, so a video playing on this Mac isn't taken for the user. Used only on the microphone's queue.
private final class CleanSource: @unchecked Sendable {
    private let rate: Double
    private let queue: DispatchQueue
    private let onSamples: Microphone.OnSamples
    private var engine: AVAudioEngine?
    private var observer: (any NSObjectProtocol)?
    private let onClean: @Sendable (Bool) -> Void
    private var usesVoiceProcessing = true
    private var isStopped = false
    private let isMuted = OSAllocatedUnfairLock(initialState: false)
    /// How often it was opened again lately, so a device that never settles can't keep it busy.
    private var reopenings: [ContinuousClock.Instant] = []

    init(rate: Double, queue: DispatchQueue, onClean: @escaping @Sendable (Bool) -> Void, onSamples: @escaping Microphone.OnSamples) throws {
        self.rate = rate
        self.onClean = onClean
        self.queue = queue
        self.onSamples = onSamples
        do { try open() }
        catch {
            // Some audio devices refuse echo cancellation.
            usesVoiceProcessing = false
            try open()
        }
    }

    /// Closing it switches the microphone back to its usual rate, which would end a recording another app has begun since. Until that is over
    /// it stays open, and what it hears is thrown away.
    func stopWhenOthersAreDone() {
        isStopped = true
        isMuted.withLock { $0 = true }
        guard usesVoiceProcessing, engine?.isRunning == true, OtherApps.areRecording else { return close() }
        queue.asyncAfter(deadline: .now() + 2) { self.stopWhenOthersAreDone() }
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
        let heardSomething = OSAllocatedUnfairLock(initialState: false), onSamples = onSamples, isMuted = isMuted
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate * 0.02), format: nil) { @Sendable buffer, _ in
            // Echo cancellation can report several channels. The first holds the cleaned voice.
            guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0, !isMuted.withLock({ $0 }) else { return }
            var level: Float = 0
            vDSP_rmsqv(channel, vDSP_Stride(buffer.stride), &level, vDSP_Length(buffer.frameLength))
            if level > 0 { heardSomething.withLock { $0 = true } }
            onSamples(converter.convert(channel, count: Int(buffer.frameLength), stride: buffer.stride), Microphone.loudness(level))
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
        if !isStopped { onClean(usesVoiceProcessing) }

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

/// One microphone for everything short or in the background, so holding the talk key while Spaceleap waits for its phrase doesn't
/// close one and open another.
private final class PlainMicrophone: @unchecked Sendable {
    static let shared = PlainMicrophone()
    static let rate = 16_000.0

    private let queue = DispatchQueue(label: "app.spaceleap.microphone.plain", qos: .userInitiated)
    private var source: QuietSource?
    private var listeners: [Int: Microphone.OnSamples] = [:]
    private var last = 0
    private var closing: DispatchWorkItem?
    /// The moment before somebody joined, since people start to speak as they press the key.
    private var recent: [Int16] = []
    private var watching: (any NSObjectProtocol)?

    func add(_ listener: @escaping Microphone.OnSamples) async throws -> Int {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Int, any Error>) in
            queue.async { [self] in
                closing?.cancel()
                closing = nil
                do {
                    if source?.device != Self.device?.uniqueID { try open() }
                    last += 1
                    if !recent.isEmpty { listener(recent, 0) }
                    listeners[last] = listener
                    done.resume(returning: last)
                } catch { done.resume(throwing: error) }
            }
        }
    }

    func remove(_ listener: Int) {
        queue.async { [self] in
            listeners[listener] = nil
            guard listeners.isEmpty, source != nil else { return }
            // Long enough for whoever listens next to take over.
            let close = DispatchWorkItem { [weak self] in self?.close() }
            closing = close
            queue.asyncAfter(deadline: .now() + 0.8, execute: close)
        }
    }

    private func open() throws {
        close()
        guard let device = Self.device else { throw CommandError("No microphone is available.") }
        source = try QuietSource(device: device, rate: Self.rate, queue: queue) { [weak self] samples, level in
            guard let self else { return }
            recent += samples
            let keep = Int(Self.rate * 0.3)
            if recent.count > keep { recent.removeFirst(recent.count - keep) }
            for listener in listeners.values { listener(samples, level) }
        }
        watching = NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil) { [weak self] note in
            let gone = (note.object as? AVCaptureDevice)?.uniqueID
            self?.queue.async { if let self, self.source?.device == gone { try? self.open() } }
        }
    }

    private func close() {
        if let watching { NotificationCenter.default.removeObserver(watching) }
        watching = nil
        source?.stop()
        source = nil
        recent = []
    }

    /// The microphone macOS uses, unless it is in Bluetooth headphones. Opening that one turns music into the sound of a phone call.
    private static var device: AVCaptureDevice? {
        let usual = AVCaptureDevice.default(for: .audio), kinds = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].map { Int32(bitPattern: $0) }
        guard let usual, kinds.contains(usual.transportType) else { return usual }
        // A Mac mini has none of its own.
        return AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
            .first { $0.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBuiltIn) } ?? usual
    }
}

private final class QuietSource: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let device: String
    private let session = AVCaptureSession()
    private let onSamples: Microphone.OnSamples

    init(device: AVCaptureDevice, rate: Double, queue: DispatchQueue, onSamples: @escaping Microphone.OnSamples) throws {
        self.device = device.uniqueID
        self.onSamples = onSamples
        super.init()
        let input = try AVCaptureDeviceInput(device: device), output = AVCaptureAudioDataOutput()
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        output.setSampleBufferDelegate(self, queue: queue)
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
        let sound = ModelPhrase.sound(samples), level = (sound.reduce(0) { $0 + $1 * $1 } / Float(sound.count)).squareRoot()
        onSamples(samples, Microphone.loudness(level))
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

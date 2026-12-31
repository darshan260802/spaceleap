import AVFoundation
import AssistantCore

/// Plays a reply while the rest of it is still being made. Everything happens on its own queue, because starting an audio device
/// can take a moment.
final class ReplyPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.spaceleap.speech.player", qos: .userInteractive)
    private let engine: AVAudioEngine
    private let player = AVAudioPlayerNode()
    private let pace = AVAudioUnitTimePitch()
    private let format = AVAudioFormat(standardFormatWithSampleRate: SpeechLine.rate, channels: 1)!
    /// Handed to the device but not heard yet, so nothing is lost when the headphones are unplugged.
    private var pending: [(id: Int, sound: AVAudioPCMBuffer)] = []
    private var lastID = 0
    /// Goes up whenever the player is emptied; the device then reports the old sound as finished too.
    private var round = 0
    private var isEnding = false
    /// Silent while the user talks. Nothing is lost, and it goes on with the very next moment of sound.
    private var isPaused = false
    /// Nothing is heard yet, because the microphone is still being opened.
    private var isWaiting = false
    /// The device changed in the meantime, so what it had been given has to be handed over again.
    private var isStale = false
    private var onEnd: (@Sendable () -> Void)?
    private var observer: (any NSObjectProtocol)?
    /// Two frames: enough that a busy moment doesn't leave a gap.
    private static let headStart = Int(SpeechLine.rate * 0.16)

    init(engine: AVAudioEngine = AVAudioEngine()) {
        self.engine = engine
        engine.attach(player)
        engine.attach(pace)
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.queue.asyncAfter(deadline: .now() + 0.1) { self?.deviceChanged() }
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    /// `onEnd` is called once all of it has been heard, and never after `stop`.
    /// With `after`, what is still playing is heard to its end first.
    func begin(speed: Double, after: Bool = false, onEnd: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            if after, self.onEnd != nil { self.onEnd = onEnd; return }
            clear()
            player.volume = 1
            self.onEnd = onEnd
            pace.rate = Float(speed)
            // At its own pace the voice goes through untouched.
            pace.bypass = abs(speed - 1) < 0.01
        }
    }

    func add(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        queue.async { [self] in
            guard onEnd != nil, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            // A little lower than made, so the loudest moments never clip.
            for (index, sample) in samples.enumerated() { buffer.floatChannelData![0][index] = min(max(sample * 0.9, -1), 1) }
            lastID += 1
            pending.append((lastID, buffer))
            if player.isPlaying { schedule(lastID, buffer) } else if !isPaused, !isWaiting, pending.reduce(0, { $0 + Int($1.sound.frameLength) }) >= Self.headStart { play() }
        }
    }

    /// Nothing more is coming.
    func end() {
        queue.async { [self] in
            guard onEnd != nil else { return }
            isEnding = true
            guard !isWaiting else { return }
            if pending.isEmpty { finish() } else if !player.isPlaying, !isPaused { play() }
        }
    }

    func stop() { queue.async { [self] in clear(); (isPaused, isWaiting) = (false, false) } }

    /// Before the first sound. `go` ends it.
    func wait() { queue.async { [self] in if !player.isPlaying { isWaiting = true } } }

    func go() {
        queue.async { [self] in
            guard isWaiting else { return }
            isWaiting = false
            guard onEnd != nil, !isPaused, !player.isPlaying else { return }
            if pending.isEmpty { if isEnding { finish() } }
            else if isEnding || pending.reduce(0, { $0 + Int($1.sound.frameLength) }) >= Self.headStart { play() }
        }
    }

    /// Also before the first sound, which then waits.
    func pause() {
        queue.async { [self] in
            guard !isPaused else { return }
            isPaused = true
            guard player.isPlaying, engine.isRunning else { return }
            fade()
            // The whole chain stops where it is. Stopping only the player would lose what the change of speed still holds.
            engine.pause()
        }
    }

    func resume() {
        queue.async { [self] in
            guard isPaused else { return }
            isPaused = false
            player.volume = 1
            guard onEnd != nil else { return }
            if isStale || (player.isPlaying && (try? engine.start()) == nil) { return replay() }
            if !player.isPlaying, !isWaiting { if !pending.isEmpty { play() } else if isEnding { finish() } }
        }
    }

    /// Cutting a wave off in the middle clicks. The mixer glides to silence within this moment.
    private func fade() {
        player.volume = 0
        usleep(15_000)
    }

    private func clear() {
        round += 1
        pending = []
        isEnding = false
        onEnd = nil
        isStale = false
        guard player.isPlaying else { return engine.stop() }
        if engine.isRunning { fade() }
        player.stop()
        engine.stop()
        player.volume = 1
    }

    private func play() {
        if !engine.isRunning {
            engine.connect(player, to: pace, format: format)
            engine.connect(pace, to: engine.mainMixerNode, format: format)
            engine.prepare()
            // Without a device to play on, the reply is still on screen.
            guard (try? engine.start()) != nil else { return finish() }
        }
        for (id, sound) in pending { schedule(id, sound) }
        player.play()
    }

    private func schedule(_ id: Int, _ sound: AVAudioPCMBuffer) {
        player.scheduleBuffer(sound, completionCallbackType: .dataPlayedBack) { [weak self, round] _ in
            self?.queue.async { self?.heard(id, round) }
        }
    }

    private func heard(_ id: Int, _ of: Int) {
        guard of == round else { return }
        pending.removeAll { $0.id <= id }
        if pending.isEmpty, isEnding { finish() }
    }

    private func finish() {
        let done = onEnd
        clear()
        done?()
    }

    /// Goes on with what hadn't been heard, on the new device.
    private func deviceChanged() {
        guard onEnd != nil, !engine.isRunning, !pending.isEmpty else { return }
        if isPaused { isStale = true } else { replay() }
    }

    private func replay() {
        isStale = false
        guard !pending.isEmpty else { return }
        round += 1
        player.stop()
        play()
    }
}

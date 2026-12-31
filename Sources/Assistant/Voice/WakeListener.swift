import AssistantCore
import AVFoundation
import Observation

/// Waits for the wake phrase while Spaceleap is closed. Everything stays on this Mac and nothing heard is kept.
///
/// The small speech detector runs all the time, which costs next to nothing. Words are only recognised while somebody speaks.
@MainActor final class WakeListener {
    /// The phrase was said, and the rest of the sentence may still be on its way. Whoever answers with true goes on with the open microphone and
    /// hears the sentence from its beginning, so nobody has to wait before saying what they want.
    var onHeard: (Handover) -> Bool = { _ in false }

    private var microphone = Microphone()
    private var trail = SoundTrail()
    private var engine: SpeechEngine?
    private var session = 0
    private(set) var isOn = false

    /// The phrase works for anyone. Half a second is too little to know a voice by, and what follows it is checked.
    func start(phrases: [String], locale: Locale) {
        guard !isOn, !phrases.isEmpty else { return }
        isOn = true
        session += 1
        let id = session
        Task {
            // Never asks here: a permission question out of nowhere would be alarming.
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return end(id) }
            do {
                let engine = SpeechEngine(locale: locale, vocabulary: phrases, dropsStrangers: false) { [weak self] signal in
                    Task { @MainActor in self?.receive(signal, phrases, id) }
                }
                let rate = try await engine.start {}
                guard id == session else { return await engine.stop() }
                self.engine = engine
                let (buffers, feed) = AsyncStream<[Int16]>.makeStream()
                Task { for await samples in buffers { await engine.feed(samples) } }
                let trail = SoundTrail()
                self.trail = trail
                // Both get the same samples, so the engine's count of them says where in the trail something is.
                try await microphone.start(rate: rate, isPlain: true) { samples, level in
                    trail.add(samples, level)
                    feed.yield(samples)
                }
            } catch { end(id) }
        }
    }

    func stop() {
        guard isOn else { return }
        session += 1
        isOn = false
        microphone.stop()
        let old = engine
        engine = nil
        Task { await old?.stop() }
    }

    private func end(_ id: Int) { if id == session { stop() } }

    private func receive(_ signal: SpeechSignal, _ phrases: [String], _ id: Int) {
        guard id == session else { return }
        switch signal {
        case .began, .voice, .close, .other: break
        // Mostly in the middle of the sentence. A short one may only be understood once it is over.
        case .words(let text): if WakePhrase.rest(of: text, after: phrases) != nil { handOver(id) }
        case .turn(let spoken): if WakePhrase.rest(of: spoken.text, after: phrases) != nil || WakePhrase.isAlone(spoken.text, phrases) { handOver(id) }
        case .failed: end(id)
        }
    }

    private func handOver(_ id: Int) {
        guard let engine else { return }
        Task {
            let start = await engine.turnStart
            // Later words of the same sentence get here too.
            guard id == session else { return }
            let open = Handover(microphone: microphone, trail: trail, start: start)
            // From here on the microphone is no longer this one's to close.
            microphone = Microphone()
            stop()
            if !onHeard(open) { open.microphone.stop() }
        }
    }
}

/// Records the wake phrase three times and remembers how the recogniser writes it, so an accent or a made-up name works.
@MainActor @Observable final class WakeRecorder {
    enum State: Equatable {
        case idle
        case listening(heard: [String])
        case failed(String)
    }

    static let needed = 3
    private(set) var state = State.idle
    @ObservationIgnored private let session = VoiceSession()

    func start(locale: Locale, onDone: @escaping (_ phrase: String, _ heard: [String]) -> Void) {
        session.stop()
        state = .listening(heard: [])
        session.onTurn = { [weak self] spoken in
            guard let self, case .listening(var heard) = state else { return }
            let text = spoken.text.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
            guard !text.isEmpty else { return }
            if let problem = WakePhrase.problem(with: text) { return fail(problem) }
            heard.append(text)
            state = .listening(heard: heard)
            guard heard.count == Self.needed else { return }
            session.stop()
            state = .idle
            // The way it was heard most often is the one shown.
            let counts = Dictionary(grouping: heard, by: { $0.lowercased() })
            onDone(counts.max { $0.value.count < $1.value.count }!.value[0], Array(Set(heard)).sorted())
        }
        session.start(.init(locale: locale))
        Task { [weak self] in
            // Starting takes a moment, and only then can it have failed.
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, case .listening = self.state else { return }
                if case .failed(let problem) = self.session.state { return self.fail(problem) }
            }
        }
    }

    func cancel() {
        session.stop()
        state = .idle
    }

    private func fail(_ problem: String) {
        session.stop()
        state = .failed(problem)
    }
}

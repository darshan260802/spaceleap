import AssistantCore
import AVFoundation
import Observation

/// Waits for the wake phrase while Spaceleap is closed. Everything stays on this Mac and nothing heard is kept.
///
/// The small speech detector runs all the time, which costs next to nothing. Words are only recognised while somebody speaks.
@MainActor final class WakeListener {
    /// The phrase was said. The rest of the sentence may still be on its way.
    var onHeard: () -> Void = {}
    /// The sentence is over. Holds what came after the phrase, which may be nothing.
    var onRequest: (SpokenWords) -> Void = { _ in }

    private let microphone = Microphone()
    private var engine: SpeechEngine?
    private var session = 0
    private var hasHeard = false
    private(set) var isOn = false

    func start(phrases: [String], locale: Locale, profile: VoiceProfile?, strictness: SpeakerCheck.Strictness = .balanced) {
        guard !isOn, !phrases.isEmpty else { return }
        isOn = true
        hasHeard = false
        session += 1
        let id = session
        Task {
            // Never asks here: a permission question out of nowhere would be alarming.
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return end(id) }
            do {
                let voice = profile == nil ? nil : try await Task.detached { try VoiceGuard(profile: profile, strictness: strictness, device: { "background" }) }.value
                let engine = SpeechEngine(locale: locale, vocabulary: phrases, voice: voice, dropsStrangers: false, turns: TurnDetector.shared) { [weak self] signal in
                    Task { @MainActor in self?.receive(signal, phrases, id) }
                }
                let rate = try await engine.start {}
                guard id == session else { return await engine.stop() }
                self.engine = engine
                let (buffers, feed) = AsyncStream<[Int16]>.makeStream()
                Task { for await samples in buffers { await engine.feed(samples) } }
                try await microphone.start(rate: rate, isPlain: true) { samples, _ in feed.yield(samples) }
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
        case .began, .other: break
        case .words(let text):
            guard !hasHeard, WakePhrase.rest(of: text, after: phrases) != nil else { return }
            hasHeard = true
            onHeard()
        case .turn(var spoken):
            let rest = WakePhrase.rest(of: spoken.text, after: phrases)
            guard hasHeard || rest != nil else { return }
            hasHeard = false
            // Half a second is too little to know a voice by, so the phrase works for anyone. What follows it doesn't.
            spoken.text = spoken.verdict == .stranger ? "" : rest ?? ""
            if spoken.verdict == .stranger { spoken.verdict = .user }
            spoken.whole = nil
            onRequest(spoken)
        case .failed: end(id)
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

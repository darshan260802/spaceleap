import AssistantCore
import AVFoundation
import Foundation
import Observation

/// What is remembered about the user's voice: numbers only, never a recording.
struct VoiceProfile: Codable, Sendable {
    var print: [Float]
    var created: Date

    private static let name = "voice-profile"
    static func load() -> VoiceProfile? { Secrets.read(name).flatMap { try? JSONDecoder().decode(VoiceProfile.self, from: $0) } }
    func save() throws { try Secrets.write(try JSONEncoder().encode(self), Self.name) }
    static func forget() throws { try Secrets.write(nil, name) }
}

/// Tells the user's voice from others.
final class VoiceGuard: Sendable {
    private let model: VoicePrint
    /// What all voices share. Taking it out leaves what is particular to one, which halves the mistakes.
    private let common: [Float]
    private let user: [Float]?
    private let strictness: SpeakerCheck.Strictness

    init(profile: VoiceProfile?, strictness: SpeakerCheck.Strictness = .strict) throws {
        self.strictness = strictness
        guard let folder = Bundle.main.url(forResource: "Voice", withExtension: nil) else { throw CommandError("The voice model is missing.") }
        model = try VoicePrint(model: folder.appending(path: "CamPlusPlus.mlmodelc"))
        common = try Data(contentsOf: folder.appending(path: "CommonVoice.f32")).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard common.count == 192 else { throw CommandError("The voice model is damaged.") }
        user = profile?.print
    }

    func describe(_ samples: [Float]) -> [Float]? {
        model.describe(samples).map { VoicePrint.unit(zip($0, common).map { $0 - $1 }) }
    }

    func judge(_ samples: [Float]) -> SpeakerCheck.Verdict {
        guard let user else { return .sure }
        guard let heard = describe(samples) else { return .unclear }
        return SpeakerCheck.judge(likeness: Double(VoicePrint.likeness(user, heard)), seconds: Double(samples.count) / VoicePrint.rate, strictness: strictness)
    }
}

/// Learns a voice from three sentences read aloud.
@MainActor @Observable final class VoiceLearner {
    enum State: Equatable {
        case idle
        /// `again` is set when the sentence ended before enough was heard.
        case reading(Int, progress: Double, again: Bool)
        case working
        case done
        case failed(String)
    }

    static let sentences = [
        "Open my calendar and tell me what's happening this afternoon.",
        "Search for a quiet place to work, then play the third song on the list.",
        "Reply that I'll be there at half past five, and move the meeting to Friday.",
    ]
    private static let needed = 3.0

    private(set) var state = State.idle
    @ObservationIgnored private let microphone = Microphone()
    @ObservationIgnored private var gate = VoiceGate()
    @ObservationIgnored private var takes: [[Float]] = []
    @ObservationIgnored private var session = 0

    func start(onDone: @escaping @MainActor @Sendable (VoiceProfile) -> Void) {
        session += 1
        let id = session
        takes = [[]]
        gate = VoiceGate()
        state = .reading(0, progress: 0, again: false)
        Task {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { return fail("Allow the microphone in System Settings > Privacy & Security.") }
            guard id == session else { return }
            do {
                try await microphone.start(rate: VoicePrint.rate) { [weak self] samples, _ in Task { @MainActor in self?.hear(samples, id, onDone) } }
            } catch { fail((error as? CommandError)?.description ?? error.localizedDescription) }
        }
    }

    func cancel() {
        session += 1
        microphone.stop()
        takes = []
        state = .idle
    }

    private func fail(_ message: String) {
        cancel()
        state = .failed(message)
    }

    private func hear(_ samples: [Int16], _ id: Int, _ onDone: @escaping @MainActor @Sendable (VoiceProfile) -> Void) {
        guard id == session, case .reading(let step, _, let again) = state, !samples.isEmpty else { return }
        let sound = samples.map { Float($0) / 32768 }
        let level = Double(sqrt(sound.reduce(0) { $0 + $1 * $1 } / Float(sound.count)))
        let event = gate.hear(level: level, seconds: Double(samples.count) / VoicePrint.rate)
        if gate.isOpen, level > gate.quietLevel { takes[step] += sound }
        let progress = min(1, Double(takes[step].count) / VoicePrint.rate / Self.needed)
        // Move on only at a pause, so nobody is cut off mid-sentence.
        guard progress >= 1, event == .ended else {
            state = .reading(step, progress: progress, again: event == .ended || (again && event != .began))
            return
        }
        if step + 1 < Self.sentences.count {
            takes.append([])
            state = .reading(step + 1, progress: 0, again: false)
        } else { learn(id, onDone) }
    }

    private func learn(_ id: Int, _ onDone: @escaping @MainActor @Sendable (VoiceProfile) -> Void) {
        microphone.stop()
        state = .working
        let takes = takes
        self.takes = []
        Task {
            let result = await Task.detached { () -> Result<VoiceProfile, CommandError> in
                guard let voice = try? VoiceGuard(profile: nil) else { return .failure(CommandError("The voice model couldn't be opened.")) }
                let prints = takes.compactMap { voice.describe($0) }
                guard prints.count == takes.count else { return .failure(CommandError("I couldn't hear enough. Please try again.")) }
                // If the three don't sound like one person, there was noise or someone else speaking.
                for (index, one) in prints.enumerated() {
                    for other in prints[(index + 1)...] where VoicePrint.likeness(one, other) < 0.42 {
                        return .failure(CommandError("That didn't sound the same each time. Please try again somewhere quieter."))
                    }
                }
                return .success(VoiceProfile(print: VoicePrint.unit((0..<192).map { place in prints.reduce(0) { $0 + $1[place] } }), created: .now))
            }.value
            guard id == session else { return }
            switch result {
            case .success(let profile):
                do {
                    try profile.save()
                    state = .done
                    onDone(profile)
                } catch { state = .failed(error.localizedDescription) }
            case .failure(let error): state = .failed(error.description)
            }
        }
    }
}

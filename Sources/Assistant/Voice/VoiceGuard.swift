import AssistantCore
import AVFoundation
import Foundation
import Observation

/// What is remembered about the user's voice: numbers only, never a recording. One sample for each microphone it was learned on,
/// because the same voice sounds different through a headset and through the Mac.
struct VoiceProfile: Codable, Sendable, Equatable {
    struct Sample: Codable, Sendable, Equatable, Identifiable {
        /// Empty for one learned before samples belonged to a microphone.
        var device: String
        var name: String
        var print: [Float]
        /// How alike the user's own sentences were. Nil in the old kind.
        var own: Double?
        var created: Date
        var id: String { device }
    }

    var samples: [Sample]

    init(samples: [Sample]) { self.samples = samples }

    private enum Keys: String, CodingKey { case samples, print, created }

    init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: Keys.self)
        if let found = try saved.decodeIfPresent([Sample].self, forKey: .samples) { samples = found; return }
        samples = [Sample(device: "", name: "Earlier recording", print: try saved.decode([Float].self, forKey: .print), own: nil, created: try saved.decode(Date.self, forKey: .created))]
    }

    func encode(to encoder: any Encoder) throws {
        var saved = encoder.container(keyedBy: Keys.self)
        try saved.encode(samples, forKey: .samples)
    }

    func sample(for device: String) -> Sample? { samples.first { $0.device == device && $0.own != nil } }

    /// A new sample takes the place of the one from the same microphone.
    func adding(_ sample: Sample) -> VoiceProfile { VoiceProfile(samples: samples.filter { $0.device != sample.device } + [sample]) }

    private static let name = "voice-profile"
    static func load() -> VoiceProfile? { Secrets.read(name).flatMap { try? JSONDecoder().decode(VoiceProfile.self, from: $0) }.flatMap { $0.samples.isEmpty ? nil : $0 } }
    func save() throws { try Secrets.write(try JSONEncoder().encode(self), Self.name) }
    static func forget() throws { try Secrets.write(nil, name) }
}

/// Tells the user's voice from others.
final class VoiceGuard: Sendable {
    private let model: VoicePrint
    /// What all voices share. Taking it out leaves what is particular to one, which halves the mistakes.
    private let common: [Float]
    private let profile: VoiceProfile?
    private let strictness: SpeakerCheck.Strictness
    /// The microphone in use right now. Asked each time, since headphones come and go in the middle of a sentence.
    private let device: @Sendable () -> String

    init(profile: VoiceProfile?, strictness: SpeakerCheck.Strictness = .strict, device: @escaping @Sendable () -> String = { Microphone.isShared ? "background" : Microphone.device.id }) throws {
        self.strictness = strictness
        self.device = device
        guard let folder = Bundle.main.url(forResource: "Voice", withExtension: nil) else { throw CommandError("The voice model is missing.") }
        model = try VoicePrint(model: folder.appending(path: "CamPlusPlus.mlmodelc"))
        common = try Data(contentsOf: folder.appending(path: "CommonVoice.f32")).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard common.count == 192 else { throw CommandError("The voice model is damaged.") }
        self.profile = profile
    }

    func describe(_ samples: [Float]) -> [Float]? {
        model.describe(samples).map { VoicePrint.unit(zip($0, common).map { $0 - $1 }) }
    }

    /// How alike a voice is, and the least that counts as the user on the microphone in use. Nil without a learned voice or enough sound.
    func compare(_ samples: [Float]) -> (likeness: Double, limit: Double)? {
        guard let profile, !profile.samples.isEmpty, let heard = describe(samples) else { return nil }
        let seconds = Double(samples.count) / VoicePrint.rate, known = profile.sample(for: device())
        let likeness = (known.map { [$0] } ?? profile.samples).map { Double(VoicePrint.likeness($0.print, heard)) }.max()!
        return (likeness, SpeakerCheck.least(for: seconds, own: known?.own, strictness: strictness))
    }

    /// The same for a word that is over before the model has enough to listen to. It hears the word again, as it does with everything short.
    func compareShort(_ samples: [Float]) -> (likeness: Double, limit: Double)? {
        let least = Int(0.425 * VoicePrint.rate)
        guard !samples.isEmpty, samples.count < least else { return compare(samples) }
        return compare(Array((0..<(least / samples.count + 1)).map { _ in samples }.joined().prefix(least)))
    }

    struct Sorted: Sendable {
        var verdict: SpeakerCheck.Verdict
        /// Close to the user's voice, but not close enough to act on.
        var isDoubtful = false
        /// The parts of the recording to keep. Nil for all of it.
        var kept: [Range<Int>]?
    }

    /// Whose words a phrase holds. `spoken` are the places of the spoken frames in `recording`.
    func sort(_ recording: [Float], spoken: [Int], frame: Int, endsWithOther: Bool = false) -> Sorted {
        func sound(_ places: ArraySlice<Int>) -> [Float] { places.flatMap { recording[$0..<min($0 + frame, recording.count)] } }
        // The model listens to five seconds at most.
        let whole = sound(spoken.prefix(Int(5 * VoicePrint.rate) / frame)), verdict = judge(whole)
        func alone() -> Sorted {
            guard verdict == .stranger, let (likeness, limit) = compare(whole) else { return Sorted(verdict: verdict) }
            return Sorted(verdict: .stranger, isDoubtful: VoicePieces.owner(likeness: likeness, limit: limit) == .doubtful)
        }
        guard Double(spoken.count * frame) >= VoicePieces.least * VoicePrint.rate else { return alone() }
        let pieces = VoicePieces(spoken: spoken, frame: frame, rate: VoicePrint.rate)
        let found = pieces.windows.map { compare(sound(spoken[$0])) }
        guard let limit = found.compactMap({ $0?.limit }).first else { return Sorted(verdict: verdict) }
        guard let kept = pieces.kept(found.map { $0?.likeness ?? 0 }, limit: limit, endsWithOther: endsWithOther) else { return Sorted(verdict: verdict == .stranger ? .user : verdict) }
        return kept.isEmpty ? alone() : Sorted(verdict: .user, kept: kept)
    }

    func judge(_ samples: [Float]) -> SpeakerCheck.Verdict {
        guard let profile, !profile.samples.isEmpty else { return .sure }
        guard let heard = describe(samples) else { return .unclear }
        let seconds = Double(samples.count) / VoicePrint.rate
        func likeness(_ sample: VoiceProfile.Sample) -> Double { Double(VoicePrint.likeness(sample.print, heard)) }
        if let known = profile.sample(for: device()), let own = known.own {
            return SpeakerCheck.judge(likeness: likeness(known), seconds: seconds, own: own, strictness: strictness)
        }
        // A microphone it hasn't been taught on. The closest of the others has to do.
        return SpeakerCheck.judge(likeness: profile.samples.map(likeness).max()!, seconds: seconds, strictness: strictness)
    }

    /// Learns from the sentences read aloud. Nil when too little was said.
    func learn(_ takes: [[Float]]) -> (print: [Float], own: Double, leastAlike: Float)? {
        let prints = takes.compactMap(describe)
        guard prints.count == takes.count, prints.count >= 2 else { return nil }
        func sum(_ some: [[Float]]) -> [Float] { VoicePrint.unit((0..<192).map { place in some.reduce(0) { $0 + $1[place] } }) }
        // Each sentence, two seconds at a time, against the other sentences. That is what listening will be like.
        var alike: [Double] = []
        let span = Int(2 * VoicePrint.rate), step = Int(0.75 * VoicePrint.rate)
        for (index, take) in takes.enumerated() {
            let others = sum(prints.enumerated().filter { $0.offset != index }.map(\.element))
            for start in stride(from: 0, through: max(0, take.count - span), by: step) {
                if let part = describe(Array(take[start..<min(take.count, start + span)])) { alike.append(Double(VoicePrint.likeness(part, others))) }
            }
        }
        var least: Float = 1
        for (index, one) in prints.enumerated() { for other in prints[(index + 1)...] { least = min(least, VoicePrint.likeness(one, other)) } }
        guard !alike.isEmpty else { return nil }
        return (sum(prints), alike.reduce(0, +) / Double(alike.count), least)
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
    @ObservationIgnored private var device = Microphone.Device(id: "", name: "")

    func start(onDone: @escaping @MainActor @Sendable (VoiceProfile) -> Void) {
        session += 1
        let id = session
        takes = [[]]
        device = Microphone.device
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
        let device = Microphone.device
        microphone.stop()
        guard device == self.device else { return fail("The microphone changed on the way. Please start again.") }
        state = .working
        let takes = takes
        self.takes = []
        Task {
            let result = await Task.detached { () -> Result<VoiceProfile, CommandError> in
                guard let voice = try? VoiceGuard(profile: nil) else { return .failure(CommandError("The voice model couldn't be opened.")) }
                guard let learned = voice.learn(takes) else { return .failure(CommandError("I couldn't hear enough. Please try again.")) }
                // If the three don't sound like one person, there was noise or someone else speaking.
                guard learned.leastAlike >= 0.42 else { return .failure(CommandError("That didn't sound the same each time. Please try again somewhere quieter.")) }
                let sample = VoiceProfile.Sample(device: device.id, name: device.name, print: learned.print, own: learned.own, created: .now)
                return .success((VoiceProfile.load() ?? VoiceProfile(samples: [])).adding(sample))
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

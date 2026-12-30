import Accelerate
import Foundation

/// How a sentence should sound. It follows from its marks, as it does for the English voices: "!" is good news, and what comes after "..." is not.
public enum Mood: Sendable, Equatable {
    case plain, happy, sad

    /// For voices that learned from people who read aloud, and sound the same with good and bad news: how many semitones higher to speak, and how much
    /// longer to take. What the lift takes from the length is in it.
    public var lift: Float { switch self { case .plain: 0; case .happy: 2; case .sad: -0.8 } }
    public var length: Float { (self == .happy ? 0.97 : self == .sad ? 1.06 : 1) * pow(2, lift / 12) }
}

/// A sentence, how it should sound, and the rest that follows it.
public struct SpokenSentence: Sendable, Equatable {
    public var text: String, mood: Mood
    /// Seconds.
    public var pause: Double

    public static func all(in text: String) -> [SpokenSentence] {
        var found: [SpokenSentence] = [], mood = Mood.plain, rest = text[...]
        func add(_ piece: Substring, _ mark: Substring) {
            guard piece.unicodeScalars.contains(where: { $0.properties.isAlphabetic || $0.properties.numericType != nil }) else { return }
            let trails = mark.contains("…") || mark.hasPrefix(".."), asks = mark.contains { "?？؟".contains($0) }, calls = mark.contains { "!！".contains($0) }
            // "Oh no... that show just sold out. Shall I look for another?" is sorry up to the question.
            mood = trails ? .sad : calls ? .happy : asks || mood == .happy ? .plain : mood
            found.append(SpokenSentence(text: (piece + mark).trimmingCharacters(in: .whitespaces), mood: mood, pause: trails ? 0.48 : asks ? 0.38 : 0.34))
        }
        // A full stop inside "3.5" or a file's name isn't an end, and neither is the one after "Dr".
        while let end = rest.range(of: #"(?<!ડૉ|डॉ|ડો|डो)(?:[.!?…]+(?=[\s"'”’»)]|$)|[।॥。！？؟۔]+)"#, options: .regularExpression) {
            add(rest[..<end.lowerBound], rest[end])
            rest = rest[end.upperBound...]
        }
        add(rest, "")
        return found
    }

    /// Neighbours of one mood in one piece, for a voice that finds its own rhythm across them.
    public static func pieces(in text: String) -> [SpokenSentence] {
        all(in: text).reduce(into: []) { found, next in
            guard let last = found.last, last.mood == next.mood else { return found.append(next) }
            found[found.count - 1] = SpokenSentence(text: last.text + " " + next.text, mood: last.mood, pause: next.pause)
        }
    }
}

/// Gives a voice that speaks evenly the melody of a lively one. Where the pitch goes up the sound is played a little faster, and where it goes down a
/// little slower, which moves both further from the middle. Nothing is cut or put together, so it adds no noise of its own.
public enum Delivery {
    /// How far the pitch of the English voices strays from its middle, in semitones.
    static let lively: Float = 4.2
    /// More than this would be heard as an unsteady pace.
    static let most: Float = 0.4
    private static let step = 0.01

    /// `lift` moves the whole voice, in semitones. `from` and `to` are samples a second.
    public static func shaped(_ samples: [Float], from: Double, to: Double = SpeechLine.rate, lift: Float = 0) -> [Float] {
        let melody = melody(of: samples, rate: from), spread = spread(melody)
        let more = spread > 0.3 ? min(max(lively / spread - 1, 0), most) : 0
        guard more > 0 || lift != 0 || from != to else { return samples }
        let curve = smooth(melody), moment = from * step
        var result: [Float] = [], place = 0.0
        result.reserveCapacity(Int(Double(samples.count) * to / from * 1.1))
        while place < Double(samples.count - 1) {
            let index = Int(place), share = Float(place - Double(index)), time = place / moment
            func sample(_ offset: Int) -> Float { samples[min(max(index + offset, 0), samples.count - 1)] }
            let (a, b, c, d) = (sample(-1), sample(0), sample(1), sample(2))
            result.append(b + 0.5 * share * (c - a + share * (2 * a - 5 * b + 4 * c - d + share * (3 * (b - c) + d - a))))
            var bend = lift
            if !curve.isEmpty {
                let left = min(Int(time), curve.count - 1), right = min(left + 1, curve.count - 1)
                bend += min(max((curve[left] + (curve[right] - curve[left]) * Float(time - Double(left))) * more, -2.5), 2.5)
            }
            place += from / to * pow(2, Double(bend) / 12)
        }
        return result
    }

    /// The pitch every hundredth of a second, in semitones from its middle. Nil where there is none, as in "s" or a pause.
    static func melody(of samples: [Float], rate: Double) -> [Float?] {
        let length = Int(rate * 0.04), hop = Int(rate * step), size = 2048
        guard samples.count > length * 2, length <= size, let forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD) else { return [] }
        defer { vDSP_DFT_DestroySetup(forward) }
        let window = (0..<length).map { 0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(length)) }, empty = [Float](repeating: 0, count: size)
        var outReal = empty, outImaginary = empty
        /// How alike a piece is to itself a little later. The transform of its power gives all distances at once.
        func alike(_ piece: [Float]) -> [Float] {
            vDSP_DFT_Execute(forward, piece + empty[piece.count...], empty, &outReal, &outImaginary)
            let power = zip(outReal, outImaginary).map { $0 * $0 + $1 * $1 }
            vDSP_DFT_Execute(forward, power, empty, &outReal, &outImaginary)
            return Array(outReal[..<length])
        }
        let own = alike(window), first = Int(rate / 450), last = min(Int(rate / 70), length * 3 / 4)
        var pitches: [Float?] = [], powers: [Float] = []
        for start in stride(from: 0, to: samples.count - length, by: hop) {
            let piece = Array(samples[start..<(start + length)]), mean = vDSP.mean(piece)
            powers.append(vDSP.rootMeanSquare(piece))
            let found = alike(zip(piece, window).map { ($0 - mean) * $1 })
            guard found[0] > 1e-6 else { pitches.append(nil); continue }
            let values = (first..<last).map { found[$0] / found[0] / (own[$0] / own[0] + 0.001) }, top = values.max() ?? 0
            // The first peak that is nearly the highest: twice the distance fits just as well, and would be an octave too low.
            let peak = values.indices.dropFirst().dropLast().first { values[$0] >= top * 0.9 && values[$0] >= values[$0 - 1] && values[$0] >= values[$0 + 1] }
            pitches.append(top > 0.55 ? peak.map { Float(rate) / Float($0 + first) } : nil)
        }
        let loudest = powers.max() ?? 0
        for index in pitches.indices where powers[index] < loudest * 0.06 { pitches[index] = nil }
        let sorted = pitches.compactMap { $0 }.sorted()
        guard sorted.count > 10 else { return [] }
        return pitches.map { $0.map { 12 * log2($0 / sorted[sorted.count / 2]) }.flatMap { abs($0) < 10 ? $0 : nil } }
    }

    static func spread(_ melody: [Float?]) -> Float {
        let known = melody.compactMap { $0 }
        guard !known.isEmpty else { return 0 }
        let mean = vDSP.mean(known)
        return sqrt(known.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(known.count))
    }

    /// A line without gaps or jumps: straight across what has no pitch, and evened out over about a syllable.
    private static func smooth(_ melody: [Float?]) -> [Float] {
        let known = melody.indices.filter { melody[$0] != nil }
        guard let first = known.first, let last = known.last else { return [] }
        var line = melody.map { $0 ?? 0 }
        for index in 0..<first { line[index] = line[first] }
        for index in last..<line.count { line[index] = line[last] }
        for (left, right) in zip(known, known.dropFirst()) where right - left > 1 {
            for index in left..<right { line[index] = line[left] + (line[right] - line[left]) * Float(index - left) / Float(right - left) }
        }
        for _ in 0..<2 { line = line.indices.map { vDSP.mean(line[max(0, $0 - 3)...min(line.count - 1, $0 + 3)]) } }
        return line
    }

    /// Without the quiet at both ends, so that the pauses between sentences can be set.
    public static func trimmed(_ samples: [Float]) -> [Float] {
        let quiet = (samples.map(abs).max() ?? 0) * 0.012
        guard let first = samples.firstIndex(where: { abs($0) > quiet }), let last = samples.lastIndex(where: { abs($0) > quiet }) else { return [] }
        // Enough for soft beginnings and for a last consonant to fade.
        return Array(samples[max(0, first - 480)..<min(samples.count, last + 1_200)])
    }
}

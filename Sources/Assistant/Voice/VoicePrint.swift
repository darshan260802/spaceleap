import Accelerate
import CoreML
import Foundation

/// Turns a few seconds of speech into 192 numbers that describe who is speaking, not what was said.
///
/// The model is CAM++ from 3D-Speaker (Apache 2.0). It runs on this Mac and nothing is sent anywhere.
final class VoicePrint: @unchecked Sendable {
    static let rate = 16_000.0
    private let model: MLModel
    private let features = MelFeatures()

    /// The model listens to exactly five seconds, in steps of 10 ms.
    private static let span = 500

    init(model url: URL) throws {
        let settings = MLModelConfiguration()
        // Preparing it for the Neural Engine took macOS 39 seconds the first time. The CPU loads it in 0.2 and answers in 4 ms.
        settings.computeUnits = .cpuOnly
        model = try MLModel(contentsOf: url, configuration: settings)
    }

    /// Nil when there is too little sound to judge.
    func describe(_ samples: [Float]) -> [Float]? {
        guard let (values, frames) = features.extract(samples), frames >= 40,
              let input = try? MLMultiArray(shape: [1, NSNumber(value: Self.span), 80], dataType: .float16) else { return nil }
        // Shorter speech is repeated to fill the span. Silence there would be taken for part of the voice.
        input.withUnsafeMutableBufferPointer(ofType: Float16.self) { buffer, _ in
            for frame in 0..<Self.span {
                let from = frame % frames * 80
                for bin in 0..<80 { buffer[frame * 80 + bin] = Float16(values[from + bin]) }
            }
        }
        guard let output = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["mel_features": input])),
              let result = output.featureValue(for: "embedding")?.multiArrayValue, result.count == 192 else { return nil }
        return Self.unit((0..<192).map { result[$0].floatValue })
    }

    static func unit(_ values: [Float]) -> [Float] {
        let length = sqrt(vDSP.sumOfSquares(values))
        return length > 0 ? vDSP.divide(values, length) : values
    }

    /// 1 for the same voice, around 0 for unrelated ones.
    static func likeness(_ a: [Float], _ b: [Float]) -> Float { a.count == b.count ? vDSP.dot(a, b) : 0 }
}

/// Log mel energies computed the way Kaldi does, because that is what the model was trained on.
private final class MelFeatures {
    private static let frame = 400, step = 160, size = 512, bins = 80
    private let window: [Float]
    private let filters: [(start: Int, weights: [Float])]
    private let transform = vDSP.DFT(count: 512, direction: .forward, transformType: .complexComplex, ofType: Float.self)!

    init() {
        window = (0..<Self.frame).map { pow(0.5 - 0.5 * cos(2 * .pi * Float($0) / Float(Self.frame - 1)), 0.85) }
        func mel(_ hertz: Float) -> Float { 1127 * log(1 + hertz / 700) }
        let low = mel(20), gap = (mel(8000) - low) / Float(Self.bins + 1), width = Float(VoicePrint.rate) / Float(Self.size)
        filters = (0..<Self.bins).map { bin in
            let left = low + Float(bin) * gap, centre = left + gap, right = centre + gap
            var start: Int?, weights: [Float] = []
            for index in 0..<(Self.size / 2) {
                let here = mel(width * Float(index))
                guard here > left, here < right else { continue }
                if start == nil { start = index }
                weights.append(here <= centre ? (here - left) / gap : (right - here) / gap)
            }
            return (start ?? 0, weights)
        }
    }

    func extract(_ samples: [Float]) -> (values: [Float], frames: Int)? {
        guard samples.count >= Self.frame else { return nil }
        let frames = 1 + (samples.count - Self.frame) / Self.step
        var values = [Float](repeating: 0, count: frames * Self.bins)
        let silent = [Float](repeating: 0, count: Self.size)
        for index in 0..<frames {
            let start = index * Self.step
            var part = Array(samples[start..<(start + Self.frame)])
            part = vDSP.add(-vDSP.mean(part), part)
            for place in stride(from: Self.frame - 1, to: 0, by: -1) { part[place] -= 0.97 * part[place - 1] }
            part[0] -= 0.97 * part[0]
            let ready = vDSP.multiply(part, window) + [Float](repeating: 0, count: Self.size - Self.frame)
            let (real, imaginary) = transform.transform(inputReal: ready, inputImaginary: silent)
            let power: [Float] = vDSP.add(vDSP.square(real), vDSP.square(imaginary))
            for (bin, filter) in filters.enumerated() {
                var sum: Float = 0
                for (offset, weight) in filter.weights.enumerated() { sum += power[filter.start + offset] * weight }
                values[index * Self.bins + bin] = log(max(sum, .ulpOfOne))
            }
        }
        // Removing the average takes out the microphone and the room, leaving the voice.
        for bin in 0..<Self.bins {
            var mean: Float = 0
            for index in 0..<frames { mean += values[index * Self.bins + bin] }
            mean /= Float(frames)
            for index in 0..<frames { values[index * Self.bins + bin] -= mean }
        }
        return (values, frames)
    }
}

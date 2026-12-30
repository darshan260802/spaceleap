import Accelerate
import Foundation

/// The arithmetic between the three parts of an Indian voice: how long each letter lasts, and the way from a spectrum to sound.
public enum IndicSound {
    public static let bands = 100
    static let size = 1024
    static let hop = 256

    /// Gives each letter as many moments as it lasts. `means` holds `bands` rows with a value for each letter; the result has a value for each moment.
    /// The model works on pairs of moments, so there may be one more than `count`.
    public static func stretched(_ means: [Float], logLengths: [Float], scale: Float) -> (means: [Float], mask: [Float], count: Int) {
        let letters = logLengths.count
        var ends: [Float] = [], total: Float = 0
        for length in logLengths { total += exp(length).rounded(.up) * scale; ends.append(total) }
        let count = max(Int(total), 1), width = count + count % 2
        var result = [Float](repeating: 0, count: bands * width), mask = [Float](repeating: 0, count: width), letter = 0
        for moment in 0..<count {
            while letter < letters, ends[letter] <= Float(moment) { letter += 1 }
            guard letter < letters else { break }
            mask[moment] = 1
            for band in 0..<bands { result[band * width + moment] = means[band * letters + letter] }
        }
        return (result, mask, count)
    }

    /// Turns a spectrum into sound. Both parts hold a row for each of the 513 frequencies, with a value for each moment.
    public static func sound(real: [Float], imaginary: [Float]) -> [Float] {
        let rows = size / 2 + 1, moments = real.count / rows
        guard moments > 0, imaginary.count == real.count, let setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .INVERSE) else { return [] }
        defer { vDSP_DFT_DestroySetup(setup) }
        let window = (0..<size).map { 0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(size)) }
        var sum = [Float](repeating: 0, count: size + hop * (moments - 1)), weight = sum
        var inReal = [Float](repeating: 0, count: size), inImaginary = inReal, outReal = inReal, outImaginary = inReal
        for moment in 0..<moments {
            for row in 0..<rows {
                inReal[row] = real[row * moments + moment]
                inImaginary[row] = row == 0 || row == size / 2 ? 0 : imaginary[row * moments + moment]
                // Real sound has a mirrored spectrum.
                if row > 0, row < size / 2 { (inReal[size - row], inImaginary[size - row]) = (inReal[row], -inImaginary[row]) }
            }
            vDSP_DFT_Execute(setup, inReal, inImaginary, &outReal, &outImaginary)
            for index in 0..<size {
                sum[moment * hop + index] += outReal[index] / Float(size) * window[index]
                weight[moment * hop + index] += window[index] * window[index]
            }
        }
        return (size / 2..<max(size / 2, sum.count - size / 2)).map { sum[$0] / max(weight[$0], 1e-9) }
    }

    /// The recordings behind the voices were not equally loud. This brings a sentence to about the level of the English voices, without cutting its peaks.
    public static func levelled(_ samples: [Float]) -> [Float] {
        let peak = samples.reduce(0) { max($0, abs($1)) }
        // The pauses between words don't count.
        let loud = samples.filter { abs($0) > peak * 0.05 }
        guard peak > 0.001, !loud.isEmpty else { return samples }
        let level = sqrt(loud.reduce(0) { $0 + $1 * $1 } / Float(loud.count)), gain = min(0.1 / level, 0.9 / peak)
        return samples.map { $0 * gain }
    }

    /// The same noise each time, so a sentence always sounds the same.
    public static func noise(_ count: Int, scale: Float) -> [Float] {
        var state: UInt64 = 0x5EED
        func next() -> Float {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = (state ^ (state >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return (Float((mixed ^ (mixed >> 31)) >> 40) + 1) / 16_777_217
        }
        return (0..<count).map { _ in sqrt(-2 * log(next())) * cos(2 * .pi * next()) * scale }
    }
}

import Accelerate
import Foundation

/// Turns words into numbers that lie close together when the meaning does, so "book a flight" finds "prefers window seats".
///
/// The model is potion-base-8M (Model2Vec, MIT): one stored row of numbers per piece of a word, averaged over the text. There is no neural
/// network to run, which is why a text takes microseconds. See scripts/meaning for how the two files are made. It knows English only.
public final class Meaning: Sendable {
    static let width = 256
    /// Each row is a scale and then one byte per number.
    private static let stride = 4 + width
    private let table: Data
    private let pieces: [Substring: Int]

    /// Takes a few milliseconds, so not on the main thread. The table stays on the disk, and only the rows in use are brought in.
    public init(folder: URL) throws {
        table = try Data(contentsOf: folder.appending(path: "meaning.bin"), options: .alwaysMapped)
        let words = try String(contentsOf: folder.appending(path: "words.txt"), encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
        guard table.count == words.count * Self.stride else { throw CommandError("The memory model is damaged.") }
        pieces = Dictionary(words.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    /// Of length 1, or empty when no word is known.
    func vector(_ text: String) -> [Float] {
        let rows = rows(in: text)
        guard !rows.isEmpty else { return [] }
        var sum = [Float](repeating: 0, count: Self.width)
        table.withUnsafeBytes { bytes in
            for row in rows {
                let start = row * Self.stride, scale = bytes.loadUnaligned(fromByteOffset: start, as: Float.self)
                for index in 0..<Self.width { sum[index] += Float(bytes.load(fromByteOffset: start + 4 + index, as: Int8.self)) * scale }
            }
        }
        let length = vDSP.sumOfSquares(sum).squareRoot()
        return length > 0 ? vDSP.divide(sum, length) : []
    }

    /// From -1 to 1. Nothing is known about an empty one, so it is like nothing else.
    static func likeness(_ one: [Float], _ other: [Float]) -> Float {
        one.count == other.count && !one.isEmpty ? vDSP.dot(one, other) : 0
    }

    /// Splits as the model was trained: the longest known piece first. A word with an unknown piece is left out.
    private func rows(in text: String) -> [Int] {
        var found: [Int] = []
        for word in text.lowercased().folding(options: .diacriticInsensitive, locale: nil).split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where word.count <= 100 {
            var rest = word, parts: [Int] = []
            while !rest.isEmpty {
                var end = rest.endIndex, row: Int?
                while end > rest.startIndex {
                    row = pieces[parts.isEmpty ? rest[..<end] : Substring("##" + rest[..<end])]
                    if row != nil { break }
                    end = rest.index(before: end)
                }
                guard let row else { parts = []; break }
                parts.append(row)
                rest = rest[end...]
            }
            found += parts
        }
        return found
    }
}

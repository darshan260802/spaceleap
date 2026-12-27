// Turns each request into vectors with every candidate and times them. See run.sh.
import Foundation
import NaturalLanguage

/// Model2Vec static embeddings: split words into known pieces, average their stored vectors, normalise.
struct StaticEmbedding {
    static let width = 256
    let vocabulary: [String: Int]
    let table: Data
    let start: Int

    init(folder: URL) throws {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "tokenizer.json"))) as! [String: Any]
        vocabulary = (json["model"] as! [String: Any])["vocab"] as! [String: Int]
        table = try Data(contentsOf: folder.appending(path: "model.safetensors"), options: .alwaysMapped)
        start = 8 + Int(table.prefix(8).enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) })
    }

    func pieces(_ text: String) -> [Int] {
        var words: [String] = [], word = ""
        for character in text.lowercased().folding(options: .diacriticInsensitive, locale: nil) {
            if character.isLetter || character.isNumber { word.append(character); continue }
            if !word.isEmpty { words.append(word); word = "" }
            if !character.isWhitespace { words.append(String(character)) }
        }
        if !word.isEmpty { words.append(word) }
        return words.flatMap { word -> [Int] in
            var found: [Int] = [], rest = Substring(word), isFirst = true
            while !rest.isEmpty {
                var end = rest.endIndex, id: Int?
                while end > rest.startIndex {
                    id = vocabulary[(isFirst ? "" : "##") + rest[..<end]]
                    if id != nil { break }
                    end = rest.index(before: end)
                }
                guard let id else { return [] }
                found.append(id)
                rest = rest[end...]
                isFirst = false
            }
            return found
        }
    }

    func vector(_ text: String) -> [Float] {
        var sum = [Float](repeating: 0, count: Self.width)
        table.withUnsafeBytes { bytes in
            for id in pieces(text) {
                for i in 0..<Self.width { sum[i] += bytes.loadUnaligned(fromByteOffset: start + (id * Self.width + i) * 4, as: Float.self) }
            }
        }
        let length = sum.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? sum.map { $0 / length } : sum
    }
}

func memory() -> Double {
    var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return Double(info.phys_footprint) / 1_048_576
}

func milliseconds(_ duration: Duration) -> Double { Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15 }

let arguments = CommandLine.arguments
let texts = try String(contentsOfFile: arguments[2], encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
let normal = texts.map(Instant.normal)
let which = arguments[4]

// One candidate per process, so load time and memory belong to it alone.
let before = memory(), loading = ContinuousClock.now
let embed: (String) -> [Double]
switch which {
case "blink":
    let model = try StaticEmbedding(folder: URL(filePath: arguments[1]))
    embed = { model.vector($0).map(Double.init) }
case "apple":
    let model = NLEmbedding.sentenceEmbedding(for: .english)!
    embed = { model.vector(for: $0) ?? [Double](repeating: 0, count: model.dimension) }
case "contextual":
    let model = NLContextualEmbedding(language: .english)!
    try model.load()
    embed = { text in
        var sum = [Double](repeating: 0, count: model.dimension), count = 0.0
        guard !text.isEmpty, let result = try? model.embeddingResult(for: text, language: .english) else { return sum }
        result.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { vector, _ in
            for i in vector.indices { sum[i] += vector[i] }
            count += 1
            return true
        }
        return sum.map { $0 / max(count, 1) }
    }
default: fatalError("unknown candidate")
}
let first = embed("open a new tab")
let loaded = milliseconds(loading.duration(to: .now))

var times: [Double] = []
let vectors = normal.map { text in
    let start = ContinuousClock.now
    let vector = embed(text)
    times.append(milliseconds(start.duration(to: .now)))
    return vector
}
times.sort()
let after = memory()

let output: [String: Any] = [
    "loadMs": loaded, "p50": times[times.count / 2], "p95": times[times.count * 95 / 100], "memoryMB": after - before, "width": first.count,
    "normal": normal,
    // A plan with a target still has to find that thing on the screen, so only target-free plans count as known.
    "instant": texts.map { text -> String in
        guard let plan = Instant.plan(for: text, app: { _ in nil }), plan.steps.allSatisfy({ $0.target == nil }) else { return "" }
        return plan.steps.map(\.line).joined(separator: ";")
    },
    "vectors": vectors.map { $0.map { ($0 * 1e6).rounded() / 1e6 } },
]
try JSONSerialization.data(withJSONObject: output).write(to: URL(filePath: arguments[3]))

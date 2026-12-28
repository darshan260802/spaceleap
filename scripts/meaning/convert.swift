// Makes Resources/Memory/meaning.bin and words.txt from potion-base-8M: one byte per number instead of four. See make.sh.
import Foundation

let from = URL(filePath: CommandLine.arguments[1]), to = URL(filePath: CommandLine.arguments[2]), width = 256
let raw = try Data(contentsOf: from.appending(path: "model.safetensors"))
let header = Int(raw.prefix(8).enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) })
let entries = try JSONSerialization.jsonObject(with: raw[8..<(8 + header)]) as! [String: Any]
let entry = entries.filter { $0.key != "__metadata__" }.values.map { $0 as! [String: Any] }.first { ($0["shape"] as! [Int]).count == 2 }!
let shape = entry["shape"] as! [Int], start = 8 + header + (entry["data_offsets"] as! [Int])[0]
precondition(shape[1] == width && entry["dtype"] as! String == "F32")

var small = Data(capacity: shape[0] * (4 + width))
raw.withUnsafeBytes { bytes in
    for row in 0..<shape[0] {
        let numbers = (0..<width).map { bytes.loadUnaligned(fromByteOffset: start + (row * width + $0) * 4, as: Float.self) }
        let scale = max(numbers.map(abs).max()! / 127, 1e-12)
        withUnsafeBytes(of: scale) { small.append(contentsOf: $0) }
        small.append(contentsOf: numbers.map { UInt8(bitPattern: Int8(($0 / scale).rounded())) })
    }
}
let tokenizer = try JSONSerialization.jsonObject(with: Data(contentsOf: from.appending(path: "tokenizer.json"))) as! [String: Any]
let words = ((tokenizer["model"] as! [String: Any])["vocab"] as! [String: Int]).sorted { $0.value < $1.value }
precondition(words.count == shape[0] && words.enumerated().allSatisfy { $0.offset == $0.element.value })
try small.write(to: to.appending(path: "meaning.bin"))
try words.map(\.key).joined(separator: "\n").write(to: to.appending(path: "words.txt"), atomically: true, encoding: .utf8)
print("\(words.count) words, \(small.count / 1000) KB")

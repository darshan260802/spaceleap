// Runs the GLiClass Core ML model on the tokens prepared by bigger.py: gliclass <model.mlpackage> <ids.json> <result.json> <time.json>
import CoreML
import Foundation

let paths = CommandLine.arguments
let input = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(filePath: paths[2]))) as! [String: Any]
let all = input["ids"] as! [[Int]], marker = input["marker"] as! Int, options = input["options"] as! Int, length = 128, slots = 25

func footprint() -> Double {
    var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return Double(info.phys_footprint) / 1_048_576
}
func ms(since start: ContinuousClock.Instant) -> Double { let d = start.duration(to: .now).components; return Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15 }

let compiled = try await MLModel.compileModel(at: URL(filePath: paths[1]))
let before = footprint(), loading = ContinuousClock.now
let settings = MLModelConfiguration()
settings.computeUnits = .cpuAndNeuralEngine
let model = try MLModel(contentsOf: compiled, configuration: settings)

func run(_ ids: [Int]) throws -> [Double] {
    let tokens = MLShapedArray<Int32>(scalars: (0..<length).map { $0 < ids.count ? Int32(ids[$0]) : 0 }, shape: [1, length])
    let mask = MLShapedArray<Int32>(scalars: (0..<length).map { $0 < ids.count ? 1 : 0 }, shape: [1, length])
    var places = [Float](repeating: 0, count: slots * length)
    for (row, place) in ids.prefix(length).indices.filter({ ids[$0] == marker }).enumerated() { places[row * length + place] = 1 }
    let features = try MLDictionaryFeatureProvider(dictionary: [
        "input_ids": MLMultiArray(tokens), "attention_mask": MLMultiArray(mask),
        "class_marker_map": MLMultiArray(MLShapedArray<Float>(scalars: places, shape: [1, slots, length])),
    ])
    let logits = try model.prediction(from: features).featureValue(for: "logits")!.multiArrayValue!
    return (0..<options).map { logits[$0].doubleValue }
}

_ = try run(all[0])
let loaded = ms(since: loading)
var times: [Double] = [], logits: [[Double]] = []
for ids in all {
    let start = ContinuousClock.now
    logits.append(try run(ids))
    times.append(ms(since: start))
}
let memory = footprint() - before
times.sort()
let scores = logits.map { row in let top = row.max()!, odds = row.map { exp($0 - top) }, sum = odds.reduce(0, +); return odds.map { $0 / sum } }
try JSONSerialization.data(withJSONObject: ["normal": input["normal"]!, "instant": input["instant"]!, "vectors": logits, "scores": scores]).write(to: URL(filePath: paths[3]))
try JSONSerialization.data(withJSONObject: ["loadMs": loaded, "p50": times[times.count / 2], "p95": times[times.count * 95 / 100], "memoryMB": memory]).write(to: URL(filePath: paths[4]))

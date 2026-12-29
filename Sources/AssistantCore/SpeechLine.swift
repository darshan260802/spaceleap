import Foundation

/// Takes the silence off both ends of a phrase, so that the pauses between phrases are ours. Quiet inside the phrase stays.
struct PhraseEdges: Sendable {
    /// About -48 dB.
    static let quiet: Float = 0.004
    /// 60 ms, for a last consonant to fade.
    static let tail = 1_440
    private static let fade = 120
    private var held: [Float] = []
    private var hasStarted = false

    mutating func add(_ samples: [Float]) -> [Float] {
        held += samples
        guard let last = held.lastIndex(where: { abs($0) > Self.quiet }) else {
            if !hasStarted { held = Array(held.suffix(Self.fade)) }
            return []
        }
        var ready = Array(held[...last])
        held.removeFirst(last + 1)
        if !hasStarted {
            hasStarted = true
            let first = ready.firstIndex { abs($0) > Self.quiet } ?? 0
            ready.removeFirst(max(0, first - Self.fade))
            for index in 0..<min(Self.fade, ready.count) { ready[index] *= Float(index) / Float(Self.fade) }
        }
        return ready
    }

    mutating func end() -> [Float] {
        defer { self = PhraseEdges() }
        guard hasStarted else { return [] }
        var last = Array(held.prefix(Self.tail))
        for index in last.indices { last[index] *= 1 - Float(index + 1) / Float(last.count) }
        return last
    }
}

/// Keeps the phrases of one reply in order. Sound for an earlier, cancelled reply may still arrive and is dropped here.
public struct SpeechLine: Sendable {
    public static let rate = 24_000.0

    private var waiting: [(id: UInt32, phrase: SpokenPhrase)] = []
    private var last: UInt32 = 0
    private var edges = PhraseEdges()
    private var owesPause = true

    public init() {}

    /// Phrases whose sound isn't complete, for another voice to go on with.
    public var unspoken: [SpokenPhrase] { waiting.map(\.phrase) }
    public var isDone: Bool { waiting.isEmpty }

    /// Takes the place of everything before it. Returns each phrase with its number.
    public mutating func begin(_ phrases: [SpokenPhrase]) -> [(id: UInt32, phrase: SpokenPhrase)] {
        cancel()
        waiting = phrases.map { last &+= 1; return (last, $0) }
        return waiting
    }

    /// Returns the last number given out: nothing up to it is wanted any more.
    @discardableResult public mutating func cancel() -> UInt32 {
        waiting = []
        edges = PhraseEdges()
        owesPause = true
        return last
    }

    /// What to play for sound that came in. Empty when it is no longer wanted.
    public mutating func sound(_ samples: [Float], for id: UInt32) -> [Float] {
        guard let now = waiting.first, now.id == id else { return [] }
        let ready = edges.add(samples)
        guard !ready.isEmpty, owesPause else { return ready }
        owesPause = false
        return [Float](repeating: 0, count: Int(now.phrase.pause * Self.rate)) + ready
    }

    public mutating func ended(_ id: UInt32) -> [Float] {
        guard waiting.first?.id == id else { return [] }
        waiting.removeFirst()
        owesPause = true
        return edges.end()
    }
}

/// How the app and its speech helper talk. To the helper: number, voice, text; without a text everything up to that number is
/// dropped. From the helper: number, kind, samples.
public enum SpeechWire {
    public enum Kind: UInt32, Sendable { case ready, sound, ended, failed }
    public struct Order: Sendable, Equatable { public var id: UInt32, voice: String, text: String }
    public struct Answer: Sendable, Equatable {
        public var id: UInt32, kind: Kind, samples: [Float]
        public init(id: UInt32, kind: Kind, samples: [Float] = []) { self.id = id; self.kind = kind; self.samples = samples }
    }

    /// More than any phrase or frame needs. Beyond it, the stream is broken.
    static let most = 1 << 20

    public static func order(_ id: UInt32, voice: String = "", text: String = "") -> Data {
        head(id, UInt32(voice.utf8.count), UInt32(text.utf8.count)) + Data(voice.utf8) + Data(text.utf8)
    }

    public static func answer(_ answer: Answer) -> Data { head(answer.id, answer.kind.rawValue, UInt32(answer.samples.count * 4)) + answer.samples.withUnsafeBytes { Data($0) } }

    private static func head(_ values: UInt32...) -> Data { values.withUnsafeBytes { Data($0) } }

    /// Puts together what a pipe delivers in pieces of any size.
    public struct Reader: Sendable {
        private var data = Data()
        public private(set) var isBroken = false
        public init() {}

        public mutating func orders(_ new: Data) -> [Order] {
            read(new) { a, b, c in b <= SpeechWire.most && c <= SpeechWire.most ? Int(b) + Int(c) : nil } make: { a, b, _, body in
                Order(id: a, voice: String(decoding: body.prefix(Int(b)), as: UTF8.self), text: String(decoding: body.dropFirst(Int(b)), as: UTF8.self))
            }
        }

        public mutating func answers(_ new: Data) -> [Answer] {
            read(new) { _, kind, size in Kind(rawValue: kind) != nil && size <= SpeechWire.most && size % 4 == 0 ? Int(size) : nil } make: { a, b, size, body in
                let samples = [Float](unsafeUninitializedCapacity: Int(size) / 4) { buffer, count in
                    _ = body.copyBytes(to: UnsafeMutableRawBufferPointer(buffer))
                    count = Int(size) / 4
                }
                return Answer(id: a, kind: Kind(rawValue: b)!, samples: samples)
            }
        }

        private mutating func read<T>(_ new: Data, size: (UInt32, UInt32, UInt32) -> Int?, make: (UInt32, UInt32, UInt32, Data) -> T) -> [T] {
            data.append(new)
            var found: [T] = [], start = data.startIndex
            while !isBroken, data.endIndex - start >= 12 {
                let (a, b, c) = data[start..<(start + 12)].withUnsafeBytes { ($0.loadUnaligned(fromByteOffset: 0, as: UInt32.self), $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self), $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)) }
                guard let count = size(a, b, c) else { isBroken = true; break }
                guard data.endIndex - start - 12 >= count else { break }
                found.append(make(a, b, c, data[(start + 12)..<(start + 12 + count)]))
                start += 12 + count
            }
            data = Data(data[start...])
            return found
        }
    }
}

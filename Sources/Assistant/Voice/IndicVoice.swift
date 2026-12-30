import AssistantCore
import COnnx
import Compression
import Foundation

/// A voice for Indian languages, inside the helper.
protocol IndicReader {
    func sentences(_ phrase: String) -> [SpokenSentence]
    /// A sentence from `sentences`, at 24,000 samples a second.
    func sound(_ sentence: SpokenSentence, gender: ReplyVoice.Gender) throws -> [Float]
}

/// Several languages in one model, VITS Rasa 13 by AI4Bharat. Its speakers were recorded happy, sad and in conversation, and it can be told which of them to be.
final class MoodyVoice: IndicReader {
    /// The speakers' numbers. Three languages have only a woman's voice.
    private static let speakers: [String: (female: Int64, male: Int64?)] = ["as": (0, 1), "bn": (2, 3), "kn": (8, 9), "ml": (11, nil), "mr": (12, 13), "pa": (15, 16), "ta": (18, nil), "te": (19, nil)]
    private static let rate = 22_050.0
    private let text: IndicText
    private let letters: [Unicode.Scalar: Int64]
    private let speaker: (female: Int64, male: Int64?)
    private let model: OnnxModel

    /// `shared` is the model when another language has loaded it already.
    init(_ language: String, in folder: URL, shared: OnnxModel?) throws {
        guard let speaker = Self.speakers[language] else { throw CommandError("This voice is missing.") }
        self.speaker = speaker
        letters = IndicText.letters(inLines: try String(contentsOf: folder.appending(path: "tokens.txt"), encoding: .utf8))
        text = IndicText(language: language, words: IndicText.words(in: try IndicVoice.unpacked(Data(contentsOf: folder.appending(path: "words/\(language).tsv.gz")))), known: Set(letters.keys))
        model = try shared ?? OnnxModel(folder.appending(path: "model.onnx"))
    }

    var shared: OnnxModel { model }

    func sentences(_ phrase: String) -> [SpokenSentence] { text.sentences(phrase) }

    func sound(_ sentence: SpokenSentence, gender: ReplyVoice.Gender) throws -> [Float] {
        let ids = sentence.text.unicodeScalars.compactMap { letters[$0] }.reduce(into: [Int64(0)]) { $0 += [$1, 0] }
        let mood: Int64 = switch sentence.mood { case .plain: 4; case .happy: 8; case .sad: 12 }
        let sound = try model.run([.init("x", ids, [1, ids.count]), .init("x_length", [Int64(ids.count)], [1]), .init("noise_scale", [Float(0.667)], []), .init("length_scale", [Float(1)], []),
                                   .init("noise_scale_w", [Float(0.8)], []), .init("sid", [gender == .male ? speaker.male ?? speaker.female : speaker.female], [1]), .init("emotion_id", [mood], [1])], ["y"])[0]
        return Delivery.shaped(IndicSound.levelled(sound), from: Self.rate)
    }
}

/// One Indian language, read by Indic Tiny TTS: letters to a rough spectrum, four steps that refine it, and a vocoder that turns it into
/// sound. All of it runs on the processor, much faster than it is spoken. Used in the speech helper only.
final class IndicVoice: IndicReader {
    private struct Card: Decodable {
        struct Vocabulary: Decodable { var symbols: [String] }
        struct Synthesis: Decodable { var n_timesteps: Int, temperature: Float, style: String, length_scale: [String: Float] }
        struct Numbers: Decodable { var language: Int64, speakers: [String: Int64], styles: [String: Int64] }
        var voices: [String: String], mel_stats: [Float], vocab: Vocabulary, synthesis: Synthesis, ids: Numbers
    }

    private let card: Card
    private let text: IndicText
    private let letters: [Unicode.Scalar: Int64]
    private let encoder: OnnxModel, refiner: OnnxModel, vocoder: OnnxModel

    /// `folder` holds the language's files. The vocoder lies next to it, since all languages share it.
    init(_ language: String, in folder: URL) throws {
        card = try JSONDecoder().decode(Card.self, from: Data(contentsOf: folder.appending(path: "config.json")))
        guard let letters = IndicText.letters(in: card.vocab.symbols) else { throw CommandError("This voice is of a newer kind.") }
        self.letters = letters
        let list = try Self.unpacked(Data(contentsOf: folder.appending(path: "words.tsv.gz")))
        text = IndicText(language: language, words: IndicText.words(in: list), known: Set(letters.keys))
        encoder = try OnnxModel(folder.appending(path: "onnx/text_encoder.onnx"))
        refiner = try OnnxModel(folder.appending(path: "onnx/flow_decoder.onnx"))
        vocoder = try OnnxModel(folder.deletingLastPathComponent().appending(path: "vocoder.onnx"))
        guard card.mel_stats.count == 2, card.synthesis.n_timesteps > 0 else { throw CommandError("This voice is of a newer kind.") }
    }

    func sentences(_ phrase: String) -> [SpokenSentence] { text.sentences(phrase) }

    func sound(_ sentence: SpokenSentence, gender: ReplyVoice.Gender) throws -> [Float] {
        guard let name = card.voices[gender.rawValue], let speaker = card.ids.speakers[name], let style = card.ids.styles[card.synthesis.style] else { throw CommandError("This voice is missing.") }
        // The model was taught with a gap around every letter.
        let ids = sentence.text.unicodeScalars.compactMap { letters[$0] }.reduce(into: [Int64(0)]) { $0 += [$1, 0] }, length = ids.count
        let read = try encoder.run([.init("tokens", ids, [1, length]), .init("token_lengths", [Int64(length)], [1]), .init("language", [card.ids.language], [1]),
                                    .init("speaker", [speaker], [1]), .init("style", [style], [1])], ["mu_x", "logw", "cond"])
        let scale = (card.synthesis.length_scale[name] ?? 1) * sentence.mood.length
        let shape = IndicSound.stretched(read[0], logLengths: read[1], scale: scale), width = shape.mask.count, bands = IndicSound.bands
        var picture = IndicSound.noise(bands * width, scale: card.synthesis.temperature)
        let step = 1 / Float(card.synthesis.n_timesteps)
        for index in 0..<card.synthesis.n_timesteps {
            let change = try refiner.run([.init("x", picture, [1, bands, width]), .init("mask", shape.mask, [1, 1, width]), .init("mu", shape.means, [1, bands, width]),
                                          .init("t", [Float(index) * step], [1]), .init("cond", read[2], [1, read[2].count])], ["v"])[0]
            guard change.count == picture.count else { throw CommandError("The voice gave an odd answer.") }
            for place in picture.indices { picture[place] += step * change[place] }
        }
        var spectrum: [Float] = []
        spectrum.reserveCapacity(bands * shape.count)
        for band in 0..<bands { for moment in 0..<shape.count { spectrum.append(picture[band * width + moment] * card.mel_stats[1] + card.mel_stats[0]) } }
        let parts = try vocoder.run([.init("mel", spectrum, [1, bands, shape.count])], ["real", "imag"])
        return Delivery.shaped(IndicSound.levelled(IndicSound.sound(real: parts[0], imaginary: parts[1])), from: SpeechLine.rate, lift: sentence.mood.lift)
    }

    /// The word list is a gzip file without any of the optional parts but a name.
    static func unpacked(_ data: Data) throws -> String {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B else { throw CommandError("The voice's word list is damaged.") }
        var start = 10
        if bytes[3] & 8 != 0 { start = (bytes[start...].firstIndex(of: 0) ?? bytes.count - 9) + 1 }
        let size = bytes.suffix(4).enumerated().reduce(0) { $0 + Int($1.element) << (8 * $1.offset) }
        guard size < 32 << 20, start < bytes.count - 8 else { throw CommandError("The voice's word list is damaged.") }
        let text = [UInt8](unsafeUninitializedCapacity: size + 1) { buffer, count in
            count = bytes[start..<(bytes.count - 8)].withUnsafeBufferPointer { compression_decode_buffer(buffer.baseAddress!, size + 1, $0.baseAddress!, $0.count, nil, COMPRESSION_ZLIB) }
        }
        guard text.count == size else { throw CommandError("The voice's word list is damaged.") }
        return String(decoding: text, as: UTF8.self)
    }
}

/// A model run by ONNX Runtime, which comes with the app and is loaded when it is first needed.
final class OnnxModel {
    struct Input {
        enum Values { case whole([Int64]), real([Float]) }
        let name: String, values: Values, shape: [Int64]
        init(_ name: String, _ values: [Int64], _ shape: [Int]) { (self.name, self.values, self.shape) = (name, .whole(values), shape.map(Int64.init)) }
        init(_ name: String, _ values: [Float], _ shape: [Int]) { (self.name, self.values, self.shape) = (name, .real(values), shape.map(Int64.init)) }
    }

    private static let isOpen = Bundle.main.privateFrameworksURL.map { onnx_open($0.appending(path: "libonnxruntime.dylib").path) } ?? false
    private let session: UnsafeMutableRawPointer

    init(_ file: URL) throws {
        guard Self.isOpen, let session = onnx_load(file.path, Int32(min(4, ProcessInfo.processInfo.activeProcessorCount))) else { throw CommandError("The voice couldn’t be loaded.") }
        self.session = session
    }

    deinit { onnx_unload(session) }

    func run(_ inputs: [Input], _ names: [String]) throws -> [[Float]] {
        // Everything C is shown has to stay where it is until the run is over.
        var free: [() -> Void] = []
        defer { free.forEach { $0() } }
        func held<T>(_ values: [T]) -> UnsafeMutablePointer<T> {
            let place = UnsafeMutablePointer<T>.allocate(capacity: max(values.count, 1))
            place.initialize(from: values, count: values.count)
            free.append { place.deallocate() }
            return place
        }
        func held(_ text: String) -> UnsafePointer<CChar>? { UnsafePointer(held(Array(text.utf8CString))) }
        let given = inputs.map { input in
            switch input.values {
            case .whole(let values): onnx_input(name: held(input.name), data: held(values), shape: held(input.shape), rank: input.shape.count, is_integer: true)
            case .real(let values): onnx_input(name: held(input.name), data: held(values), shape: held(input.shape), rank: input.shape.count, is_integer: false)
            }
        }
        var results = [onnx_output](repeating: onnx_output(), count: names.count)
        guard onnx_run(session, given, given.count, names.map { held($0) }, &results, names.count) else { throw CommandError("The voice couldn’t read this.") }
        defer { for result in results { Darwin.free(result.data) } }
        return results.map { Array(UnsafeBufferPointer(start: $0.data, count: $0.count)) }
    }
}

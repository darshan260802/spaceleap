import CTranscribe
import Darwin
import Foundation

/// The helper side of `Transcriber`: a second copy of the app that holds the recognition model, so that a fault in the
/// graphics driver or the engine can't close Spaceleap.
///
/// Each question is the number of samples and the style, then the samples. Each answer is its length, then the text.
/// An answer of length -1 means it couldn't be read. The first answer comes when the model is ready.
enum TranscriberProcess {
    static let argument = "--transcribe"

    static func question(_ samples: [Float], clean: Bool) -> Data {
        var data = Data()
        withUnsafeBytes(of: (UInt32(samples.count), UInt32(clean ? 1 : 0))) { data.append(contentsOf: $0) }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    static func answer(from file: Int32) -> String? {
        guard let head = read(4, from: file) else { return nil }
        let length = head.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard length >= 0, let text = read(Int(length), from: file) else { return nil }
        return String(decoding: text, as: UTF8.self)
    }

    static func serve() -> Never {
        signal(SIGPIPE, SIG_IGN)
        guard CommandLine.arguments.count > 2 else { _exit(1) }
        transcribe_log_set({ _, _, _ in }, nil)
        var model: OpaquePointer?, session: OpaquePointer?
        var options = transcribe_model_load_params(), settings = transcribe_session_params()
        transcribe_model_load_params_init(&options)
        transcribe_session_params_init(&settings)
        guard transcribe_model_load_file(CommandLine.arguments[2], &options, &model) == TRANSCRIBE_OK, let model,
              transcribe_session_init(model, &settings, &session) == TRANSCRIBE_OK, let session else {
            reply(nil)
            _exit(1)
        }
        // The first reading prepares the graphics chip, which takes half a second. Better now than on the first word.
        _ = text(of: [Float](repeating: 0, count: 32_000), clean: true, session)
        reply("")
        while let head = read(8, from: STDIN_FILENO) {
            let (count, style) = head.withUnsafeBytes { ($0.loadUnaligned(as: UInt32.self), $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
            guard count <= 16_000 * 60, let sound = read(Int(count) * 4, from: STDIN_FILENO) else { break }
            let samples = sound.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            reply(text(of: samples, clean: style == 1, session))
        }
        transcribe_session_free(session)
        transcribe_model_free(model)
        // The engine's own clean-up on a normal exit can stop with a crash report.
        _exit(0)
    }

    private static func text(of samples: [Float], clean: Bool, _ session: OpaquePointer) -> String? {
        var options = transcribe_run_params()
        transcribe_run_params_init(&options)
        options.timestamps = TRANSCRIBE_TIMESTAMPS_NONE
        options.transcript_style = clean ? TRANSCRIBE_TRANSCRIPT_STYLE_CLEAN : TRANSCRIBE_TRANSCRIPT_STYLE_VERBATIM
        return "en".withCString { language in
            options.language = language
            guard transcribe_run(session, samples, Int32(samples.count), &options) == TRANSCRIBE_OK else { return nil }
            return String(cString: transcribe_full_text(session)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func reply(_ text: String?) {
        let words = Data((text ?? "").utf8)
        var data = withUnsafeBytes(of: text == nil ? Int32(-1) : Int32(words.count)) { Data($0) }
        data.append(words)
        try? FileHandle.standardOutput.write(contentsOf: data)
    }

    private static func read(_ count: Int, from file: Int32) -> Data? {
        var data = Data(count: count), done = 0
        while done < count {
            let got = data.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress! + done, count - done) }
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { return nil }
            done += got
        }
        return data
    }
}

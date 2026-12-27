import CTranscribe
import Darwin
import Foundation

/// The helper side of `Transcriber`: a second copy of the app that holds the recognition model, so that a fault in the
/// graphics driver or the engine can't close Spaceleap.
///
/// Each question is the number of samples and the style, then the samples. Each answer is its length, then the text.
/// An answer of length -1 means it couldn't be read. The first answer comes when the model is ready. The arguments are the model's
/// file, then names to listen for, which some models can use.
enum TranscriberProcess {
    static let argument = "--transcribe"
    /// Asks which of the files that follow are speech models for English. Files from elsewhere may be damaged, so they are never
    /// opened in the app itself.
    static let namesArgument = "--name-models"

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
        let reader = Reader(model: model, session: session, names: Array(CommandLine.arguments.dropFirst(3)))
        _ = reader.text(of: [Float](repeating: 0, count: 32_000), clean: true)
        reply("")
        while let head = read(8, from: STDIN_FILENO) {
            let (count, style) = head.withUnsafeBytes { ($0.loadUnaligned(as: UInt32.self), $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
            guard count <= 16_000 * 60, let sound = read(Int(count) * 4, from: STDIN_FILENO) else { break }
            let samples = sound.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            reply(reader.text(of: samples, clean: style == 1))
        }
        transcribe_session_free(session)
        transcribe_model_free(model)
        // The engine's own clean-up on a normal exit can stop with a crash report.
        _exit(0)
    }

    /// Models differ in what they accept, so each is only asked for what it can do.
    private struct Reader {
        let session: OpaquePointer
        let hasStyles: Bool
        /// Kept for as long as the process runs.
        let language: UnsafePointer<CChar>?
        let names: [UnsafePointer<CChar>?]

        init(model: OpaquePointer, session: OpaquePointer, names: [String]) {
            self.session = session
            hasStyles = transcribe_model_supports(model, TRANSCRIBE_FEATURE_TRANSCRIPT_STYLE)
            language = TranscriberProcess.languages(of: model).contains("en") ? UnsafePointer(strdup("en")) : nil
            self.names = transcribe_model_supports(model, TRANSCRIBE_FEATURE_VOCABULARY) ? names.map { UnsafePointer(strdup($0)) } : []
        }

        func text(of samples: [Float], clean: Bool) -> String? {
            var options = transcribe_run_params()
            transcribe_run_params_init(&options)
            options.timestamps = TRANSCRIBE_TIMESTAMPS_NONE
            options.language = language
            if hasStyles { options.transcript_style = clean ? TRANSCRIBE_TRANSCRIPT_STYLE_CLEAN : TRANSCRIBE_TRANSCRIPT_STYLE_VERBATIM }
            return names.withUnsafeBufferPointer { list in
                if !list.isEmpty {
                    options.vocabulary = list.baseAddress
                    options.n_vocabulary = Int32(list.count)
                }
                guard transcribe_run(session, samples, Int32(samples.count), &options) == TRANSCRIBE_OK else { return nil }
                return String(cString: transcribe_full_text(session)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    fileprivate static func languages(of model: OpaquePointer) -> [String] {
        var facts = transcribe_capabilities()
        transcribe_capabilities_init(&facts)
        guard transcribe_model_get_capabilities(model, &facts) == TRANSCRIBE_OK, let list = facts.languages else { return [] }
        return (0..<Int(facts.n_languages)).compactMap { list[$0].map { String(cString: $0) } }
    }

    // MARK: Naming models

    /// The names of those files that are speech models for English.
    static func names(of files: [URL]) async -> [URL: String] {
        guard let app = Bundle.main.executableURL else { return [:] }
        return await Task.detached(priority: .userInitiated) {
            let process = Process(), answered = Pipe()
            process.executableURL = app
            process.arguments = [namesArgument] + files.map(\.path)
            process.environment = [:]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = answered
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return [:] }
            let id = process.processIdentifier, stuck = DispatchWorkItem { kill(id, SIGKILL) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: stuck)
            defer { stuck.cancel() }
            var names: [URL: String] = [:]
            // Each file that is understood gives one line. If one stops the helper, those before it still count.
            for line in String(decoding: (try? answered.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self).split(separator: "\n") {
                let parts = line.split(separator: "\t", maxSplits: 1)
                if parts.count == 2, let index = Int(parts[0]), files.indices.contains(index) { names[files[index]] = String(parts[1]) }
            }
            return names
        }.value
    }

    static func serveNames() -> Never {
        transcribe_log_set({ _, _, _ in }, nil)
        for (index, path) in CommandLine.arguments.dropFirst(2).enumerated() {
            var options = transcribe_model_load_params(), model: OpaquePointer?
            transcribe_model_load_params_init(&options)
            options.backend = TRANSCRIBE_BACKEND_CPU
            options.metadata_only = true
            guard transcribe_model_load_file(path, &options, &model) == TRANSCRIBE_OK, let model else { continue }
            defer { transcribe_model_free(model) }
            guard transcribe_model_roles(model) & UInt32(TRANSCRIBE_ROLE_ASR.rawValue) != 0, languages(of: model).contains("en") else { continue }
            let name = transcribe_model_meta_val_str(model, "general.name").map { String(cString: $0) } ?? ""
            let shown = name.isEmpty ? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent : name
            try? FileHandle.standardOutput.write(contentsOf: Data("\(index)\t\(shown.filter { !$0.isNewline }.prefix(60))\n".utf8))
        }
        _exit(0)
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

import CTranscribe
import Foundation

/// Smart Turn, a small model that hears from the tone and the pace whether somebody has finished or is only thinking.
/// It runs on the processor, on this Mac.
final class TurnDetector: @unchecked Sendable {
    /// It listens to the last eight seconds.
    static let span = 8 * 16_000

    /// One for the whole app. It is loaded when somebody first speaks.
    static let shared = TurnDetector()

    private let model: OpaquePointer
    private let session: OpaquePointer
    private let lock = NSLock()

    init?(file: URL? = Bundle.main.url(forResource: "Voice", withExtension: nil)?.appending(path: "SmartTurn.gguf")) {
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return nil }
        transcribe_log_set({ _, _, _ in }, nil)
        var options = transcribe_model_load_params()
        transcribe_model_load_params_init(&options)
        options.backend = TRANSCRIBE_BACKEND_CPU
        var model: OpaquePointer?
        guard transcribe_model_load_file(file.path, &options, &model) == TRANSCRIBE_OK, let model else { return nil }
        var settings = transcribe_turn_session_params()
        transcribe_turn_session_params_init(&settings)
        settings.n_threads = 2
        var session: OpaquePointer?
        guard transcribe_turn_session_init(model, &settings, &session) == TRANSCRIBE_OK, let session else {
            transcribe_model_free(model)
            return nil
        }
        self.model = model
        self.session = session
    }

    deinit {
        transcribe_turn_session_free(session)
        transcribe_model_free(model)
    }

    /// How likely the speaker is to have finished, 0 to 1. `samples` is the request so far, up to the pause.
    func finished(_ samples: [Float]) -> Double? {
        guard samples.count >= 4_000 else { return nil }
        let last = Array(samples.suffix(Self.span))
        return lock.withLock {
            var options = transcribe_turn_params()
            transcribe_turn_params_init(&options)
            guard transcribe_turn_run(session, last, Int32(last.count), &options) == TRANSCRIBE_OK else { return nil }
            var result = transcribe_turn_result()
            transcribe_turn_result_init(&result)
            return transcribe_turn_get_result(session, &result) == TRANSCRIBE_OK ? Double(result.p) : nil
        }
    }
}

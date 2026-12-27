import CTranscribe
import Foundation

/// Silero, a small model that tells speech from other sounds. It runs on the processor and takes well under a millisecond a frame.
final class SpeechDetector {
    static let rate = 16_000.0
    /// The model listens in pieces of exactly this size, 32 ms.
    static let frame = 512

    private let model: OpaquePointer
    private let session: OpaquePointer

    init?() {
        guard let file = Bundle.main.url(forResource: "Voice", withExtension: nil)?.appending(path: "SileroVAD.gguf") else { return nil }
        transcribe_log_set({ _, _, _ in }, nil)
        var options = transcribe_model_load_params()
        transcribe_model_load_params_init(&options)
        options.backend = TRANSCRIBE_BACKEND_CPU
        var model: OpaquePointer?
        guard transcribe_model_load_file(file.path, &options, &model) == TRANSCRIBE_OK, let model else { return nil }
        var settings = transcribe_vad_session_params()
        transcribe_vad_session_params_init(&settings)
        settings.n_threads = 1
        var session: OpaquePointer?
        guard transcribe_vad_session_init(model, &settings, &session) == TRANSCRIBE_OK, let session else {
            transcribe_model_free(model)
            return nil
        }
        self.model = model
        self.session = session
    }

    deinit {
        transcribe_vad_session_free(session)
        transcribe_model_free(model)
    }

    /// How likely this frame is to be speech, 0 to 1. Nil when the model stopped working.
    func listen(_ samples: [Float]) -> Double? {
        guard samples.count == Self.frame, transcribe_vad_stream_feed(session, samples, Int32(samples.count)) == TRANSCRIBE_OK else { return nil }
        return transcribe_vad_probs(session).map { Double($0[0]) }
    }
}

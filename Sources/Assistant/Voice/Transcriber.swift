import AssistantCore
import Darwin
import Foundation

/// Reads speech with the downloaded model, in a helper process that is started when listening starts.
actor Transcriber {
    static let shared = Transcriber()
    /// The longest piece the model reads well in one go.
    static let longest = 30 * 16_000

    private var helper: Helper?
    private(set) var isReady = false
    /// Ready, or will be in a moment. What is said meanwhile is kept and read then.
    var isComing: Bool { isReady || helper != nil }
    private var model: URL?
    private var names: [String] = []
    private var failures = 0
    private var idle: Task<Void, Never>?

    /// Starts loading the model unless it is already there. Speech goes to Apple's recogniser until `isReady`.
    /// `names` are apps and sites to listen for, which some models can use.
    func prepare(_ file: URL, names: [String] = []) {
        idle?.cancel()
        failures = 0
        if helper != nil, model == file { return }
        unload()
        model = file
        self.names = names
        load()
    }

    /// Gives the memory back after a while without listening.
    func rest() {
        idle?.cancel()
        guard helper != nil else { return }
        idle = Task {
            try? await Task.sleep(for: .seconds(300))
            if !Task.isCancelled { unload() }
        }
    }

    func unload() {
        idle?.cancel()
        helper?.close()
        helper = nil
        isReady = false
        model = nil
    }

    /// A finished phrase or request, without thinking sounds unless it asks for exact words.
    func request(_ samples: [Float]) async throws -> String {
        let clean = try await read(samples)
        return SpokenTidy.wantsExactWords(clean) ? try await read(samples, clean: false) : SpokenTidy.tidy(clean)
    }

    func read(_ samples: [Float], clean: Bool = true) async throws -> String {
        for _ in 0..<80 where !isReady && helper != nil { try await Task.sleep(for: .milliseconds(50)) }
        guard isReady, let helper else { throw CommandError("The speech model isn't ready.") }
        do { return try await helper.ask(TranscriberProcess.question(samples, clean: clean), limit: 8) }
        catch {
            if self.helper === helper { restart() }
            throw error
        }
    }

    private func load() {
        guard let model, let new = try? Helper(model: model, names: names) else { return }
        helper = new
        Task {
            do {
                _ = try await new.ask(nil, limit: 90)
                if helper === new { isReady = true }
            } catch { if helper === new { restart() } }
        }
    }

    /// Tries again after a fault, but not for ever.
    private func restart() {
        helper?.close()
        helper = nil
        isReady = false
        failures += 1
        if failures < 3 { load() }
    }
}

/// The helper process and the pipes to it.
private final class Helper: Sendable {
    private let process: Process
    private let input: FileHandle
    private let output: FileHandle
    /// One question at a time, in the order they were asked.
    private let line = DispatchQueue(label: "transcriber", qos: .userInitiated)

    init(model: URL, names: [String]) throws {
        guard let app = Bundle.main.executableURL else { throw CommandError("The speech model can't be started.") }
        let process = Process(), asked = Pipe(), answered = Pipe()
        process.executableURL = app
        process.arguments = [TranscriberProcess.argument, model.path] + names
        process.environment = [:]
        process.standardInput = asked
        process.standardOutput = answered
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .userInitiated
        // Writing to a helper that has died must be an error, not the end of this app.
        _ = fcntl(asked.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        self.process = process
        input = asked.fileHandleForWriting
        output = answered.fileHandleForReading
    }

    /// Without a question, waits for the model to be ready.
    func ask(_ question: Data?, limit: Double) async throws -> String {
        try await withCheckedThrowingContinuation { result in
            line.async { [self] in
                let id = process.processIdentifier
                let stuck = DispatchWorkItem { kill(id, SIGKILL) }
                DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: stuck)
                defer { stuck.cancel() }
                do {
                    if let question { try input.write(contentsOf: question) }
                    guard let answer = TranscriberProcess.answer(from: output.fileDescriptor) else { throw CommandError("The speech model stopped.") }
                    result.resume(returning: answer)
                } catch { result.resume(throwing: error) }
            }
        }
    }

    /// The helper frees its memory and leaves when its input closes. Waits for the question being answered.
    func close() { line.async { [self] in try? input.close() } }
}

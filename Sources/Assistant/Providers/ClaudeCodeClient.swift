import AssistantCore
import Darwin
import Foundation

/// Uses the Claude Code the user installed and signed in to. Spaceleap brings no copy of its own and never changes theirs.
///
/// Work goes to one conversation that stays open, so the model remembers what was done and "go back to the one before" makes sense.
/// Questions that stand alone, such as drawings and "was that meant for me?", get a short-lived copy of their own.
struct ClaudeCodeClient: ModelClient {
    let config: ProviderConfig

    func stream(_ request: ModelRequest) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let work = Task {
                do {
                    let worker = try await ClaudeSessions.shared.worker(for: request, config)
                    try Task.checkCancellation()
                    let text = worker.isNew ? request.text : request.update ?? request.text
                    let line = try ClaudeCode.message(text, images: request.images.map(\.jpeg))
                    for try await words in worker.ask(line) { continuation.yield(words) }
                    try Task.checkCancellation()
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    func warmUp(for instructions: String) {
        Task { await ClaudeSessions.shared.warmUp(config, instructions: instructions) }
    }
}

/// Keeps the copies of Claude Code that are running.
actor ClaudeSessions {
    static let shared = ClaudeSessions()

    private struct Kind: Hashable { var model: String, thinking: Thinking, instructions: String }

    private var main: (kind: Kind, worker: ClaudeWorker)?
    /// Started ahead of time and not used yet, which saves half a second.
    private var waiting: [Kind: ClaudeWorker] = [:]
    private var idle: Task<Void, Never>?

    /// The ongoing conversation for work, and a fresh copy for everything else.
    func worker(for request: ModelRequest, _ config: ProviderConfig) async throws -> ClaudeWorker {
        rest()
        let isAside = request.update == nil, isJudging = request.instructions == Addressed.instructions
        let kind = isJudging ? Self.judging : Kind(model: config.model, thinking: config.thinking, instructions: request.instructions)
        if isAside {
            let worker = try waiting.removeValue(forKey: kind).flatMap { $0.isAlive ? $0 : nil } ?? start(kind)
            worker.closesWhenDone = true
            // There will be more of these while people are talking.
            if isJudging { waiting[kind] = try? start(kind) }
            return worker
        }
        if let main, main.kind == kind, main.worker.isAlive, main.worker.size < ClaudeCode.room(for: config.model), await main.worker.isFree() { return main.worker }
        main?.worker.close()
        main = nil
        let worker = try start(kind)
        main = (kind, worker)
        return worker
    }

    func warmUp(_ config: ProviderConfig, instructions: String) {
        rest()
        let kind = Kind(model: config.model, thinking: config.thinking, instructions: instructions)
        if instructions == Addressed.instructions {
            if waiting[Self.judging]?.isAlive != true { waiting[Self.judging] = try? start(Self.judging) }
        } else if main?.kind != kind || main?.worker.isAlive != true {
            main?.worker.close()
            main = (try? start(kind)).map { (kind, $0) }
        }
    }

    /// A new account or a new start: nothing said before is kept.
    func forget() {
        main?.worker.close()
        main = nil
        waiting.values.forEach { $0.close() }
        waiting = [:]
    }

    private static let judging = Kind(model: ClaudeCode.judge, thinking: .off, instructions: Addressed.instructions)

    private func start(_ kind: Kind) throws -> ClaudeWorker {
        guard let program = ClaudeProgram.file else { throw ProviderError("Claude Code isn't on this Mac. Install it, then connect it in Settings.", status: 401) }
        return try ClaudeWorker(program, ClaudeCode.arguments(model: kind.model, thinking: kind.thinking, instructions: kind.instructions),
                                ClaudeCode.environment(ProcessInfo.processInfo.environment, thinking: kind.thinking))
    }

    /// Each copy takes over 200 MB. The spare ones go after a few minutes and the conversation after half an hour.
    private func rest() {
        idle?.cancel()
        idle = Task {
            try? await Task.sleep(for: .seconds(300))
            guard !Task.isCancelled else { return }
            waiting.values.forEach { $0.close() }
            waiting = [:]
            try? await Task.sleep(for: .seconds(1500))
            guard !Task.isCancelled else { return }
            forget()
        }
    }
}

/// One running copy of Claude Code and the pipes to it. It answers one question at a time.
final class ClaudeWorker: @unchecked Sendable {
    typealias Reply = AsyncThrowingStream<String, any Error>

    private let process = Process()
    private let input: FileHandle
    /// Pictures are larger than a pipe holds, so writing may have to wait and never does so on a shared thread.
    private let writing = DispatchQueue(label: "claude-code", qos: .userInitiated)
    private let lock = NSLock()
    // Everything below is only touched with the lock held.
    private var reader = ClaudeReader()
    private var reply: Reply.Continuation?
    /// An answer is still being written, perhaps one nobody waits for any more.
    private var isBusy = false
    private var asked = 0
    private var ending = false
    private var tokens = 0
    private var complaint = Data()
    private var closes = false

    var isAlive: Bool { lock.withLock { !ending } && process.isRunning }
    var isNew: Bool { lock.withLock { asked == 0 } }
    var size: Int { lock.withLock { tokens } }
    var closesWhenDone: Bool {
        get { lock.withLock { closes } }
        set { lock.withLock { closes = newValue } }
    }

    init(_ program: URL, _ arguments: [String], _ environment: [String: String]) throws {
        let asked = Pipe(), answered = Pipe(), complained = Pipe()
        process.executableURL = program
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = try ClaudeProgram.folder()
        process.standardInput = asked
        process.standardOutput = answered
        process.standardError = complained
        process.qualityOfService = .userInitiated
        input = asked.fileHandleForWriting
        // Writing to a copy that has died must be an error, not the end of this app.
        _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
        answered.fileHandleForReading.readabilityHandler = { [weak self] file in
            let data = file.availableData
            if data.isEmpty { file.readabilityHandler = nil; self?.ended() } else { self?.heard(data) }
        }
        complained.fileHandleForReading.readabilityHandler = { [weak self] file in
            let data = file.availableData
            guard !data.isEmpty, let self else { file.readabilityHandler = nil; return }
            lock.withLock { if complaint.count < 4000 { complaint.append(data) } }
        }
        try process.run()
    }

    deinit { if process.isRunning { process.terminate() } }

    func ask(_ line: Data) -> Reply {
        Reply { continuation in
            let turn = lock.withLock { () -> Int? in
                guard !ending, !isBusy else { return nil }
                asked += 1
                isBusy = true
                reply = continuation
                return asked
            }
            guard let turn else { return continuation.finish(throwing: ProviderError("Claude Code stopped.", isRetryable: true)) }
            // Nobody listens any more: the user said stop, or changed the request.
            continuation.onTermination = { [weak self] in if case .cancelled = $0 { self?.interrupt() } }
            writing.async { [self] in
                do { try input.write(contentsOf: line) } catch { end(ProviderError("Claude Code stopped.", isRetryable: true)) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 90) { [weak self] in
                guard let self, lock.withLock({ isBusy && asked == turn }) else { return }
                end(ProviderError("Claude Code took too long to answer.", isRetryable: true))
            }
        }
    }

    /// Ends the answer being written. What was said so far stays in the conversation.
    func interrupt() {
        let (turn, last) = lock.withLock { () -> (Int?, Bool) in
            let waiting = reply
            reply = nil
            waiting?.finish(throwing: CancellationError())
            return (isBusy ? asked : nil, closes)
        }
        if last { return close() }
        guard let turn else { return }
        writing.async { [self] in try? input.write(contentsOf: ClaudeCode.interrupt(turn)) }
    }

    /// Waits a moment for an interrupted answer to end. False when it doesn't, and a new copy is needed.
    func isFree() async -> Bool {
        for _ in 0..<100 {
            if lock.withLock({ !isBusy || ending }) { return isAlive }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    func close() { end(ProviderError("Claude Code was closed.", isRetryable: true)) }

    private func end(_ error: ProviderError) {
        let waiting = lock.withLock { () -> Reply.Continuation? in
            defer { reply = nil }
            ending = true
            isBusy = false
            return reply
        }
        waiting?.finish(throwing: error)
        if process.isRunning { process.terminate() }
    }

    private func heard(_ data: Data) {
        var refusal: ProviderError?, isDone = false
        lock.withLock {
            for event in reader.feed(data) {
                switch event {
                case .text(let words): reply?.yield(words)
                case .finished(let size):
                    tokens = size
                    isBusy = false
                    isDone = true
                    reply?.finish()
                    reply = nil
                case .failed(let error):
                    isBusy = false
                    isDone = true
                    reply?.finish(throwing: error)
                    reply = nil
                case .refused(let error): refusal = error
                }
            }
        }
        if let refusal { end(refusal) } else if isDone, closesWhenDone { close() }
    }

    private func ended() {
        let words = lock.withLock { String(decoding: complaint, as: UTF8.self) }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // A version from before one of the options says so and leaves.
        if words.contains("unknown option") { return end(ProviderError("This Claude Code is too old. Update it with “claude update”.")) }
        end(ProviderError(words.isEmpty ? "Claude Code stopped." : "Claude Code stopped: \(words.prefix(200))", isRetryable: words.isEmpty))
    }
}

/// Finds Claude Code and asks it who is signed in. Spaceleap never sees the sign-in itself.
enum ClaudeProgram {
    static var file: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [home + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", home + "/.claude/local/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(filePath: $0) }
    }

    /// An empty folder to run in, so it finds no project of the user's.
    static func folder() throws -> URL {
        let folder = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "app.spaceleap.Spaceleap").appending(path: "claude-code")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }

    static func account() async throws -> ClaudeCode.Account? {
        try ClaudeCode.account(from: try await run(["auth", "status"], limit: 15))
    }

    /// The models this account and this version of Claude Code offer, from Claude Code itself.
    static func models() async -> [ClaudeCode.Model] {
        guard let file, let folder = try? folder() else { return [] }
        return await Task.detached {
            let process = Process(), asked = Pipe(), answered = Pipe()
            process.executableURL = file
            process.arguments = ClaudeCode.arguments(model: ClaudeCode.judge, thinking: .low, instructions: "Reply with ok.")
            process.environment = ClaudeCode.environment(ProcessInfo.processInfo.environment)
            process.currentDirectoryURL = folder
            process.standardInput = asked
            process.standardOutput = answered
            process.standardError = FileHandle.nullDevice
            _ = fcntl(asked.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            guard (try? process.run()) != nil else { return [] }
            defer { process.terminate() }
            let stuck = DispatchWorkItem { process.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: stuck)
            defer { stuck.cancel() }
            guard (try? asked.fileHandleForWriting.write(contentsOf: ClaudeCode.listing)) != nil else { return [] }
            var heard = Data()
            while true {
                let more = answered.fileHandleForReading.availableData
                if more.isEmpty { return [] }
                heard.append(more)
                while let end = heard.firstIndex(of: 0x0A) {
                    if let models = ClaudeCode.models(in: Data(heard[heard.startIndex..<end])) { return models }
                    heard.removeSubrange(heard.startIndex...end)
                }
            }
        }.value
    }

    /// Claude Code opens the browser and finishes by itself.
    static func signIn() async throws { _ = try await run(["auth", "login"], limit: 300) }

    private static func run(_ arguments: [String], limit: Double) async throws -> Data {
        guard let file else { throw ProviderError("Claude Code isn't on this Mac.") }
        let process = Process(), answered = Pipe()
        process.executableURL = file
        process.arguments = arguments
        process.environment = ClaudeCode.environment(ProcessInfo.processInfo.environment)
        process.currentDirectoryURL = try folder()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = answered
        process.standardError = FileHandle.nullDevice
        try process.run()
        let id = process.processIdentifier
        return try await withTaskCancellationHandler {
            let data = await Task.detached {
                let stuck = DispatchWorkItem { kill(id, SIGTERM) }
                DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: stuck)
                defer { stuck.cancel() }
                return (try? answered.fileHandleForReading.readToEnd()) ?? Data()
            }.value
            try Task.checkCancellation()
            return data
        } onCancel: { kill(id, SIGTERM) }
    }
}

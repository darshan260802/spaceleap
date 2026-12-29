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
                                ClaudeCode.environment(ProcessInfo.processInfo.environment, thinking: kind.thinking), in: ClaudeProgram.folder())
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

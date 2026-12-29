import Darwin
import Foundation
import os

/// One running copy of Claude Code and the pipes to it. It answers one question at a time.
///
/// Never yield to or finish a reply while holding `lock`. Swift cancels a task with that task's own lock held and calls `interrupt` from there,
/// and resuming the task needs the same lock. Each side would wait for the other for good, and so would every later question.
public final class ClaudeWorker: @unchecked Sendable {
    public typealias Reply = AsyncThrowingStream<String, any Error>

    /// Says when copies start and why they end, never what was asked or answered.
    private static let log = Logger(subsystem: "app.spaceleap", category: "claude")
    /// While it thinks it says so every few seconds, so a copy that has said nothing at all for this long is stuck.
    public static let longestSilence = Duration.seconds(120)

    private enum Ending: String { case notNeeded = "not needed", refused, silent, stopped = "stopped by itself", unwritable = "couldn't be written to" }

    private let process = Process()
    private let input: FileHandle
    /// Pictures are larger than a pipe holds, so writing may have to wait and never does so on a shared thread.
    private let writing = DispatchQueue(label: "claude-code", qos: .userInitiated)
    private let silenceLimit: Duration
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
    /// When it last wrote anything, or was asked. This clock stands still while the Mac sleeps.
    private var lastSign = SuspendingClock.now

    public var isAlive: Bool { lock.withLock { !ending } && process.isRunning }
    public var isNew: Bool { lock.withLock { asked == 0 } }
    public var size: Int { lock.withLock { tokens } }
    public var closesWhenDone: Bool {
        get { lock.withLock { closes } }
        set { lock.withLock { closes = newValue } }
    }

    public init(_ program: URL, _ arguments: [String], _ environment: [String: String], in folder: URL, silenceLimit: Duration = longestSilence) throws {
        let asked = Pipe(), answered = Pipe(), complained = Pipe()
        self.silenceLimit = silenceLimit
        process.executableURL = program
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = folder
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
        Self.log.notice("Copy \(self.process.processIdentifier) started")
    }

    deinit { if process.isRunning { process.terminate() } }

    public func ask(_ line: Data) -> Reply {
        Reply { continuation in
            let turn = lock.withLock { () -> Int? in
                guard !ending, !isBusy else { return nil }
                asked += 1
                isBusy = true
                reply = continuation
                lastSign = .now
                return asked
            }
            guard let turn else { return continuation.finish(throwing: ProviderError("Claude Code stopped.", isRetryable: true)) }
            // Nobody listens any more: the user said stop, or changed the request.
            continuation.onTermination = { [weak self] in if case .cancelled = $0 { self?.interrupt() } }
            writing.async { [self] in
                do { try input.write(contentsOf: line) } catch { end(ProviderError("Claude Code stopped.", isRetryable: true), .unwritable) }
            }
            watch(turn)
        }
    }

    /// Ends the answer being written. What was said so far stays in the conversation.
    public func interrupt() {
        let (waiting, turn, last) = lock.withLock { () -> (Reply.Continuation?, Int?, Bool) in
            defer { reply = nil }
            return (reply, isBusy ? asked : nil, closes)
        }
        waiting?.finish(throwing: CancellationError())
        if last { return close() }
        guard let turn else { return }
        Self.log.notice("Copy \(self.process.processIdentifier) interrupted in answer \(turn)")
        writing.async { [self] in try? input.write(contentsOf: ClaudeCode.interrupt(turn)) }
    }

    /// Waits a moment for an interrupted answer to end. False when it doesn't, and a new copy is needed.
    public func isFree() async -> Bool {
        for _ in 0..<100 {
            if lock.withLock({ !isBusy || ending }) { return isAlive }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    public func close() { end(ProviderError("Claude Code was closed.", isRetryable: true), .notNeeded) }

    private func end(_ error: ProviderError, _ why: Ending) {
        let (waiting, isFirst) = lock.withLock { () -> (Reply.Continuation?, Bool) in
            defer { reply = nil; ending = true; isBusy = false }
            return (reply, !ending)
        }
        waiting?.finish(throwing: error)
        if isFirst { Self.log.notice("Copy \(self.process.processIdentifier) closed: \(why.rawValue, privacy: .public)") }
        guard process.isRunning else { return }
        process.terminate()
        // A stuck one may not listen to that either.
        if why == .silent { DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [process] in if process.isRunning { kill(process.processIdentifier, SIGKILL) } } }
    }

    /// Ends a copy that shows no sign of life while an answer is due. Any line counts as one, also about thinking or trying again.
    private func watch(_ turn: Int) {
        Task { [weak self] in
            while let left = self?.patience(for: turn) {
                guard left > .zero else {
                    self?.end(ProviderError("Claude Code stopped responding, so I closed it. Ask me again."), .silent)
                    return
                }
                try? await Task.sleep(for: left, clock: .suspending)
            }
        }
    }

    /// How much longer it may stay silent. Nil once the answer is over.
    private func patience(for turn: Int) -> Duration? {
        lock.withLock { isBusy && asked == turn ? silenceLimit - lastSign.duration(to: .now) : nil }
    }

    private func heard(_ data: Data) {
        var refusal: ProviderError?, isDone = false
        // Passed on in this order once the lock is free.
        var news: [() -> Void] = []
        lock.withLock {
            lastSign = .now
            for event in reader.feed(data) {
                let waiting = reply
                switch event {
                case .text(let words): news.append { waiting?.yield(words) }
                case .finished(let size):
                    tokens = size
                    isBusy = false
                    isDone = true
                    reply = nil
                    news.append { waiting?.finish() }
                case .failed(let error):
                    isBusy = false
                    isDone = true
                    reply = nil
                    news.append { waiting?.finish(throwing: error) }
                case .refused(let error): refusal = error
                }
            }
        }
        for tell in news { tell() }
        if let refusal { end(refusal, .refused) } else if isDone, closesWhenDone { close() }
    }

    private func ended() {
        let words = lock.withLock { String(decoding: complaint, as: UTF8.self) }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // A version from before one of the options says so and leaves.
        if words.contains("unknown option") { return end(ProviderError("This Claude Code is too old. Update it with “claude update”."), .stopped) }
        end(ProviderError(words.isEmpty ? "Claude Code stopped." : "Claude Code stopped: \(words.prefix(200))", isRetryable: words.isEmpty), .stopped)
    }
}

import Foundation
import os
import Testing
@testable import AssistantCore

/// Runs the worker against a small stand-in for Claude Code, which speaks the same lines and needs no account.
@Suite(.serialized) struct ClaudeWorkerTests {
    /// `count` pieces of text for each question, `pause` seconds apart. `lines` runs once for each question before that.
    private func program(count: Int = 400, pause: Double = 0.0002, first lines: String = "pass") throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "claude-\(UUID().uuidString)")
        try """
        #!/usr/bin/python3 -u
        import json, sys, threading, time
        lock, stop, worker = threading.Lock(), threading.Event(), None
        def out(o):
            with lock: sys.stdout.write(json.dumps(o) + "\\n"); sys.stdout.flush()
        def answer():
            \(lines)
            for i in range(\(count)):
                if stop.is_set(): return out({"type": "result", "subtype": "error_during_execution", "is_error": True})
                out({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"text": "%d " % i}}})
                time.sleep(\(pause))
            out({"type": "result", "subtype": "success", "is_error": False, "usage": {"input_tokens": 7}})
        for line in sys.stdin:
            if json.loads(line)["type"] == "control_request": stop.set(); continue
            if worker: worker.join()
            stop.clear(); worker = threading.Thread(target=answer, daemon=True); worker.start()
        """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }

    private func worker(_ program: URL, silenceLimit: Duration = ClaudeWorker.longestSilence) throws -> ClaudeWorker {
        try ClaudeWorker(program, [], ["PATH": "/usr/bin:/bin"], in: FileManager.default.temporaryDirectory, silenceLimit: silenceLimit)
    }

    private func question() throws -> Data { try ClaudeCode.message("hello", images: []) }

    /// Runs `work` where a deadlock can't take the test with it, and says whether it ended in time.
    private func ends(within limit: Duration, _ work: @escaping @Sendable () async -> Void) async -> Bool {
        let isDone = OSAllocatedUnfairLock(initialState: false)
        Task.detached { await work(); isDone.withLock { $0 = true } }
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            if isDone.withLock({ $0 }) { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    /// Spaceleap "thought" until it was restarted: a request was cut off at the moment its next words came in, and both sides waited for each other.
    @Test func neverLocksUpWhenCutOffWhileWordsComeIn() async throws {
        let program = try program()
        defer { try? FileManager.default.removeItem(at: program) }
        let worker = try worker(program), line = try question()
        defer { Task.detached { worker.close() } }
        // Starting may take longer than an interrupted answer is given to end.
        for try await _ in worker.ask(line) {}
        let ended = await ends(within: .seconds(60)) {
            for _ in 0..<300 {
                let reading = Task.detached { for try await _ in worker.ask(line) {} }
                try? await Task.sleep(for: .microseconds(Int.random(in: 500...30_000)))
                reading.cancel()
                _ = await reading.result
                guard await worker.isFree() else { Issue.record("the interrupted answer never ended"); return }
            }
        }
        #expect(ended, "locked up")
    }

    @Test func keepsTheOrderAndTheSize() async throws {
        let program = try program(count: 3000, pause: 0)
        defer { try? FileManager.default.removeItem(at: program) }
        let worker = try worker(program)
        for _ in 0..<3 {
            var text = ""
            for try await words in worker.ask(try question()) { text += words }
            #expect(text == (0..<3000).map { "\($0) " }.joined())
        }
        #expect(worker.size == 7 && worker.isAlive && !worker.isNew)
        worker.close()
        #expect(!worker.isAlive)
    }

    @Test func aSilentCopyIsClosedWithAnError() async throws {
        let program = try program(first: "time.sleep(600)")
        defer { try? FileManager.default.removeItem(at: program) }
        let worker = try worker(program, silenceLimit: .milliseconds(600)), started = ContinuousClock.now
        await #expect { for try await _ in worker.ask(try question()) {} } throws: { ($0 as? ProviderError)?.message.contains("stopped responding") == true && ($0 as? ProviderError)?.isRetryable == false }
        #expect(started.duration(to: .now) < .seconds(5) && !worker.isAlive)
    }

    /// Thinking for long isn't silence: every sign of it counts, though no word of the answer has come yet.
    @Test func longThinkingIsNotCutOff() async throws {
        let program = try program(count: 3, first: "[(out({'type': 'system', 'subtype': 'thinking_tokens'}), time.sleep(0.25)) for _ in range(12)]")
        defer { try? FileManager.default.removeItem(at: program) }
        let worker = try worker(program, silenceLimit: .milliseconds(1500)), started = ContinuousClock.now
        var text = ""
        for try await words in worker.ask(try question()) { text += words }
        #expect(text == "0 1 2 " && started.duration(to: .now) > .milliseconds(2500))
        // Nor is waiting for the next question.
        try await Task.sleep(for: .milliseconds(1800))
        #expect(worker.isAlive)
        worker.close()
    }

    @Test func aCopyThatDiesIsAnErrorToTryAgain() async throws {
        let program = try program(first: "import os; os._exit(1)")
        defer { try? FileManager.default.removeItem(at: program) }
        let worker = try worker(program)
        await #expect { for try await _ in worker.ask(try question()) {} } throws: { ($0 as? ProviderError)?.isRetryable == true }
        #expect(!worker.isAlive)
    }
}

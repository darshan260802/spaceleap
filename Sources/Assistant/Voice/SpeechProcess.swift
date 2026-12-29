import AssistantCore
import Darwin
import FluidAudio
import Foundation
import os

/// The helper side of `SpeechHelper`: a second copy of the app that holds the voice model, so that a fault in it can't close
/// Spaceleap, and its memory is given back when it leaves. The argument is the model's folder.
enum SpeechProcess {
    static let argument = "--speak"

    static func serve() -> Never {
        signal(SIGPIPE, SIG_IGN)
        guard CommandLine.arguments.count > 2 else { _exit(1) }
        // The engine logs what it reads at a lower level.
        AppLogger.minimumLevel = .warning
        AppLogger.mirrorsToConsole = false
        // Nothing but answers may get into the pipe.
        let pipe = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        let folder = URL(fileURLWithPath: CommandLine.arguments[2])
        let dropped = OSAllocatedUnfairLock<UInt32>(initialState: 0)
        let (orders, line) = AsyncStream.makeStream(of: SpeechWire.Order.self)
        Thread.detachNewThread {
            var reader = SpeechWire.Reader()
            while true {
                var bytes = [UInt8](repeating: 0, count: 65_536)
                let count = Darwin.read(STDIN_FILENO, &bytes, bytes.count)
                if count < 0, errno == EINTR { continue }
                // The app closed the pipe or is gone.
                guard count > 0, !reader.isBroken else { _exit(0) }
                for order in reader.orders(Data(bytes[..<count])) {
                    if order.text.isEmpty { dropped.withLock { $0 = max($0, order.id) } } else { line.yield(order) }
                }
            }
        }
        Task.detached(priority: .userInitiated) {
            func send(_ answer: SpeechWire.Answer) {
                SpeechWire.answer(answer).withUnsafeBytes { bytes in
                    var done = 0
                    while done < bytes.count {
                        let count = Darwin.write(pipe, bytes.baseAddress! + done, bytes.count - done)
                        if count < 0, errno == EINTR { continue }
                        guard count > 0 else { _exit(0) }
                        done += count
                    }
                }
            }
            let voices = PocketTtsSmallManager(model: .phonon31m)
            do {
                try await voices.load(from: folder)
                // The first words prepare the chip, which would otherwise delay the first reply.
                for try await _ in try await voices.synthesizeStreaming(text: "Ready.") {}
            } catch {
                send(.init(id: 0, kind: .failed))
                _exit(1)
            }
            send(.init(id: 0, kind: .ready))
            for await order in orders {
                func isDropped() -> Bool { dropped.withLock { $0 >= order.id } }
                if isDropped() { continue }
                do {
                    let session = try await voices.makeSession(voice: order.voice)
                    session.enqueue(order.text)
                    session.finish()
                    for try await frame in session.frames {
                        if isDropped() { break }
                        send(.init(id: order.id, kind: .sound, samples: frame.samples))
                    }
                    if isDropped() { await session.cancel() } else { send(.init(id: order.id, kind: .ended)) }
                } catch { send(.init(id: order.id, kind: .failed)) }
            }
        }
        while true { pause() }
    }
}

/// The helper process and the pipes to it. `onAnswer` runs on the main actor; nil means the helper is gone.
final class SpeechHelper: Sendable {
    private let process: Process
    private let input: FileHandle
    private let line = DispatchQueue(label: "app.spaceleap.speech.orders", qos: .userInitiated)

    init(folder: URL, onAnswer: @escaping @MainActor @Sendable (SpeechWire.Answer?) -> Void) throws {
        guard let app = Bundle.main.executableURL else { throw CommandError("The voice can't be started.") }
        let process = Process(), orders = Pipe(), answers = Pipe()
        process.executableURL = app
        process.arguments = [SpeechProcess.argument, folder.path]
        process.environment = [:]
        process.standardInput = orders
        process.standardOutput = answers
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .userInitiated
        _ = fcntl(orders.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        self.process = process
        input = orders.fileHandleForWriting
        let output = answers.fileHandleForReading
        Thread.detachNewThread {
            var reader = SpeechWire.Reader()
            while true {
                let data = output.availableData
                if data.isEmpty || reader.isBroken { break }
                let found = reader.answers(data)
                // The main queue keeps them in order, which separate tasks wouldn't.
                if !found.isEmpty { DispatchQueue.main.async { MainActor.assumeIsolated { for answer in found { onAnswer(answer) } } } }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { onAnswer(nil) } }
        }
    }

    func say(_ id: UInt32, _ text: String, voice: String) { send(SpeechWire.order(id, voice: voice, text: text)) }
    func drop(upTo id: UInt32) { send(SpeechWire.order(id)) }
    private func send(_ data: Data) { line.async { [input] in try? input.write(contentsOf: data) } }

    /// Also ends one that hangs.
    func close() {
        let id = process.processIdentifier, process = process
        line.async { [input] in try? input.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if process.isRunning { kill(id, SIGKILL) } }
    }
}

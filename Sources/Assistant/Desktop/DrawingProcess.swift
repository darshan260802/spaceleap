import AssistantCore
import Darwin
import Foundation

/// Runs a program a model wrote in a second, locked copy of the app: no files, no network, no permissions of its own, and a
/// few seconds at most. The two only pass text to each other.
enum DrawingProcess {
    static let argument = "--draw-program"
    private static let seconds = 3

    @Sendable static func run(_ input: DrawingProgram.Input) async throws -> DrawingProgram.Output {
        guard let app = Bundle.main.executableURL else { return DrawingProgram.Output(error: "the drawing tool is not available") }
        let process = Process(), asked = Pipe(), answered = Pipe()
        process.executableURL = app
        process.arguments = [argument]
        process.environment = [:]
        process.standardInput = asked
        process.standardOutput = answered
        process.standardError = FileHandle.nullDevice
        let question = try JSONEncoder().encode(input)
        return try await withTaskCancellationHandler {
            try process.run()
            let id = process.processIdentifier
            let limit = Task {
                try await Task.sleep(for: .seconds(seconds))
                if process.isRunning { kill(id, SIGKILL) }
            }
            defer { limit.cancel() }
            let answer = await Task.detached {
                try? asked.fileHandleForWriting.write(contentsOf: question)
                try? asked.fileHandleForWriting.close()
                return (try? answered.fileHandleForReading.readToEnd()) ?? Data()
            }.value
            try Task.checkCancellation()
            guard let output = try? JSONDecoder().decode(DrawingProgram.Output.self, from: answer) else {
                return DrawingProgram.Output(error: "the program did not finish. Check for a loop that never ends")
            }
            return output
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    /// The other side. Locks itself before reading anything, and refuses to run a program if that fails.
    static func serve() -> Never {
        signal(SIGPIPE, SIG_IGN)
        var output = DrawingProgram.Output(error: "the drawing tool could not be locked")
        if lock(), let data = try? FileHandle.standardInput.readToEnd(), let input = try? JSONDecoder().decode(DrawingProgram.Input.self, from: data) {
            output = DrawingProgram.evaluate(input)
        }
        if let data = try? JSONEncoder().encode(output) { try? FileHandle.standardOutput.write(contentsOf: data) }
        exit(0)
    }

    private static func lock() -> Bool {
        // Dates need the system's time zone and month names, which load on first use.
        _ = DrawingProgram.evaluate(.init(code: "new Date().toLocaleDateString('en-GB', {month: 'long'}) + new Date().getDay()", screen: .zero))
        var time = rlimit(rlim_cur: rlim_t(seconds), rlim_max: rlim_t(seconds + 1))
        guard setrlimit(RLIMIT_CPU, &time) == 0 else { return false }
        typealias Lock = @convention(c) (UnsafePointer<CChar>, UInt64, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32
        guard let found = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_init") else { return false }
        return unsafeBitCast(found, to: Lock.self)("(version 1)(deny default)(allow sysctl-read)(allow file-read* (subpath \"/usr/share\") (subpath \"/private/var/db/timezone\") (literal \"/private/etc/localtime\"))", 0, nil) == 0
    }
}

import Foundation
import AssistantCore
import Network

/// Receives one sign-in callback on this Mac only, then closes.
final class LoopbackServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.spaceleap.sign-in")
    private let lock = NSLock()
    private var listener: NWListener?
    private var waiter: CheckedContinuation<[String: String], any Error>?
    private var received: [String: String]?

    func start() async throws -> UInt16 {
        for port in [UInt16(1455), 1457, 14550, 54321] {
            if try await listen(on: port) { return port }
        }
        throw ProviderError("Sign-in needs a free local port. Quit other sign-in windows and try again.")
    }

    private func listen(on port: UInt16) async throws -> Bool {
        let settings = NWParameters.tcp
        settings.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        guard let listener = try? NWListener(using: settings) else { return false }
        listener.newConnectionHandler = { [weak self] in self?.receive($0) }
        let isReady = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { continuation.resume(returning: true) }
                case .failed, .cancelled, .waiting: once.run { continuation.resume(returning: false) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        if isReady { lock.withLock { self.listener = listener } } else { listener.cancel() }
        return isReady
    }

    func callback(timeout: Duration) async throws -> [String: String] {
        let timer = Task {
            try await Task.sleep(for: timeout)
            self.finish(.failure(ProviderError("Sign-in timed out. Please try again.")))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let ready = lock.withLock {
                    if received == nil { waiter = continuation }
                    return received
                }
                if let ready { continuation.resume(returning: ready) }
            }
        } onCancel: { finish(.failure(CancellationError())) }
    }

    func stop() {
        lock.withLock {
            listener?.cancel()
            listener = nil
        }
    }

    private func finish(_ result: Result<[String: String], any Error>) {
        let waiting = lock.withLock {
            defer { waiter = nil }
            if case .success(let values) = result { received = values }
            return waiter
        }
        waiting?.resume(with: result)
    }

    private func receive(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            let line = data.map { String(decoding: $0, as: UTF8.self) }?.split(separator: "\r\n").first?.split(separator: " ") ?? []
            guard line.count >= 2, line[0] == "GET", let parts = URLComponents(string: "http://127.0.0.1" + line[1]), parts.path == "/auth/callback" else {
                Self.reply(connection, status: "404 Not Found", body: "")
                return
            }
            // Form encoding writes spaces as plus signs, which URLComponents leaves alone.
            let values = Dictionary((parts.queryItems ?? []).map { ($0.name, ($0.value ?? "").replacingOccurrences(of: "+", with: " ")) },
                                    uniquingKeysWith: { first, _ in first })
            Self.reply(connection, status: "200 OK", body: """
            <!doctype html><meta charset="utf-8"><title>\(Brand.name)</title>
            <style>:root{color-scheme:light dark}body{font:17px/1.5 system-ui;display:grid;place-items:center;height:90vh;margin:0}</style>
            <p>You can close this tab and return to \(Brand.name).</p>
            """)
            self?.finish(.success(values))
        }
    }

    private static func reply(_ connection: NWConnection, status: String, body: String) {
        let text = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ action: () -> Void) {
        let isFirst = lock.withLock { defer { done = true }; return !done }
        if isFirst { action() }
    }
}

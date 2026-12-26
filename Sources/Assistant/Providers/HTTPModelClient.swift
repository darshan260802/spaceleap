import Foundation
import AssistantCore

/// Streams replies over one long-lived session, so later turns reuse the open connection.
final class HTTPModelClient: ModelClient {
    static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.requestCachePolicy = .reloadIgnoringLocalCacheData
        settings.httpShouldSetCookies = false
        settings.timeoutIntervalForRequest = 120
        settings.networkServiceType = .responsiveData
        return URLSession(configuration: settings)
    }()

    private let config: ProviderConfig
    /// Used for ordinary turns when thinking is Automatic. Turns after a failure use the model's own default.
    private let quick: Thinking?
    private let secret: @Sendable () async throws -> String

    init(config: ProviderConfig, quick: Thinking? = nil, secret: @escaping @Sendable () async throws -> String) {
        self.config = config
        self.quick = quick
        self.secret = secret
    }

    /// Opens the connection before the first request needs it. Sends no key and no content.
    func warmUp() {
        guard let url = try? RequestBuilder.url(base: config.kind == .chatGPT ? config.kind.defaultBaseURL : config.baseURL, path: "") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        Self.session.dataTask(with: request).resume()
    }

    func stream(_ request: ModelRequest) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let handle = RequestHandle()
            continuation.onTermination = { _ in handle.cancel() }
            Task {
                do {
                    var config = config
                    if config.thinking == .automatic, !request.needsCare, let quick { config.thinking = quick }
                    let http = try RequestBuilder.build(request, config: config, secret: try await secret())
                    let task = Self.session.dataTask(with: http)
                    task.delegate = StreamReceiver(kind: config.kind, continuation: continuation)
                    handle.start(task)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}

/// Makes Stop reliable even when it lands before the request has been created.
private final class RequestHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var isCancelled = false

    func start(_ task: URLSessionDataTask) {
        lock.withLock {
            guard !isCancelled else { return }
            self.task = task
            task.resume()
        }
    }

    func cancel() {
        lock.withLock {
            isCancelled = true
            task?.cancel()
        }
    }
}

/// Called on the session's serial delegate queue.
private final class StreamReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let continuation: AsyncThrowingStream<String, any Error>.Continuation
    private let decoder: StreamDecoder
    private var events = SSEDecoder()
    private var status = 200
    private var errorBody = Data()
    private var isComplete = false

    init(kind: ProviderKind, continuation: AsyncThrowingStream<String, any Error>.Continuation) {
        decoder = StreamDecoder(kind: kind)
        self.continuation = continuation
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        status = (response as? HTTPURLResponse)?.statusCode ?? 200
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard (200..<300).contains(status) else {
            if errorBody.count < 65_536 { errorBody.append(data) }
            return
        }
        do {
            for payload in events.feed(data) {
                switch try decoder.decode(payload) {
                case .text(let text): continuation.yield(text)
                case .completed: isComplete = true
                case nil: break
                }
            }
        } catch {
            continuation.finish(throwing: error)
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if !(200..<300).contains(status) {
            continuation.finish(throwing: ProviderError.from(status: status, body: errorBody))
        } else if isComplete {
            continuation.finish()
        } else if let error = error as? URLError {
            let retryable: Set<URLError.Code> = [.networkConnectionLost, .timedOut, .cannotConnectToHost, .dnsLookupFailed]
            continuation.finish(throwing: ProviderError(error.localizedDescription, isRetryable: retryable.contains(error.code)))
        } else {
            continuation.finish(throwing: ProviderError("The model's reply ended early.", isRetryable: true))
        }
    }

    /// A redirect could send the key somewhere the user did not choose.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

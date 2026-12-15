import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Fixed loopback destination of AnkiConnect API v1 at FooSoft/anki-connect 97979f0a0629fedca75748874742c481af98958a
// (plugin/config.json defaults; plugin/web.py serves POST /api/v1 and checks `Authorization: Bearer <apiKey>`).
public enum AnkiLoopbackEndpoint {
    public static let url = URL(string: "http://127.0.0.1:8765/api/v1")!
}

public enum AnkiHTTPError: Error, Equatable, Sendable {
    case disallowedMethod
    case transportFailure
    case timeout
    case authenticationFailed
    case httpStatus(Int)
    case redirectRejected
    case responseTooLarge
}

// Returns a transport bound to the loopback endpoint. Each call is one POST with no retries.
// Redirects are rejected, the response body is capped at maxResponseBytes, and cancelling the
// calling task cancels the underlying URLSession task.
public func ankiLoopbackTransport(
    apiKey: String? = nil,
    timeout: TimeInterval = 10,
    maxResponseBytes: Int = 1 << 20,
    makeSessionConfiguration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }
) -> AnkiAsyncTransport {
    { body in
        guard let probe = try? JSONDecoder().decode(MethodProbe.self, from: body),
              AnkiMethod(rawValue: probe.method) != nil
        else { throw AnkiHTTPError.disallowedMethod }

        var request = URLRequest(url: AnkiLoopbackEndpoint.url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body

        let configuration = makeSessionConfiguration()
        configuration.urlCache = nil
        return try await LoopbackExchange(maxResponseBytes: maxResponseBytes)
            .perform(request, configuration: configuration)
    }
}

private struct MethodProbe: Decodable { let method: String }

// One exchange per call. The session is invalidated when the exchange finishes, so no session outlives its request.
private final class LoopbackExchange: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let maxResponseBytes: Int
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<Data, Error>?
    private var cancelled = false
    private var status = 0
    private var body = Data()
    private var overflow = false

    init(maxResponseBytes: Int) {
        self.maxResponseBytes = maxResponseBytes
        super.init()
    }

    func perform(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> Data {
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if cancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let task = session.dataTask(with: request)
                self.task = task
                self.continuation = continuation
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            self.cancelExchange()
        }
    }

    private func cancelExchange() {
        lock.lock()
        cancelled = true
        let task = self.task
        let pending = continuation
        continuation = nil
        lock.unlock()
        task?.cancel()
        pending?.resume(throwing: CancellationError())
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Declining delivers the 3xx response itself, which completion reports as redirectRejected.
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if body.count + data.count > maxResponseBytes {
            overflow = true
            lock.unlock()
            dataTask.cancel()
            return
        }
        body.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        let result = outcome(error: error)
        lock.unlock()
        pending?.resume(with: result)
    }

    // Called with the lock held.
    private func outcome(error: Error?) -> Result<Data, Error> {
        if overflow { return .failure(AnkiHTTPError.responseTooLarge) }
        if let error {
            if let urlError = error as? URLError {
                switch urlError.code {
                case .cancelled: return .failure(CancellationError())
                case .timedOut: return .failure(AnkiHTTPError.timeout)
                default: return .failure(AnkiHTTPError.transportFailure)
                }
            }
            return .failure(AnkiHTTPError.transportFailure)
        }
        switch status {
        case 200..<300: return .success(body)
        case 401: return .failure(AnkiHTTPError.authenticationFailed)
        case 300..<400: return .failure(AnkiHTTPError.redirectRejected)
        case 0: return .failure(AnkiHTTPError.transportFailure)
        default: return .failure(AnkiHTTPError.httpStatus(status))
        }
    }
}

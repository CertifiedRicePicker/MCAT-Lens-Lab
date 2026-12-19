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
    case invalidConfiguration
    case invalidRPCRequest
    case disallowedMethod
    case transportFailure
    case timeout
    case authenticationFailed
    case httpStatus(Int)
    case redirectRejected
    case responseTooLarge
}

// Returns a transport bound to the loopback endpoint. Each call is one POST with no retries.
// `timeout` is an absolute deadline for the whole exchange. Redirects are declined, the response body is
// capped at `maxResponseBytes`, and cancelling the calling task cancels the underlying URLSession task.
public func ankiLoopbackTransport(
    apiKey: String? = nil,
    timeout: TimeInterval = 10,
    maxResponseBytes: Int = 1 << 20
) throws -> AnkiAsyncTransport {
    try makeLoopbackTransport(
        apiKey: apiKey, timeout: timeout, maxResponseBytes: maxResponseBytes,
        makeConfiguration: hardenedLoopbackConfiguration)
}

// Internal seam: tests inject a URLProtocol fixture through makeConfiguration. Production callers cannot.
func makeLoopbackTransport(
    apiKey: String?,
    timeout: TimeInterval,
    maxResponseBytes: Int,
    makeConfiguration: @escaping @Sendable () -> URLSessionConfiguration
) throws -> AnkiAsyncTransport {
    guard timeout.isFinite, timeout > 0, timeout <= 3600, maxResponseBytes > 0,
          apiKey.map({ !$0.unicodeScalars.contains(where: { $0.value <= 0x1F || $0.value == 0x7F }) }) ?? true
    else {
        throw AnkiHTTPError.invalidConfiguration
    }
    return { body in
        let envelope = try canonicalEnvelope(body)

        var request = URLRequest(url: AnkiLoopbackEndpoint.url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = envelope

        let outgoing = request
        let exchange = LoopbackExchange(maxResponseBytes: maxResponseBytes)
        return try await withThrowingTaskGroup(of: Data.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                try await exchange.perform(outgoing, makeConfiguration: makeConfiguration)
            }
            group.addTask {
                try await _Concurrency.Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw AnkiHTTPError.timeout
            }
            guard let data = try await group.next() else { throw AnkiHTTPError.transportFailure }
            return data
        }
    }
}

func hardenedLoopbackConfiguration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.urlCredentialStorage = nil
    #if canImport(Darwin)
    configuration.connectionProxyDictionary = [:]
    #endif
    return configuration
}

// The forwarded bytes are re-encoded from the validated value, never the caller's original bytes, so
// duplicate keys or other parser-dependent input cannot change what is sent. Batches and non-object
// envelopes are rejected, and so are numeric parameters, which the allowlisted methods never use.
private func canonicalEnvelope(_ body: Data) throws -> Data {
    guard let envelope = try? JSONDecoder().decode(CanonicalRPCRequest.self, from: body),
          envelope.jsonrpc == "2.0"
    else { throw AnkiHTTPError.invalidRPCRequest }
    guard AnkiMethod(rawValue: envelope.method) != nil else { throw AnkiHTTPError.disallowedMethod }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(envelope)
}

private struct CanonicalRPCRequest: Codable {
    let jsonrpc: String
    let id: Int
    let method: String
    let params: CanonicalJSON?
}

private indirect enum CanonicalJSON: Codable {
    case null
    case bool(Bool)
    case string(String)
    case array([CanonicalJSON])
    case object([String: CanonicalJSON])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([CanonicalJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: CanonicalJSON].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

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

    func perform(
        _ request: URLRequest,
        makeConfiguration: @escaping @Sendable () -> URLSessionConfiguration
    ) async throws -> Data {
        let session = URLSession(configuration: makeConfiguration(), delegate: self, delegateQueue: nil)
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

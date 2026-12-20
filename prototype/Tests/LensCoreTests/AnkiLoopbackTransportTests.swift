import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

@testable import LensCore

// Deterministic HTTP fixture injected through URLProtocol. No socket is opened and no Anki instance is contacted.
private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    struct Captured: Sendable {
        let authorization: String?
        let rpcMethod: String
        let body: Data
    }

    struct Fixture: Sendable {
        var status = 200
        var body = Data()
        var location: String?
        var error: URLError.Code?
        var hangs = false
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var captured: [Captured] = []
    nonisolated(unsafe) private static var stops = 0
    nonisolated(unsafe) private static var responder: (@Sendable (String, Int) -> Fixture)?
    nonisolated(unsafe) private static var startContinuation: AsyncStream<Void>.Continuation?
    nonisolated(unsafe) private static var stopContinuation: AsyncStream<Void>.Continuation?
    nonisolated(unsafe) private static var stopStream: AsyncStream<Void>?

    // Resets fixture state. The returned stream yields once for each response that hangs, so a test can
    // wait until a request is in flight before cancelling.
    @discardableResult
    static func reset(_ responder: @escaping @Sendable (String, Int) -> Fixture) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let (stopEvents, stopContinuation) = AsyncStream<Void>.makeStream()
        lock.lock()
        captured = []
        self.stops = 0
        self.responder = responder
        startContinuation = continuation
        self.stopContinuation = stopContinuation
        self.stopStream = stopEvents
        lock.unlock()
        return stream
    }

    // Yields once per URLProtocol.stopLoading. stopLoading runs on URLSession's queue, so tests await this
    // stream rather than reading a count that may not have been updated yet.
    static var stopEvents: AsyncStream<Void> {
        lock.lock()
        defer { lock.unlock() }
        return stopStream!
    }

    static var requests: [Captured] {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    static var stopCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return stops
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = hardenedLoopbackConfiguration()
        configuration.protocolClasses = [FixtureProtocol.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func stopLoading() {
        Self.lock.lock()
        Self.stops += 1
        let continuation = Self.stopContinuation
        Self.lock.unlock()
        continuation?.yield()
    }

    override func startLoading() {
        let body = Self.bodyData(of: request)
        let envelope = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        let method = envelope["method"] as? String ?? ""
        let id = envelope["id"] as? Int ?? 0

        Self.lock.lock()
        Self.captured.append(Captured(
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            rpcMethod: method, body: body))
        let responder = Self.responder
        let continuation = Self.startContinuation
        Self.lock.unlock()

        let fixture = responder?(method, id) ?? Fixture()
        if fixture.hangs {
            continuation?.yield()
            return
        }
        if let code = fixture.error {
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        let headers = fixture.location.map { ["Location": $0] }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: fixture.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !fixture.body.isEmpty { client?.urlProtocol(self, didLoad: fixture.body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func bodyData(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

// Fabricated Anki responses for a normal five-call assembly.
private func rpcResponse(id: Int, result: String) -> Data {
    Data(#"{"jsonrpc":"2.0","id":\#(id),"result":\#(result)}"#.utf8)
}

private let describeResult = #"{"apiMajor":1,"ankiVersion":"25.02.7","schema":{"version":1},"methods":[{"name":"api.describe","available":true,"reason":null},{"name":"collection.get","available":true,"reason":null},{"name":"decks.list","available":true,"reason":null},{"name":"decks.getCounts","available":true,"reason":null}],"limits":{"maxBatch":100}}"#
private let collectionResult = #"{"profile":"Main","session":"sess-A","scheduler":"fsrs"}"#
private let decksResult = #"[{"id":"1001","name":"Biochemistry","kind":"normal"}]"#
private let countsResult = #"{"deckId":"1001","new":5,"learning":2,"review":11,"total":18}"#

private func normalResponder(method: String, id: Int) -> FixtureProtocol.Fixture {
    let result: String
    switch method {
    case "api.describe": result = describeResult
    case "collection.get": result = collectionResult
    case "decks.list": result = decksResult
    case "decks.getCounts": result = countsResult
    default: return FixtureProtocol.Fixture(status: 500)
    }
    return FixtureProtocol.Fixture(body: rpcResponse(id: id, result: result))
}

private let describeRequest = Data(#"{"jsonrpc":"2.0","id":1,"method":"api.describe","params":{}}"#.utf8)
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let fabricatedKey = "fabricated-test-key"

@Suite(.serialized) struct AnkiLoopbackTransportTests {
    private func transport(
        key: String? = fabricatedKey, timeout: TimeInterval = 10, maxResponseBytes: Int = 1 << 20
    ) throws -> AnkiAsyncTransport {
        try makeLoopbackTransport(
            apiKey: key, timeout: timeout, maxResponseBytes: maxResponseBytes,
            makeConfiguration: { FixtureProtocol.configuration() })
    }

    @Test func normalAssemblyOverLoopbackFixtureSendsBearerOnEveryCall() async throws {
        FixtureProtocol.reset(normalResponder)
        let snapshot = try await assembleAnkiSnapshotAsync(
            deckID: "1001", retrievedAt: t0, transport: try transport())

        #expect(snapshot.profile == "Main")
        #expect(snapshot.session == "sess-A")
        #expect(snapshot.deckName == "Biochemistry")
        #expect(snapshot.counts == AnkiDeckCounts(new: 5, learning: 2, review: 11, total: 18))

        let requests = FixtureProtocol.requests
        #expect(requests.map(\.rpcMethod) == ["api.describe", "collection.get", "decks.list", "decks.getCounts", "collection.get"])
        #expect(requests.allSatisfy { $0.authorization == "Bearer \(fabricatedKey)" })
    }

    @Test func noAPIKeyOmitsAuthorizationHeader() async throws {
        FixtureProtocol.reset(normalResponder)
        _ = try await transport(key: nil)(describeRequest)
        #expect(FixtureProtocol.requests.first?.authorization == nil)
    }

    @Test func unauthorizedResponseIsAuthenticationFailure() async throws {
        FixtureProtocol.reset { _, _ in FixtureProtocol.Fixture(status: 401) }
        let call = try transport()
        await #expect(throws: AnkiHTTPError.authenticationFailed) {
            try await call(describeRequest)
        }
    }

    @Test func forbiddenOriginResponseIsHTTPStatusError() async throws {
        FixtureProtocol.reset { _, _ in FixtureProtocol.Fixture(status: 403) }
        let call = try transport()
        await #expect(throws: AnkiHTTPError.httpStatus(403)) {
            try await call(describeRequest)
        }
    }

    // Platform enforcement: URLSession's redirect delegate declines the 302, so the Location target is never
    // requested. If the delegate were not honored, URLSession would follow it and record a second request.
    @Test func platformRedirectIsDeclinedAndLocationIsNotRequested() async throws {
        FixtureProtocol.reset { _, _ in
            FixtureProtocol.Fixture(status: 302, location: "http://127.0.0.1:9999/elsewhere")
        }
        let call = try transport()
        await #expect(throws: AnkiHTTPError.redirectRejected) {
            try await call(describeRequest)
        }
        #expect(FixtureProtocol.requests.count == 1)
    }

    // Synthetic: only checks that a 3xx status without a Location is mapped to redirectRejected.
    @Test func syntheticRedirectStatusMappingWithoutLocation() async throws {
        FixtureProtocol.reset { _, _ in FixtureProtocol.Fixture(status: 307) }
        let call = try transport()
        await #expect(throws: AnkiHTTPError.redirectRejected) {
            try await call(describeRequest)
        }
    }

    @Test func connectionFailureIsTransportFailure() async throws {
        FixtureProtocol.reset { _, _ in FixtureProtocol.Fixture(error: .cannotConnectToHost) }
        let call = try transport()
        await #expect(throws: AnkiHTTPError.transportFailure) {
            try await call(describeRequest)
        }
    }

    // A stalled fixture never answers. The absolute deadline must fire, and URLSession must actually stop the
    // in-flight load (observed through URLProtocol.stopLoading), rather than merely surfacing an injected error.
    @Test func stalledExchangeTimesOutAndStopsTheURLSessionLoad() async throws {
        FixtureProtocol.reset { _, _ in FixtureProtocol.Fixture(hangs: true) }
        var stops = FixtureProtocol.stopEvents.makeAsyncIterator()
        let call = try transport(timeout: 0.3)
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: AnkiHTTPError.timeout) {
            try await call(describeRequest)
        }
        #expect(start.duration(to: clock.now) < .seconds(10))
        #expect(FixtureProtocol.requests.count == 1)
        _ = await stops.next()
    }

    // Cancellation is driven only after the fixture has received the collection.get request.
    @Test func cancellationAfterInFlightRequestStopsWithoutSubsequentCalls() async throws {
        let started = FixtureProtocol.reset { method, id in
            method == "collection.get" ? FixtureProtocol.Fixture(hangs: true) : normalResponder(method: method, id: id)
        }
        let call = try transport()
        let task = _Concurrency.Task {
            try await assembleAnkiSnapshotAsync(deckID: "1001", retrievedAt: t0, transport: call)
        }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(FixtureProtocol.requests.map(\.rpcMethod) == ["api.describe", "collection.get"])
    }

    @Test func oversizedResponseIsRejected() async throws {
        FixtureProtocol.reset { _, id in
            FixtureProtocol.Fixture(body: rpcResponse(id: id, result: #""\#(String(repeating: "x", count: 2048))""#))
        }
        let call = try transport(maxResponseBytes: 256)
        await #expect(throws: AnkiHTTPError.responseTooLarge) {
            try await call(describeRequest)
        }
    }

    @Test func malformedResponseBodyIsMalformedInterpretation() async throws {
        FixtureProtocol.reset { _, _ in FixtureProtocol.Fixture(body: Data("not json".utf8)) }
        let call = try transport()
        await #expect(throws: AnkiSnapshotError.malformedResponse(.apiDescribe)) {
            try await assembleAnkiSnapshotAsync(deckID: "1001", retrievedAt: t0, transport: call)
        }
    }

    @Test func nonAllowlistedMethodIsNeverSent() async throws {
        FixtureProtocol.reset(normalResponder)
        let call = try transport()
        let disallowed = Data(#"{"jsonrpc":"2.0","id":1,"method":"gui.showQuestion","params":{}}"#.utf8)
        await #expect(throws: AnkiHTTPError.disallowedMethod) {
            try await call(disallowed)
        }
        #expect(FixtureProtocol.requests.isEmpty)
    }

    @Test func batchEnvelopeIsRejectedBeforeAnyRequest() async throws {
        FixtureProtocol.reset(normalResponder)
        let call = try transport()
        let batch = Data(#"[{"jsonrpc":"2.0","id":1,"method":"decks.list","params":{}}]"#.utf8)
        await #expect(throws: AnkiHTTPError.invalidRPCRequest) {
            try await call(batch)
        }
        #expect(FixtureProtocol.requests.isEmpty)
    }

    // Duplicate keys: whichever value the decoder resolves to is the one validated. The bytes that reach the
    // fixture must be the canonical re-encoding of that value and never contain the other method.
    @Test func forwardedBytesAreCanonicalRerenderingOfValidatedEnvelope() async throws {
        FixtureProtocol.reset(normalResponder)
        let call = try transport()
        let duplicated = Data(#"{"jsonrpc":"2.0","id":1,"method":"gui.showQuestion","method":"decks.list","params":{"x":"y"}}"#.utf8)
        do {
            _ = try await call(duplicated)
        } catch {
            #expect(error as? AnkiHTTPError == .disallowedMethod)
            #expect(FixtureProtocol.requests.isEmpty)
            return
        }
        let sent = try #require(FixtureProtocol.requests.first)
        #expect(AnkiMethod(rawValue: sent.rpcMethod) != nil)
        #expect(!String(decoding: sent.body, as: UTF8.self).contains("gui."))
        #expect(sent.body == Data(#"{"id":1,"jsonrpc":"2.0","method":"\#(sent.rpcMethod)","params":{"x":"y"}}"#.utf8))
    }

    @Test func numericParametersAreRejectedBeforeAnyRequest() async throws {
        FixtureProtocol.reset(normalResponder)
        let call = try transport()
        let numeric = Data(#"{"jsonrpc":"2.0","id":1,"method":"decks.list","params":{"n":12345678901234567890}}"#.utf8)
        await #expect(throws: AnkiHTTPError.invalidRPCRequest) {
            try await call(numeric)
        }
        #expect(FixtureProtocol.requests.isEmpty)
    }

    @Test func nonPositiveOrNonFiniteLimitsAreInvalidConfiguration() {
        #expect(throws: AnkiHTTPError.invalidConfiguration) {
            _ = try makeLoopbackTransport(apiKey: nil, timeout: 0, maxResponseBytes: 1, makeConfiguration: { .ephemeral })
        }
        #expect(throws: AnkiHTTPError.invalidConfiguration) {
            _ = try makeLoopbackTransport(apiKey: nil, timeout: .nan, maxResponseBytes: 1, makeConfiguration: { .ephemeral })
        }
        #expect(throws: AnkiHTTPError.invalidConfiguration) {
            _ = try makeLoopbackTransport(apiKey: nil, timeout: 10, maxResponseBytes: 0, makeConfiguration: { .ephemeral })
        }
    }

    @Test func controlCharactersInAPIKeyAreInvalidConfiguration() {
        FixtureProtocol.reset(normalResponder)
        for badKey in ["tok\r\nX-Injected: 1", "tok\r", "tok\n", "tok\0", "tok\t", "tok\u{7F}"] {
            #expect(throws: AnkiHTTPError.invalidConfiguration) {
                _ = try makeLoopbackTransport(apiKey: badKey, timeout: 10, maxResponseBytes: 1024, makeConfiguration: { FixtureProtocol.configuration() })
            }
        }
        #expect(FixtureProtocol.requests.isEmpty)
    }

    @Test func hardenedConfigurationDisablesCookiesCachingAndCredentials() {
        let configuration = hardenedLoopbackConfiguration()
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.urlCache == nil)
        #expect(configuration.urlCredentialStorage == nil)
    }

    @Test func internalFixtureEndpointOnlyAcceptsLiteralLoopbackAPIV1() {
        let invalidEndpoints = [
            "https://127.0.0.1:12345/api/v1",
            "http://localhost:12345/api/v1",
            "http://0.0.0.0:12345/api/v1",
            "http://127.0.0.2:12345/api/v1",
            "http://127.0.0.1/api/v1",
            "http://127.0.0.1:12345/",
            "http://127.0.0.1:12345/api/v1?x=1",
            "http://127.0.0.1:12345/api/v1#fragment",
            "http://user:pass@127.0.0.1:12345/api/v1",
        ]
        for raw in invalidEndpoints {
            let endpoint = URL(string: raw)!
            #expect(throws: AnkiHTTPError.invalidConfiguration) {
                _ = try makeLoopbackTransport(
                    apiKey: nil, timeout: 10, maxResponseBytes: 1024,
                    endpoint: endpoint, makeConfiguration: { .ephemeral })
            }
        }
        #expect(throws: Never.self) {
            _ = try makeLoopbackTransport(
                apiKey: nil, timeout: 10, maxResponseBytes: 1024,
                endpoint: URL(string: "http://127.0.0.1:12345/api/v1")!,
                makeConfiguration: { .ephemeral })
        }
    }

    @Test func publicHTTPErrorDescriptionsAreFixedSafeText() {
        let error = AnkiHTTPError.httpStatus(503)
        #expect(error.localizedDescription == "The Anki loopback endpoint returned HTTP status 503.")
        #expect(String(describing: error) == error.localizedDescription)
        #expect(String(reflecting: error) == error.localizedDescription)
        #expect(AnkiHTTPError.redirectRejected.localizedDescription.contains("redirects are not allowed"))
    }
}

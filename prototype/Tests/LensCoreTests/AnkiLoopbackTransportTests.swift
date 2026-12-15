import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

@testable import LensCore

// Deterministic HTTP fixture injected through URLProtocol. No socket is opened and no Anki instance is contacted.
private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    struct Captured: Sendable {
        let url: URL?
        let authorization: String?
        let method: String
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
    nonisolated(unsafe) private static var responder: (@Sendable (String, Int) -> Fixture)?

    static func reset(_ responder: @escaping @Sendable (String, Int) -> Fixture) {
        lock.lock()
        captured = []
        self.responder = responder
        lock.unlock()
    }

    static var requests: [Captured] {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = Self.bodyData(of: request)
        let envelope = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        let method = envelope["method"] as? String ?? ""
        let id = envelope["id"] as? Int ?? 0

        Self.lock.lock()
        Self.captured.append(Captured(
            url: request.url, authorization: request.value(forHTTPHeaderField: "Authorization"),
            method: request.httpMethod ?? "", body: body))
        let responder = Self.responder
        Self.lock.unlock()

        let fixture = responder?(method, id) ?? Fixture()
        if fixture.hangs { return }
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
    ) -> AnkiAsyncTransport {
        ankiLoopbackTransport(
            apiKey: key, timeout: timeout, maxResponseBytes: maxResponseBytes,
            makeSessionConfiguration: { FixtureProtocol.configuration() })
    }

    @Test func normalAssemblyOverLoopbackFixtureSendsBearerOnEveryCall() async throws {
        FixtureProtocol.reset(normalResponder)
        let snapshot = try await assembleAnkiSnapshotAsync(
            deckID: "1001", retrievedAt: t0, transport: transport())

        #expect(snapshot.profile == "Main")
        #expect(snapshot.session == "sess-A")
        #expect(snapshot.deckName == "Biochemistry")
        #expect(snapshot.counts == AnkiDeckCounts(new: 5, learning: 2, review: 11, total: 18))

        let requests = FixtureProtocol.requests
        #expect(requests.count == 5)
        #expect(requests.allSatisfy { $0.url == AnkiLoopbackEndpoint.url && $0.method == "POST" })
        #expect(requests.allSatisfy { $0.authorization == "Bearer \(fabricatedKey)" })
    }

    @Test func noAPIKeyOmitsAuthorizationHeader() async throws {
        FixtureProtocol.reset(normalResponder)
        _ = try await transport(key: nil)(describeRequest)
        #expect(FixtureProtocol.requests.first?.authorization == nil)
    }

    @Test func unauthorizedResponseIsAuthenticationFailure() async {
        FixtureProtocol.reset { _, _ in FixtureProtocol.Fixture(status: 401) }
        await #expect(throws: AnkiHTTPError.authenticationFailed) {
            try await transport()(describeRequest)
        }
    }

    @Test func forbiddenOriginResponseIsHTTPStatusError() async {
        FixtureProtocol.reset { _, _ in FixtureProtocol.Fixture(status: 403) }
        await #expect(throws: AnkiHTTPError.httpStatus(403)) {
            try await transport()(describeRequest)
        }
    }

    @Test func redirectIsRejectedWithoutFollowingLocation() async {
        FixtureProtocol.reset { _, _ in
            FixtureProtocol.Fixture(status: 302, location: "http://127.0.0.1:9999/elsewhere")
        }
        await #expect(throws: AnkiHTTPError.redirectRejected) {
            try await transport()(describeRequest)
        }
        #expect(FixtureProtocol.requests.count == 1)
    }

    @Test func timeoutIsDistinctFromTransportFailure() async {
        FixtureProtocol.reset { _, _ in FixtureProtocol.Fixture(error: .timedOut) }
        await #expect(throws: AnkiHTTPError.timeout) {
            try await transport()(describeRequest)
        }
    }

    @Test func connectionFailureIsTransportFailure() async {
        FixtureProtocol.reset { _, _ in FixtureProtocol.Fixture(error: .cannotConnectToHost) }
        await #expect(throws: AnkiHTTPError.transportFailure) {
            try await transport()(describeRequest)
        }
    }

    @Test func cancellationDoesNotBlockOnAHungResponse() async {
        FixtureProtocol.reset { _, _ in FixtureProtocol.Fixture(hangs: true) }
        let call = transport()
        let task = _Concurrency.Task { try await call(describeRequest) }
        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    @Test func oversizedResponseIsRejected() async {
        FixtureProtocol.reset { method, id in
            FixtureProtocol.Fixture(body: rpcResponse(id: id, result: #""\#(String(repeating: "x", count: 2048))""#))
        }
        await #expect(throws: AnkiHTTPError.responseTooLarge) {
            try await transport(maxResponseBytes: 256)(describeRequest)
        }
    }

    @Test func malformedResponseBodyIsMalformedInterpretation() async {
        FixtureProtocol.reset { _, _ in FixtureProtocol.Fixture(body: Data("not json".utf8)) }
        await #expect(throws: AnkiSnapshotError.malformedResponse(.apiDescribe)) {
            try await assembleAnkiSnapshotAsync(deckID: "1001", retrievedAt: t0, transport: transport())
        }
    }

    @Test func nonAllowlistedMethodIsNeverSent() async {
        FixtureProtocol.reset(normalResponder)
        let disallowed = Data(#"{"jsonrpc":"2.0","id":1,"method":"gui.showQuestion","params":{}}"#.utf8)
        await #expect(throws: AnkiHTTPError.disallowedMethod) {
            try await transport()(disallowed)
        }
        #expect(FixtureProtocol.requests.isEmpty)
    }
}

#if canImport(Darwin)
import Darwin
import Foundation
import Testing

@testable import LensCore

// A minimal synthetic HTTP fixture bound only to literal IPv4 loopback on an ephemeral port.
// It never binds 0.0.0.0 or port 8765, and it never uses an Anki installation or collection.
private final class LoopbackHTTPFixture: @unchecked Sendable {
    enum Mode: Sendable {
        case rpc
        case redirect(URL)
        case stall
        case partial
        case chunkedDrip(totalBytes: Int, chunkBytes: Int, delayMicroseconds: UInt32)
        case rawBody(Data)
    }

    struct CapturedRequest: Sendable {
        let httpMethod: String
        let path: String
        let authorization: String?
        let body: Data
        let rpcMethod: String
        let rpcID: Int
    }

    enum FixtureError: Error {
        case socket(String)
        case identity(String)
    }

    let port: UInt16
    let boundAddress: String

    private let stateLock = NSLock()
    private var mode: Mode
    private var running = true
    private var listenerFD: Int32 = -1
    private var requestsStorage: [CapturedRequest] = []
    private var activeConnectionCount = 0
    private var closedConnectionCountStorage = 0
    private var clientFDs: Set<Int32> = []
    private var streamingBytesWrittenStorage = 0
    private let group = DispatchGroup()

    var url: URL { URL(string: "http://127.0.0.1:\(port)/api/v1")! }

    var requestCount: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return requestsStorage.count
    }

    var requests: [CapturedRequest] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return requestsStorage
    }

    var activeConnections: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeConnectionCount
    }

    var closedConnections: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return closedConnectionCountStorage
    }

    var streamingBytesWritten: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return streamingBytesWrittenStorage
    }

    var isListening: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running && listenerFD >= 0
    }

    init(mode: Mode) throws {
        self.mode = mode

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw FixtureError.socket("socket errno \(errno)") }

        var reuse: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            let code = errno
            close(fd)
            throw FixtureError.socket("SO_REUSEADDR errno \(code)")
        }

        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = 0
        local.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindResult = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let code = errno
            close(fd)
            throw FixtureError.socket("bind errno \(code)")
        }
        guard listen(fd, 64) == 0 else {
            let code = errno
            close(fd)
            throw FixtureError.socket("listen errno \(code)")
        }

        var bound = sockaddr_in()
        var boundLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &boundLength)
            }
        }
        guard nameResult == 0 else {
            let code = errno
            close(fd)
            throw FixtureError.identity("getsockname errno \(code)")
        }
        let host = String(cString: inet_ntoa(bound.sin_addr))
        let boundPort = UInt16(bigEndian: bound.sin_port)
        guard host == "127.0.0.1", boundPort > 0, boundPort != 8765 else {
            close(fd)
            throw FixtureError.identity("unexpected listener \(host):\(boundPort)")
        }

        self.listenerFD = fd
        self.boundAddress = host
        self.port = boundPort

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.acceptLoop(fd: fd)
        }
    }

    deinit {
        stop()
    }

    func setMode(_ newMode: Mode) {
        stateLock.lock()
        mode = newMode
        stateLock.unlock()
    }

    func stop() {
        stateLock.lock()
        if !running {
            stateLock.unlock()
            return
        }
        running = false
        let clients = Array(clientFDs)
        let descriptor = listenerFD
        listenerFD = -1
        stateLock.unlock()

        for client in clients {
            shutdown(client, SHUT_RDWR)
        }
        _ = group.wait(timeout: .now() + 3)
        if descriptor >= 0 {
            close(descriptor)
        }
    }

    private func acceptLoop(fd: Int32) {
        defer { group.leave() }
        while true {
            stateLock.lock()
            let shouldRun = running
            stateLock.unlock()
            if !shouldRun { return }

            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, 50)
            if ready <= 0 { continue }

            var peer = sockaddr_in()
            var peerLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &peer) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    accept(fd, $0, &peerLength)
                }
            }
            if client < 0 { continue }

            stateLock.lock()
            guard running else {
                stateLock.unlock()
                close(client)
                return
            }
            activeConnectionCount += 1
            clientFDs.insert(client)
            let currentMode = mode
            group.enter()
            stateLock.unlock()

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { close(client); return }
                self.handleConnection(client, mode: currentMode)
            }
        }
    }

    private func handleConnection(_ fd: Int32, mode: Mode) {
        defer {
            close(fd)
            stateLock.lock()
            clientFDs.remove(fd)
            activeConnectionCount -= 1
            closedConnectionCountStorage += 1
            stateLock.unlock()
            group.leave()
        }

        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))

        guard let request = readRequest(fd: fd) else { return }
        stateLock.lock()
        requestsStorage.append(request)
        stateLock.unlock()

        switch mode {
        case .rpc:
            let response = rpcResponse(method: request.rpcMethod, id: request.rpcID)
            _ = sendResponse(fd: fd, status: 200, reason: "OK", headers: [("Content-Type", "application/json")], body: response)
        case .rawBody(let body):
            _ = sendResponse(fd: fd, status: 200, reason: "OK", headers: [("Content-Type", "application/json")], body: body)
        case .redirect(let target):
            _ = sendResponse(fd: fd, status: 302, reason: "Found", headers: [("Location", target.absoluteString)], body: Data())
        case .partial:
            let head = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 256\r\nConnection: close\r\n\r\n".utf8)
            _ = writeAll(fd, head)
            _ = writeAll(fd, Data(repeating: UInt8(ascii: "x"), count: 16))
        case .stall:
            waitForPeerClose(fd: fd)
        case .chunkedDrip(let totalBytes, let chunkBytes, let delayMicroseconds):
            sendChunkedDrip(
                fd: fd, totalBytes: totalBytes, chunkBytes: chunkBytes, delayMicroseconds: delayMicroseconds)
        }
    }

    private func waitForPeerClose(fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 32)
        while true {
            stateLock.lock()
            let shouldRun = running
            stateLock.unlock()
            if !shouldRun { return }

            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, 50)
            if ready <= 0 { continue }
            let count = buffer.withUnsafeMutableBytes { raw in
                recv(fd, raw.baseAddress, raw.count, 0)
            }
            if count <= 0 { return }
        }
    }

    private func sendChunkedDrip(fd: Int32, totalBytes: Int, chunkBytes: Int, delayMicroseconds: UInt32) {
        let head = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n".utf8)
        guard writeAll(fd, head) else { return }

        let payload = Data(repeating: UInt8(ascii: "x"), count: chunkBytes)
        let crlf = Data("\r\n".utf8)
        var written = 0
        while written < totalBytes {
            stateLock.lock()
            let shouldRun = running
            stateLock.unlock()
            if !shouldRun { return }

            let current = min(chunkBytes, totalBytes - written)
            let prefix = Data("\(String(current, radix: 16))\r\n".utf8)
            guard writeAll(fd, prefix),
                  writeAll(fd, Data(payload.prefix(current))),
                  writeAll(fd, crlf)
            else { return }
            written += current
            stateLock.lock()
            streamingBytesWrittenStorage = max(streamingBytesWrittenStorage, written)
            stateLock.unlock()
            if delayMicroseconds > 0 {
                usleep(delayMicroseconds)
            }
        }
        _ = writeAll(fd, Data("0\r\n\r\n".utf8))
    }

    private func readRequest(fd: Int32) -> CapturedRequest? {
        let separator = Data("\r\n\r\n".utf8)
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)

        while received.range(of: separator) == nil {
            let count = buffer.withUnsafeMutableBytes { raw in
                recv(fd, raw.baseAddress, raw.count, 0)
            }
            if count <= 0 { return nil }
            received.append(buffer, count: count)
            if received.count > 131_072 { return nil }
        }
        guard let headerRange = received.range(of: separator) else { return nil }
        let head = String(decoding: received.subdata(in: 0..<headerRange.lowerBound), as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let requestLine = (lines.first ?? "").split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        let httpMethod = String(requestLine[0])
        let path = String(requestLine[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        if headers["expect"]?.lowercased() == "100-continue" {
            _ = writeAll(fd, Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        var body = Data(received[headerRange.upperBound...])
        while body.count < contentLength {
            let count = buffer.withUnsafeMutableBytes { raw in
                recv(fd, raw.baseAddress, raw.count, 0)
            }
            if count <= 0 { return nil }
            body.append(buffer, count: count)
        }
        if body.count > contentLength {
            body = Data(body.prefix(contentLength))
        }

        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        return CapturedRequest(
            httpMethod: httpMethod,
            path: path,
            authorization: headers["authorization"],
            body: body,
            rpcMethod: object?["method"] as? String ?? "",
            rpcID: object?["id"] as? Int ?? 0)
    }

    private func sendResponse(
        fd: Int32, status: Int, reason: String, headers: [(String, String)], body: Data
    ) -> Bool {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        for (name, value) in headers {
            head += "\(name): \(value)\r\n"
        }
        head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        guard writeAll(fd, Data(head.utf8)) else { return false }
        return body.isEmpty || writeAll(fd, body)
    }

    @discardableResult
    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let sent = send(fd, base.advanced(by: offset), raw.count - offset, 0)
                if sent > 0 {
                    offset += sent
                } else if sent < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }
}

private func rpcResponse(method: String, id: Int) -> Data {
    let result: String
    switch method {
    case "api.describe": result = qualDescribeResult
    case "collection.get": result = qualCollectionResult
    case "decks.list": result = qualDecksResult
    case "decks.getCounts": result = qualCountsResult
    default: result = "{}"
    }
    return Data(#"{"jsonrpc":"2.0","id":\#(id),"result":\#(result)}"#.utf8)
}

private let qualDescribeResult = #"{"apiMajor":1,"ankiVersion":"25.02.7","schema":{"version":1},"methods":[{"name":"api.describe","available":true,"reason":null},{"name":"collection.get","available":true,"reason":null},{"name":"decks.list","available":true,"reason":null},{"name":"decks.getCounts","available":true,"reason":null}],"limits":{"maxBatch":100}}"#
private let qualCollectionResult = #"{"profile":"Main","session":"sess-A","scheduler":"fsrs"}"#
private let qualDecksResult = #"[{"id":"1001","name":"Biochemistry","kind":"normal"}]"#
private let qualCountsResult = #"{"deckId":"1001","new":5,"learning":2,"review":11,"total":18}"#

private let qualDescribeRequest = Data(#"{"jsonrpc":"2.0","id":1,"method":"api.describe","params":{}}"#.utf8)
private let qualRetrievedAt = Date(timeIntervalSince1970: 1_800_000_000)
private let qualAPIKey = "fabricated-test-key"

private func qualTransport(
    server: LoopbackHTTPFixture,
    apiKey: String? = qualAPIKey,
    timeout: TimeInterval = 5,
    maxResponseBytes: Int = 1 << 20
) throws -> AnkiAsyncTransport {
    try makeLoopbackTransport(
        apiKey: apiKey,
        timeout: timeout,
        maxResponseBytes: maxResponseBytes,
        endpoint: server.url,
        makeConfiguration: hardenedLoopbackConfiguration)
}

private func waitUntil(
    timeout: Duration = .seconds(8),
    _ condition: @escaping @Sendable () -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if condition() { return true }
        try? await _Concurrency.Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

private func canConnect(host: String, port: UInt16) -> Bool {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr = in_addr(s_addr: inet_addr(host))
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    return result == 0
}

private func jsonObject(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

@Suite(.serialized) struct AnkiLoopbackQualificationTests {
    @Test func realLoopbackSnapshotAssemblyPreservesSessionAndRequestBoundaries() async throws {
        let server = try LoopbackHTTPFixture(mode: .rpc)
        defer { server.stop() }

        // Verify fixture listener identity and isolation before sending any request.
        #expect(server.boundAddress == "127.0.0.1")
        #expect(server.port > 0)
        #expect(server.port != 8765)
        #expect(server.url.host == "127.0.0.1")
        #expect(server.url.port == Int(server.port))

        let snapshot = try await assembleAnkiSnapshotAsync(
            deckID: "1001", retrievedAt: qualRetrievedAt, transport: try qualTransport(server: server))
        #expect(snapshot.profile == "Main")
        #expect(snapshot.session == "sess-A")
        #expect(snapshot.deckName == "Biochemistry")
        #expect(snapshot.counts == AnkiDeckCounts(new: 5, learning: 2, review: 11, total: 18))

        #expect(await waitUntil { server.closedConnections == 5 })
        let requests = server.requests
        #expect(requests.count == 5)
        #expect(requests.map(\.httpMethod) == Array(repeating: "POST", count: 5))
        #expect(requests.map(\.path) == Array(repeating: "/api/v1", count: 5))
        #expect(requests.map(\.rpcMethod) == ["api.describe", "collection.get", "decks.list", "decks.getCounts", "collection.get"])
        #expect(requests.allSatisfy { $0.authorization == "Bearer \(qualAPIKey)" })
        #expect(requests.map(\.rpcID) == [1, 2, 3, 4, 5])

        let firstCollectionParams = jsonObject(requests[1].body)["params"] as? [String: Any]
        #expect(firstCollectionParams?.isEmpty == true)
        for index in [2, 3, 4] {
            let params = jsonObject(requests[index].body)["params"] as? [String: Any]
            #expect(params?["session"] as? String == "sess-A")
        }
        #expect(server.activeConnections == 0)
    }

    @Test func reviewsListIsRejectedBeforeAnyLoopbackRequest() async throws {
        let server = try LoopbackHTTPFixture(mode: .rpc)
        defer { server.stop() }
        let call = try qualTransport(server: server)
        let reviewsList = Data(#"{"jsonrpc":"2.0","id":1,"method":"reviews.list","params":{}}"#.utf8)
        await #expect(throws: AnkiHTTPError.disallowedMethod) {
            try await call(reviewsList)
        }
        #expect(server.requestCount == 0)
        #expect(server.activeConnections == 0)
    }

    @Test func fixtureListenerIdentityAndCleanup() async throws {
        let server = try LoopbackHTTPFixture(mode: .rpc)
        let port = server.port
        #expect(server.boundAddress == "127.0.0.1")
        #expect(port != 8765)
        #expect(server.isListening)

        let call = try qualTransport(server: server)
        let data = try await call(qualDescribeRequest)
        #expect(String(decoding: data, as: UTF8.self).contains("\"apiMajor\":1"))
        #expect(await waitUntil { server.closedConnections == 1 })

        server.stop()
        #expect(!server.isListening)
        #expect(server.activeConnections == 0)
        #expect(!canConnect(host: "127.0.0.1", port: port))
    }

    @Test func realLoopbackStalledResponseTimesOutAndClosesConnection() async throws {
        let server = try LoopbackHTTPFixture(mode: .stall)
        defer { server.stop() }
        let call = try qualTransport(server: server, timeout: 0.25)
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: AnkiHTTPError.timeout) {
            try await call(qualDescribeRequest)
        }
        #expect(start.duration(to: clock.now) < .seconds(3))
        #expect(server.requestCount == 1)
        #expect(await waitUntil { server.closedConnections == 1 && server.activeConnections == 0 })

        server.setMode(.rpc)
        let data = try await call(qualDescribeRequest)
        #expect(String(decoding: data, as: UTF8.self).contains("\"apiMajor\":1"))
        #expect(await waitUntil { server.closedConnections == 2 })
    }

    @Test func cancelledInFlightRequestReturnsAndClosesConnection() async throws {
        let server = try LoopbackHTTPFixture(mode: .stall)
        defer { server.stop() }
        let call = try qualTransport(server: server)
        let task = _Concurrency.Task { try await call(qualDescribeRequest) }
        #expect(await waitUntil { server.requestCount == 1 })
        let clock = ContinuousClock()
        let cancelTime = clock.now
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(cancelTime.duration(to: clock.now) < .seconds(3))
        #expect(await waitUntil { server.closedConnections == 1 && server.activeConnections == 0 })

        server.setMode(.rpc)
        _ = try await call(qualDescribeRequest)
        #expect(await waitUntil { server.closedConnections == 2 })
    }

    @Test func repeatedCancelledRequestsDoNotAccumulateConnectionsOrTasks() async throws {
        let requestTotal = 20
        let server = try LoopbackHTTPFixture(mode: .stall)
        defer { server.stop() }
        let call = try qualTransport(server: server)
        let tasks = (0..<requestTotal).map { _ in
            _Concurrency.Task { try await call(qualDescribeRequest) }
        }
        #expect(await waitUntil(timeout: .seconds(10)) {
            server.requestCount == requestTotal && server.activeConnections == requestTotal
        })

        for task in tasks { task.cancel() }
        for task in tasks {
            await #expect(throws: CancellationError.self) {
                _ = try await task.value
            }
        }
        #expect(await waitUntil(timeout: .seconds(10)) {
            server.closedConnections == requestTotal && server.activeConnections == 0
        })
        #expect(server.closedConnections == requestTotal)
        #expect(server.activeConnections == 0)

        server.setMode(.rpc)
        _ = try await call(qualDescribeRequest)
        #expect(await waitUntil { server.closedConnections == requestTotal + 1 })
    }

    @Test func redirectToSyntheticDecoyListenerIsDeclined() async throws {
        let decoy = try LoopbackHTTPFixture(mode: .rpc)
        defer { decoy.stop() }
        let server = try LoopbackHTTPFixture(mode: .redirect(decoy.url))
        defer { server.stop() }

        let call = try qualTransport(server: server)
        await #expect(throws: AnkiHTTPError.redirectRejected) {
            try await call(qualDescribeRequest)
        }
        #expect(server.requestCount == 1)
        #expect(decoy.requestCount == 0)
        #expect(await waitUntil { server.closedConnections == 1 })
        #expect(decoy.activeConnections == 0)
    }

    @Test func partialContentLengthResponseFailsSafely() async throws {
        let server = try LoopbackHTTPFixture(mode: .partial)
        defer { server.stop() }
        let call = try qualTransport(server: server)
        await #expect(throws: AnkiHTTPError.transportFailure) {
            try await call(qualDescribeRequest)
        }
        #expect(server.requestCount == 1)
        #expect(await waitUntil { server.closedConnections == 1 })
    }

    @Test func oversizedChunkedResponseStopsDuringReceipt() async throws {
        let totalBytes = 8 * 1024 * 1024
        let chunkBytes = 16 * 1024
        let server = try LoopbackHTTPFixture(mode: .chunkedDrip(
            totalBytes: totalBytes, chunkBytes: chunkBytes, delayMicroseconds: 3000))
        defer { server.stop() }
        let call = try qualTransport(server: server, maxResponseBytes: 64 * 1024)
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: AnkiHTTPError.responseTooLarge) {
            try await call(qualDescribeRequest)
        }
        let elapsed = start.duration(to: clock.now)
        // The full paced stream would take about 1.5 s; the receipt-time cap must reject far sooner.
        #expect(elapsed < .seconds(1))
        #expect(await waitUntil { server.closedConnections == 1 })
        #expect(server.streamingBytesWritten > 0)
        #expect(server.streamingBytesWritten < totalBytes / 2)
    }

    @Test func responseSizeBoundaryAcceptsExactLimitAndRejectsOneByteMore() async throws {
        let body = Data(repeating: UInt8(ascii: "x"), count: 256)
        let server = try LoopbackHTTPFixture(mode: .rawBody(body))
        defer { server.stop() }
        let exact = try qualTransport(server: server, maxResponseBytes: body.count)
        let accepted = try await exact(qualDescribeRequest)
        #expect(accepted == body)
        #expect(await waitUntil { server.closedConnections == 1 })

        let below = try qualTransport(server: server, maxResponseBytes: body.count - 1)
        await #expect(throws: AnkiHTTPError.responseTooLarge) {
            try await below(qualDescribeRequest)
        }
        #expect(await waitUntil { server.closedConnections == 2 })
    }

    @Test func hardenedConfigurationDisablesProxyRoutingOnDarwin() {
        let configuration = hardenedLoopbackConfiguration()
        #expect(configuration.connectionProxyDictionary?.isEmpty == true)
    }
}
#endif

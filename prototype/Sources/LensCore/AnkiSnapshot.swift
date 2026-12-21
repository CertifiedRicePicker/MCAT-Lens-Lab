import Foundation

// Read-only interpretation of AnkiConnect API v1 (JSON-RPC 2.0) snapshots over an injected transport.
// No networking, persistence, polling, study-time estimates or forecasts.
// Field names follow the verified upstream contract at FooSoft/anki-connect 97979f0a0629fedca75748874742c481af98958a.
// Live compatibility with a running Anki instance and the distributed add-on remains unverified.

public enum AnkiMethod: String, CaseIterable, Sendable {
    case apiDescribe = "api.describe"
    case collectionGet = "collection.get"
    case decksList = "decks.list"
    case decksGetCounts = "decks.getCounts"
}

// Receives one serialized JSON-RPC request and returns one raw response body.
public typealias AnkiTransport = @Sendable (Data) throws -> Data

// Asynchronous counterpart for I/O-backed transports. Synchronous synthetic transports also satisfy this type.
public typealias AnkiAsyncTransport = @Sendable (Data) async throws -> Data

// A positive decimal string representing a signed 64-bit integer, in canonical form (no sign, no leading zeros).
public struct AnkiEntityID: Equatable, Hashable, Sendable {
    public let rawValue: String

    public init?(_ rawValue: String) {
        guard let first = rawValue.first, first != "0",
              rawValue.allSatisfy({ ("0"..."9").contains($0) }),
              let value = Int64(rawValue), value > 0
        else { return nil }
        self.rawValue = rawValue
    }
}

public enum AnkiScheduler: String, Equatable, Sendable { case sm2, fsrs }

public struct AnkiDeckCounts: Equatable, Sendable {
    public let new: Int
    public let learning: Int
    public let review: Int
    public let total: Int
}

public struct AnkiSnapshot: Equatable, Sendable {
    // Internal collection identity diagnostics; not public so a UI cannot directly display profile or session IDs.
    let profile: String
    let session: String
    public let scheduler: AnkiScheduler
    public let deckID: AnkiEntityID
    public let deckName: String
    // Reported with includeChildren=true and kept per deck; parent and child counts are never summed.
    public let counts: AnkiDeckCounts
    public let retrievedAt: Date

    public func age(at now: Date) -> TimeInterval { now.timeIntervalSince(retrievedAt) }
}

extension AnkiSnapshot: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "AnkiSnapshot(deckID: \(deckID.rawValue), scheduler: \(scheduler.rawValue), counts: new \(counts.new), learning \(counts.learning), review \(counts.review), total \(counts.total), retrievedAt: \(retrievedAt.timeIntervalSince1970))"
    }
    public var debugDescription: String { description }
}

// Diagnostic detail is internal so raw upstream messages and identifiers are not part of the
// public error surface. The public error exposes only a fixed UI-safe summary.
public struct AnkiSnapshotError: Error, Equatable, Sendable {
    public let summary: String
    private let diagnostic: Diagnostic

    // Typed invalidation signal for callers of the privacy-preserving wrapper.
    // Raw diagnostics stay private, and callers must not parse the summary text.
    public var requiresCollectionIdentityInvalidation: Bool {
        switch diagnostic {
        case .staleSession, .collectionChanged:
            return true
        default:
            return false
        }
    }

    private enum Diagnostic: Equatable, Sendable {
        case invalidDeckID
        case unsupportedAPIVersion(Int)
        case missingCapability(String)
        case unsupportedScheduler(String)
        case malformedResponse(AnkiMethod)
        case responseIDMismatch(expected: Int, actual: Int?)
        case apiError(code: Int, message: String)
        case duplicateDeck(id: String)
        case missingDeck(id: String)
        case nonNormalDeck(id: String)
        case deckIDMismatch(expected: String, actual: String)
        case negativeCount
        case staleSession
        case collectionChanged

        var safeDescription: String {
            switch self {
            case .invalidDeckID:
                return "The deck identifier is invalid."
            case .unsupportedAPIVersion(let major):
                return "The AnkiConnect API version is not supported (major \(major))."
            case .missingCapability:
                return "A required AnkiConnect capability is unavailable."
            case .unsupportedScheduler:
                return "The collection uses an unsupported scheduler."
            case .malformedResponse(let method):
                return "The \(method.rawValue) response is malformed."
            case .responseIDMismatch:
                return "A response identifier did not match its request."
            case .apiError(let code, _):
                return "AnkiConnect returned an API error (code \(code))."
            case .duplicateDeck:
                return "The deck list contains duplicate deck identifiers."
            case .missingDeck:
                return "The requested deck was not found."
            case .nonNormalDeck:
                return "The requested deck is not a normal deck."
            case .deckIDMismatch:
                return "The returned deck identifier did not match the request."
            case .negativeCount:
                return "The deck counts contained a negative value."
            case .staleSession:
                return "The collection session changed during snapshot assembly. Retry the request."
            case .collectionChanged:
                return "The collection changed during snapshot assembly. Retry the request."
            }
        }
    }

    private init(_ diagnostic: Diagnostic) {
        self.diagnostic = diagnostic
        self.summary = diagnostic.safeDescription
    }

    static var invalidDeckID: Self { Self(.invalidDeckID) }
    static func unsupportedAPIVersion(_ major: Int) -> Self { Self(.unsupportedAPIVersion(major)) }
    static func missingCapability(_ name: String) -> Self { Self(.missingCapability(name)) }
    static func unsupportedScheduler(_ scheduler: String) -> Self { Self(.unsupportedScheduler(scheduler)) }
    static func malformedResponse(_ method: AnkiMethod) -> Self { Self(.malformedResponse(method)) }
    static func responseIDMismatch(expected: Int, actual: Int?) -> Self {
        Self(.responseIDMismatch(expected: expected, actual: actual))
    }
    static func apiError(code: Int, message: String) -> Self {
        Self(.apiError(code: code, message: message))
    }
    static func duplicateDeck(id: String) -> Self { Self(.duplicateDeck(id: id)) }
    static func missingDeck(id: String) -> Self { Self(.missingDeck(id: id)) }
    static func nonNormalDeck(id: String) -> Self { Self(.nonNormalDeck(id: id)) }
    static func deckIDMismatch(expected: String, actual: String) -> Self {
        Self(.deckIDMismatch(expected: expected, actual: actual))
    }
    static var negativeCount: Self { Self(.negativeCount) }
    static var staleSession: Self { Self(.staleSession) }
    static var collectionChanged: Self { Self(.collectionChanged) }
}

extension AnkiSnapshotError: LocalizedError, CustomStringConvertible, CustomDebugStringConvertible {
    public var errorDescription: String? { summary }
    public var description: String { summary }
    public var debugDescription: String { summary }
}

// Assembles one snapshot with sequential calls, all bound to the initial collection session.
// The final collection.get must return the same session and identity, so a change during assembly is rejected.
public func assembleAnkiSnapshot(
    deckID: String,
    retrievedAt: Date,
    transport: @escaping AnkiTransport
) throws -> AnkiSnapshot {
    let requested = try requestedDeckID(deckID)
    var rpc = RPCClient(transport: transport)

    let describe = try rpc.call(.apiDescribe, params: NoParams(), as: DescribeWire.self)
    try validateDescribe(describe)

    let initial = try identity(try rpc.call(.collectionGet, params: SessionParams(session: nil), as: CollectionWire.self))
    let decks = try rpc.call(.decksList, params: SessionParams(session: initial.session), as: [DeckWire].self)
    let deck = try selectDeck(decks, requested: requested)

    let counts = try rpc.call(
        .decksGetCounts,
        params: DeckCountsParams(deck: DeckSelector(id: requested.rawValue), session: initial.session),
        as: CountsWire.self
    )
    try checkReturnedDeck(counts, requested: requested)

    let final = try identity(try rpc.call(.collectionGet, params: SessionParams(session: initial.session), as: CollectionWire.self))
    return try finishSnapshot(
        requested: requested, deck: deck, counts: counts, initial: initial, final: final, retrievedAt: retrievedAt)
}

// Same sequence and validation as assembleAnkiSnapshot, driven by an asynchronous transport.
// The caller's task owns cancellation: a cancelled task stops before the next request.
public func assembleAnkiSnapshotAsync(
    deckID: String,
    retrievedAt: Date,
    transport: @escaping AnkiAsyncTransport
) async throws -> AnkiSnapshot {
    let requested = try requestedDeckID(deckID)
    var rpc = AsyncRPCClient(transport: transport)

    let describe = try await rpc.call(.apiDescribe, params: NoParams(), as: DescribeWire.self)
    try validateDescribe(describe)

    let initial = try identity(try await rpc.call(.collectionGet, params: SessionParams(session: nil), as: CollectionWire.self))
    let decks = try await rpc.call(.decksList, params: SessionParams(session: initial.session), as: [DeckWire].self)
    let deck = try selectDeck(decks, requested: requested)

    let counts = try await rpc.call(
        .decksGetCounts,
        params: DeckCountsParams(deck: DeckSelector(id: requested.rawValue), session: initial.session),
        as: CountsWire.self
    )
    try checkReturnedDeck(counts, requested: requested)

    let final = try identity(try await rpc.call(.collectionGet, params: SessionParams(session: initial.session), as: CollectionWire.self))
    return try finishSnapshot(
        requested: requested, deck: deck, counts: counts, initial: initial, final: final, retrievedAt: retrievedAt)
}

private func requestedDeckID(_ raw: String) throws -> AnkiEntityID {
    guard let id = AnkiEntityID(raw) else { throw AnkiSnapshotError.invalidDeckID }
    return id
}

private func validateDescribe(_ describe: DescribeWire) throws {
    guard !describe.ankiVersion.isEmpty else { throw AnkiSnapshotError.malformedResponse(.apiDescribe) }
    guard describe.apiMajor == 1 else { throw AnkiSnapshotError.unsupportedAPIVersion(describe.apiMajor) }
    for required in [AnkiMethod.apiDescribe, .collectionGet, .decksList, .decksGetCounts] {
        let matches = describe.methods.filter { $0.name == required.rawValue }
        guard matches.count <= 1 else { throw AnkiSnapshotError.malformedResponse(.apiDescribe) }
        guard let method = matches.first, method.available else {
            throw AnkiSnapshotError.missingCapability(required.rawValue)
        }
    }
}

private func selectDeck(_ decks: [DeckWire], requested: AnkiEntityID) throws -> DeckWire {
    guard decks.allSatisfy({ AnkiEntityID($0.id) != nil }) else {
        throw AnkiSnapshotError.malformedResponse(.decksList)
    }
    let matches = decks.filter { $0.id == requested.rawValue }
    guard matches.count <= 1 else { throw AnkiSnapshotError.duplicateDeck(id: requested.rawValue) }
    guard let deck = matches.first else { throw AnkiSnapshotError.missingDeck(id: requested.rawValue) }
    guard deck.kind == "normal" else { throw AnkiSnapshotError.nonNormalDeck(id: requested.rawValue) }
    guard !deck.name.isEmpty else { throw AnkiSnapshotError.malformedResponse(.decksList) }
    return deck
}

private func checkReturnedDeck(_ wire: CountsWire, requested: AnkiEntityID) throws {
    guard let returnedID = wire.deckId else { throw AnkiSnapshotError.malformedResponse(.decksGetCounts) }
    guard returnedID == requested.rawValue else {
        throw AnkiSnapshotError.deckIDMismatch(expected: requested.rawValue, actual: returnedID)
    }
}

private func finishSnapshot(
    requested: AnkiEntityID,
    deck: DeckWire,
    counts: CountsWire,
    initial: CollectionIdentity,
    final: CollectionIdentity,
    retrievedAt: Date
) throws -> AnkiSnapshot {
    guard final.session == initial.session else { throw AnkiSnapshotError.staleSession }
    guard final.profile == initial.profile, final.scheduler == initial.scheduler else {
        throw AnkiSnapshotError.collectionChanged
    }
    return AnkiSnapshot(
        profile: initial.profile,
        session: initial.session,
        scheduler: initial.scheduler,
        deckID: requested,
        deckName: deck.name,
        counts: try validate(counts),
        retrievedAt: retrievedAt
    )
}

private struct RPCRequest<Params: Encodable>: Encodable {
    let jsonrpc = "2.0"
    let id: Int
    let method: String
    let params: Params
}

// Exactly one of `result` or `error` must be present as a non-null value; absent and explicit null are both rejected.
private struct RPCResponse<Payload: Decodable>: Decodable {
    struct Failure: Decodable {
        let code: Int
        let message: String
    }
    enum Keys: String, CodingKey { case jsonrpc, id, result, error }

    let jsonrpc: String
    let id: Int?
    let payload: Payload?
    let failure: Failure?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        jsonrpc = try container.decode(String.self, forKey: .jsonrpc)
        id = try container.decodeIfPresent(Int.self, forKey: .id)
        let hasResult = container.contains(.result)
        guard hasResult != container.contains(.error) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "exactly one of result or error is required"))
        }
        var mutable = container
        if hasResult {
            guard try !mutable.decodeNil(forKey: .result) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "result is null"))
            }
            payload = try container.decode(Payload.self, forKey: .result)
            failure = nil
        } else {
            guard try !mutable.decodeNil(forKey: .error) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "error is null"))
            }
            failure = try container.decode(Failure.self, forKey: .error)
            payload = nil
        }
    }
}

private func encodeRPCRequest<Params: Encodable>(_ method: AnkiMethod, id: Int, params: Params) throws -> Data {
    try JSONEncoder().encode(RPCRequest(id: id, method: method.rawValue, params: params))
}

private func decodeRPCResponse<Payload: Decodable>(
    _ raw: Data, id: Int, method: AnkiMethod, as: Payload.Type
) throws -> Payload {
    guard let response = try? JSONDecoder().decode(RPCResponse<Payload>.self, from: raw),
          response.jsonrpc == "2.0"
    else { throw AnkiSnapshotError.malformedResponse(method) }
    guard response.id == id else {
        throw AnkiSnapshotError.responseIDMismatch(expected: id, actual: response.id)
    }
    if let failure = response.failure {
        // AnkiConnect reserves code 1005 for staleSession, including collection-scoped reads.
        if failure.code == 1005 {
            throw AnkiSnapshotError.staleSession
        }
        throw AnkiSnapshotError.apiError(code: failure.code, message: failure.message)
    }
    guard let payload = response.payload else { throw AnkiSnapshotError.malformedResponse(method) }
    return payload
}

private struct RPCClient {
    let transport: AnkiTransport
    private var lastID = 0

    init(transport: @escaping AnkiTransport) { self.transport = transport }

    mutating func call<Params: Encodable, Payload: Decodable>(
        _ method: AnkiMethod,
        params: Params,
        as: Payload.Type
    ) throws -> Payload {
        lastID += 1
        let id = lastID
        let raw = try transport(try encodeRPCRequest(method, id: id, params: params))
        return try decodeRPCResponse(raw, id: id, method: method, as: Payload.self)
    }
}

private struct AsyncRPCClient {
    let transport: AnkiAsyncTransport
    private var lastID = 0

    init(transport: @escaping AnkiAsyncTransport) { self.transport = transport }

    mutating func call<Params: Encodable, Payload: Decodable>(
        _ method: AnkiMethod,
        params: Params,
        as: Payload.Type
    ) async throws -> Payload {
        lastID += 1
        let id = lastID
        try _Concurrency.Task.checkCancellation()
        let raw = try await transport(try encodeRPCRequest(method, id: id, params: params))
        try _Concurrency.Task.checkCancellation()
        return try decodeRPCResponse(raw, id: id, method: method, as: Payload.self)
    }
}

private struct NoParams: Encodable {}

// The initial collection.get sends no session, so the key is omitted rather than sent as null.
private struct SessionParams: Encodable {
    enum Keys: CodingKey { case session }
    let session: String?

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        if let session { try container.encode(session, forKey: .session) }
    }
}

private struct DeckSelector: Encodable { let id: String }

private struct DeckCountsParams: Encodable {
    let deck: DeckSelector
    let includeChildren = true
    let session: String
}

// Accepts any JSON object, with any nested values; its contents are not interpreted.
private struct OpaqueObject: Decodable {
    private struct AnyValue: Decodable { init(from decoder: Decoder) throws {} }
    init(from decoder: Decoder) throws { _ = try [String: AnyValue](from: decoder) }
}

private struct DescribeWire: Decodable {
    struct Method: Decodable {
        let name: String
        let available: Bool
        let reason: String?
    }
    let apiMajor: Int
    let ankiVersion: String
    let schema: OpaqueObject
    let methods: [Method]
    let limits: OpaqueObject
}

private struct CollectionWire: Decodable {
    let profile: String
    let session: String
    let scheduler: String
}

private struct DeckWire: Decodable {
    let id: String
    let name: String
    let kind: String
}

// Optional so that a missing field is distinguishable from a valid zero.
private struct CountsWire: Decodable {
    let deckId: String?
    let new: Int?
    let learning: Int?
    let review: Int?
    let total: Int?
}

private struct CollectionIdentity: Equatable {
    let profile: String
    let session: String
    let scheduler: AnkiScheduler
}

private func identity(_ wire: CollectionWire) throws -> CollectionIdentity {
    guard !wire.profile.isEmpty, !wire.session.isEmpty else {
        throw AnkiSnapshotError.malformedResponse(.collectionGet)
    }
    guard let scheduler = AnkiScheduler(rawValue: wire.scheduler) else {
        throw AnkiSnapshotError.unsupportedScheduler(wire.scheduler)
    }
    return CollectionIdentity(profile: wire.profile, session: wire.session, scheduler: scheduler)
}

private func validate(_ wire: CountsWire) throws -> AnkiDeckCounts {
    guard let new = wire.new, let learning = wire.learning, let review = wire.review, let total = wire.total else {
        throw AnkiSnapshotError.malformedResponse(.decksGetCounts)
    }
    guard [new, learning, review, total].allSatisfy({ $0 >= 0 }) else { throw AnkiSnapshotError.negativeCount }
    return AnkiDeckCounts(new: new, learning: learning, review: review, total: total)
}

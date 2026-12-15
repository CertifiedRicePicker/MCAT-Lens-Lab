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
    public let profile: String
    public let session: String
    public let scheduler: AnkiScheduler
    public let deckID: AnkiEntityID
    public let deckName: String
    // Reported with includeChildren=true and kept per deck; parent and child counts are never summed.
    public let counts: AnkiDeckCounts
    public let retrievedAt: Date

    public func age(at now: Date) -> TimeInterval { now.timeIntervalSince(retrievedAt) }
}

public enum AnkiSnapshotError: Error, Equatable, Sendable {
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
}

// Assembles one snapshot with sequential calls, all bound to the initial collection session.
// The final collection.get must return the same session and identity, so a change during assembly is rejected.
public func assembleAnkiSnapshot(
    deckID: String,
    retrievedAt: Date,
    transport: @escaping AnkiTransport
) throws -> AnkiSnapshot {
    guard let requested = AnkiEntityID(deckID) else { throw AnkiSnapshotError.invalidDeckID }
    var rpc = RPCClient(transport: transport)

    let describe = try rpc.call(.apiDescribe, params: NoParams(), as: DescribeWire.self)
    guard describe.apiMajor == 1 else { throw AnkiSnapshotError.unsupportedAPIVersion(describe.apiMajor) }
    for required in [AnkiMethod.apiDescribe, .collectionGet, .decksList, .decksGetCounts] {
        guard describe.methods.contains(where: { $0.name == required.rawValue && $0.available }) else {
            throw AnkiSnapshotError.missingCapability(required.rawValue)
        }
    }

    let initial = try collectionIdentity(&rpc, session: nil)
    let decks = try rpc.call(
        .decksList, params: SessionParams(session: initial.session), as: [DeckWire].self)
    guard decks.allSatisfy({ AnkiEntityID($0.id) != nil }) else {
        throw AnkiSnapshotError.malformedResponse(.decksList)
    }
    let matches = decks.filter { $0.id == requested.rawValue }
    guard matches.count <= 1 else { throw AnkiSnapshotError.duplicateDeck(id: requested.rawValue) }
    guard let deck = matches.first else { throw AnkiSnapshotError.missingDeck(id: requested.rawValue) }
    guard deck.kind == "normal" else { throw AnkiSnapshotError.nonNormalDeck(id: requested.rawValue) }

    let wire = try rpc.call(
        .decksGetCounts,
        params: DeckCountsParams(deck: DeckSelector(id: requested.rawValue), session: initial.session),
        as: CountsWire.self
    )
    guard let returnedID = wire.deckId else { throw AnkiSnapshotError.malformedResponse(.decksGetCounts) }
    guard returnedID == requested.rawValue else {
        throw AnkiSnapshotError.deckIDMismatch(expected: requested.rawValue, actual: returnedID)
    }

    let final = try collectionIdentity(&rpc, session: initial.session)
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
        counts: try validate(wire),
        retrievedAt: retrievedAt
    )
}

private struct RPCRequest<Params: Encodable>: Encodable {
    let jsonrpc = "2.0"
    let id: Int
    let method: String
    let params: Params
}

private struct RPCResponse<Payload: Decodable>: Decodable {
    struct Failure: Decodable {
        let code: Int
        let message: String
    }
    let jsonrpc: String
    let id: Int?
    let result: Payload?
    let error: Failure?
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
        let request = try JSONEncoder().encode(RPCRequest(id: id, method: method.rawValue, params: params))
        let raw = try transport(request)
        guard let response = try? JSONDecoder().decode(RPCResponse<Payload>.self, from: raw),
              response.jsonrpc == "2.0"
        else { throw AnkiSnapshotError.malformedResponse(method) }
        guard response.id == id else {
            throw AnkiSnapshotError.responseIDMismatch(expected: id, actual: response.id)
        }
        switch (response.result, response.error) {
        case let (payload?, nil): return payload
        case let (nil, failure?): throw AnkiSnapshotError.apiError(code: failure.code, message: failure.message)
        default: throw AnkiSnapshotError.malformedResponse(method)
        }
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

// Accepts any JSON object; the upstream schema and limits are not interpreted here.
private struct OpaqueObject: Decodable {}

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

private func collectionIdentity(_ rpc: inout RPCClient, session: String?) throws -> CollectionIdentity {
    let wire = try rpc.call(.collectionGet, params: SessionParams(session: session), as: CollectionWire.self)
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

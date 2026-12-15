import Foundation

// Read-only interpretation of AnkiConnect API v1 (JSON-RPC 2.0) snapshots over an injected transport.
// No networking, persistence, polling, study-time estimates or forecasts.
// The wire field names in the Wire types below are not verified against the pinned API_V1.md type
// definitions (Description, Collection, DeckCounts were not retrievable) and must be confirmed before live use.

public enum AnkiMethod: String, CaseIterable, Sendable {
    case apiDescribe = "api.describe"
    case collectionGet = "collection.get"
    case decksList = "decks.list"
    case decksGetCounts = "decks.getCounts"
}

// Receives one serialized JSON-RPC request and returns one raw response body.
public typealias AnkiTransport = @Sendable (Data) throws -> Data

public enum AnkiScheduler: String, Equatable, Sendable { case v1, v2, v3 }

public struct AnkiDeckCounts: Equatable, Sendable {
    public let new: Int
    public let learning: Int
    public let review: Int
    public let total: Int
}

public struct AnkiSnapshot: Equatable, Sendable {
    public let collectionID: String
    public let session: String
    public let scheduler: AnkiScheduler
    public let deckID: String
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
    case negativeCount
    case inconsistentCounts
    case collectionChanged
}

// Assembles one snapshot with sequential calls. The collection identity is read before and after
// the deck calls, so a change in between is rejected instead of being mixed into one snapshot.
public func assembleAnkiSnapshot(
    deckID: String,
    retrievedAt: Date,
    transport: @escaping AnkiTransport
) throws -> AnkiSnapshot {
    guard !deckID.isEmpty else { throw AnkiSnapshotError.invalidDeckID }
    var rpc = RPCClient(transport: transport)

    let describe = try rpc.call(.apiDescribe, params: NoParams(), as: DescribeWire.self)
    guard describe.apiVersion == 1 else { throw AnkiSnapshotError.unsupportedAPIVersion(describe.apiVersion) }
    for required in [AnkiMethod.collectionGet, .decksList, .decksGetCounts]
    where !describe.methods.contains(required.rawValue) {
        throw AnkiSnapshotError.missingCapability(required.rawValue)
    }

    let before = try collectionIdentity(&rpc)
    let decks = try rpc.call(.decksList, params: NoParams(), as: [DeckWire].self)
    let matches = decks.filter { $0.id == deckID }
    guard matches.count <= 1 else { throw AnkiSnapshotError.duplicateDeck(id: deckID) }
    guard let deck = matches.first else { throw AnkiSnapshotError.missingDeck(id: deckID) }
    guard deck.kind == "normal" else { throw AnkiSnapshotError.nonNormalDeck(id: deckID) }

    let wire = try rpc.call(
        .decksGetCounts,
        params: DeckCountsParams(deck: DeckSelector(id: deckID)),
        as: CountsWire.self
    )
    guard try collectionIdentity(&rpc) == before else { throw AnkiSnapshotError.collectionChanged }

    return AnkiSnapshot(
        collectionID: before.collectionID,
        session: before.session,
        scheduler: before.scheduler,
        deckID: deck.id,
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

private struct DeckSelector: Encodable { let id: String }

private struct DeckCountsParams: Encodable {
    let deck: DeckSelector
    let includeChildren = true
}

private struct DescribeWire: Decodable {
    let apiVersion: Int
    let methods: [String]
}

private struct CollectionWire: Decodable {
    let collectionId: String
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
    let new: Int?
    let learning: Int?
    let review: Int?
    let total: Int?
}

private struct CollectionIdentity: Equatable {
    let collectionID: String
    let session: String
    let scheduler: AnkiScheduler
}

private func collectionIdentity(_ rpc: inout RPCClient) throws -> CollectionIdentity {
    let wire = try rpc.call(.collectionGet, params: NoParams(), as: CollectionWire.self)
    guard !wire.collectionId.isEmpty, !wire.session.isEmpty else {
        throw AnkiSnapshotError.malformedResponse(.collectionGet)
    }
    guard let scheduler = AnkiScheduler(rawValue: wire.scheduler) else {
        throw AnkiSnapshotError.unsupportedScheduler(wire.scheduler)
    }
    return CollectionIdentity(collectionID: wire.collectionId, session: wire.session, scheduler: scheduler)
}

private func validate(_ wire: CountsWire) throws -> AnkiDeckCounts {
    guard let new = wire.new, let learning = wire.learning, let review = wire.review, let total = wire.total else {
        throw AnkiSnapshotError.malformedResponse(.decksGetCounts)
    }
    guard [new, learning, review, total].allSatisfy({ $0 >= 0 }) else { throw AnkiSnapshotError.negativeCount }
    // Due categories cannot exceed the total reported for the same deck.
    let (partial, overflowA) = new.addingReportingOverflow(learning)
    let (sum, overflowB) = partial.addingReportingOverflow(review)
    guard !overflowA, !overflowB, sum <= total else { throw AnkiSnapshotError.inconsistentCounts }
    return AnkiDeckCounts(new: new, learning: learning, review: review, total: total)
}

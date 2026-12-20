import Foundation

// Synthetic-only, fixture-injected adapter for AnkiConnect API v1 review history.
// Upstream contract verified at FooSoft/anki-connect 97979f0a0629fedca75748874742c481af98958a.
// It uses only injected transports, does not perform network access, does not
// change the live method allowlist, and does not persist data.

public typealias AnkiReviewHistoryTransport = AnkiAsyncTransport

public enum AnkiReviewDeckMembership: String, Equatable, Sendable {
    case current
    case home
}

public enum AnkiReviewDeckReference: Equatable, Sendable {
    case id(AnkiEntityID)
    case name(String)
}

public enum AnkiReviewHistorySelector: Equatable, Sendable {
    case allHistory
    case cards([AnkiEntityID])
    case deck(AnkiReviewDeckReference, includeChildren: Bool, membership: AnkiReviewDeckMembership)
}

// Defaults are tied to the pinned upstream limits: maxPageSize=1000, snapshot
// capacity=1,000,000 IDs, and cursor lifetime=600 seconds. The default 60-second
// deadline stays well below cursor expiration. A 4 MiB response cap is generous
// for 1,000 review records while still bounding each response.
public struct AnkiReviewHistoryPolicy: Equatable, Sendable {
    public static let maxPageSize = 1000
    public static let maxSnapshotRecords = 1_000_000
    public static let maxCursorLifetimeSeconds = 600
    public static let standard = AnkiReviewHistoryPolicy(
        pageSize: 1000,
        maxPages: 1000,
        maxRecords: 1_000_000,
        maxResponseBytes: 4 * 1024 * 1024,
        maxElapsed: .seconds(60)
    )!

    public let pageSize: Int
    public let maxPages: Int
    public let maxRecords: Int
    public let maxResponseBytes: Int
    public let maxElapsed: Duration

    public init?(
        pageSize: Int = 1000,
        maxPages: Int = 1000,
        maxRecords: Int = 1_000_000,
        maxResponseBytes: Int = 4 * 1024 * 1024,
        maxElapsed: Duration = .seconds(60)
    ) {
        guard (1...AnkiReviewHistoryPolicy.maxPageSize).contains(pageSize),
              (1...AnkiReviewHistoryPolicy.maxSnapshotRecords).contains(maxPages),
              (1...AnkiReviewHistoryPolicy.maxSnapshotRecords).contains(maxRecords),
              maxResponseBytes > 0,
              maxElapsed > .zero,
              maxElapsed <= .seconds(AnkiReviewHistoryPolicy.maxCursorLifetimeSeconds)
        else { return nil }
        self.pageSize = pageSize
        self.maxPages = maxPages
        self.maxRecords = maxRecords
        self.maxResponseBytes = maxResponseBytes
        self.maxElapsed = maxElapsed
    }
}

public enum AnkiReviewHistoryIncompletenessReason: String, Equatable, Sendable {
    case currentDeckMembershipNotHistorical
    case partialStudyDayWindow
    case upstreamCursorOmittedRowsDetected
}

extension AnkiReviewHistoryIncompletenessReason: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        switch self {
        case .currentDeckMembershipNotHistorical:
            return "deck membership is current, not historical"
        case .partialStudyDayWindow:
            return "the window does not align to study-day boundaries"
        case .upstreamCursorOmittedRowsDetected:
            return "the upstream cursor detected omitted rows"
        }
    }
    public var debugDescription: String { description }
}

// .complete means no detectable incompleteness or selector limitation was found;
// snapshot consistency is still not established and is always disclosed separately.
public enum AnkiReviewHistoryStatus: Equatable, Sendable {
    case complete
    case incomplete(reasons: [AnkiReviewHistoryIncompletenessReason])
}

extension AnkiReviewHistoryStatus: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        switch self {
        case .complete:
            return "No detectable retrieval incompleteness; snapshot consistency is not established."
        case .incomplete(let reasons):
            return "Incomplete retrieval: \(reasons.map(\.description).joined(separator: "; "))."
        }
    }
    public var debugDescription: String { description }
}

public enum AnkiReviewHistoryLimitation: String, Equatable, Sendable {
    case cursorSnapshotMayOmitRemovedRows
    case snapshotConsistencyNotEstablished
    case currentDeckMembershipIsRetroactive
    case deletedCardHistoryUnavailableForCardAndDeckSelectors
}

extension AnkiReviewHistoryLimitation: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        switch self {
        case .cursorSnapshotMayOmitRemovedRows:
            return "Cursor snapshots may omit removed rows."
        case .snapshotConsistencyNotEstablished:
            return "Snapshot consistency is not established."
        case .currentDeckMembershipIsRetroactive:
            return "Deck membership is current, not historical."
        case .deletedCardHistoryUnavailableForCardAndDeckSelectors:
            return "Deleted-card history is unavailable for card and deck selectors."
        }
    }
    public var debugDescription: String { description }
}

public enum AnkiReviewHistoryStudyDayCoverage: String, Equatable, Sendable {
    case completeStudyDays
    case partialStudyDays
}

extension AnkiReviewHistoryStudyDayCoverage: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        switch self {
        case .completeStudyDays:
            return "The retrieval window aligns to complete study days."
        case .partialStudyDays:
            return "The retrieval window covers partial study days."
        }
    }
    public var debugDescription: String { description }
}

public struct AnkiReviewHistoryDiagnostics: Equatable, Sendable {
    public let pagesFetched: Int
    public let recordsReceived: Int
    public let uniqueReviewIDs: Int
    public let detectedOmittedRowPages: Int
    public let largestResponseBytes: Int
}

public struct AnkiReviewHistoryResult: Equatable, Sendable {
    public let status: AnkiReviewHistoryStatus
    public let selector: AnkiReviewHistorySelector
    public let window: AnkiRecallWindow
    public let dayBoundary: AnkiDayBoundary
    public let studyDayCoverage: AnkiReviewHistoryStudyDayCoverage
    // Internal collection identity diagnostics; not public so a UI cannot directly display profile or session IDs.
    let profile: String
    let session: String
    public let scheduler: AnkiScheduler
    // Validated records in upstream page order, including exact duplicates.
    public let records: [AnkiReviewRecord]
    public let report: AnkiObservedRecallReport
    public let diagnostics: AnkiReviewHistoryDiagnostics
    public let limitations: [AnkiReviewHistoryLimitation]
}

public extension AnkiReviewHistoryResult {
    // UI-safe summary. It never includes profile/session identifiers, raw upstream messages,
    // cursors or review rows, and never claims complete snapshot consistency.
    var disclosureSummary: String {
        let statusText: String
        switch status {
        case .complete:
            statusText = "No detectable retrieval incompleteness found."
        case .incomplete(let reasons):
            statusText = "Incomplete retrieval: \(reasons.map(\.description).joined(separator: "; "))."
        }
        let coverageText = studyDayCoverage.description
        let limitationText = limitations.map(\.description).joined(separator: " ")
        return "\(statusText) \(coverageText) \(limitationText) Retrieved \(records.count) records across \(diagnostics.pagesFetched) pages."
    }
}

extension AnkiReviewHistoryResult: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String { disclosureSummary }
    public var debugDescription: String { disclosureSummary }
}

// Diagnostic detail is internal so raw upstream messages and cursors are not part of the public
// error surface. The public error exposes only fixed UI-safe summaries.
enum AnkiReviewHistoryUnavailableReason: Equatable, Sendable {
    case collectionUnavailable(message: String)
    case unsupportedCapability(message: String)

    var safeDescription: String {
        switch self {
        case .collectionUnavailable:
            return "The Anki collection is unavailable."
        case .unsupportedCapability:
            return "The required review-history capability is unavailable."
        }
    }
}

enum AnkiReviewHistoryFailure: Equatable, Sendable {
    case invalidSelector(String)
    case malformedEnvelope(page: Int?, reason: String)
    case unexpectedResponseID(page: Int?, expected: Int, actual: Int?)
    case malformedCollectionResponse(reason: String)
    case malformedReviewPage(page: Int, reason: String)
    case invalidReview(page: Int, index: Int, reason: String)
    case conflictingReviewIdentity(reviewID: Int64, firstPage: Int, duplicatePage: Int)
    case staleSession(page: Int?, message: String)
    case staleCursor(page: Int?, message: String)
    case apiError(page: Int?, code: Int, type: String?, message: String)
    case repeatedCursor(page: Int, cursor: String)
    case nonprogressingPage(page: Int, reason: String)
    case responseTooLarge(page: Int?, bytes: Int, limit: Int)
    case pageLimitExceeded(limit: Int)
    case recordLimitExceeded(limit: Int)
    case timeout

    var safeDescription: String {
        switch self {
        case .invalidSelector:
            return "The review-history selector is invalid."
        case .malformedEnvelope:
            return "The review-history response envelope is malformed."
        case .unexpectedResponseID:
            return "A review-history response identifier did not match its request."
        case .malformedCollectionResponse:
            return "The collection response is malformed."
        case .malformedReviewPage:
            return "A review-history page is malformed."
        case .invalidReview:
            return "A review-history record is malformed."
        case .conflictingReviewIdentity:
            return "Conflicting review-history records share the same review identifier."
        case .staleSession:
            return "The collection session changed during retrieval. Retry the request."
        case .staleCursor:
            return "The review-history cursor changed or expired during retrieval. Retry the request."
        case .apiError(_, let code, _, _):
            return "AnkiConnect returned an API error (code \(code))."
        case .repeatedCursor:
            return "The upstream cursor repeated; retrieval stopped."
        case .nonprogressingPage:
            return "A review-history page did not advance."
        case .responseTooLarge:
            return "A review-history response exceeded the configured size limit."
        case .pageLimitExceeded:
            return "The review-history page limit was exceeded."
        case .recordLimitExceeded:
            return "The review-history record limit was exceeded."
        case .timeout:
            return "The review-history request timed out."
        }
    }
}

public struct AnkiReviewHistoryError: Error, Equatable, Sendable {
    public let summary: String
    private let diagnostic: Diagnostic

    private enum Diagnostic: Equatable, Sendable {
        case unavailable(AnkiReviewHistoryUnavailableReason)
        case failed(AnkiReviewHistoryFailure)
    }

    private init(diagnostic: Diagnostic, summary: String) {
        self.diagnostic = diagnostic
        self.summary = summary
    }

    static func unavailable(_ reason: AnkiReviewHistoryUnavailableReason) -> Self {
        Self(diagnostic: .unavailable(reason), summary: reason.safeDescription)
    }

    static func failed(_ failure: AnkiReviewHistoryFailure) -> Self {
        Self(diagnostic: .failed(failure), summary: failure.safeDescription)
    }

    var failurePayload: AnkiReviewHistoryFailure? {
        if case .failed(let failure) = diagnostic { return failure }
        return nil
    }

    var unavailablePayload: AnkiReviewHistoryUnavailableReason? {
        if case .unavailable(let reason) = diagnostic { return reason }
        return nil
    }
}

extension AnkiReviewHistoryError: LocalizedError, CustomStringConvertible, CustomDebugStringConvertible {
    public var errorDescription: String? { summary }
    public var description: String { summary }
    public var debugDescription: String { summary }
}

// Retrieves a bounded synthetic review-history snapshot through the injected
// fixture transport and maps it into accepted ANKI-02 analytics.
// CancellationError and arbitrary injected-transport errors propagate unchanged.
public func retrieveAnkiReviewHistory(
    selector: AnkiReviewHistorySelector = .allHistory,
    window: AnkiRecallWindow,
    dayBoundary: AnkiDayBoundary,
    policy: AnkiReviewHistoryPolicy = .standard,
    transport: @escaping AnkiReviewHistoryTransport
) async throws -> AnkiReviewHistoryResult {
    try validateSelector(selector)
    try _Concurrency.Task.checkCancellation()
    return try await withOperationTimeout(policy.maxElapsed) {
        try await retrieveAnkiReviewHistoryBody(
            selector: selector,
            window: window,
            dayBoundary: dayBoundary,
            policy: policy,
            transport: transport
        )
    }
}

// Races the operation against a deadline without waiting for an uncooperative
// operation task on exit. Cancellation is requested, but a transport that never
// resumes may continue its detached task after this call has already failed.
// The first terminal outcome wins; later completion and cancellation attempts
// cannot overwrite it. Internal so execution-order tests can pin the state.
final class TimeoutRace<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: Result<T, any Error>?
    private var continuation: CheckedContinuation<T, any Error>?

    func attach(_ continuation: CheckedContinuation<T, any Error>) {
        let immediate: Result<T, any Error>?
        lock.lock()
        if let outcome {
            immediate = outcome
        } else {
            self.continuation = continuation
            immediate = nil
        }
        lock.unlock()
        if let immediate {
            continuation.resume(with: immediate)
        }
    }

    // Stores the first terminal outcome before resuming any attached waiter.
    // Returns false when an outcome was already accepted.
    @discardableResult
    func finish(_ result: Result<T, any Error>) -> Bool {
        let waiting: CheckedContinuation<T, any Error>?
        lock.lock()
        guard outcome == nil else {
            lock.unlock()
            return false
        }
        outcome = result
        waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(with: result)
        return true
    }

    // Publishes the intended outcome before cancellation effects run, so a
    // cooperative operation cannot replace timeout or caller cancellation.
    @discardableResult
    func finish(
        _ result: Result<T, any Error>,
        thenCancel cancel: () -> Void
    ) -> Bool {
        let accepted = finish(result)
        cancel()
        return accepted
    }
}

private func withOperationTimeout<T: Sendable>(
    _ timeout: Duration,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let race = TimeoutRace<T>()
    let operationTask = _Concurrency.Task {
        do {
            race.finish(.success(try await operation()))
        } catch {
            race.finish(.failure(error))
        }
    }
    let timeoutTask = _Concurrency.Task {
        do {
            try await _Concurrency.Task.sleep(for: timeout)
            race.finish(.failure(AnkiReviewHistoryError.failed(.timeout))) {
                operationTask.cancel()
            }
        } catch {
            // The operation finished first or the caller was cancelled.
        }
    }
    defer {
        operationTask.cancel()
        timeoutTask.cancel()
    }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            race.attach(continuation)
        }
    } onCancel: {
        race.finish(.failure(CancellationError())) {
            operationTask.cancel()
            timeoutTask.cancel()
        }
    }
}

private func validateSelector(_ selector: AnkiReviewHistorySelector) throws {
    switch selector {
    case .allHistory:
        return
    case .cards(let ids):
        guard !ids.isEmpty else {
            throw AnkiReviewHistoryError.failed(
                .invalidSelector("cardIds must contain at least one positive EntityId"))
        }
        guard Set(ids).count == ids.count else {
            throw AnkiReviewHistoryError.failed(
                .invalidSelector("cardIds must not contain duplicates"))
        }
    case .deck(let reference, _, _):
        if case .name(let name) = reference, name.isEmpty {
            throw AnkiReviewHistoryError.failed(.invalidSelector("deck.name must not be empty"))
        }
    }
}

private func retrieveAnkiReviewHistoryBody(
    selector: AnkiReviewHistorySelector,
    window: AnkiRecallWindow,
    dayBoundary: AnkiDayBoundary,
    policy: AnkiReviewHistoryPolicy,
    transport: @escaping AnkiReviewHistoryTransport
) async throws -> AnkiReviewHistoryResult {
    let timeZone = TimeZone(identifier: dayBoundary.timeZoneIdentifier) ?? TimeZone(secondsFromGMT: 0)!
    let coverage = studyDayCoverage(window: window, dayBoundary: dayBoundary, timeZone: timeZone)
    var rpc = AnkiReviewHistoryRPC(
        transport: transport,
        maxResponseBytes: policy.maxResponseBytes
    )

    let collectionCall = try await rpc.call(
        method: "collection.get",
        params: EmptyParams(),
        page: nil
    )
    let identity = try decodeCollectionIdentity(collectionCall.payload)
    var largestResponseBytes = collectionCall.bytes

    var records: [AnkiReviewRecord] = []
    var seen: [Int64: (review: DecodedReview, page: Int)] = [:]
    var seenCursors = Set<String>()
    var cursor: String?
    var pagesFetched = 0
    var detectedOmittedRowPages = 0
    var reachedEnd = false

    while !reachedEnd {
        try _Concurrency.Task.checkCancellation()
        guard pagesFetched < policy.maxPages else {
            throw AnkiReviewHistoryError.failed(.pageLimitExceeded(limit: policy.maxPages))
        }
        let pageNumber = pagesFetched + 1
        let params = makeReviewsListParams(
            selector: selector,
            session: identity.session,
            limit: policy.pageSize,
            cursor: cursor
        )
        let call = try await rpc.call(method: "reviews.list", params: params, page: pageNumber)
        largestResponseBytes = max(largestResponseBytes, call.bytes)
        let page = try decodeReviewPage(call.payload, page: pageNumber, maxItems: policy.pageSize)
        pagesFetched = pageNumber

        guard records.count + page.reviews.count <= policy.maxRecords else {
            throw AnkiReviewHistoryError.failed(.recordLimitExceeded(limit: policy.maxRecords))
        }

        if page.reviews.isEmpty {
            if pageNumber != 1 || page.nextCursor != nil {
                throw AnkiReviewHistoryError.failed(
                    .nonprogressingPage(page: pageNumber, reason: "page returned no records"))
            }
        }

        var newIDsInPage = 0
        for decoded in page.reviews {
            let record = decoded.record
            if let existing = seen[record.id] {
                guard existing.review == decoded else {
                    throw AnkiReviewHistoryError.failed(
                        .conflictingReviewIdentity(
                            reviewID: record.id,
                            firstPage: existing.page,
                            duplicatePage: pageNumber
                        ))
                }
            } else {
                seen[record.id] = (decoded, pageNumber)
                newIDsInPage += 1
            }
            records.append(record)
        }

        if !page.reviews.isEmpty, newIDsInPage == 0 {
            throw AnkiReviewHistoryError.failed(
                .nonprogressingPage(page: pageNumber, reason: "page added no new review IDs"))
        }

        // A cursor continuation in runtime.page always represents a full slice of
        // the snapshot IDs. Fewer returned records means rows vanished before reads.
        if page.nextCursor != nil, page.reviews.count < policy.pageSize {
            detectedOmittedRowPages += 1
        }

        if let nextCursor = page.nextCursor {
            guard !seenCursors.contains(nextCursor) else {
                throw AnkiReviewHistoryError.failed(
                    .repeatedCursor(page: pageNumber, cursor: nextCursor))
            }
            seenCursors.insert(nextCursor)
            cursor = nextCursor
        } else {
            reachedEnd = true
        }
    }

    let currentCardIDs: Set<Int64>?
    if case .cards(let ids) = selector {
        currentCardIDs = Set(ids.compactMap { Int64($0.rawValue) })
    } else {
        currentCardIDs = nil
    }
    let report = aggregateAnkiObservedRecall(
        records: records,
        window: window,
        dayBoundary: dayBoundary,
        currentCardIDs: currentCardIDs
    )

    var reasons: [AnkiReviewHistoryIncompletenessReason] = []
    if case .deck = selector {
        reasons.append(.currentDeckMembershipNotHistorical)
    }
    if coverage == .partialStudyDays {
        reasons.append(.partialStudyDayWindow)
    }
    if detectedOmittedRowPages > 0 {
        reasons.append(.upstreamCursorOmittedRowsDetected)
    }
    let status: AnkiReviewHistoryStatus = reasons.isEmpty
        ? .complete
        : .incomplete(reasons: reasons)

    var limitations: [AnkiReviewHistoryLimitation] = [
        .cursorSnapshotMayOmitRemovedRows,
        .snapshotConsistencyNotEstablished,
    ]
    switch selector {
    case .allHistory:
        break
    case .cards:
        limitations.append(.deletedCardHistoryUnavailableForCardAndDeckSelectors)
    case .deck:
        limitations.append(.currentDeckMembershipIsRetroactive)
        limitations.append(.deletedCardHistoryUnavailableForCardAndDeckSelectors)
    }

    return AnkiReviewHistoryResult(
        status: status,
        selector: selector,
        window: window,
        dayBoundary: dayBoundary,
        studyDayCoverage: coverage,
        profile: identity.profile,
        session: identity.session,
        scheduler: identity.scheduler,
        records: records,
        report: report,
        diagnostics: AnkiReviewHistoryDiagnostics(
            pagesFetched: pagesFetched,
            recordsReceived: records.count,
            uniqueReviewIDs: seen.count,
            detectedOmittedRowPages: detectedOmittedRowPages,
            largestResponseBytes: largestResponseBytes
        ),
        limitations: limitations
    )
}

private struct AnkiReviewHistoryRPC {
    let transport: AnkiReviewHistoryTransport
    let maxResponseBytes: Int
    private var lastID = 0

    mutating func call<Params: Encodable>(
        method: String,
        params: Params,
        page: Int?
    ) async throws -> (payload: JSONValue, bytes: Int) {
        lastID += 1
        let id = lastID
        let request = AnkiReviewHistoryRPCRequest(
            jsonrpc: "2.0",
            id: id,
            method: method,
            params: params
        )
        let encoded: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoded = try encoder.encode(request)
        } catch {
            throw AnkiReviewHistoryError.failed(
                .malformedEnvelope(page: page, reason: "request encoding failed"))
        }
        try _Concurrency.Task.checkCancellation()
        let raw = try await transport(encoded)
        try _Concurrency.Task.checkCancellation()
        guard raw.count <= maxResponseBytes else {
            throw AnkiReviewHistoryError.failed(
                .responseTooLarge(page: page, bytes: raw.count, limit: maxResponseBytes))
        }
        let payload = try decodeAnkiReviewHistoryEnvelope(raw, expectedID: id, page: page)
        return (payload, raw.count)
    }
}

private struct AnkiReviewHistoryRPCRequest<Params: Encodable>: Encodable {
    let jsonrpc: String
    let id: Int
    let method: String
    let params: Params
}

private struct EmptyParams: Encodable {}

private enum DeckReferenceParams: Encodable {
    case id(String)
    case name(String)

    enum Keys: String, CodingKey {
        case id
        case name
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        switch self {
        case .id(let value):
            try container.encode(value, forKey: .id)
        case .name(let value):
            try container.encode(value, forKey: .name)
        }
    }
}

private struct ReviewsListParams: Encodable {
    let cardIds: [String]?
    let deck: DeckReferenceParams?
    let includeChildren: Bool?
    let membership: String?
    let includeManual: Bool
    let limit: Int
    let cursor: String?
    let session: String
}

private func makeReviewsListParams(
    selector: AnkiReviewHistorySelector,
    session: String,
    limit: Int,
    cursor: String?
) -> ReviewsListParams {
    switch selector {
    case .allHistory:
        return ReviewsListParams(
            cardIds: nil,
            deck: nil,
            includeChildren: nil,
            membership: nil,
            includeManual: true,
            limit: limit,
            cursor: cursor,
            session: session
        )
    case .cards(let ids):
        return ReviewsListParams(
            cardIds: ids.map(\.rawValue),
            deck: nil,
            includeChildren: nil,
            membership: nil,
            includeManual: true,
            limit: limit,
            cursor: cursor,
            session: session
        )
    case .deck(let reference, let includeChildren, let membership):
        let deck: DeckReferenceParams
        switch reference {
        case .id(let id):
            deck = .id(id.rawValue)
        case .name(let name):
            deck = .name(name)
        }
        return ReviewsListParams(
            cardIds: nil,
            deck: deck,
            includeChildren: includeChildren,
            membership: membership.rawValue,
            includeManual: true,
            limit: limit,
            cursor: cursor,
            session: session
        )
    }
}

private indirect enum JSONValue: Equatable, Sendable, Decodable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }
}

private func exactKeysError(
    _ object: [String: JSONValue],
    required: Set<String>,
    allowed: Set<String>? = nil
) -> String? {
    let keys = Set(object.keys)
    let missing = required.subtracting(keys).sorted()
    if !missing.isEmpty {
        return "missing required field(s): " + missing.joined(separator: ", ")
    }
    let extra = keys.subtracting(allowed ?? required).sorted()
    if !extra.isEmpty {
        return "unexpected field(s): " + extra.joined(separator: ", ")
    }
    return nil
}

private func decodeAnkiReviewHistoryEnvelope(
    _ raw: Data,
    expectedID: Int,
    page: Int?
) throws -> JSONValue {
    let parsed: JSONValue
    do {
        parsed = try JSONDecoder().decode(JSONValue.self, from: raw)
    } catch {
        throw AnkiReviewHistoryError.failed(
            .malformedEnvelope(page: page, reason: "invalid JSON"))
    }
    guard case .object(let object) = parsed else {
        throw AnkiReviewHistoryError.failed(
            .malformedEnvelope(page: page, reason: "envelope must be an object"))
    }
    guard case .string(let version)? = object["jsonrpc"], version == "2.0" else {
        throw AnkiReviewHistoryError.failed(
            .malformedEnvelope(page: page, reason: "jsonrpc must be 2.0"))
    }
    let allowedEnvelopeKeys: Set<String> = ["jsonrpc", "id", "result", "error"]
    let extraEnvelopeKeys = Set(object.keys).subtracting(allowedEnvelopeKeys).sorted()
    guard extraEnvelopeKeys.isEmpty else {
        throw AnkiReviewHistoryError.failed(
            .malformedEnvelope(
                page: page,
                reason: "unexpected envelope field(s): " + extraEnvelopeKeys.joined(separator: ", ")))
    }
    let hasResult = object.keys.contains("result")
    let hasError = object.keys.contains("error")
    guard hasResult != hasError else {
        throw AnkiReviewHistoryError.failed(
            .malformedEnvelope(
                page: page,
                reason: hasResult ? "both result and error are present" : "result or error is required"))
    }

    let actualID: Int?
    if case .int(let value)? = object["id"], let converted = Int(exactly: value) {
        actualID = converted
    } else {
        actualID = nil
    }
    guard actualID == expectedID else {
        throw AnkiReviewHistoryError.failed(
            .unexpectedResponseID(page: page, expected: expectedID, actual: actualID))
    }

    if hasResult {
        guard let result = object["result"], result != .null else {
            throw AnkiReviewHistoryError.failed(
                .malformedEnvelope(page: page, reason: "result must not be null"))
        }
        return result
    }

    guard let errorValue = object["error"] else {
        throw AnkiReviewHistoryError.failed(
            .malformedEnvelope(page: page, reason: "error is missing"))
    }
    try decodeAndThrowAPIError(errorValue, page: page)
}

private let knownErrorTypes: [Int: String] = [
    -32700: "parseError",
    -32600: "invalidRequest",
    -32601: "methodNotFound",
    -32602: "invalidParams",
    -32603: "internalError",
    1001: "notFound",
    1002: "validationFailed",
    1003: "editorConflict",
    1004: "collectionUnavailable",
    1005: "staleSession",
    1006: "unsupportedCapability",
    1007: "cancelled",
    1008: "conflict",
    1009: "invalidState",
    1010: "busy",
    1011: "authenticationRequired",
    1012: "ioError",
    1013: "invalidSearch",
    1014: "staleCursor",
    1015: "vetoed",
    1016: "compatibilityError",
]

private func decodeAndThrowAPIError(_ value: JSONValue, page: Int?) throws -> Never {
    guard case .object(let object) = value else {
        throw AnkiReviewHistoryError.failed(
            .malformedEnvelope(page: page, reason: "error must be an object"))
    }
    if let keysError = exactKeysError(
        object,
        required: ["code", "message"],
        allowed: ["code", "message", "data"]
    ) {
        throw AnkiReviewHistoryError.failed(
            .malformedEnvelope(page: page, reason: "error: " + keysError))
    }
    guard case .int(let codeValue)? = object["code"], let code = Int(exactly: codeValue),
          case .string(let message)? = object["message"], !message.isEmpty
    else {
        throw AnkiReviewHistoryError.failed(
            .malformedEnvelope(page: page, reason: "error code/message is malformed"))
    }

    var type: String?
    if let dataValue = object["data"] {
        guard case .object(let data) = dataValue else {
            throw AnkiReviewHistoryError.failed(
                .malformedEnvelope(page: page, reason: "error.data must be an object"))
        }
        if let keysError = exactKeysError(
            data,
            required: ["type"],
            allowed: ["type", "details", "retryable"]
        ) {
            throw AnkiReviewHistoryError.failed(
                .malformedEnvelope(page: page, reason: "error.data: " + keysError))
        }
        guard case .string(let errorType)? = data["type"], !errorType.isEmpty else {
            throw AnkiReviewHistoryError.failed(
                .malformedEnvelope(page: page, reason: "error.data.type must be a nonempty string"))
        }
        if let details = data["details"], case .object = details {
            // Nested details are opaque but must be an object per schema.
        } else if data["details"] != nil {
            throw AnkiReviewHistoryError.failed(
                .malformedEnvelope(page: page, reason: "error.data.details must be an object"))
        }
        if let retryable = data["retryable"] {
            guard case .bool = retryable else {
                throw AnkiReviewHistoryError.failed(
                    .malformedEnvelope(page: page, reason: "error.data.retryable must be boolean"))
            }
        }
        type = errorType
        if let expected = knownErrorTypes[code], errorType != expected {
            throw AnkiReviewHistoryError.failed(
                .malformedEnvelope(page: page, reason: "error.data.type does not match error.code"))
        }
    }
    if (1001...1016).contains(code), type == nil {
        throw AnkiReviewHistoryError.failed(
            .malformedEnvelope(page: page, reason: "error.data.type is required for this error code"))
    }

    if code == 1004 || type == "collectionUnavailable" {
        throw AnkiReviewHistoryError.unavailable(.collectionUnavailable(message: message))
    }
    if code == 1006 || type == "unsupportedCapability" {
        throw AnkiReviewHistoryError.unavailable(.unsupportedCapability(message: message))
    }
    if code == 1005 || type == "staleSession" {
        throw AnkiReviewHistoryError.failed(.staleSession(page: page, message: message))
    }
    if code == 1014 || type == "staleCursor" {
        throw AnkiReviewHistoryError.failed(.staleCursor(page: page, message: message))
    }
    throw AnkiReviewHistoryError.failed(
        .apiError(page: page, code: code, type: type, message: message))
}

private struct CollectionIdentity {
    let profile: String
    let session: String
    let scheduler: AnkiScheduler
}

private func decodeCollectionIdentity(_ payload: JSONValue) throws -> CollectionIdentity {
    guard case .object(let object) = payload else {
        throw AnkiReviewHistoryError.failed(
            .malformedCollectionResponse(reason: "result must be an object"))
    }
    if let keysError = exactKeysError(
        object,
        required: ["profile", "session", "scheduler"]
    ) {
        throw AnkiReviewHistoryError.failed(
            .malformedCollectionResponse(reason: keysError))
    }
    guard case .string(let profile)? = object["profile"], !profile.isEmpty,
          case .string(let session)? = object["session"], !session.isEmpty,
          case .string(let schedulerRaw)? = object["scheduler"],
          let scheduler = AnkiScheduler(rawValue: schedulerRaw)
    else {
        throw AnkiReviewHistoryError.failed(
            .malformedCollectionResponse(reason: "profile/session/scheduler is invalid"))
    }
    return CollectionIdentity(profile: profile, session: session, scheduler: scheduler)
}

private enum ReviewFactorEncoding: String, Equatable, Sendable {
    case legacySm2EasePermille
    case fsrsNormalizedDifficulty
    case unknown
}

private struct DecodedReview: Equatable, Sendable {
    let record: AnkiReviewRecord
    let factorEncoding: ReviewFactorEncoding
}

private struct DecodedReviewPage {
    let reviews: [DecodedReview]
    let nextCursor: String?
}

private func decodeReviewPage(
    _ payload: JSONValue,
    page: Int,
    maxItems: Int
) throws -> DecodedReviewPage {
    guard case .object(let object) = payload else {
        throw AnkiReviewHistoryError.failed(
            .malformedReviewPage(page: page, reason: "result must be an object"))
    }
    if let keysError = exactKeysError(object, required: ["items", "nextCursor"]) {
        throw AnkiReviewHistoryError.failed(
            .malformedReviewPage(page: page, reason: keysError))
    }
    guard case .array(let itemValues)? = object["items"] else {
        throw AnkiReviewHistoryError.failed(
            .malformedReviewPage(page: page, reason: "items must be an array"))
    }
    let nextCursor: String?
    switch object["nextCursor"] {
    case .some(.null):
        nextCursor = nil
    case .some(.string(let value)) where !value.isEmpty:
        nextCursor = value
    default:
        throw AnkiReviewHistoryError.failed(
            .malformedReviewPage(page: page, reason: "nextCursor must be a nonempty string or null"))
    }
    guard itemValues.count <= maxItems else {
        throw AnkiReviewHistoryError.failed(
            .malformedReviewPage(
                page: page,
                reason: "page contains \(itemValues.count) records; requested limit is \(maxItems)"))
    }
    var reviews: [DecodedReview] = []
    reviews.reserveCapacity(itemValues.count)
    for (index, item) in itemValues.enumerated() {
        reviews.append(try decodeReview(item, page: page, index: index))
    }
    return DecodedReviewPage(reviews: reviews, nextCursor: nextCursor)
}

private func decodeReview(_ value: JSONValue, page: Int, index: Int) throws -> DecodedReview {
    func fail(_ reason: String) -> AnkiReviewHistoryError {
        .failed(.invalidReview(page: page, index: index, reason: reason))
    }
    guard case .object(let object) = value else {
        throw fail("review must be an object")
    }
    let requiredKeys: Set<String> = [
        "id", "cardId", "answeredAt", "rating", "interval", "previousInterval",
        "factor", "elapsedMs", "kind", "syncSequence",
    ]
    if let keysError = exactKeysError(object, required: requiredKeys) {
        throw fail(keysError)
    }

    guard case .string(let idText)? = object["id"],
          let idEntity = AnkiEntityID(idText),
          let id = Int64(idEntity.rawValue)
    else { throw fail("id must be a positive canonical EntityId") }

    guard case .string(let cardIDText)? = object["cardId"],
          let cardEntity = AnkiEntityID(cardIDText),
          let cardID = Int64(cardEntity.rawValue)
    else { throw fail("cardId must be a positive canonical EntityId") }

    guard case .string(let answeredAtText)? = object["answeredAt"],
          let answeredAt = parseRenderedReviewTimestamp(answeredAtText)
    else { throw fail("answeredAt must be a UTC RFC 3339 timestamp with millisecond precision") }
    guard answeredAt == id else {
        throw fail("answeredAt does not match the review id millisecond timestamp")
    }

    guard let ratingValue = object["rating"] else {
        throw fail("missing rating")
    }
    let rating: AnkiReviewRating?
    switch ratingValue {
    case .null:
        rating = nil
    case .string(let raw):
        guard let parsed = AnkiReviewRating(rawValue: raw) else {
            throw fail("rating is not a supported value")
        }
        rating = parsed
    default:
        throw fail("rating must be a string or null")
    }

    func decodeInterval(_ field: String) throws -> AnkiReviewInterval {
        guard case .object(let intervalValue)? = object[field] else {
            throw fail("\(field) must be an object")
        }
        if let keysError = exactKeysError(intervalValue, required: ["value", "unit"]) {
            throw fail("\(field): " + keysError)
        }
        guard case .int(let amount)? = intervalValue["value"], amount >= 0 else {
            throw fail("\(field).value must be a non-negative integer")
        }
        guard case .string(let unitRaw)? = intervalValue["unit"],
              let unit = AnkiReviewIntervalUnit(rawValue: unitRaw)
        else { throw fail("\(field).unit must be seconds or days") }
        return AnkiReviewInterval(value: amount, unit: unit)
    }

    let interval = try decodeInterval("interval")
    let previousInterval = try decodeInterval("previousInterval")

    guard case .object(let factorValue)? = object["factor"] else {
        throw fail("factor must be an object")
    }
    if let keysError = exactKeysError(factorValue, required: ["encoding", "value"]) {
        throw fail("factor: " + keysError)
    }
    guard case .string(let encodingRaw)? = factorValue["encoding"],
          let factorEncoding = ReviewFactorEncoding(rawValue: encodingRaw)
    else { throw fail("factor.encoding is not supported") }
    guard case .int(let factorAmount)? = factorValue["value"], factorAmount >= 0 else {
        throw fail("factor.value must be a non-negative integer")
    }

    guard case .int(let elapsed)? = object["elapsedMs"], elapsed >= 0 else {
        throw fail("elapsedMs must be a non-negative integer")
    }
    guard case .string(let kindRaw)? = object["kind"],
          let kind = AnkiReviewKind(rawValue: kindRaw)
    else { throw fail("kind is not a supported value") }
    guard case .int(let syncSequence)? = object["syncSequence"], syncSequence >= -1 else {
        throw fail("syncSequence must be an integer greater than or equal to -1")
    }

    let record = AnkiReviewRecord(
        id: id,
        cardID: cardID,
        answeredAtMilliseconds: answeredAt,
        rating: rating,
        interval: interval,
        previousInterval: previousInterval,
        factorValue: factorAmount,
        elapsedMilliseconds: elapsed,
        kind: kind,
        syncSequence: syncSequence
    )
    return DecodedReview(record: record, factorEncoding: factorEncoding)
}

// Pinned AnkiConnect services.review_record derives answeredAt from id / 1000
// using timestamp(...), which emits fixed millisecond precision in UTC with Z.
// Anki's revlog ID is epoch milliseconds. This parser accepts only that exact
// rendered shape and verifies agreement with the ID.
private func parseRenderedReviewTimestamp(_ text: String) -> Int64? {
    let bytes = Array(text.utf8)
    guard bytes.count == 24,
          bytes[4] == 45, bytes[7] == 45, bytes[10] == 84,
          bytes[13] == 58, bytes[16] == 58, bytes[19] == 46, bytes[23] == 90
    else { return nil }

    func digits(_ range: Range<Int>) -> Int? {
        var result = 0
        for index in range {
            let byte = bytes[index]
            guard byte >= 48, byte <= 57 else { return nil }
            result = result * 10 + Int(byte - 48)
        }
        return result
    }

    guard let year = digits(0..<4),
          let month = digits(5..<7),
          let day = digits(8..<10),
          let hour = digits(11..<13),
          let minute = digits(14..<16),
          let second = digits(17..<19),
          let milliseconds = digits(20..<23),
          (1...9999).contains(year),
          (1...12).contains(month)
    else { return nil }

    let leapYear = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    let monthDays = [31, leapYear ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    guard (1...monthDays[month - 1]).contains(day),
          (0...23).contains(hour),
          (0...59).contains(minute),
          (0...59).contains(second)
    else { return nil }

    let days = daysFromCivil(year: Int64(year), month: Int64(month), day: Int64(day))
    let totalSeconds = days * 86_400
        + Int64(hour) * 3_600
        + Int64(minute) * 60
        + Int64(second)
    return totalSeconds * 1_000 + Int64(milliseconds)
}

private func daysFromCivil(year: Int64, month: Int64, day: Int64) -> Int64 {
    let adjustedYear = month <= 2 ? year - 1 : year
    let era = adjustedYear / 400
    let yearOfEra = adjustedYear - era * 400
    let adjustedMonth = month + (month > 2 ? -3 : 9)
    let dayOfYear = (153 * adjustedMonth + 2) / 5 + day - 1
    let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
    return era * 146_097 + dayOfEra - 719_468
}

private func studyDayCoverage(
    window: AnkiRecallWindow,
    dayBoundary: AnkiDayBoundary,
    timeZone: TimeZone
) -> AnkiReviewHistoryStudyDayCoverage {
    let startAligned = isStudyDayBoundary(
        milliseconds: window.startMilliseconds,
        rolloverHour: dayBoundary.rolloverHour,
        timeZone: timeZone
    )
    let endAligned = isStudyDayBoundary(
        milliseconds: window.endMilliseconds,
        rolloverHour: dayBoundary.rolloverHour,
        timeZone: timeZone
    )
    return startAligned && endAligned ? .completeStudyDays : .partialStudyDays
}

private func isStudyDayBoundary(
    milliseconds: Int64,
    rolloverHour: Int,
    timeZone: TimeZone
) -> Bool {
    guard milliseconds % 1_000 == 0 else { return false }
    return studyDayIndex(milliseconds: milliseconds, rolloverHour: rolloverHour, timeZone: timeZone)
        != studyDayIndex(
            milliseconds: milliseconds - 1_000,
            rolloverHour: rolloverHour,
            timeZone: timeZone
        )
}

// Mirrors the integer, DST-safe study-day grouping used by ANKI-02 analytics.
private func studyDayIndex(
    milliseconds: Int64,
    rolloverHour: Int,
    timeZone: TimeZone
) -> Int64 {
    let seconds = milliseconds / 1_000
    let offset = Int64(
        timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(milliseconds) / 1_000))
    )
    let localSeconds = seconds + offset
    let daySeconds: Int64 = 86_400
    var day = floorDiv(localSeconds, daySeconds)
    let secondOfDay = localSeconds - day * daySeconds
    let localHour = secondOfDay / 3_600
    if localHour < Int64(rolloverHour) {
        day -= 1
    }
    return day
}

private func floorDiv(_ value: Int64, _ divisor: Int64) -> Int64 {
    let quotient = value / divisor
    let remainder = value % divisor
    return remainder < 0 ? quotient - 1 : quotient
}

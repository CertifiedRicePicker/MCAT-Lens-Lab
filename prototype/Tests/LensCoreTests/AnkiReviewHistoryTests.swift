import Foundation
import Testing

@testable import LensCore

// Synthetic fixtures only. No transport in this file opens a socket or contacts Anki.
// Wire results are fabricated strings shaped like the pinned AnkiConnect v1 contract.

private let utcMidnight = AnkiDayBoundary(rolloverHour: 0, timeZoneIdentifier: "UTC")!
private let alignedWindow = AnkiRecallWindow(
  startMilliseconds: 0, endMilliseconds: 10 * 86_400_000)!
private let identityResult = #"{"profile":"Main","session":"sess-A","scheduler":"sm2"}"#

private func testPolicy(
  pageSize: Int = 1000,
  maxPages: Int = 1000,
  maxRecords: Int = 1_000_000,
  maxResponseBytes: Int = 4 * 1024 * 1024,
  maxElapsed: Duration = .seconds(60)
) -> AnkiReviewHistoryPolicy {
  AnkiReviewHistoryPolicy(
    pageSize: pageSize, maxPages: maxPages, maxRecords: maxRecords,
    maxResponseBytes: maxResponseBytes, maxElapsed: maxElapsed)!
}

private func envelope(id: Int, result: String) -> Data {
  Data("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"result\":\(result)}".utf8)
}

private enum ScriptedReply: Sendable {
  case result(String)
  case error(code: Int, message: String, dataType: String?, retryable: Bool?)
  case raw(String)
  case hanging
  case uncooperative(milliseconds: Int)
}

private struct FixtureTransportError: Error, Equatable, Sendable {
  let marker: String
}

private final class ScriptedTransport: @unchecked Sendable {
  private let lock = NSLock()
  private let collectionReply: ScriptedReply
  private let pageReplies: [ScriptedReply]
  private var pageIndex = 0
  private var bodies: [Data] = []
  private var capturedMethods: [String] = []
  private var capturedIDs: [Int] = []

  init(collectionReply: ScriptedReply, pageReplies: [ScriptedReply]) {
    self.collectionReply = collectionReply
    self.pageReplies = pageReplies
  }

  private func recordAndSelectReply(method: String, id: Int, body: Data) -> ScriptedReply {
    lock.lock()
    defer { lock.unlock() }
    bodies.append(body)
    capturedMethods.append(method)
    capturedIDs.append(id)
    if method == "collection.get" {
      return collectionReply
    } else if method == "reviews.list" {
      if pageIndex < pageReplies.count {
        let reply = pageReplies[pageIndex]
        pageIndex += 1
        return reply
      }
      return .raw("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"error\":{\"code\":-32603,\"message\":\"fixture exhausted\"}}")
    }
    return .raw("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"error\":{\"code\":-32601,\"message\":\"unexpected method\"}}")
  }

  func send(_ body: Data) async throws -> Data {
    let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    let method = object["method"] as? String ?? ""
    let id = object["id"] as? Int ?? -1
    let reply = recordAndSelectReply(method: method, id: id, body: body)

    switch reply {
    case .result(let result):
      return envelope(id: id, result: result)
    case .error(let code, let message, let dataType, let retryable):
      return errorEnvelope(id: id, code: code, message: message, dataType: dataType, retryable: retryable)
    case .raw(let text):
      return Data(text.utf8)
    case .hanging:
      try await _Concurrency.Task.sleep(for: .seconds(3600))
      return Data()
    case .uncooperative(let milliseconds):
      return try await withCheckedThrowingContinuation { continuation in
        _Concurrency.Task.detached {
          try? await _Concurrency.Task.sleep(for: .milliseconds(milliseconds))
          continuation.resume(throwing: FixtureTransportError(marker: "late"))
        }
      }
    }
  }

  private func errorEnvelope(
    id: Int, code: Int, message: String, dataType: String?, retryable: Bool?
  ) -> Data {
    let escaped = message
      .replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
    var text = "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"error\":{\"code\":\(code),\"message\":\"\(escaped)\""
    if let dataType {
      var data = "{\"type\":\"\(dataType)\""
      if let retryable {
        data += ",\"retryable\":\(retryable ? "true" : "false")"
      }
      data += "}"
      text += ",\"data\":\(data)"
    }
    text += "}}"
    return Data(text.utf8)
  }

  var requestBodies: [Data] {
    lock.lock()
    defer { lock.unlock() }
    return bodies
  }

  var methods: [String] {
    lock.lock()
    defer { lock.unlock() }
    return capturedMethods
  }

  var requestIDs: [Int] {
    lock.lock()
    defer { lock.unlock() }
    return capturedIDs
  }

  var requestCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return bodies.count
  }

  var requests: [[String: Any]] {
    requestBodies.map { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] ?? [:] }
  }
}

private func makeTransport(
  collection: ScriptedReply = .result(identityResult),
  pages: [ScriptedReply]
) -> (ScriptedTransport, AnkiReviewHistoryTransport) {
  let server = ScriptedTransport(collectionReply: collection, pageReplies: pages)
  return (server, { body in try await server.send(body) })
}

private func captureError(
  selector: AnkiReviewHistorySelector = .allHistory,
  window: AnkiRecallWindow = alignedWindow,
  dayBoundary: AnkiDayBoundary = utcMidnight,
  policy: AnkiReviewHistoryPolicy = .standard,
  transport: @escaping AnkiReviewHistoryTransport
) async -> (any Error)? {
  do {
    _ = try await retrieveAnkiReviewHistory(
      selector: selector, window: window, dayBoundary: dayBoundary,
      policy: policy, transport: transport)
    return nil
  } catch {
    return error
  }
}

private func expectFailed(
  _ expected: AnkiReviewHistoryFailure,
  label: String = "",
  transport: @escaping AnkiReviewHistoryTransport,
  selector: AnkiReviewHistorySelector = .allHistory,
  window: AnkiRecallWindow = alignedWindow,
  dayBoundary: AnkiDayBoundary = utcMidnight,
  policy: AnkiReviewHistoryPolicy = .standard,
  sourceLocation: SourceLocation = #_sourceLocation
) async {
  let error = await captureError(
    selector: selector, window: window, dayBoundary: dayBoundary,
    policy: policy, transport: transport)
  guard let reviewError = error as? AnkiReviewHistoryError else {
    Issue.record(
      "\(label): expected \(expected), got \(String(describing: error))",
      sourceLocation: sourceLocation)
    return
  }
  guard reviewError == .failed(expected) else {
    Issue.record(
      "\(label): expected \(expected), got \(reviewError)",
      sourceLocation: sourceLocation)
    return
  }
}

private func expectUnavailable(
  _ expected: AnkiReviewHistoryUnavailableReason,
  transport: @escaping AnkiReviewHistoryTransport,
  sourceLocation: SourceLocation = #_sourceLocation
) async {
  let error = await captureError(transport: transport)
  guard let reviewError = error as? AnkiReviewHistoryError, reviewError == .unavailable(expected) else {
    Issue.record(
      "expected unavailable \(expected), got \(String(describing: error))",
      sourceLocation: sourceLocation)
    return
  }
}

private func expectFailureMatching(
  label: String,
  transport: @escaping AnkiReviewHistoryTransport,
  selector: AnkiReviewHistorySelector = .allHistory,
  window: AnkiRecallWindow = alignedWindow,
  dayBoundary: AnkiDayBoundary = utcMidnight,
  policy: AnkiReviewHistoryPolicy = .standard,
  sourceLocation: SourceLocation = #_sourceLocation,
  match: (AnkiReviewHistoryFailure) -> Bool
) async {
  let error = await captureError(
    selector: selector, window: window, dayBoundary: dayBoundary,
    policy: policy, transport: transport)
  if let reviewError = error as? AnkiReviewHistoryError,
     let failure = reviewError.failurePayload, match(failure) {
    return
  }
  Issue.record(
    "\(label): unexpected outcome \(String(describing: error))",
    sourceLocation: sourceLocation)
}

// Integer civil conversion keeps fixture timestamp text deterministic on every host.
private func civilDate(daysSinceEpoch: Int64) -> (Int, Int, Int) {
  let z = daysSinceEpoch + 719_468
  let era = (z >= 0 ? z : z - 146_096) / 146_097
  let doe = z - era * 146_097
  let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
  let y = yoe + era * 400
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let d = doy - (153 * mp + 2) / 5 + 1
  let m = mp + (mp < 10 ? 3 : -9)
  return (Int(y + (m <= 2 ? 1 : 0)), Int(m), Int(d))
}

private func timestampText(_ milliseconds: Int64) -> String {
  let msPerDay: Int64 = 86_400_000
  let days = milliseconds / msPerDay
  let msOfDay = milliseconds - days * msPerDay
  let (year, month, day) = civilDate(daysSinceEpoch: days)
  let hour = msOfDay / 3_600_000
  let minute = (msOfDay % 3_600_000) / 60_000
  let second = (msOfDay % 60_000) / 1_000
  let milli = msOfDay % 1_000
  return String(
    format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
    year, month, day, hour, minute, second, milli)
}

private func baseReview(id: Int64, cardID: Int64) -> [String: Any] {
  [
    "id": String(id),
    "cardId": String(cardID),
    "answeredAt": timestampText(id),
    "rating": "good",
    "interval": ["value": 10, "unit": "days"],
    "previousInterval": ["value": 30, "unit": "days"],
    "factor": ["encoding": "unknown", "value": 2500],
    "elapsedMs": 4000,
    "kind": "review",
    "syncSequence": 0,
  ]
}

private func encodeJSON(_ value: Any) -> String {
  let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
  return String(decoding: data, as: UTF8.self)
}

private func validReviewJSON(
  id: Int64,
  cardID: Int64,
  _ mutate: ((inout [String: Any]) -> Void)? = nil
) -> String {
  var object = baseReview(id: id, cardID: cardID)
  mutate?(&object)
  return encodeJSON(object)
}

private func pageResult(_ items: [String], nextCursor: String? = nil) -> String {
  let cursor = nextCursor.map { "\"\($0)\"" } ?? "null"
  return "{\"items\":[\(items.joined(separator: ","))],\"nextCursor\":\(cursor)}"
}

private func interpolatedReview(
  id: Int64,
  cardID: Int64,
  rating: String,
  intervalValue: Int64,
  intervalUnit: String,
  previousValue: Int64,
  previousUnit: String,
  elapsedMs: Int64,
  syncSequence: Int64
) -> String {
  "{\"id\":\"\(id)\",\"cardId\":\"\(cardID)\",\"answeredAt\":\"\(timestampText(id))\","
    + "\"rating\":\"\(rating)\","
    + "\"interval\":{\"value\":\(intervalValue),\"unit\":\"\(intervalUnit)\"},"
    + "\"previousInterval\":{\"value\":\(previousValue),\"unit\":\"\(previousUnit)\"},"
    + "\"factor\":{\"encoding\":\"unknown\",\"value\":2500},"
    + "\"elapsedMs\":\(elapsedMs),\"kind\":\"review\",\"syncSequence\":\(syncSequence)}"
}

private func expectInvalidReviewObject(
  _ object: [String: Any],
  label: String,
  sourceLocation: SourceLocation = #_sourceLocation
) async {
  await expectInvalidReviewText(encodeJSON(object), label: label, sourceLocation: sourceLocation)
}

private func expectInvalidReviewText(
  _ recordText: String,
  label: String,
  sourceLocation: SourceLocation = #_sourceLocation
) async {
  let (_, transport) = makeTransport(pages: [.result(pageResult([recordText]))])
  let error = await captureError(transport: transport)
  if let reviewError = error as? AnkiReviewHistoryError,
     let failure = reviewError.failurePayload {
    if case .invalidReview(let page, let index, _) = failure,
       page == 1, index == 0 {
      return
    }
  }
  Issue.record(
    "\(label): expected invalidReview(page: 1, index: 0), got \(String(describing: error))",
    sourceLocation: sourceLocation)
}

private func startAttachedRace<T: Sendable>(
  _ race: TimeoutRace<T>
) async -> _Concurrency.Task<T, any Error> {
  let (stream, continuation) = AsyncStream<Int>.makeStream()
  let task = _Concurrency.Task<T, any Error> {
    return try await withCheckedThrowingContinuation {
      (checked: CheckedContinuation<T, any Error>) in
      race.attach(checked)
      continuation.yield(1)
    }
  }
  var iterator = stream.makeAsyncIterator()
  _ = await iterator.next()
  return task
}

// Hand-calculated wire fixture with seven records across two study days and two cards.
private func handCalculatedWireRecords() -> [String] {
  [
    validReviewJSON(id: 36_000_123, cardID: 101) { r in
      r["syncSequence"] = 5
    },
    validReviewJSON(id: 39_600_456, cardID: 101) { r in
      r["rating"] = "again"
      r["interval"] = ["value": 1, "unit": "days"]
      r["previousInterval"] = ["value": 25, "unit": "days"]
      r["elapsedMs"] = 6000
      r["syncSequence"] = 6
    },
    validReviewJSON(id: 118_800_000, cardID: 101) { r in
      r["rating"] = "hard"
      r["interval"] = ["value": 3, "unit": "days"]
      r["previousInterval"] = ["value": 2, "unit": "days"]
      r["elapsedMs"] = 3000
      r["syncSequence"] = 7
    },
    validReviewJSON(id: 122_400_000, cardID: 202) { r in
      r["rating"] = "easy"
      r["interval"] = ["value": 4, "unit": "days"]
      r["previousInterval"] = ["value": 22, "unit": "days"]
      r["elapsedMs"] = 2000
      r["syncSequence"] = 8
    },
    validReviewJSON(id: 201_600_789, cardID: 202) { r in
      r["interval"] = ["value": 5, "unit": "days"]
      r["previousInterval"] = ["value": 0, "unit": "days"]
      r["elapsedMs"] = 1500
      r["kind"] = "learning"
      r["syncSequence"] = 9
    },
    validReviewJSON(id: 205_200_000, cardID: 202) { r in
      r["interval"] = ["value": 1, "unit": "days"]
      r["previousInterval"] = ["value": 30, "unit": "days"]
      r["elapsedMs"] = 1000
      r["kind"] = "learning"
      r["syncSequence"] = 10
    },
    validReviewJSON(id: 302_400_000, cardID: 101) { r in
      r["rating"] = "again"
      r["interval"] = ["value": 1, "unit": "days"]
      r["previousInterval"] = ["value": 21, "unit": "days"]
      r["elapsedMs"] = 5000
      r["syncSequence"] = 11
    },
  ]
}

struct AnkiReviewHistoryTests {
  @Test func testValidSinglePageAndEmptyHistory() async throws {
    let id: Int64 = 36_000_123
    let review = validReviewJSON(id: id, cardID: 101) { r in
      r["syncSequence"] = 5
    }
    let (server, transport) = makeTransport(pages: [.result(pageResult([review]))])
    let result = try await retrieveAnkiReviewHistory(
      window: alignedWindow, dayBoundary: utcMidnight, transport: transport)

    #expect(result.status == .complete)
    #expect(result.selector == .allHistory)
    #expect(result.window == alignedWindow)
    #expect(result.dayBoundary == utcMidnight)
    #expect(result.studyDayCoverage == .completeStudyDays)
    #expect(result.profile == "Main")
    #expect(result.session == "sess-A")
    #expect(result.scheduler == .sm2)
    #expect(result.limitations == [.cursorSnapshotMayOmitRemovedRows, .snapshotConsistencyNotEstablished])
    #expect(result.records == [
      AnkiReviewRecord(
        id: id, cardID: 101, answeredAtMilliseconds: id, rating: .good,
        interval: AnkiReviewInterval(value: 10, unit: .days),
        previousInterval: AnkiReviewInterval(value: 30, unit: .days),
        factorValue: 2500, elapsedMilliseconds: 4000, kind: .review, syncSequence: 5)
    ])
    #expect(result.diagnostics.pagesFetched == 1)
    #expect(result.diagnostics.recordsReceived == 1)
    #expect(result.diagnostics.uniqueReviewIDs == 1)
    #expect(result.diagnostics.detectedOmittedRowPages == 0)
    #expect(result.diagnostics.largestResponseBytes > 0)
    #expect(result.report.firstPerCardPerDay.all.denominator == 1)
    #expect(result.report.firstPerCardPerDay.all.numerator == 1)
    #expect(result.report.firstPerCardPerDay.mature.denominator == 1)
    #expect(result.report.categories.review == 1)

    #expect(server.methods == ["collection.get", "reviews.list"])
    #expect(server.requestIDs == [1, 2])
    let requests = server.requests
    #expect(requests[0]["jsonrpc"] as? String == "2.0")
    let collectionParams = requests[0]["params"] as? [String: Any]
    #expect(collectionParams?.isEmpty == true)
    let params = requests[1]["params"] as? [String: Any]
    #expect(params?.count == 3)
    #expect(params?["session"] as? String == "sess-A")
    #expect(params?["limit"] as? Int == 1000)
    #expect(params?["includeManual"] as? Bool == true)
    #expect(params?["cursor"] == nil)
    #expect(params?["cardIds"] == nil)
    #expect(params?["deck"] == nil)
    #expect(params?["includeChildren"] == nil)
    #expect(params?["membership"] == nil)
    #expect(params?["afterId"] == nil)

    // Nullable rating decodes as nil without defaulting to a rating.
    let manual = validReviewJSON(id: 36_000_456, cardID: 102) { r in
      r["rating"] = NSNull()
      r["kind"] = "manual"
      r["interval"] = ["value": 0, "unit": "seconds"]
      r["previousInterval"] = ["value": 0, "unit": "seconds"]
      r["elapsedMs"] = 0
    }
    let (_, manualTransport) = makeTransport(pages: [.result(pageResult([manual]))])
    let manualResult = try await retrieveAnkiReviewHistory(
      window: alignedWindow, dayBoundary: utcMidnight, transport: manualTransport)
    #expect(manualResult.records.count == 1)
    #expect(manualResult.records[0].rating == nil)
    #expect(manualResult.records[0].kind == .manual)
    #expect(manualResult.records[0].interval == AnkiReviewInterval(value: 0, unit: .seconds))
    #expect(manualResult.records[0].elapsedMilliseconds == 0)
    #expect(manualResult.report.categories.manual == 1)
    #expect(manualResult.report.firstPerCardPerDay.all.denominator == 0)

    let (emptyServer, emptyTransport) = makeTransport(pages: [.result(pageResult([]))])
    let empty = try await retrieveAnkiReviewHistory(
      window: alignedWindow, dayBoundary: utcMidnight, transport: emptyTransport)
    #expect(empty.status == .complete)
    #expect(empty.records.isEmpty)
    #expect(empty.diagnostics.pagesFetched == 1)
    #expect(empty.diagnostics.recordsReceived == 0)
    #expect(empty.report.firstPerCardPerDay.all.denominator == 0)
    #expect(empty.report.firstPerCardPerDay.all.passRate == nil)
    #expect(emptyServer.methods == ["collection.get", "reviews.list"])
  }

  @Test func testHandCalculatedMultipageEndToEnd() async throws {
    let records = handCalculatedWireRecords()
    let (server, transport) = makeTransport(pages: [
      .result(pageResult(Array(records[0..<4]), nextCursor: "cursor-2")),
      .result(pageResult(Array(records[4...])))
    ])
    let result = try await retrieveAnkiReviewHistory(
      window: alignedWindow, dayBoundary: utcMidnight,
      policy: testPolicy(pageSize: 4), transport: transport)

    #expect(result.status == .complete)
    #expect(result.studyDayCoverage == .completeStudyDays)
    #expect(result.diagnostics.pagesFetched == 2)
    #expect(result.diagnostics.recordsReceived == 7)
    #expect(result.diagnostics.uniqueReviewIDs == 7)
    #expect(result.diagnostics.detectedOmittedRowPages == 0)
    #expect(result.session == "sess-A")
    #expect(result.records.count == 7)
    #expect(result.records[0] == AnkiReviewRecord(
      id: 36_000_123, cardID: 101, answeredAtMilliseconds: 36_000_123, rating: .good,
      interval: AnkiReviewInterval(value: 10, unit: .days),
      previousInterval: AnkiReviewInterval(value: 30, unit: .days),
      factorValue: 2500, elapsedMilliseconds: 4000, kind: .review, syncSequence: 5))
    #expect(result.records[4].answeredAtMilliseconds == 201_600_789)
    #expect(result.records[4].kind == .learning)
    #expect(result.records[4].previousInterval == AnkiReviewInterval(value: 0, unit: .days))
    #expect(result.records[6].id == 302_400_000)
    #expect(result.records[6].rating == .again)

    let report = result.report
    let first = report.firstPerCardPerDay
    let compat = report.anki2611RetentionGraph

    // First eligible review-kind rated record per card and study day:
    // ids e1, e3, e4, e7 -> 4 events, 3 passes, 2 unique cards; e2 suppressed.
    #expect(first.all.numerator == 3)
    #expect(first.all.denominator == 4)
    #expect(first.all.uniqueCardCount == 2)
    #expect(first.all.passRate == 0.75)
    #expect(first.all.elapsedTime.eventsWithUsableTime == 4)
    #expect(first.all.elapsedTime.eventsWithoutUsableTime == 0)
    #expect(first.all.elapsedTime.totalMilliseconds == 14_000)
    #expect(first.all.elapsedTime.medianMilliseconds == 3500)
    // Semantic mature: e1 (30 days), e4 (22 days), e7 (21 days) -> 2/3 passes.
    #expect(first.mature.numerator == 2)
    #expect(first.mature.denominator == 3)
    #expect(first.mature.uniqueCardCount == 2)
    #expect(first.mature.elapsedTime.totalMilliseconds == 11_000)
    #expect(first.mature.elapsedTime.medianMilliseconds == 4000)
    // Young: e3 (2 days) -> 1/1.
    #expect(first.young.numerator == 1)
    #expect(first.young.denominator == 1)
    #expect(first.young.uniqueCardCount == 1)
    #expect(first.young.elapsedTime.totalMilliseconds == 3000)
    #expect(first.maturityUnclassified.denominator == 0)
    #expect(first.maturityUnclassified.passRate == nil)

    // Compatibility view: review events e1..e4,e7 plus learning e6 (prior 30 days).
    #expect(compat.all.numerator == 4)
    #expect(compat.all.denominator == 6)
    #expect(compat.all.uniqueCardCount == 2)
    #expect(compat.all.elapsedTime.eventsWithUsableTime == 6)
    #expect(compat.all.elapsedTime.totalMilliseconds == 21_000)
    #expect(compat.all.elapsedTime.medianMilliseconds == 3500)
    #expect(compat.mature.numerator == 3)
    #expect(compat.mature.denominator == 5)
    #expect(compat.mature.uniqueCardCount == 2)
    #expect(compat.mature.elapsedTime.totalMilliseconds == 18_000)
    #expect(compat.mature.elapsedTime.medianMilliseconds == 4000)
    #expect(compat.young.numerator == 1)
    #expect(compat.young.denominator == 1)
    #expect(compat.young.uniqueCardCount == 1)
    #expect(compat.maturityUnclassified.denominator == 0)
    #expect(report.uncertainty == .notEstimated(reason: AnkiRecallUncertainty.repeatedCardDependenceReason))

    #expect(report.categories.review == 5)
    #expect(report.categories.learning == 2)
    #expect(report.categories.relearning == 0)
    #expect(report.categories.filtered == 0)
    #expect(report.categories.manual == 0)
    #expect(report.categories.rescheduled == 0)
    #expect(report.categories.missingKind == 0)
    #expect(report.categories.total == 7)

    // Lapses: e2 and e7 are review-kind again on card 101; both mature.
    #expect(report.lapses.eventCount == 2)
    #expect(report.lapses.uniqueCardCount == 1)
    #expect(report.lapses.matureEventCount == 2)
    #expect(report.lapses.youngEventCount == 0)
    #expect(report.lapses.unclassifiedMaturityEventCount == 0)

    let d = report.diagnostics
    #expect(d.inputRecordCount == 7)
    #expect(d.invalidIdentityRecords == 0)
    #expect(d.exactDuplicateRecordsSuppressed == 0)
    #expect(d.conflictingReviewIDs == 0)
    #expect(d.missingOrInvalidTimestampRecords == 0)
    #expect(d.outOfWindowRecords == 0)
    #expect(d.unattributedCardRecords == 0)
    #expect(d.cardScopeApplied == false)
    #expect(d.missingRatingRecords == 0)
    #expect(d.missingIntervalRecords == 0)
    #expect(d.missingPreviousIntervalRecords == 0)
    #expect(d.negativeIntervalRecords == 0)
    #expect(d.missingElapsedTimeRecords == 0)
    #expect(d.negativeElapsedTimeRecords == 0)
    #expect(d.firstPerCardPerDaySuppressedEvents == 1)

    #expect(server.methods == ["collection.get", "reviews.list", "reviews.list"])
    #expect(server.requestIDs == [1, 2, 3])
    let firstParams = server.requests[1]["params"] as? [String: Any]
    let secondParams = server.requests[2]["params"] as? [String: Any]
    #expect(firstParams?["session"] as? String == "sess-A")
    #expect(firstParams?["cursor"] == nil)
    #expect(firstParams?["limit"] as? Int == 4)
    #expect(secondParams?["session"] as? String == "sess-A")
    #expect(secondParams?["cursor"] as? String == "cursor-2")
  }

  @Test func testRequiredFieldTypeAndRangeValidation() async {
    var missingKind = baseReview(id: 36_000_123, cardID: 101)
    missingKind.removeValue(forKey: "kind")
    await expectInvalidReviewObject(missingKind, label: "missing kind")

    var missingCard = baseReview(id: 36_000_123, cardID: 101)
    missingCard.removeValue(forKey: "cardId")
    await expectInvalidReviewObject(missingCard, label: "missing cardId")

    var extra = baseReview(id: 36_000_123, cardID: 101)
    extra["extra"] = 1
    await expectInvalidReviewObject(extra, label: "extra field")

    var numericID = baseReview(id: 36_000_123, cardID: 101)
    numericID["id"] = 36_000_123
    await expectInvalidReviewObject(numericID, label: "numeric id")

    var leadingZeroID = baseReview(id: 36_000_123, cardID: 101)
    leadingZeroID["id"] = "036000123"
    await expectInvalidReviewObject(leadingZeroID, label: "leading zero id")

    var zeroCard = baseReview(id: 36_000_123, cardID: 101)
    zeroCard["cardId"] = "0"
    await expectInvalidReviewObject(zeroCard, label: "zero cardId")

    var negativeCard = baseReview(id: 36_000_123, cardID: 101)
    negativeCard["cardId"] = "-5"
    await expectInvalidReviewObject(negativeCard, label: "negative cardId")

    var overflowID = baseReview(id: 36_000_123, cardID: 101)
    overflowID["id"] = "9223372036854775808"
    await expectInvalidReviewObject(overflowID, label: "overflow id")

    var invalidRatings: [[String: Any]] = []
    var badRating = baseReview(id: 36_000_123, cardID: 101)
    badRating["rating"] = "perfect"
    invalidRatings.append(badRating)
    var numericRating = baseReview(id: 36_000_123, cardID: 101)
    numericRating["rating"] = 3
    invalidRatings.append(numericRating)
    for (index, object) in invalidRatings.enumerated() {
      await expectInvalidReviewObject(object, label: "rating case \(index)")
    }

    var intervalString = baseReview(id: 36_000_123, cardID: 101)
    intervalString["interval"] = "10 days"
    await expectInvalidReviewObject(intervalString, label: "interval not object")

    var negativeInterval = baseReview(id: 36_000_123, cardID: 101)
    negativeInterval["interval"] = ["value": -1, "unit": "days"]
    await expectInvalidReviewObject(negativeInterval, label: "negative interval")

    var badIntervalUnit = baseReview(id: 36_000_123, cardID: 101)
    badIntervalUnit["interval"] = ["value": 1, "unit": "minutes"]
    await expectInvalidReviewObject(badIntervalUnit, label: "bad interval unit")

    var missingIntervalUnit = baseReview(id: 36_000_123, cardID: 101)
    missingIntervalUnit["interval"] = ["value": 1]
    await expectInvalidReviewObject(missingIntervalUnit, label: "missing interval unit")

    var extraIntervalField = baseReview(id: 36_000_123, cardID: 101)
    extraIntervalField["interval"] = ["value": 1, "unit": "days", "extra": 1]
    await expectInvalidReviewObject(extraIntervalField, label: "extra interval field")

    var fractionalInterval = baseReview(id: 36_000_123, cardID: 101)
    fractionalInterval["interval"] = ["value": 1.5, "unit": "days"]
    await expectInvalidReviewObject(fractionalInterval, label: "fractional interval")

    var negativePrevious = baseReview(id: 36_000_123, cardID: 101)
    negativePrevious["previousInterval"] = ["value": -2, "unit": "days"]
    await expectInvalidReviewObject(negativePrevious, label: "negative previousInterval")

    var badPreviousUnit = baseReview(id: 36_000_123, cardID: 101)
    badPreviousUnit["previousInterval"] = ["value": 2, "unit": "weeks"]
    await expectInvalidReviewObject(badPreviousUnit, label: "bad previousInterval unit")

    var factorString = baseReview(id: 36_000_123, cardID: 101)
    factorString["factor"] = 2500
    await expectInvalidReviewObject(factorString, label: "factor not object")

    var badFactorEncoding = baseReview(id: 36_000_123, cardID: 101)
    badFactorEncoding["factor"] = ["encoding": "percent", "value": 2500]
    await expectInvalidReviewObject(badFactorEncoding, label: "bad factor encoding")

    var missingFactorValue = baseReview(id: 36_000_123, cardID: 101)
    missingFactorValue["factor"] = ["encoding": "unknown"]
    await expectInvalidReviewObject(missingFactorValue, label: "missing factor value")

    var negativeFactor = baseReview(id: 36_000_123, cardID: 101)
    negativeFactor["factor"] = ["encoding": "unknown", "value": -1]
    await expectInvalidReviewObject(negativeFactor, label: "negative factor")

    var fractionalFactor = baseReview(id: 36_000_123, cardID: 101)
    fractionalFactor["factor"] = ["encoding": "unknown", "value": 2500.5]
    await expectInvalidReviewObject(fractionalFactor, label: "fractional factor")

    var negativeElapsed = baseReview(id: 36_000_123, cardID: 101)
    negativeElapsed["elapsedMs"] = -1
    await expectInvalidReviewObject(negativeElapsed, label: "negative elapsedMs")

    var fractionalElapsed = baseReview(id: 36_000_123, cardID: 101)
    fractionalElapsed["elapsedMs"] = 4000.5
    await expectInvalidReviewObject(fractionalElapsed, label: "fractional elapsedMs")

    var stringElapsed = baseReview(id: 36_000_123, cardID: 101)
    stringElapsed["elapsedMs"] = "4000"
    await expectInvalidReviewObject(stringElapsed, label: "string elapsedMs")

    var badKind = baseReview(id: 36_000_123, cardID: 101)
    badKind["kind"] = "cram"
    await expectInvalidReviewObject(badKind, label: "bad kind")

    var negativeSync = baseReview(id: 36_000_123, cardID: 101)
    negativeSync["syncSequence"] = -2
    await expectInvalidReviewObject(negativeSync, label: "negative syncSequence")

    var stringSync = baseReview(id: 36_000_123, cardID: 101)
    stringSync["syncSequence"] = "0"
    await expectInvalidReviewObject(stringSync, label: "string syncSequence")

    await expectInvalidReviewText("[]", label: "review not object")
  }

  @Test func testTimestampPrecisionAndIntervalWindowBoundaries() async throws {
    // Anchor timestamps validated against known UTC values.
    let anchorID: Int64 = 1_709_210_096_789
    let anchor = validReviewJSON(id: anchorID, cardID: 501) { r in
      r["answeredAt"] = "2024-02-29T12:34:56.789Z"
    }
    let epochOne = validReviewJSON(id: 1, cardID: 501) { r in
      r["answeredAt"] = "1970-01-01T00:00:00.001Z"
    }
    let wideWindow = AnkiRecallWindow(
      startMilliseconds: 0, endMilliseconds: 20_000 * 86_400_000)!
    let (_, timestampTransport) = makeTransport(pages: [.result(pageResult([anchor, epochOne]))])
    let timestampResult = try await retrieveAnkiReviewHistory(
      window: wideWindow, dayBoundary: utcMidnight, transport: timestampTransport)
    #expect(timestampResult.records.map(\.id) == [anchorID, 1])
    #expect(timestampResult.records.map(\.answeredAtMilliseconds) == [anchorID, 1])
    #expect(timestampResult.report.diagnostics.outOfWindowRecords == 0)

    let malformedTimestamps: [(String, Int64, String)] = [
      ("missing milliseconds", 1_709_210_096_000, "2024-02-29T12:34:56Z"),
      ("six fractional digits", 1_709_210_096_789, "2024-02-29T12:34:56.789123Z"),
      ("offset instead of Z", 1_709_210_096_789, "2024-02-29T12:34:56.789+00:00"),
      ("lowercase z", 1_709_210_096_789, "2024-02-29T12:34:56.789z"),
      ("space separator", 1_709_210_096_789, "2024-02-29 12:34:56.789Z"),
      ("non-leap February 29", 1_772_386_496_000, "2026-02-29T12:34:56.000Z"),
      ("leap second", 1_709_218_796_000, "2024-02-29T23:59:60.000Z"),
      ("hour 24", 1_709_222_400_000, "2024-02-29T24:00:00.000Z"),
      ("month 13", 1_709_210_096_789, "2024-13-01T00:00:00.000Z"),
      ("year zero", 1, "0000-01-01T00:00:00.000Z"),
      ("mismatched id", anchorID, "2024-02-29T12:34:56.790Z"),
    ]
    for (label, id, text) in malformedTimestamps {
      let review = validReviewJSON(id: id, cardID: 501) { r in
        r["answeredAt"] = text
      }
      await expectInvalidReviewText(review, label: label)
    }

    // Window [day 10, day 11) in UTC with midnight rollover.
    let day10: Int64 = 864_000_000
    let day11: Int64 = 950_400_000
    let window = AnkiRecallWindow(startMilliseconds: day10, endMilliseconds: day11)!
    let boundaryStart = validReviewJSON(id: day10, cardID: 601) { r in
      r["interval"] = ["value": 0, "unit": "days"]
      r["previousInterval"] = ["value": 21, "unit": "days"]
      r["factor"] = ["encoding": "unknown", "value": 0]
      r["elapsedMs"] = 0
      r["syncSequence"] = -1
    }
    let beforeEnd = validReviewJSON(id: day11 - 1, cardID: 601) { r in
      r["previousInterval"] = ["value": 1_814_399, "unit": "seconds"]
      r["elapsedMs"] = 500
    }
    let secondsMature = validReviewJSON(id: day10 + 5_000, cardID: 602) { r in
      r["interval"] = ["value": 0, "unit": "seconds"]
      r["previousInterval"] = ["value": 1_814_400, "unit": "seconds"]
      r["factor"] = ["encoding": "fsrsNormalizedDifficulty", "value": 5000]
      r["elapsedMs"] = 1234
    }
    let atEnd = validReviewJSON(id: day11, cardID: 603)
    let (_, boundaryTransport) = makeTransport(pages: [.result(pageResult([
      boundaryStart, beforeEnd, secondsMature, atEnd
    ]))])
    let boundaryResult = try await retrieveAnkiReviewHistory(
      window: window, dayBoundary: utcMidnight, transport: boundaryTransport)

    #expect(boundaryResult.status == .complete)
    #expect(boundaryResult.records.count == 4)
    #expect(boundaryResult.records[0].answeredAtMilliseconds == day10)
    #expect(boundaryResult.records[0].interval == AnkiReviewInterval(value: 0, unit: .days))
    #expect(boundaryResult.records[0].factorValue == 0)
    #expect(boundaryResult.records[0].elapsedMilliseconds == 0)
    #expect(boundaryResult.records[0].syncSequence == -1)
    #expect(boundaryResult.records[1].answeredAtMilliseconds == day11 - 1)
    #expect(boundaryResult.records[2].factorValue == 5000)
    #expect(boundaryResult.records[3].answeredAtMilliseconds == day11)

    let report = boundaryResult.report
    #expect(report.diagnostics.outOfWindowRecords == 1)
    #expect(report.diagnostics.missingOrInvalidTimestampRecords == 0)
    #expect(report.diagnostics.firstPerCardPerDaySuppressedEvents == 1)
    #expect(report.firstPerCardPerDay.all.denominator == 2)
    #expect(report.firstPerCardPerDay.all.numerator == 2)
    #expect(report.firstPerCardPerDay.all.uniqueCardCount == 2)
    #expect(report.firstPerCardPerDay.all.elapsedTime.totalMilliseconds == 1234)
    #expect(report.firstPerCardPerDay.all.elapsedTime.medianMilliseconds == 617)
    // Semantic maturity counts 1,814,400 seconds as 21 days; compatibility view keeps
    // seconds-encoded prior intervals young.
    #expect(report.firstPerCardPerDay.mature.denominator == 2)
    #expect(report.firstPerCardPerDay.young.denominator == 0)
    #expect(report.firstPerCardPerDay.maturityUnclassified.denominator == 0)
    #expect(report.anki2611RetentionGraph.all.denominator == 3)
    #expect(report.anki2611RetentionGraph.all.numerator == 3)
    #expect(report.anki2611RetentionGraph.mature.denominator == 1)
    #expect(report.anki2611RetentionGraph.young.denominator == 2)
    #expect(report.anki2611RetentionGraph.all.elapsedTime.totalMilliseconds == 1734)
    #expect(report.anki2611RetentionGraph.all.elapsedTime.medianMilliseconds == 500)
  }

  @Test func testDuplicateRecordsAndConflictingIdentitiesAcrossPages() async throws {
    let a = validReviewJSON(id: 36_000_001, cardID: 101)
    let b = validReviewJSON(id: 36_000_002, cardID: 102)
    let c = validReviewJSON(id: 36_000_003, cardID: 103)
    let d = validReviewJSON(id: 36_000_004, cardID: 104)

    // Exact duplicate across pages is preserved as a record and suppressed by analytics.
    let (_, duplicateTransport) = makeTransport(pages: [
      .result(pageResult([a, b, c], nextCursor: "c1")),
      .result(pageResult([a, d]))
    ])
    let duplicateResult = try await retrieveAnkiReviewHistory(
      window: alignedWindow, dayBoundary: utcMidnight,
      policy: testPolicy(pageSize: 3), transport: duplicateTransport)
    #expect(duplicateResult.status == .complete)
    #expect(duplicateResult.records.count == 5)
    #expect(duplicateResult.diagnostics.pagesFetched == 2)
    #expect(duplicateResult.diagnostics.recordsReceived == 5)
    #expect(duplicateResult.diagnostics.uniqueReviewIDs == 4)
    #expect(duplicateResult.diagnostics.detectedOmittedRowPages == 0)
    #expect(duplicateResult.report.diagnostics.inputRecordCount == 5)
    #expect(duplicateResult.report.diagnostics.exactDuplicateRecordsSuppressed == 1)
    #expect(duplicateResult.report.diagnostics.conflictingReviewIDs == 0)
    #expect(duplicateResult.report.firstPerCardPerDay.all.denominator == 4)
    #expect(duplicateResult.report.firstPerCardPerDay.all.numerator == 4)
    #expect(duplicateResult.report.firstPerCardPerDay.all.uniqueCardCount == 4)

    // Same review ID with a changed field across pages is rejected, not merged.
    let changedElapsed = validReviewJSON(id: 36_000_001, cardID: 101) { r in
      r["elapsedMs"] = 4001
    }
    let (_, conflictTransport) = makeTransport(pages: [
      .result(pageResult([a], nextCursor: "c1")),
      .result(pageResult([changedElapsed]))
    ])
    await expectFailed(
      .conflictingReviewIdentity(reviewID: 36_000_001, firstPage: 1, duplicatePage: 2),
      label: "elapsed conflict", transport: conflictTransport, policy: testPolicy(pageSize: 1))

    // Same numeric factor and all analytic fields equal, but encoding differs: conflict.
    let changedEncoding = validReviewJSON(id: 36_000_001, cardID: 101) { r in
      r["factor"] = ["encoding": "legacySm2EasePermille", "value": 2500]
    }
    let (_, encodingTransport) = makeTransport(pages: [
      .result(pageResult([a], nextCursor: "c1")),
      .result(pageResult([changedEncoding]))
    ])
    await expectFailed(
      .conflictingReviewIdentity(reviewID: 36_000_001, firstPage: 1, duplicatePage: 2),
      label: "factor encoding conflict", transport: encodingTransport, policy: testPolicy(pageSize: 1))

    // Conflict within one page is also rejected.
    let (_, samePageTransport) = makeTransport(pages: [
      .result(pageResult([a, changedElapsed]))
    ])
    await expectFailed(
      .conflictingReviewIdentity(reviewID: 36_000_001, firstPage: 1, duplicatePage: 1),
      label: "same-page conflict", transport: samePageTransport)
  }

  @Test func testSessionBindingAndUpstreamErrorClassification() async throws {
    let r1 = validReviewJSON(id: 36_000_001, cardID: 101)
    let r2 = validReviewJSON(id: 36_000_002, cardID: 102)
    let r3 = validReviewJSON(id: 36_000_003, cardID: 103)
    let (server, transport) = makeTransport(pages: [
      .result(pageResult([r1, r2], nextCursor: "c1")),
      .result(pageResult([r3]))
    ])
    let result = try await retrieveAnkiReviewHistory(
      window: alignedWindow, dayBoundary: utcMidnight,
      policy: testPolicy(pageSize: 2), transport: transport)
    #expect(result.status == .complete)
    #expect(result.session == "sess-A")
    #expect(server.methods == ["collection.get", "reviews.list", "reviews.list"])
    let listRequests = server.requests.filter { ($0["method"] as? String) == "reviews.list" }
    #expect(listRequests.count == 2)
    for request in listRequests {
      let params = request["params"] as? [String: Any]
      #expect(params?["session"] as? String == "sess-A")
    }
    #expect((listRequests[0]["params"] as? [String: Any])?["cursor"] == nil)
    #expect((listRequests[1]["params"] as? [String: Any])?["cursor"] as? String == "c1")

    // Stale session on a continuation page fails without returning partial history.
    let (_, staleSessionTransport) = makeTransport(pages: [
      .result(pageResult([r1], nextCursor: "c1")),
      .error(code: 1005, message: "Session changed", dataType: "staleSession", retryable: false)
    ])
    await expectFailed(
      .staleSession(page: 2, message: "Session changed"),
      label: "stale session", transport: staleSessionTransport, policy: testPolicy(pageSize: 1))

    let (_, staleCursorTransport) = makeTransport(pages: [
      .result(pageResult([r1], nextCursor: "c1")),
      .error(code: 1014, message: "Cursor expired", dataType: "staleCursor", retryable: false)
    ])
    await expectFailed(
      .staleCursor(page: 2, message: "Cursor expired"),
      label: "stale cursor", transport: staleCursorTransport, policy: testPolicy(pageSize: 1))

    let unavailableMessage = "Collection is busy"
    let (_, unavailableTransport) = makeTransport(
      collection: .error(
        code: 1004, message: unavailableMessage, dataType: "collectionUnavailable", retryable: true),
      pages: [])
    await expectUnavailable(
      .collectionUnavailable(message: unavailableMessage), transport: unavailableTransport)

    let capabilityMessage = "reviews.list is not available"
    let (_, capabilityTransport) = makeTransport(
      collection: .error(
        code: 1006, message: capabilityMessage, dataType: "unsupportedCapability", retryable: false),
      pages: [])
    await expectUnavailable(
      .unsupportedCapability(message: capabilityMessage), transport: capabilityTransport)

    // Busy can surface from page capacity even though reviews.list docs omit it.
    let (_, busyTransport) = makeTransport(pages: [
      .error(code: 1010, message: "Server busy", dataType: "busy", retryable: true)
    ])
    await expectFailed(
      .apiError(page: 1, code: 1010, type: "busy", message: "Server busy"),
      label: "busy error", transport: busyTransport)

    let (_, notFoundTransport) = makeTransport(pages: [
      .error(code: 1001, message: "Card not found", dataType: "notFound", retryable: false)
    ])
    await expectFailed(
      .apiError(page: 1, code: 1001, type: "notFound", message: "Card not found"),
      label: "notFound error", transport: notFoundTransport)

    let (_, internalTransport) = makeTransport(pages: [
      .raw("{\"jsonrpc\":\"2.0\",\"id\":2,\"error\":{\"code\":-32603,\"message\":\"Internal error\"}}")
    ])
    await expectFailed(
      .apiError(page: 1, code: -32603, type: nil, message: "Internal error"),
      label: "internal error without data", transport: internalTransport)
  }

  @Test func testMalformedEnvelopesAndResponsesAreRejectedConservatively() async {
    let pageEnvelopeCases: [(String, String, String)] = [
      ("invalid JSON", "not json", "invalid JSON"),
      ("non-object envelope", "[]", "envelope must be an object"),
      ("wrong version", #"{"jsonrpc":"1.0","id":2,"result":{"items":[],"nextCursor":null}}"#, "jsonrpc must be 2.0"),
      ("extra envelope field", #"{"jsonrpc":"2.0","id":2,"result":{"items":[],"nextCursor":null},"extra":1}"#, "unexpected envelope field(s): extra"),
      ("both result and error", #"{"jsonrpc":"2.0","id":2,"result":{"items":[],"nextCursor":null},"error":{"code":-32603,"message":"x"}}"#, "both result and error are present"),
      ("neither result nor error", #"{"jsonrpc":"2.0","id":2}"#, "result or error is required"),
      ("null result", #"{"jsonrpc":"2.0","id":2,"result":null}"#, "result must not be null"),
      ("non-object error", #"{"jsonrpc":"2.0","id":2,"error":"bad"}"#, "error must be an object"),
      ("missing error message", #"{"jsonrpc":"2.0","id":2,"error":{"code":-32603}}"#, "error: missing required field(s): message"),
      ("non-integer error code", #"{"jsonrpc":"2.0","id":2,"error":{"code":"-32603","message":"x"}}"#, "error code/message is malformed"),
      ("empty error message", #"{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":""}}"#, "error code/message is malformed"),
      ("extra error field", #"{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"x","extra":1}}"#, "error: unexpected field(s): extra"),
      ("error data not object", #"{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"x","data":[]}}"#, "error.data must be an object"),
      ("error data missing type", #"{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"x","data":{}}}"#, "error.data: missing required field(s): type"),
      ("error data empty type", #"{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"x","data":{"type":""}}}"#, "error.data.type must be a nonempty string"),
      ("error data extra field", #"{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"x","data":{"type":"internalError","extra":1}}}"#, "error.data: unexpected field(s): extra"),
      ("error details not object", #"{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"x","data":{"type":"internalError","details":"bad"}}}"#, "error.data.details must be an object"),
      ("error retryable not bool", #"{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"x","data":{"type":"internalError","retryable":"yes"}}}"#, "error.data.retryable must be boolean"),
      ("error type mismatch", #"{"jsonrpc":"2.0","id":2,"error":{"code":1005,"message":"x","data":{"type":"busy"}}}"#, "error.data.type does not match error.code"),
      ("known code without data", #"{"jsonrpc":"2.0","id":2,"error":{"code":1005,"message":"x"}}"#, "error.data.type is required for this error code"),
    ]
    for (label, raw, reason) in pageEnvelopeCases {
      let (_, transport) = makeTransport(pages: [.raw(raw)])
      await expectFailed(
        .malformedEnvelope(page: 1, reason: reason), label: label, transport: transport)
    }

    let (_, wrongIDTransport) = makeTransport(pages: [
      .raw(#"{"jsonrpc":"2.0","id":3,"result":{"items":[],"nextCursor":null}}"#)
    ])
    await expectFailed(
      .unexpectedResponseID(page: 1, expected: 2, actual: 3),
      label: "wrong response id", transport: wrongIDTransport)

    let (_, stringIDTransport) = makeTransport(pages: [
      .raw(#"{"jsonrpc":"2.0","id":"2","result":{"items":[],"nextCursor":null}}"#)
    ])
    await expectFailed(
      .unexpectedResponseID(page: 1, expected: 2, actual: nil),
      label: "string response id", transport: stringIDTransport)

    let (_, wrongCollectionIDTransport) = makeTransport(
      collection: .raw(#"{"jsonrpc":"2.0","id":5,"result":{"profile":"Main","session":"s","scheduler":"sm2"}}"#),
      pages: [])
    await expectFailed(
      .unexpectedResponseID(page: nil, expected: 1, actual: 5),
      label: "wrong collection response id", transport: wrongCollectionIDTransport)

    let collectionCases: [(String, ScriptedReply, String)] = [
      ("collection result not object", .result("[]"), "result must be an object"),
      ("collection missing profile", .result(#"{"session":"s","scheduler":"sm2"}"#), "missing required field(s): profile"),
      ("collection missing session", .result(#"{"profile":"Main","scheduler":"sm2"}"#), "missing required field(s): session"),
      ("collection extra field", .result(#"{"profile":"Main","session":"s","scheduler":"sm2","extra":1}"#), "unexpected field(s): extra"),
      ("collection empty profile", .result(#"{"profile":"","session":"s","scheduler":"sm2"}"#), "profile/session/scheduler is invalid"),
      ("collection empty session", .result(#"{"profile":"Main","session":"","scheduler":"sm2"}"#), "profile/session/scheduler is invalid"),
      ("collection unsupported scheduler", .result(#"{"profile":"Main","session":"s","scheduler":"v3"}"#), "profile/session/scheduler is invalid"),
      ("collection non-string profile", .result(#"{"profile":1,"session":"s","scheduler":"sm2"}"#), "profile/session/scheduler is invalid"),
    ]
    for (label, collectionReply, reason) in collectionCases {
      let (_, transport) = makeTransport(collection: collectionReply, pages: [])
      await expectFailed(
        .malformedCollectionResponse(reason: reason), label: label, transport: transport)
    }

    let pageCases: [(String, String, String)] = [
      ("page result not object", "[]", "result must be an object"),
      ("page missing nextCursor", #"{"items":[]}"#, "missing required field(s): nextCursor"),
      ("page extra field", #"{"items":[],"nextCursor":null,"extra":1}"#, "unexpected field(s): extra"),
      ("page items not array", #"{"items":{},"nextCursor":null}"#, "items must be an array"),
      ("page empty cursor string", #"{"items":[],"nextCursor":""}"#, "nextCursor must be a nonempty string or null"),
      ("page numeric cursor", #"{"items":[],"nextCursor":123}"#, "nextCursor must be a nonempty string or null"),
    ]
    for (label, result, reason) in pageCases {
      let (_, transport) = makeTransport(pages: [.result(result)])
      await expectFailed(
        .malformedReviewPage(page: 1, reason: reason), label: label, transport: transport)
    }

    let r1 = validReviewJSON(id: 36_000_001, cardID: 101)
    let r2 = validReviewJSON(id: 36_000_002, cardID: 102)
    let r3 = validReviewJSON(id: 36_000_003, cardID: 103)
    let (_, tooManyTransport) = makeTransport(pages: [
      .result(pageResult([r1, r2, r3]))
    ])
    await expectFailed(
      .malformedReviewPage(page: 1, reason: "page contains 3 records; requested limit is 2"),
      label: "page exceeds requested limit", transport: tooManyTransport,
      policy: testPolicy(pageSize: 2))
  }

  @Test func testRepeatedCursorNonprogressingAndResourceLimits() async {
    let r1 = validReviewJSON(id: 36_000_001, cardID: 101)
    let r2 = validReviewJSON(id: 36_000_002, cardID: 102)
    let r3 = validReviewJSON(id: 36_000_003, cardID: 103)
    let r4 = validReviewJSON(id: 36_000_004, cardID: 104)

    let (_, repeatedTransport) = makeTransport(pages: [
      .result(pageResult([r1, r2], nextCursor: "c1")),
      .result(pageResult([r3, r4], nextCursor: "c1"))
    ])
    await expectFailed(
      .repeatedCursor(page: 2, cursor: "c1"),
      label: "repeated cursor", transport: repeatedTransport, policy: testPolicy(pageSize: 2))

    let (_, cycledTransport) = makeTransport(pages: [
      .result(pageResult([r1], nextCursor: "c1")),
      .result(pageResult([r2], nextCursor: "c2")),
      .result(pageResult([r3], nextCursor: "c1"))
    ])
    await expectFailed(
      .repeatedCursor(page: 3, cursor: "c1"),
      label: "cycled cursor", transport: cycledTransport, policy: testPolicy(pageSize: 1))

    // An exact duplicate page adds no new IDs and is rejected as nonprogressing.
    let (_, duplicatePageTransport) = makeTransport(pages: [
      .result(pageResult([r1], nextCursor: "c1")),
      .result(pageResult([r1]))
    ])
    await expectFailed(
      .nonprogressingPage(page: 2, reason: "page added no new review IDs"),
      label: "nonprogressing duplicate page", transport: duplicatePageTransport,
      policy: testPolicy(pageSize: 1))

    let (_, emptyNonFinalTransport) = makeTransport(pages: [
      .result(pageResult([], nextCursor: "c1"))
    ])
    await expectFailed(
      .nonprogressingPage(page: 1, reason: "page returned no records"),
      label: "empty nonfinal page", transport: emptyNonFinalTransport)

    let (_, emptyLaterTransport) = makeTransport(pages: [
      .result(pageResult([r1], nextCursor: "c1")),
      .result(pageResult([]))
    ])
    await expectFailed(
      .nonprogressingPage(page: 2, reason: "page returned no records"),
      label: "empty later page", transport: emptyLaterTransport,
      policy: testPolicy(pageSize: 1))

    // A nonfinal short page detects omitted rows and marks incomplete.
    let (_, shortTransport) = makeTransport(pages: [
      .result(pageResult([r1, r2], nextCursor: "c1")),
      .result(pageResult([r3]))
    ])
    let short = try? await retrieveAnkiReviewHistory(
      window: alignedWindow, dayBoundary: utcMidnight,
      policy: testPolicy(pageSize: 3), transport: shortTransport)
    #expect(short?.status == .incomplete(reasons: [.upstreamCursorOmittedRowsDetected]))
    #expect(short?.diagnostics.detectedOmittedRowPages == 1)

    // Page limit is enforced before requesting another page.
    let (pageLimitServer, pageLimitTransport) = makeTransport(pages: [
      .result(pageResult([r1], nextCursor: "c1")),
      .result(pageResult([r2]))
    ])
    await expectFailed(
      .pageLimitExceeded(limit: 1),
      label: "page limit", transport: pageLimitTransport, policy: testPolicy(pageSize: 1, maxPages: 1))
    #expect(pageLimitServer.methods == ["collection.get", "reviews.list"])

    // Record limit spans pages.
    let (recordLimitServer, recordLimitTransport) = makeTransport(pages: [
      .result(pageResult([r1, r2], nextCursor: "c1")),
      .result(pageResult([r3]))
    ])
    await expectFailed(
      .recordLimitExceeded(limit: 2),
      label: "record limit", transport: recordLimitTransport,
      policy: testPolicy(pageSize: 2, maxRecords: 2))
    #expect(recordLimitServer.methods == ["collection.get", "reviews.list", "reviews.list"])

    // Response byte cap applies to collection responses and page responses.
    let (_, bigPageTransport) = makeTransport(pages: [
      .result(pageResult([r1]))
    ])
    await expectFailureMatching(
      label: "page response too large", transport: bigPageTransport,
      policy: testPolicy(maxResponseBytes: 250)
    ) { failure in
      if case .responseTooLarge(let page, let bytes, let limit) = failure {
        return page == 1 && bytes > 250 && limit == 250
      }
      return false
    }
    let (_, bigCollectionTransport) = makeTransport(pages: [.result(pageResult([]))])
    await expectFailureMatching(
      label: "collection response too large", transport: bigCollectionTransport,
      policy: testPolicy(maxResponseBytes: 50)
    ) { failure in
      if case .responseTooLarge(let page, let bytes, let limit) = failure {
        return page == nil && bytes > 50 && limit == 50
      }
      return false
    }
  }

  @Test func testPolicyBoundsAndStandardDefaults() {
    #expect(AnkiReviewHistoryPolicy(pageSize: 0) == nil)
    #expect(AnkiReviewHistoryPolicy(pageSize: 1001) == nil)
    #expect(AnkiReviewHistoryPolicy(pageSize: 1) != nil)
    #expect(AnkiReviewHistoryPolicy(pageSize: 1000) != nil)
    #expect(AnkiReviewHistoryPolicy(maxPages: 0) == nil)
    #expect(AnkiReviewHistoryPolicy(maxRecords: 0) == nil)
    #expect(AnkiReviewHistoryPolicy(maxResponseBytes: 0) == nil)
    #expect(AnkiReviewHistoryPolicy(maxElapsed: .zero) == nil)
    #expect(AnkiReviewHistoryPolicy(maxElapsed: .milliseconds(600_001)) == nil)
    #expect(AnkiReviewHistoryPolicy(maxElapsed: .seconds(600)) != nil)
    let standard = AnkiReviewHistoryPolicy.standard
    #expect(standard.pageSize == 1000)
    #expect(standard.maxPages == 1000)
    #expect(standard.maxRecords == 1_000_000)
    #expect(standard.maxResponseBytes == 4 * 1024 * 1024)
    #expect(standard.maxElapsed == .seconds(60))
  }

  @Test func testTimeoutRaceAcceptsOnlyFirstOutcomeAndResumesOnce() async throws {
    // An outcome stored before attachment cannot be overwritten.
    let earlyRace = TimeoutRace<String>()
    #expect(earlyRace.finish(.success("stored")) == true)
    #expect(earlyRace.finish(.failure(AnkiReviewHistoryError.failed(.timeout))) == false)
    #expect(earlyRace.finish(.failure(CancellationError())) == false)
    let earlyValue = try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<String, any Error>) in
      earlyRace.attach(continuation)
    }
    #expect(earlyValue == "stored")

    // Resuming an attached continuation also stores the accepted outcome.
    let attachedRace = TimeoutRace<String>()
    let attachedTask = await startAttachedRace(attachedRace)
    #expect(attachedRace.finish(.success("first")) == true)
    #expect(attachedRace.finish(.failure(AnkiReviewHistoryError.failed(.timeout))) == false)
    #expect(attachedRace.finish(.failure(CancellationError())) == false)
    let attachedValue = try await attachedTask.value
    #expect(attachedValue == "first")

    // Concurrent completion attempts accept exactly one winner and resume once.
    let concurrentRace = TimeoutRace<Int>()
    let concurrentTask = await startAttachedRace(concurrentRace)
    let acceptedCount = await withTaskGroup(of: Bool.self, returning: Int.self) { group in
      for index in 0..<8 {
        group.addTask { concurrentRace.finish(.success(index)) }
      }
      var count = 0
      for await accepted in group {
        if accepted {
          count += 1
        }
      }
      return count
    }
    #expect(acceptedCount == 1)
    let winner = try await concurrentTask.value
    #expect((0..<8).contains(winner))
  }

  @Test func testTimeoutRacePublishesOutcomeBeforeCancellationEffects() async throws {
    let cases: [(
      name: String,
      outcome: Result<String, any Error>,
      competing: Result<String, any Error>
    )] = [
      (
        "timeout",
        .failure(AnkiReviewHistoryError.failed(.timeout)),
        .failure(CancellationError())
      ),
      (
        "caller cancellation",
        .failure(CancellationError()),
        .failure(AnkiReviewHistoryError.failed(.timeout))
      ),
    ]
    for testCase in cases {
      let race = TimeoutRace<String>()
      let resultTask = await startAttachedRace(race)
      var cancelRan = false
      var competingAccepted = true
      let accepted = race.finish(testCase.outcome, thenCancel: {
        competingAccepted = race.finish(testCase.competing)
        cancelRan = true
      })
      #expect(accepted == true, Comment(rawValue: testCase.name))
      #expect(cancelRan, Comment(rawValue: testCase.name))
      #expect(competingAccepted == false, Comment(rawValue: testCase.name))
      do {
        _ = try await resultTask.value
        Issue.record("\(testCase.name): expected failure outcome")
      } catch {
        if testCase.name == "timeout" {
          #expect(error as? AnkiReviewHistoryError == .failed(.timeout))
        } else {
          #expect(error is CancellationError)
        }
      }
    }
  }

  @Test func testCancellationTimeoutAndPartialResponse() async {
    // Cancellation before the operation begins.
    let (_, preCancelledTransport) = makeTransport(collection: .hanging, pages: [])
    let cancelledTask = _Concurrency.Task {
      try await retrieveAnkiReviewHistory(
        window: alignedWindow, dayBoundary: utcMidnight, transport: preCancelledTransport)
    }
    cancelledTask.cancel()
    var preCancelledError: (any Error)?
    do {
      _ = try await cancelledTask.value
    } catch {
      preCancelledError = error
    }
    #expect(preCancelledError is CancellationError)

    // Cancellation while a continuation page is in flight.
    let r1 = validReviewJSON(id: 36_000_001, cardID: 101)
    let (cancelServer, cancelTransport) = makeTransport(pages: [
      .result(pageResult([r1], nextCursor: "c1")),
      .hanging
    ])
    let inFlightTask = _Concurrency.Task {
      try await retrieveAnkiReviewHistory(
        selector: .allHistory, window: alignedWindow, dayBoundary: utcMidnight,
        policy: testPolicy(pageSize: 1), transport: cancelTransport)
    }
    var waited = 0
    while cancelServer.requestCount < 3 && waited < 400 {
      try? await _Concurrency.Task.sleep(for: .milliseconds(5))
      waited += 1
    }
    #expect(cancelServer.requestCount == 3)
    inFlightTask.cancel()
    var inFlightError: (any Error)?
    do {
      _ = try await inFlightTask.value
    } catch {
      inFlightError = error
    }
    #expect(inFlightError is CancellationError)
    #expect(cancelServer.methods == ["collection.get", "reviews.list", "reviews.list"])

    // Whole-operation timeout, including an injected transport that ignores cancellation.
    let (_, timeoutTransport) = makeTransport(collection: .hanging, pages: [])
    await expectFailed(
      .timeout,
      label: "timeout", transport: timeoutTransport,
      policy: testPolicy(maxElapsed: .milliseconds(100)))

    let (_, uncooperativeTransport) = makeTransport(
      collection: .uncooperative(milliseconds: 800), pages: [])
    let timeoutClock = ContinuousClock()
    let timeoutStart = timeoutClock.now
    let uncooperativeError = await captureError(
      policy: testPolicy(maxElapsed: .milliseconds(80)),
      transport: uncooperativeTransport)
    let timeoutElapsed = timeoutStart.duration(to: timeoutClock.now)
    #expect(uncooperativeError as? AnkiReviewHistoryError == .failed(.timeout))
    #expect(timeoutElapsed < .milliseconds(500))

    // Cancellation returns promptly even when an in-flight transport ignores cancellation.
    let r2 = validReviewJSON(id: 36_000_002, cardID: 102)
    let (stubbornServer, stubbornTransport) = makeTransport(pages: [
      .result(pageResult([r2], nextCursor: "c1")),
      .uncooperative(milliseconds: 800)
    ])
    let stubbornTask = _Concurrency.Task {
      try await retrieveAnkiReviewHistory(
        selector: .allHistory, window: alignedWindow, dayBoundary: utcMidnight,
        policy: testPolicy(pageSize: 1), transport: stubbornTransport)
    }
    var waitedForStubborn = 0
    while stubbornServer.requestCount < 3 && waitedForStubborn < 400 {
      try? await _Concurrency.Task.sleep(for: .milliseconds(5))
      waitedForStubborn += 1
    }
    #expect(stubbornServer.requestCount == 3)
    let cancelClock = ContinuousClock()
    let cancelStart = cancelClock.now
    stubbornTask.cancel()
    var stubbornError: (any Error)?
    do {
      _ = try await stubbornTask.value
    } catch {
      stubbornError = error
    }
    let cancelElapsed = cancelStart.duration(to: cancelClock.now)
    #expect(stubbornError is CancellationError)
    #expect(cancelElapsed < .milliseconds(500))

    // Injected transport errors propagate unchanged.
    let throwingTransport: AnkiReviewHistoryTransport = { _ in
      throw FixtureTransportError(marker: "boom")
    }
    let transportError = await captureError(transport: throwingTransport)
    #expect(transportError as? FixtureTransportError == FixtureTransportError(marker: "boom"))

    // Truncated partial continuation response fails the whole retrieval.
    let (_, partialTransport) = makeTransport(pages: [
      .result(pageResult([r1], nextCursor: "c1")),
      .raw("{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"items\":[")
    ])
    await expectFailed(
      .malformedEnvelope(page: 2, reason: "invalid JSON"),
      label: "partial response", transport: partialTransport, policy: testPolicy(pageSize: 1))
  }

  @Test func testSelectorValidationRequestsAndIncompleteHistoryDisclosure() async throws {
    // Invalid selectors fail before any transport call.
    let (unusedServer, unusedTransport) = makeTransport(pages: [])
    await expectFailed(
      .invalidSelector("cardIds must contain at least one positive EntityId"),
      label: "empty cardIds", transport: unusedTransport, selector: .cards([]))
    await expectFailed(
      .invalidSelector("cardIds must not contain duplicates"),
      label: "duplicate cardIds", transport: unusedTransport,
      selector: .cards([AnkiEntityID("1")!, AnkiEntityID("1")!]))
    await expectFailed(
      .invalidSelector("deck.name must not be empty"),
      label: "empty deck name", transport: unusedTransport,
      selector: .deck(.name(""), includeChildren: false, membership: .current))
    #expect(unusedServer.requestCount == 0)

    let r101 = validReviewJSON(id: 36_000_001, cardID: 101)
    let r999 = validReviewJSON(id: 36_000_002, cardID: 999)

    // Cards selector sends cardIds and applies card scope in analytics.
    let (cardsServer, cardsTransport) = makeTransport(pages: [
      .result(pageResult([r101, r999]))
    ])
    let cardsResult = try await retrieveAnkiReviewHistory(
      selector: .cards([AnkiEntityID("101")!, AnkiEntityID("202")!]),
      window: alignedWindow, dayBoundary: utcMidnight, transport: cardsTransport)
    #expect(cardsResult.status == .complete)
    #expect(cardsResult.studyDayCoverage == .completeStudyDays)
    #expect(cardsResult.selector == .cards([AnkiEntityID("101")!, AnkiEntityID("202")!]))
    #expect(cardsResult.limitations == [
      .cursorSnapshotMayOmitRemovedRows,
      .snapshotConsistencyNotEstablished,
      .deletedCardHistoryUnavailableForCardAndDeckSelectors,
    ])
    #expect(cardsResult.records.count == 2)
    #expect(cardsResult.report.diagnostics.cardScopeApplied == true)
    #expect(cardsResult.report.diagnostics.unattributedCardRecords == 1)
    #expect(cardsResult.report.firstPerCardPerDay.all.denominator == 1)
    #expect(cardsResult.report.firstPerCardPerDay.all.numerator == 1)
    let cardsParams = cardsServer.requests[1]["params"] as? [String: Any]
    #expect(cardsParams?["cardIds"] as? [String] == ["101", "202"])
    #expect(cardsParams?["deck"] == nil)
    #expect(cardsParams?["includeChildren"] == nil)
    #expect(cardsParams?["membership"] == nil)
    #expect(cardsParams?["afterId"] == nil)
    #expect(cardsParams?["includeManual"] as? Bool == true)
    #expect(cardsParams?["session"] as? String == "sess-A")

    // Deck selector by id with children and home membership is explicitly incomplete.
    let (deckServer, deckTransport) = makeTransport(pages: [.result(pageResult([r101]))])
    let deckSelector = AnkiReviewHistorySelector.deck(
      .id(AnkiEntityID("555")!), includeChildren: true, membership: .home)
    let deckResult = try await retrieveAnkiReviewHistory(
      selector: deckSelector, window: alignedWindow, dayBoundary: utcMidnight,
      transport: deckTransport)
    #expect(deckResult.status == .incomplete(reasons: [.currentDeckMembershipNotHistorical]))
    #expect(deckResult.selector == deckSelector)
    #expect(deckResult.limitations == [
      .cursorSnapshotMayOmitRemovedRows,
      .snapshotConsistencyNotEstablished,
      .currentDeckMembershipIsRetroactive,
      .deletedCardHistoryUnavailableForCardAndDeckSelectors,
    ])
    #expect(deckResult.report.diagnostics.cardScopeApplied == false)
    let deckParams = deckServer.requests[1]["params"] as? [String: Any]
    let deckRef = deckParams?["deck"] as? [String: Any]
    #expect(deckRef?["id"] as? String == "555")
    #expect(deckRef?["name"] == nil)
    #expect(deckParams?["includeChildren"] as? Bool == true)
    #expect(deckParams?["membership"] as? String == "home")
    #expect(deckParams?["includeManual"] as? Bool == true)
    #expect(deckParams?["cardIds"] == nil)
    #expect(deckParams?["afterId"] == nil)

    // Deck selector by name with current membership and no children.
    let (namedServer, namedTransport) = makeTransport(pages: [.result(pageResult([r101]))])
    let namedSelector = AnkiReviewHistorySelector.deck(
      .name("Biochemistry"), includeChildren: false, membership: .current)
    let namedResult = try await retrieveAnkiReviewHistory(
      selector: namedSelector, window: alignedWindow, dayBoundary: utcMidnight,
      transport: namedTransport)
    #expect(namedResult.status == .incomplete(reasons: [.currentDeckMembershipNotHistorical]))
    let namedParams = namedServer.requests[1]["params"] as? [String: Any]
    let namedRef = namedParams?["deck"] as? [String: Any]
    #expect(namedRef?["name"] as? String == "Biochemistry")
    #expect(namedRef?["id"] == nil)
    #expect(namedParams?["includeChildren"] as? Bool == false)
    #expect(namedParams?["membership"] as? String == "current")

    // Partial study-day window is disclosed along with deck incompleteness.
    let partialWindow = AnkiRecallWindow(
      startMilliseconds: 3_600_000, endMilliseconds: 2 * 86_400_000 + 3_600_000)!
    let (partialServer, partialTransport) = makeTransport(pages: [.result(pageResult([r101]))])
    let partialResult = try await retrieveAnkiReviewHistory(
      selector: deckSelector, window: partialWindow, dayBoundary: utcMidnight,
      transport: partialTransport)
    #expect(partialResult.studyDayCoverage == .partialStudyDays)
    #expect(partialResult.status == .incomplete(reasons: [
      .currentDeckMembershipNotHistorical,
      .partialStudyDayWindow,
    ]))
    #expect(partialServer.requestCount == 2)

    // With rollover at 04:00 UTC, windows aligned at 04:00 are complete study days.
    let rollover = AnkiDayBoundary(rolloverHour: 4, timeZoneIdentifier: "UTC")!
    let alignedAtFour = AnkiRecallWindow(
      startMilliseconds: 4 * 3_600_000, endMilliseconds: 86_400_000 + 4 * 3_600_000)!
    let (_, alignedFourTransport) = makeTransport(pages: [.result(pageResult([]))])
    let alignedFour = try await retrieveAnkiReviewHistory(
      window: alignedAtFour, dayBoundary: rollover, transport: alignedFourTransport)
    #expect(alignedFour.studyDayCoverage == .completeStudyDays)
    #expect(alignedFour.status == .complete)
    let shiftedAtFour = AnkiRecallWindow(
      startMilliseconds: 4 * 3_600_000 + 1, endMilliseconds: 86_400_000 + 4 * 3_600_000)!
    let (_, shiftedFourTransport) = makeTransport(pages: [.result(pageResult([]))])
    let shiftedFour = try await retrieveAnkiReviewHistory(
      window: shiftedAtFour, dayBoundary: rollover, transport: shiftedFourTransport)
    #expect(shiftedFour.studyDayCoverage == .partialStudyDays)
    #expect(shiftedFour.status == .incomplete(reasons: [.partialStudyDayWindow]))

    // DST spring-forward in America/New_York: 2026-03-07 04:00 EST to
    // 2026-03-08 04:00 EDT is a 23-hour window but still day-aligned.
    let formatter = ISO8601DateFormatter()
    let dstStart = Int64(formatter.date(from: "2026-03-07T09:00:00Z")!.timeIntervalSince1970) * 1000
    let dstEnd = Int64(formatter.date(from: "2026-03-08T08:00:00Z")!.timeIntervalSince1970) * 1000
    #expect(dstEnd - dstStart == 23 * 3_600_000)
    let dstBoundary = AnkiDayBoundary(rolloverHour: 4, timeZoneIdentifier: "America/New_York")!
    let dstWindow = AnkiRecallWindow(startMilliseconds: dstStart, endMilliseconds: dstEnd)!
    let (_, dstTransport) = makeTransport(pages: [.result(pageResult([]))])
    let dstResult = try await retrieveAnkiReviewHistory(
      window: dstWindow, dayBoundary: dstBoundary, transport: dstTransport)
    #expect(dstResult.studyDayCoverage == .completeStudyDays)
    #expect(dstResult.status == .complete)
    let dstShiftedWindow = AnkiRecallWindow(
      startMilliseconds: dstStart, endMilliseconds: dstEnd + 1)!
    let (_, dstShiftedTransport) = makeTransport(pages: [.result(pageResult([]))])
    let dstShiftedResult = try await retrieveAnkiReviewHistory(
      window: dstShiftedWindow, dayBoundary: dstBoundary, transport: dstShiftedTransport)
    #expect(dstShiftedResult.studyDayCoverage == .partialStudyDays)

    // DST fall-back in America/New_York: 2026-10-31 04:00 EDT to
    // 2026-11-01 04:00 EST spans 25 hours including the repeated local hour,
    // and is still one day-aligned study-day window.
    let fallStart = Int64(formatter.date(from: "2026-10-31T08:00:00Z")!.timeIntervalSince1970) * 1000
    let fallEnd = Int64(formatter.date(from: "2026-11-01T09:00:00Z")!.timeIntervalSince1970) * 1000
    #expect(fallEnd - fallStart == 25 * 3_600_000)
    let fallWindow = AnkiRecallWindow(startMilliseconds: fallStart, endMilliseconds: fallEnd)!
    let (_, fallTransport) = makeTransport(pages: [.result(pageResult([]))])
    let fallResult = try await retrieveAnkiReviewHistory(
      window: fallWindow, dayBoundary: dstBoundary, transport: fallTransport)
    #expect(fallResult.studyDayCoverage == .completeStudyDays)
    #expect(fallResult.status == .complete)
    let fallShiftedWindow = AnkiRecallWindow(
      startMilliseconds: fallStart, endMilliseconds: fallEnd + 1)!
    let (_, fallShiftedTransport) = makeTransport(pages: [.result(pageResult([]))])
    let fallShiftedResult = try await retrieveAnkiReviewHistory(
      window: fallShiftedWindow, dayBoundary: dstBoundary, transport: fallShiftedTransport)
    #expect(fallShiftedResult.studyDayCoverage == .partialStudyDays)
  }

  @Test func testRepresentativeSevenThousandCardHistory() async throws {
    let cardCount = 7000
    let ratings = ["again", "hard", "good", "easy"]
    var recordStrings: [String] = []
    recordStrings.reserveCapacity(cardCount * 4)
    for day in 0..<4 {
      for card in 1...cardCount {
        let id = Int64(day) * 86_400_000 + 36_000_000 + Int64(card) * 10
        let rating = ratings[(card + day) % 4]
        let previousValue: Int64
        let previousUnit: String
        switch day {
        case 0:
          previousValue = 25
          previousUnit = "days"
        case 1:
          previousValue = 5
          previousUnit = "days"
        case 2:
          previousValue = 86_400
          previousUnit = "seconds"
        default:
          previousValue = 21
          previousUnit = "days"
        }
        recordStrings.append(interpolatedReview(
          id: id, cardID: Int64(card), rating: rating,
          intervalValue: Int64(day + 1), intervalUnit: "days",
          previousValue: previousValue, previousUnit: previousUnit,
          elapsedMs: 1000 + Int64(card % 100) * 10, syncSequence: 0))
      }
    }
    #expect(recordStrings.count == 28_000)

    let pageSize = 1000
    let pageCount = 28
    var pages: [ScriptedReply] = []
    pages.reserveCapacity(pageCount)
    for page in 0..<pageCount {
      let slice = Array(recordStrings[(page * pageSize)..<((page + 1) * pageSize)])
      let cursor = page + 1 < pageCount ? "cursor-\(page + 1)" : nil
      pages.append(.result(pageResult(slice, nextCursor: cursor)))
    }
    let (server, transport) = makeTransport(pages: pages)
    let result = try await retrieveAnkiReviewHistory(
      window: alignedWindow, dayBoundary: utcMidnight, transport: transport)

    #expect(result.status == .complete)
    #expect(result.studyDayCoverage == .completeStudyDays)
    #expect(result.selector == .allHistory)
    #expect(result.session == "sess-A")
    #expect(result.records.count == 28_000)
    #expect(result.records.first?.cardID == 1)
    #expect(result.records.last?.cardID == 7000)
    #expect(result.diagnostics.pagesFetched == 28)
    #expect(result.diagnostics.recordsReceived == 28_000)
    #expect(result.diagnostics.uniqueReviewIDs == 28_000)
    #expect(result.diagnostics.detectedOmittedRowPages == 0)
    #expect(result.diagnostics.largestResponseBytes > 0)
    #expect(result.diagnostics.largestResponseBytes <= 4 * 1024 * 1024)

    let report = result.report
    let first = report.firstPerCardPerDay
    let compat = report.anki2611RetentionGraph
    // 7,000 cards x 4 study days, one review-kind rated event per card-day.
    #expect(first.all.numerator == 21_000)
    #expect(first.all.denominator == 28_000)
    #expect(first.all.uniqueCardCount == 7000)
    #expect(first.all.passRate == 0.75)
    #expect(first.all.elapsedTime.eventsWithUsableTime == 28_000)
    #expect(first.all.elapsedTime.eventsWithoutUsableTime == 0)
    #expect(first.all.elapsedTime.totalMilliseconds == 41_860_000)
    #expect(first.all.elapsedTime.medianMilliseconds == 1495)
    // Days 0 and 3 have mature prior intervals (25 and 21 days).
    #expect(first.mature.numerator == 10_500)
    #expect(first.mature.denominator == 14_000)
    #expect(first.mature.uniqueCardCount == 7000)
    #expect(first.mature.elapsedTime.totalMilliseconds == 20_930_000)
    #expect(first.mature.elapsedTime.medianMilliseconds == 1495)
    // Days 1 and 2 have 5 days and 86,400 seconds (1 day): semantically young.
    #expect(first.young.numerator == 10_500)
    #expect(first.young.denominator == 14_000)
    #expect(first.young.uniqueCardCount == 7000)
    #expect(first.young.elapsedTime.totalMilliseconds == 20_930_000)
    #expect(first.young.elapsedTime.medianMilliseconds == 1495)
    #expect(first.maturityUnclassified.denominator == 0)
    #expect(first.maturityUnclassified.passRate == nil)

    #expect(compat.all.numerator == 21_000)
    #expect(compat.all.denominator == 28_000)
    #expect(compat.all.uniqueCardCount == 7000)
    #expect(compat.all.passRate == 0.75)
    #expect(compat.mature.numerator == 10_500)
    #expect(compat.mature.denominator == 14_000)
    #expect(compat.mature.uniqueCardCount == 7000)
    // Seconds-encoded prior intervals are young in the compatibility view.
    #expect(compat.young.numerator == 10_500)
    #expect(compat.young.denominator == 14_000)
    #expect(compat.young.uniqueCardCount == 7000)
    #expect(compat.maturityUnclassified.denominator == 0)

    #expect(report.categories.review == 28_000)
    #expect(report.categories.learning == 0)
    #expect(report.categories.total == 28_000)
    // Exactly one review-kind again per card across the four days.
    #expect(report.lapses.eventCount == 7000)
    #expect(report.lapses.uniqueCardCount == 7000)
    #expect(report.lapses.matureEventCount == 3500)
    #expect(report.lapses.youngEventCount == 3500)
    #expect(report.lapses.unclassifiedMaturityEventCount == 0)

    let d = report.diagnostics
    #expect(d.inputRecordCount == 28_000)
    #expect(d.invalidIdentityRecords == 0)
    #expect(d.exactDuplicateRecordsSuppressed == 0)
    #expect(d.conflictingReviewIDs == 0)
    #expect(d.missingOrInvalidTimestampRecords == 0)
    #expect(d.outOfWindowRecords == 0)
    #expect(d.unattributedCardRecords == 0)
    #expect(d.cardScopeApplied == false)
    #expect(d.missingRatingRecords == 0)
    #expect(d.missingIntervalRecords == 0)
    #expect(d.missingPreviousIntervalRecords == 0)
    #expect(d.negativeIntervalRecords == 0)
    #expect(d.missingElapsedTimeRecords == 0)
    #expect(d.negativeElapsedTimeRecords == 0)
    #expect(d.firstPerCardPerDaySuppressedEvents == 0)

    #expect(server.methods.count == 29)
    #expect(server.methods.first == "collection.get")
    #expect(server.methods.dropFirst().allSatisfy { $0 == "reviews.list" })
    #expect(server.requestIDs == Array(1...29))
    for (index, request) in server.requests.dropFirst().enumerated() {
      let params = request["params"] as? [String: Any]
      #expect(params?["session"] as? String == "sess-A")
      #expect(params?["limit"] as? Int == 1000)
      #expect(params?["includeManual"] as? Bool == true)
      if index == 0 {
        #expect(params?["cursor"] == nil)
      } else {
        #expect(params?["cursor"] as? String == "cursor-\(index)")
      }
    }
  }

  @Test func testUISafeResultSummaryAndErrorDescriptionsHideRawValues() async throws {
    let review = validReviewJSON(id: 36_000_123, cardID: 101)
    let (_, transport) = makeTransport(pages: [.result(pageResult([review]))])
    let result = try await retrieveAnkiReviewHistory(
      window: alignedWindow, dayBoundary: utcMidnight, transport: transport)

    let summary = result.disclosureSummary
    #expect(summary.contains("Snapshot consistency is not established."))
    #expect(summary.contains("Cursor snapshots may omit removed rows."))
    #expect(summary.contains("Retrieved 1 records across 1 pages."))
    #expect(!summary.contains("Main"))
    #expect(!summary.contains("sess-A"))
    #expect(String(describing: result) == summary)
    #expect(String(reflecting: result) == summary)
    #expect(String(describing: result.status).contains("snapshot consistency is not established"))
    #expect(String(describing: result.limitations).contains("Cursor snapshots may omit removed rows."))
    #expect(String(describing: result.studyDayCoverage).contains("complete study days"))

    let rawMarker = "raw-upstream-message-sess-A-profile-Main"
    let api = AnkiReviewHistoryError.failed(
      .apiError(page: 2, code: 1001, type: "invalidRequest", message: rawMarker))
    #expect(api.localizedDescription.contains("code 1001"))
    #expect(!api.localizedDescription.contains(rawMarker))
    #expect(!String(describing: api).contains(rawMarker))
    #expect(!String(reflecting: api).contains(rawMarker))
    #expect(String(describing: api) == api.localizedDescription)

    let stale = AnkiReviewHistoryError.failed(.staleSession(page: 2, message: rawMarker))
    #expect(!String(describing: stale).contains(rawMarker))
    #expect(!stale.localizedDescription.contains(rawMarker))
    let repeated = AnkiReviewHistoryError.failed(.repeatedCursor(page: 2, cursor: "raw-cursor-value"))
    #expect(!String(describing: repeated).contains("raw-cursor-value"))
    #expect(!String(reflecting: repeated).contains("raw-cursor-value"))
    let unavailable = AnkiReviewHistoryError.unavailable(.collectionUnavailable(message: rawMarker))
    #expect(!unavailable.localizedDescription.contains(rawMarker))
    #expect(!String(describing: unavailable).contains(rawMarker))
    #expect(!String(reflecting: unavailable).contains(rawMarker))
    #expect(String(describing: unavailable) == unavailable.localizedDescription)
  }
}

import Foundation
import Testing

@testable import LensCore

// Synthetic fixtures only. No test opens a live connection or touches a real Anki collection.

private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
private let catalogIdentity = AnkiDeckCatalogIdentity(profile: "Main", session: "sess-A", scheduler: .sm2)!
private let utcMidnight = AnkiDayBoundary(rolloverHour: 0, timeZoneIdentifier: "UTC")!
private let alignedWindow = AnkiRecallWindow(
  startMilliseconds: 0, endMilliseconds: 10 * 86_400_000)!
private let partialWindow = AnkiRecallWindow(
  startMilliseconds: 0, endMilliseconds: 10 * 86_400_000 - 1)!

private func eid(_ value: String) -> AnkiEntityID { AnkiEntityID(value)! }

private func deck(_ id: String, _ name: String) -> AnkiDeckDescriptor {
  AnkiDeckDescriptor(id: eid(id), name: name)!
}

private func counts(_ new: Int, _ learning: Int, _ review: Int, _ total: Int) -> AnkiDeckCounts {
  AnkiDeckCounts(new: new, learning: learning, review: review, total: total)
}

private func snapshot(
  _ id: String,
  _ name: String,
  _ value: AnkiDeckCounts,
  at retrievedAt: Date = fixedNow,
  profile: String = "Main",
  session: String = "sess-A",
  scheduler: AnkiScheduler = .sm2
) -> AnkiSnapshot {
  AnkiSnapshot(
    profile: profile, session: session, scheduler: scheduler,
    deckID: eid(id), deckName: name, counts: value, retrievedAt: retrievedAt)
}

private let mcatParent = deck("1700000000100", "MCAT")
private let mcatBiology = deck("1700000000101", "MCAT::Biology & Biochemistry")
private let mcatCARS = deck("1700000000102", "MCAT::CARS")
private let mcatChem = deck("1700000000103", "MCAT::Chemistry & Physics")
private let universityOld = deck("1700000000204", "University::Old Notes")
private let universityOrganic = deck("1700000000201", "University::Organic Chemistry")
private let universityPhysics = deck("1700000000202", "University::Physics 101")
private let universityStatistics = deck("1700000000203", "University::Statistics")

private let fixtureDecks: [AnkiDeckDescriptor] = [
  mcatParent, mcatBiology, mcatCARS, mcatChem,
  universityOld, universityOrganic, universityPhysics, universityStatistics,
]

private let fixtureSnapshots: [AnkiEntityID: AnkiDeckSnapshotState] = [
  mcatParent.id: AnkiDeckSnapshotState(snapshot: snapshot("1700000000100", mcatParent.name, counts(18, 4, 57, 79))),
  mcatBiology.id: AnkiDeckSnapshotState(snapshot: snapshot("1700000000101", mcatBiology.name, counts(12, 4, 38, 54))),
  mcatCARS.id: AnkiDeckSnapshotState(snapshot: snapshot("1700000000102", mcatCARS.name, counts(0, 0, 0, 0))),
  mcatChem.id: AnkiDeckSnapshotState(snapshot: snapshot("1700000000103", mcatChem.name, counts(6, 0, 19, 25))),
  universityOld.id: AnkiDeckSnapshotState(snapshot: snapshot("1700000000204", universityOld.name, counts(20, 1, 19, 40))),
  universityOrganic.id: AnkiDeckSnapshotState(snapshot: snapshot("1700000000201", universityOrganic.name, counts(5, 1, 20, 26))),
  universityPhysics.id: AnkiDeckSnapshotState(snapshot: snapshot("1700000000202", universityPhysics.name, counts(8, 0, 14, 22))),
  universityStatistics.id: AnkiDeckSnapshotState(snapshot: snapshot("1700000000203", universityStatistics.name, counts(3, 0, 8, 11))),
]

private func makeState(
  decks: [AnkiDeckDescriptor] = fixtureDecks,
  identity: AnkiDeckCatalogIdentity = catalogIdentity
) throws -> AnkiDeckSelectionState {
  AnkiDeckSelectionState(catalog: try AnkiDeckCatalog(identity: identity, decks: decks))
}

private func confirmedState(
  _ assignments: [(AnkiDeckDescriptor, AnkiDeckClassification)],
  decks: [AnkiDeckDescriptor] = fixtureDecks,
  identity: AnkiDeckCatalogIdentity = catalogIdentity
) throws -> AnkiDeckSelectionState {
  var state = try makeState(decks: decks, identity: identity)
  state.beginDraft()
  for (deck, classification) in assignments {
    let accepted = state.setDraftClassification(classification, for: deck.id)
    #expect(accepted)
  }
  let confirmed = state.confirmDraft()
  #expect(confirmed)
  return state
}

// MARK: - Recall fixture (synthetic AnkiConnect v1 wire data)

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

private func reviewWire(
  id: Int64,
  cardID: Int64,
  rating: String,
  previousDays: Int64,
  elapsedMs: Int64
) -> String {
  "{\"id\":\"\(id)\",\"cardId\":\"\(cardID)\",\"answeredAt\":\"\(timestampText(id))\","
    + "\"rating\":\"\(rating)\",\"interval\":{\"value\":1,\"unit\":\"days\"},"
    + "\"previousInterval\":{\"value\":\(previousDays),\"unit\":\"days\"},"
    + "\"factor\":{\"encoding\":\"unknown\",\"value\":2500},\"elapsedMs\":\(elapsedMs),"
    + "\"kind\":\"review\",\"syncSequence\":0}"
}

// Six synthetic review rows. Card 999 is outside the MCAT card scope.
// Card 101 has two reviews on study day 0, so the second is suppressed by
// first-per-card-per-day recall while still counting as a lapse.
private func recallWireItems() -> [String] {
  [
    reviewWire(id: 36_000_123, cardID: 101, rating: "good", previousDays: 30, elapsedMs: 4000),
    reviewWire(id: 39_600_456, cardID: 101, rating: "again", previousDays: 25, elapsedMs: 6000),
    reviewWire(id: 118_800_000, cardID: 101, rating: "hard", previousDays: 2, elapsedMs: 3000),
    reviewWire(id: 122_400_000, cardID: 202, rating: "easy", previousDays: 22, elapsedMs: 2000),
    reviewWire(id: 201_600_000, cardID: 999, rating: "good", previousDays: 30, elapsedMs: 1000),
    reviewWire(id: 302_400_000, cardID: 101, rating: "again", previousDays: 21, elapsedMs: 5000),
  ]
}

private final class DashboardScriptedTransport: @unchecked Sendable {
  private let lock = NSLock()
  private let collectionResult: String
  private let pageResult: String
  private var capturedMethods: [String] = []
  private var capturedRequests: [[String: Any]] = []

  init(session: String = "sess-A", items: [String] = recallWireItems()) {
    collectionResult = "{\"profile\":\"Main\",\"session\":\"\(session)\",\"scheduler\":\"sm2\"}"
    pageResult = "{\"items\":[\(items.joined(separator: ","))],\"nextCursor\":null}"
  }

  func send(_ body: Data) async throws -> Data {
    let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    let method = object["method"] as? String ?? ""
    let id = object["id"] as? Int ?? -1
    lock.withLock {
      capturedMethods.append(method)
      capturedRequests.append(object)
    }
    let result: String
    switch method {
    case "collection.get":
      result = collectionResult
    case "reviews.list":
      result = pageResult
    default:
      return Data("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"error\":{\"code\":-32601,\"message\":\"unexpected\"}}".utf8)
    }
    return Data("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"result\":\(result)}".utf8)
  }

  var methods: [String] {
    lock.lock()
    defer { lock.unlock() }
    return capturedMethods
  }

  var requests: [[String: Any]] {
    lock.lock()
    defer { lock.unlock() }
    return capturedRequests
  }
}

private func retrieveRecall(
  selector: AnkiReviewHistorySelector,
  window: AnkiRecallWindow = alignedWindow,
  session: String = "sess-A",
  items: [String] = recallWireItems()
) async throws -> (AnkiReviewHistoryResult, DashboardScriptedTransport) {
  let transport = DashboardScriptedTransport(session: session, items: items)
  let result = try await retrieveAnkiReviewHistory(
    selector: selector, window: window, dayBoundary: utcMidnight,
    transport: { body in try await transport.send(body) })
  return (result, transport)
}

private let mcatCardSelector = AnkiReviewHistorySelector.cards([eid("101"), eid("202")])
private let mcatCardIDs: Set<Int64> = [101, 202]

private func scopeBinding(
  for state: AnkiDeckSelectionState,
  cardIDs: Set<Int64> = mcatCardIDs
) -> AnkiRecallScopeBinding {
  let resolved = resolveAnkiDeckScope(selection: state.confirmed, catalog: state.catalog)
  return AnkiRecallScopeBinding(
    confirmedRevision: state.confirmedRevision,
    catalogRevision: state.catalogRevision,
    cardIDs: cardIDs,
    mcatDeckIDs: Set(resolved.countedMCATDecks))
}

// MARK: - Tests

struct AnkiDeckDashboardTests {
  @Test func mixedMCATUniversityIgnoredAndUnclassifiedDecks() throws {
    var state = try makeState()
    let before = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(before.isSyntheticDemo)
    #expect(before.state == .notConfirmed)
    #expect(before.mcatCardScope.empty)
    #expect(before.mcatCardScope.freshCounts == nil)
    #expect(before.mcatCardScope.lastKnownCounts == nil)
    #expect(before.unclassifiedDeckIDs.count == fixtureDecks.count)
    #expect(before.rows.allSatisfy { $0.role == .unclassified })

    state.beginDraft()
    for id in [mcatBiology.id, mcatCARS.id, mcatChem.id] {
      let accepted = state.setDraftClassification(.mcat, for: id)
      #expect(accepted)
    }
    for id in [universityOrganic.id, universityPhysics.id] {
      let accepted = state.setDraftClassification(.otherActive, for: id)
      #expect(accepted)
    }
    let ignored = state.setDraftClassification(.ignoredInactive, for: universityOld.id)
    #expect(ignored)

    // Draft edits must not change the confirmed report before confirmation.
    let draftReport = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(draftReport.state == .notConfirmed)
    #expect(draftReport.mcatCardScope.freshCounts == nil)
    #expect(draftReport.rows.first { $0.deckID == mcatBiology.id }?.draftClassification == .mcat)
    #expect(draftReport.rows.first { $0.deckID == mcatBiology.id }?.confirmedClassification == .unclassified)

    #expect(state.hasUnconfirmedChanges)
    let confirmed = state.confirmDraft()
    #expect(confirmed)
    #expect(!state.hasUnconfirmedChanges)
    #expect(state.confirmedRevision == 1)

    let report = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(report.state == .confirmed)
    #expect(report.mcatCardScope.countedDeckIDs == [mcatBiology.id, mcatCARS.id, mcatChem.id])
    // 54 + 0 + 25 cards: zero counts are preserved, not treated as missing.
    #expect(report.mcatCardScope.freshCounts == counts(18, 4, 57, 79))
    #expect(report.mcatCardScope.isComplete)
    #expect(report.otherActiveWorkload.countedDeckIDs == [universityOrganic.id, universityPhysics.id])
    // 26 + 22 cards: other active workload is separate from MCAT analytics.
    #expect(report.otherActiveWorkload.freshCounts == counts(13, 1, 34, 48))
    #expect(report.otherActiveWorkload.isComplete)
    #expect(report.unclassifiedDeckIDs == [mcatParent.id, universityStatistics.id])
    #expect(report.rows.first { $0.deckID == universityOld.id }?.role == .ignoredInactive)
    // Unclassified and ignored deck counts are never added to either scope.
    #expect(report.mcatCardScope.freshCounts?.total == 79)
    #expect(report.otherActiveWorkload.freshCounts?.total == 48)
    #expect(report.limitations.contains(AnkiDeckDashboardLimitations.syntheticDemo))
    #expect(report.limitations.contains(AnkiDeckDashboardLimitations.currentMembership))
    #expect(report.limitations.contains(AnkiDeckDashboardLimitations.noIntervals))
  }

  @Test func draftCancelKeepsConfirmedSelectionAndConfirmCommitsNewRevision() throws {
    var state = try confirmedState([
      (mcatBiology, .mcat),
      (universityOrganic, .otherActive),
    ])
    let confirmedReport = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(confirmedReport.mcatCardScope.freshCounts?.total == 54)
    #expect(confirmedReport.otherActiveWorkload.freshCounts?.total == 26)
    #expect(state.confirmedRevision == 1)

    // Editing starts from the confirmed selection.
    let movedToMCAT = state.setDraftClassification(.mcat, for: universityOrganic.id)
    #expect(movedToMCAT)
    #expect(state.hasUnconfirmedChanges)
    let duringDraft = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(duringDraft.mcatCardScope.freshCounts?.total == 54)
    #expect(duringDraft.otherActiveWorkload.freshCounts?.total == 26)
    #expect(duringDraft.rows.first { $0.deckID == universityOrganic.id }?.draftClassification == .mcat)

    state.cancelDraft()
    #expect(!state.hasUnconfirmedChanges)
    #expect(state.isDrafting == false)
    #expect(state.confirmedClassification(for: universityOrganic.id) == .otherActive)
    #expect(state.draftClassification(for: universityOrganic.id) == .otherActive)

    // Unknown deck identifiers are rejected without changing the draft.
    let draftBefore = state.draft
    let rejectedUnknown = state.setDraftClassification(.mcat, for: eid("9999999999999"))
    #expect(!rejectedUnknown)
    #expect(state.draft == draftBefore)

    // Confirm a real change: university deck moves from workload-only to MCAT analytics.
    let changedDraft = state.setDraftClassification(.mcat, for: universityOrganic.id)
    #expect(changedDraft)
    let confirmedChange = state.confirmDraft()
    #expect(confirmedChange)
    #expect(state.confirmedRevision == 2)
    let updated = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(updated.mcatCardScope.freshCounts?.total == 80) // 54 + 26
    #expect(updated.otherActiveWorkload.empty)
    #expect(updated.otherActiveWorkload.freshCounts == nil)
  }

  @Test func unclassifiedZeroAndUnavailableStatesStayDistinct() throws {
    let state = try confirmedState([(mcatCARS, .mcat)])
    let zeroReport = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots, now: fixedNow)
    // A confirmed zero-count deck is a real zero, not unavailable.
    #expect(zeroReport.mcatCardScope.freshCounts == counts(0, 0, 0, 0))
    #expect(zeroReport.mcatCardScope.isComplete)
    #expect(zeroReport.otherActiveWorkload.empty)
    #expect(zeroReport.otherActiveWorkload.freshCounts == nil)
    #expect(zeroReport.unclassifiedDeckIDs.contains(universityStatistics.id))
    #expect(zeroReport.rows.first { $0.deckID == universityStatistics.id }?.role == .unclassified)

    // Without a snapshot the same deck is unavailable, not zero.
    let missing = assembleAnkiDeckDashboard(state: state, snapshots: [:], now: fixedNow)
    #expect(missing.mcatCardScope.freshCounts == nil)
    #expect(missing.mcatCardScope.unavailableDeckIDs == [mcatCARS.id])
    #expect(missing.mcatCardScope.lastKnownCounts == nil)
    #expect(missing.mcatCardScope.lastKnownIsPartial)
    #expect(!missing.mcatCardScope.isComplete)
    #expect(missing.rows.first { $0.deckID == mcatCARS.id }?.freshness == .unavailable(reason: "No snapshot has been retrieved for this deck."))

    // Empty catalog is valid and distinct from an empty confirmed selection.
    let emptyCatalog = try AnkiDeckCatalog(identity: catalogIdentity, decks: [])
    var emptyState = AnkiDeckSelectionState(catalog: emptyCatalog)
    let emptyReport = assembleAnkiDeckDashboard(
      state: emptyState, snapshots: [:], now: fixedNow)
    #expect(emptyReport.catalogEmpty)
    #expect(emptyReport.rows.isEmpty)
    #expect(emptyReport.unclassifiedDeckIDs.isEmpty)
    #expect(emptyReport.mcatCardScope.empty)
    #expect(emptyReport.state == .notConfirmed)
    let confirmedEmpty = emptyState.confirmDraft()
    #expect(confirmedEmpty)
    #expect(emptyState.status == .confirmed)

    // Unavailable recall evidence is explicit and carries no fabricated numbers.
    let unavailable = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots,
      recall: .unavailable(reason: "No historical review evidence is available."),
      now: fixedNow)
    #expect(unavailable.recall == .unavailable(reason: "No historical review evidence is available."))
  }

  @Test func parentAndChildSameClassAreCountedOnce() throws {
    let decks = [mcatParent, mcatBiology, mcatCARS, mcatChem, universityOrganic]
    let state = try confirmedState([
      (mcatParent, .mcat),
      (mcatBiology, .mcat),
      (mcatCARS, .mcat),
      (mcatChem, .mcat),
      (universityOrganic, .otherActive),
    ], decks: decks)
    let report = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(report.resolvedScope.countedMCATDecks == [mcatParent.id])
    #expect(report.resolvedScope.coveredNestedDecks == [mcatBiology.id, mcatCARS.id, mcatChem.id])
    #expect(report.resolvedScope.excludedOverlapAncestorDecks.isEmpty)
    #expect(report.overlaps.isEmpty)
    // Parent include-children count (79) is used once; child counts are not added again.
    #expect(report.mcatCardScope.freshCounts == counts(18, 4, 57, 79))
    #expect(report.mcatCardScope.isComplete)
    #expect(report.rows.first { $0.deckID == mcatBiology.id }?.role == .coveredNested)

    // A nested unclassified deck makes the parent count mixed, so the parent is excluded.
    let missingChild = try confirmedState([
      (mcatParent, .mcat),
      (mcatBiology, .mcat),
      (mcatChem, .mcat),
    ], decks: decks)
    let partial = assembleAnkiDeckDashboard(
      state: missingChild, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(partial.resolvedScope.countedMCATDecks == [mcatBiology.id, mcatChem.id])
    #expect(partial.resolvedScope.coveredNestedDecks.isEmpty)
    #expect(partial.resolvedScope.excludedOverlapAncestorDecks == [mcatParent.id])
    #expect(partial.overlaps.count == 1)
    #expect(partial.overlaps[0].ancestorID == mcatParent.id)
    #expect(partial.overlaps[0].unclassifiedDescendantIDs == [mcatCARS.id])
    #expect(partial.overlaps[0].differentlyClassifiedDescendantIDs.isEmpty)
    #expect(partial.unclassifiedDeckIDs.contains(mcatCARS.id))
    #expect(partial.mcatCardScope.freshCounts?.total == 79) // child subtrees only
    #expect(!partial.mcatCardScope.isComplete) // overlap exclusion makes scope incomplete
    #expect(partial.rows.first { $0.deckID == mcatParent.id }?.role == .excludedOverlap)
  }

  @Test func overlappingParentAndChildDifferentClassesNeverDoubleCount() throws {
    let decks = [mcatParent, mcatBiology, mcatChem, universityOrganic]
    let state = try confirmedState([
      (mcatParent, .mcat),
      (mcatBiology, .otherActive),
      (mcatChem, .otherActive),
      (universityOrganic, .mcat),
    ], decks: decks)
    let report = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(report.resolvedScope.excludedOverlapAncestorDecks == [mcatParent.id])
    #expect(report.resolvedScope.countedOtherActiveDecks == [mcatBiology.id, mcatChem.id])
    #expect(report.overlaps.count == 1)
    #expect(report.overlaps[0].classification == .mcat)
    #expect(report.overlaps[0].differentlyClassifiedDescendantIDs == [mcatBiology.id, mcatChem.id])
    #expect(report.overlaps[0].unclassifiedDescendantIDs.isEmpty)
    // The excluded MCAT parent (79 cards) is not counted; only the separate MCAT deck (26) is.
    #expect(report.mcatCardScope.countedDeckIDs == [universityOrganic.id])
    #expect(report.mcatCardScope.freshCounts?.total == 26)
    #expect(!report.mcatCardScope.isComplete)
    #expect(report.otherActiveWorkload.freshCounts?.total == 79) // 54 + 25, parent not added
    #expect(report.otherActiveWorkload.isComplete)
    #expect(report.rows.first { $0.deckID == mcatParent.id }?.role == .excludedOverlap)
  }

  @Test func renameKeepsStableIdentityAndRecomputesHierarchy() throws {
    var state = try confirmedState([
      (mcatBiology, .mcat),
      (mcatCARS, .mcat),
    ], decks: [mcatParent, mcatBiology, mcatCARS])
    let before = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(before.mcatCardScope.countedDeckIDs == [mcatBiology.id, mcatCARS.id])
    let revisionBefore = state.catalogRevision

    // Same deck ID, new name. The classification follows the stable ID.
    let renamedBiology = deck("1700000000101", "MCAT::Biology")
    state.reconcile(with: try AnkiDeckCatalog(
      identity: catalogIdentity, decks: [mcatParent, renamedBiology, mcatCARS]))
    #expect(state.confirmedClassification(for: mcatBiology.id) == .mcat)
    #expect(state.catalogChanges == [
      .renamedDeck(id: mcatBiology.id, oldName: "MCAT::Biology & Biochemistry", newName: "MCAT::Biology")
    ])
    #expect(state.catalogRevision == revisionBefore + 1)
    let renamedReport = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(renamedReport.mcatCardScope.countedDeckIDs == [mcatBiology.id, mcatCARS.id])
    #expect(renamedReport.rows.first { $0.deckID == mcatBiology.id }?.name == "MCAT::Biology")

    // A rename that moves the deck out of its parent changes current hierarchy.
    var hierarchyState = try confirmedState([
      (mcatParent, .mcat),
      (mcatBiology, .mcat),
      (mcatCARS, .mcat),
    ], decks: [mcatParent, mcatBiology, mcatCARS])
    let beforeMove = assembleAnkiDeckDashboard(
      state: hierarchyState, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(beforeMove.resolvedScope.countedMCATDecks == [mcatParent.id])
    #expect(beforeMove.resolvedScope.coveredNestedDecks == [mcatBiology.id, mcatCARS.id])

    let movedBiology = deck("1700000000101", "University::Biology")
    hierarchyState.reconcile(with: try AnkiDeckCatalog(
      identity: catalogIdentity, decks: [mcatParent, movedBiology, mcatCARS]))
    let afterMove = assembleAnkiDeckDashboard(
      state: hierarchyState, snapshots: fixtureSnapshots, now: fixedNow)
    // The card membership change is respected: parent now covers only CARS (0 cards),
    // while the moved deck is a separate counted MCAT deck (54 cards).
    let movedSnapshots: [AnkiEntityID: AnkiDeckSnapshotState] = [
      mcatParent.id: AnkiDeckSnapshotState(
        snapshot: snapshot("1700000000100", mcatParent.name, counts(0, 0, 0, 0)),
        catalogRevision: hierarchyState.catalogRevision),
      movedBiology.id: AnkiDeckSnapshotState(
        snapshot: snapshot("1700000000101", movedBiology.name, counts(12, 4, 38, 54)),
        catalogRevision: hierarchyState.catalogRevision),
      mcatCARS.id: AnkiDeckSnapshotState(
        snapshot: snapshot("1700000000102", mcatCARS.name, counts(0, 0, 0, 0)),
        catalogRevision: hierarchyState.catalogRevision),
    ]
    let afterMoveReport = assembleAnkiDeckDashboard(
      state: hierarchyState, snapshots: movedSnapshots, now: fixedNow)
    #expect(afterMove.resolvedScope.countedMCATDecks == [mcatParent.id, mcatBiology.id])
    #expect(afterMove.resolvedScope.coveredNestedDecks == [mcatCARS.id])
    #expect(afterMoveReport.mcatCardScope.freshCounts?.total == 54)
    #expect(afterMoveReport.rows.first { $0.deckID == mcatBiology.id }?.name == "University::Biology")
  }

  @Test func deletedDecksAreRemovedAndNewDecksAreUnclassified() throws {
    var state = try confirmedState([
      (mcatBiology, .mcat),
      (mcatCARS, .mcat),
      (universityOrganic, .otherActive),
    ])
    // Leave a draft edit open to verify it is reconciled as well.
    let draftEdit = state.setDraftClassification(.ignoredInactive, for: universityOld.id)
    #expect(draftEdit)
    let newDeck = deck("1700000000205", "University::Biochemistry")
    let surviving = fixtureDecks.filter { $0.id != mcatCARS.id } + [newDeck]
    state.reconcile(with: try AnkiDeckCatalog(identity: catalogIdentity, decks: surviving))

    #expect(state.catalogChanges == [
      .removedDeck(id: mcatCARS.id, name: mcatCARS.name),
      .discoveredDeck(id: newDeck.id, name: newDeck.name),
    ])
    #expect(state.confirmedClassification(for: mcatCARS.id) == .unclassified)
    #expect(state.confirmedClassification(for: mcatBiology.id) == .mcat)
    #expect(state.confirmedClassification(for: universityOrganic.id) == .otherActive)

    let revision = state.catalogRevision
    var snapshots = fixtureSnapshots.mapValues {
      AnkiDeckSnapshotState(
        snapshot: $0.snapshot,
        failureSummary: $0.failureSummary,
        catalogRevision: revision)
    }
    snapshots[newDeck.id] = AnkiDeckSnapshotState(
      snapshot: snapshot("1700000000205", newDeck.name, counts(7, 1, 12, 20)),
      catalogRevision: revision)
    let report = assembleAnkiDeckDashboard(state: state, snapshots: snapshots, now: fixedNow)
    #expect(report.rows.contains { $0.deckID == mcatCARS.id } == false)
    #expect(report.mcatCardScope.countedDeckIDs == [mcatBiology.id])
    #expect(report.mcatCardScope.freshCounts?.total == 54)
    #expect(report.unclassifiedDeckIDs.contains(newDeck.id))
    #expect(report.unclassifiedDeckIDs.contains(universityStatistics.id))
    #expect(report.rows.first { $0.deckID == newDeck.id }?.role == .unclassified)
    #expect(report.catalogChanges == state.catalogChanges)
    // The deleted deck is absent from rows and totals even though an old snapshot remains in the input.
    #expect(report.mcatCardScope.freshCounts?.total == 54)
    #expect(report.otherActiveWorkload.countedDeckIDs == [universityOrganic.id])
  }

  @Test func profileSessionAndSchedulerChangesInvalidateConfirmedSelection() throws {
    var state = try confirmedState([
      (mcatBiology, .mcat),
      (universityOrganic, .otherActive),
    ])
    let oldRevision = state.confirmedRevision
    let newIdentity = AnkiDeckCatalogIdentity(profile: "Main", session: "sess-B", scheduler: .sm2)!
    state.reconcile(with: try AnkiDeckCatalog(identity: newIdentity, decks: fixtureDecks))
    #expect(state.status == .invalidatedProfileOrSessionChange)
    #expect(state.confirmed == nil)
    #expect(state.draft.isEmpty)
    #expect(state.confirmedRevision == oldRevision + 1)
    #expect(state.hasUnconfirmedChanges)

    let invalidated = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(invalidated.state == .invalidatedProfileOrSessionChange)
    #expect(invalidated.mcatCardScope.freshCounts == nil)
    #expect(invalidated.mcatCardScope.empty)
    #expect(invalidated.unclassifiedDeckIDs.count == fixtureDecks.count)
    #expect(invalidated.rows.allSatisfy { $0.role == .unclassified })
    // Snapshots from the previous session are never shown for the new session.
    #expect(invalidated.rows.allSatisfy {
      if case .unavailable = $0.freshness { return $0.counts == nil }
      return false
    })

    // Reclassification is required for the new session.
    state.beginDraft()
    let newDraft = state.setDraftClassification(.mcat, for: mcatBiology.id)
    #expect(newDraft)
    let newConfirmed = state.confirmDraft()
    #expect(newConfirmed)
    #expect(state.status == .confirmed)
    let freshSnapshots = Dictionary(uniqueKeysWithValues: fixtureSnapshots.map { entry in
      (entry.key, AnkiDeckSnapshotState(snapshot: entry.value.snapshot.map {
        AnkiSnapshot(
          profile: "Main", session: "sess-B", scheduler: .sm2,
          deckID: $0.deckID, deckName: $0.deckName, counts: $0.counts, retrievedAt: $0.retrievedAt)
      }, failureSummary: entry.value.failureSummary,
         catalogRevision: state.catalogRevision))
    })
    let reconfirmed = assembleAnkiDeckDashboard(
      state: state, snapshots: freshSnapshots, now: fixedNow)
    #expect(reconfirmed.state == .confirmed)
    #expect(reconfirmed.mcatCardScope.freshCounts?.total == 54)

    // A scheduler change with the same profile/session also invalidates.
    var schedulerState = try confirmedState([(mcatBiology, .mcat)])
    let otherScheduler = AnkiDeckCatalogIdentity(profile: "Main", session: "sess-A", scheduler: .fsrs)!
    schedulerState.reconcile(with: try AnkiDeckCatalog(identity: otherScheduler, decks: fixtureDecks))
    #expect(schedulerState.status == .invalidatedSchedulerChange)
    #expect(schedulerState.confirmed == nil)
  }

  @Test func snapshotFreshnessStaleFailureAndMismatchStates() throws {
    let state = try confirmedState([
      (mcatBiology, .mcat),
      (mcatCARS, .mcat),
      (universityOrganic, .otherActive),
    ])
    let agedSnapshot = snapshot("1700000000102", mcatCARS.name, counts(0, 0, 0, 0), at: fixedNow.addingTimeInterval(-301))
    var snapshots = fixtureSnapshots
    snapshots[mcatCARS.id] = AnkiDeckSnapshotState(snapshot: agedSnapshot)
    let stale = assembleAnkiDeckDashboard(state: state, snapshots: snapshots, now: fixedNow)
    #expect(stale.mcatCardScope.freshCounts == nil)
    #expect(stale.mcatCardScope.freshDeckIDs == [mcatBiology.id])
    #expect(stale.mcatCardScope.staleDeckIDs == [mcatCARS.id])
    #expect(stale.mcatCardScope.unavailableDeckIDs.isEmpty)
    #expect(stale.mcatCardScope.lastKnownCounts == counts(12, 4, 38, 54))
    #expect(stale.mcatCardScope.lastKnownIncludesStale)
    #expect(!stale.mcatCardScope.lastKnownIsPartial)
    #expect(!stale.mcatCardScope.isComplete)
    #expect(stale.rows.first { $0.deckID == mcatCARS.id }?.freshness == .staleAged(retrievedAt: fixedNow.addingTimeInterval(-301)))

    // Exact staleAfter boundary is stale.
    snapshots[mcatCARS.id] = AnkiDeckSnapshotState(
      snapshot: snapshot("1700000000102", mcatCARS.name, counts(0, 0, 0, 0), at: fixedNow.addingTimeInterval(-300)))
    let boundary = assembleAnkiDeckDashboard(state: state, snapshots: snapshots, now: fixedNow)
    #expect(boundary.rows.first { $0.deckID == mcatCARS.id }?.freshness == .staleAged(retrievedAt: fixedNow.addingTimeInterval(-300)))

    // Failed refresh retains the last successful snapshot only as stale.
    snapshots[mcatCARS.id] = AnkiDeckSnapshotState(
      snapshot: snapshot("1700000000102", mcatCARS.name, counts(0, 0, 0, 0)))
    snapshots[mcatBiology.id] = AnkiDeckSnapshotState(
      snapshot: snapshot("1700000000101", mcatBiology.name, counts(12, 4, 38, 54)),
      failureSummary: "Synthetic Anki RPC error.")
    let failed = assembleAnkiDeckDashboard(state: state, snapshots: snapshots, now: fixedNow)
    #expect(failed.mcatCardScope.freshCounts == nil)
    #expect(failed.mcatCardScope.staleDeckIDs == [mcatBiology.id])
    #expect(failed.mcatCardScope.lastKnownCounts?.total == 54)
    let failedRow = failed.rows.first { $0.deckID == mcatBiology.id }
    #expect(failedRow?.freshness == .staleRefreshFailed(
      retrievedAt: fixedNow, summary: "Synthetic Anki RPC error."))
    #expect(failedRow?.counts?.total == 54)
    #expect(failedRow?.failureSummary == "Synthetic Anki RPC error.")

    // A snapshot from another session is unavailable and never counted.
    snapshots[mcatBiology.id] = AnkiDeckSnapshotState(
      snapshot: snapshot("1700000000101", mcatBiology.name, counts(12, 4, 38, 54), session: "sess-OLD"))
    snapshots[mcatCARS.id] = AnkiDeckSnapshotState(
      snapshot: snapshot("1700000000102", mcatCARS.name, counts(0, 0, 0, 0)))
    let mismatched = assembleAnkiDeckDashboard(state: state, snapshots: snapshots, now: fixedNow)
    #expect(mismatched.mcatCardScope.unavailableDeckIDs == [mcatBiology.id])
    #expect(mismatched.mcatCardScope.freshCounts == nil)
    #expect(mismatched.mcatCardScope.lastKnownCounts == counts(0, 0, 0, 0))
    #expect(mismatched.mcatCardScope.lastKnownIsPartial)
    #expect(mismatched.rows.first { $0.deckID == mcatBiology.id }?.freshness == .unavailable(reason: "Snapshot belongs to a different collection session.")
    )
    #expect(mismatched.rows.first { $0.deckID == mcatBiology.id }?.counts == nil)

    // A snapshot filed under the wrong deck ID is rejected.
    snapshots[mcatBiology.id] = AnkiDeckSnapshotState(
      snapshot: snapshot("1700000000103", mcatBiology.name, counts(12, 4, 38, 54)))
    let wrongID = assembleAnkiDeckDashboard(state: state, snapshots: snapshots, now: fixedNow)
    #expect(wrongID.rows.first { $0.deckID == mcatBiology.id }?.freshness == .unavailable(reason: "Snapshot deck identity did not match."))

    // Non-overlapping other active deck remains a complete fresh total.
    #expect(mismatched.otherActiveWorkload.freshCounts?.total == 26)
    #expect(mismatched.otherActiveWorkload.isComplete)

    // Count overflow is reported and produces no totals.
    let huge = counts(Int.max, 0, 0, Int.max)
    let overflowState = try confirmedState([(mcatBiology, .mcat), (mcatChem, .mcat)])
    let overflowSnapshots: [AnkiEntityID: AnkiDeckSnapshotState] = [
      mcatBiology.id: AnkiDeckSnapshotState(snapshot: snapshot("1700000000101", mcatBiology.name, huge)),
      mcatChem.id: AnkiDeckSnapshotState(snapshot: snapshot("1700000000103", mcatChem.name, counts(6, 0, 19, 25))),
    ]
    let overflow = assembleAnkiDeckDashboard(
      state: overflowState, snapshots: overflowSnapshots, now: fixedNow)
    #expect(overflow.mcatCardScope.overflowed)
    #expect(overflow.mcatCardScope.freshCounts == nil)
    #expect(overflow.mcatCardScope.lastKnownCounts == nil)
    #expect(!overflow.mcatCardScope.isComplete)

    // Reading the dashboard does not mutate selection state.
    let snapshotOfState = overflowState
    _ = assembleAnkiDeckDashboard(state: overflowState, snapshots: overflowSnapshots, now: fixedNow)
    #expect(overflowState == snapshotOfState)
  }

  @Test func observedRecallUsesAcceptedDenominatorsAndDefinitions() async throws {
    let state = try confirmedState([
      (mcatBiology, .mcat),
      (mcatCARS, .mcat),
      (mcatChem, .mcat),
    ])
    let (result, transport) = try await retrieveRecall(selector: mcatCardSelector)
    let binding = scopeBinding(for: state)
    let report = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots,
      recall: .retrieved(result: result, retrievedAt: fixedNow, binding: binding),
      now: fixedNow)

    guard case .available(let view) = report.recall else {
      Issue.record("Expected available recall, got \(report.recall)")
      return
    }
    #expect(view.freshness == .current(retrievedAt: fixedNow))
    #expect(view.selector == mcatCardSelector)
    #expect(view.disclosure.status == .complete)
    #expect(view.disclosure.cardScopeCount == 2)
    #expect(view.disclosure.studyDayCoverage == .completeStudyDays)
    #expect(view.disclosure.limitations.contains(.deletedCardHistoryUnavailableForCardAndDeckSelectors))
    #expect(view.disclosure.limitations.contains(.currentDeckMembershipIsRetroactive) == false)
    #expect(view.disclosure.disclosureSummary.contains("No detectable retrieval incompleteness found."))
    #expect(report.limitations.contains(AnkiDeckDashboardLimitations.currentMembership))
    #expect(!view.disclosure.disclosureSummary.contains("Main"))
    #expect(!view.disclosure.disclosureSummary.contains("sess-A"))

    let recall = view.report
    #expect(recall.algorithmVersion == ankiObservedRecallAlgorithmVersion)
    #expect(recall.window == alignedWindow)
    #expect(recall.dayBoundary == utcMidnight)
    let first = recall.firstPerCardPerDay
    // In scope: 5 reviews on cards 101 and 202; first per card/day = 4 events, 3 passes.
    #expect(first.all.numerator == 3)
    #expect(first.all.denominator == 4)
    #expect(first.all.uniqueCardCount == 2)
    #expect(first.all.passRate == 0.75)
    #expect(first.all.elapsedTime.eventsWithUsableTime == 4)
    #expect(first.all.elapsedTime.eventsWithoutUsableTime == 0)
    #expect(first.all.elapsedTime.totalMilliseconds == 14_000)
    #expect(first.all.elapsedTime.medianMilliseconds == 3500)
    #expect(first.all.definition == .reviewRecallFirstPerDayAll)
    // Mature: 3 events (2 passes); young: 1 event (1 pass); unclassified: none.
    #expect(first.mature.numerator == 2)
    #expect(first.mature.denominator == 3)
    #expect(first.mature.uniqueCardCount == 2)
    #expect(first.mature.passRate == 2.0 / 3.0)
    #expect(first.mature.definition == .documentedTrueRetentionMatureFirstPerDay)
    #expect(first.young.numerator == 1)
    #expect(first.young.denominator == 1)
    #expect(first.young.uniqueCardCount == 1)
    #expect(first.maturityUnclassified.denominator == 0)
    #expect(first.maturityUnclassified.passRate == nil)
    // Compatibility view is reported separately with its own denominator.
    let compat = recall.anki2611RetentionGraph
    #expect(compat.all.numerator == 3)
    #expect(compat.all.denominator == 5)
    #expect(compat.all.uniqueCardCount == 2)
    #expect(compat.mature.numerator == 2)
    #expect(compat.mature.denominator == 4)
    #expect(compat.young.numerator == 1)
    #expect(compat.young.denominator == 1)
    #expect(compat.all.definition == .anki2611RetentionGraphAll)
    // Lapses include the suppressed same-day Again on card 101.
    #expect(recall.lapses.eventCount == 2)
    #expect(recall.lapses.uniqueCardCount == 1)
    #expect(recall.lapses.matureEventCount == 2)
    #expect(recall.lapses.uniqueCardCount == 1)
    // Card 999 is outside the confirmed MCAT card scope and is diagnosed, not counted.
    #expect(recall.diagnostics.inputRecordCount == 6)
    #expect(recall.diagnostics.unattributedCardRecords == 1)
    #expect(recall.diagnostics.cardScopeApplied)
    #expect(recall.diagnostics.firstPerCardPerDaySuppressedEvents == 1)
    #expect(recall.categories.review == 5)
    #expect(recall.uncertainty == .notEstimated(reason: AnkiRecallUncertainty.repeatedCardDependenceReason))

    // Only read methods are used; no mutation method is sent.
    #expect(transport.methods == ["collection.get", "reviews.list"])
    let firstRequest = transport.requests[0]
    let pageRequest = transport.requests[1]
    #expect(firstRequest["method"] as? String == "collection.get")
    #expect(pageRequest["method"] as? String == "reviews.list")
    let params = pageRequest["params"] as? [String: Any]
    #expect(params?["cardIds"] as? [String] == ["101", "202"])
    #expect(params?["session"] as? String == "sess-A")
    #expect(params?["includeManual"] as? Bool == true)
  }

  @Test func incompleteStaleFailedAndOutOfScopeRecallEvidence() async throws {
    let state = try confirmedState([
      (mcatBiology, .mcat),
      (mcatCARS, .mcat),
      (mcatChem, .mcat),
    ])
    let binding = scopeBinding(for: state)

    // Partial study-day window marks retrieval incomplete while keeping explicit limits.
    let (partialResult, _) = try await retrieveRecall(selector: mcatCardSelector, window: partialWindow)
    let incompleteReport = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots,
      recall: .retrieved(result: partialResult, retrievedAt: fixedNow, binding: binding),
      now: fixedNow)
    guard case .available(let incompleteView) = incompleteReport.recall else {
      Issue.record("Expected available incomplete recall, got \(incompleteReport.recall)")
      return
    }
    #expect(incompleteView.disclosure.status == .incomplete(reasons: [.partialStudyDayWindow]))
    #expect(incompleteView.disclosure.studyDayCoverage == .partialStudyDays)
    #expect(incompleteView.disclosure.disclosureSummary.contains("Incomplete retrieval"))
    #expect(incompleteView.disclosure.disclosureSummary.contains("partial study days"))

    // Aged evidence is explicitly stale, not silently current.
    let (freshResult, _) = try await retrieveRecall(selector: mcatCardSelector)
    let staleReport = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots,
      recall: .retrieved(
        result: freshResult, retrievedAt: fixedNow.addingTimeInterval(-300), binding: binding),
      now: fixedNow)
    guard case .available(let staleView) = staleReport.recall else {
      Issue.record("Expected available stale recall, got \(staleReport.recall)")
      return
    }
    #expect(staleView.freshness == .staleAged(retrievedAt: fixedNow.addingTimeInterval(-300)))
    #expect(staleView.report.firstPerCardPerDay.all.denominator == 4)

    // Retrieval failure is surfaced with its safe summary, without numbers.
    let failed = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots,
      recall: .failed(summary: "The review-history request timed out."), now: fixedNow)
    #expect(failed.recall == .failed(summary: "The review-history request timed out."))

    // Unconfirmed selection cannot display retrieved recall.
    let unconfirmed = try makeState()
    let unconfirmedReport = assembleAnkiDeckDashboard(
      state: unconfirmed, snapshots: fixtureSnapshots,
      recall: .retrieved(result: freshResult, retrievedAt: fixedNow, binding: binding),
      now: fixedNow)
    guard case .outOfDate(let unconfirmedReason, let unconfirmedLast) = unconfirmedReport.recall else {
      Issue.record("Expected out-of-date recall before confirmation, got \(unconfirmedReport.recall)")
      return
    }
    #expect(unconfirmedReason.contains("not confirmed"))
    #expect(unconfirmedLast == nil)

    // `.allHistory` is not scoped to confirmed MCAT cards and is rejected.
    let (allHistoryResult, _) = try await retrieveRecall(selector: .allHistory)
    let allHistoryReport = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots,
      recall: .retrieved(result: allHistoryResult, retrievedAt: fixedNow, binding: binding),
      now: fixedNow)
    guard case .outOfDate(let allReason, _) = allHistoryReport.recall else {
      Issue.record("Expected out-of-date recall for all-history evidence, got \(allHistoryReport.recall)")
      return
    }
    #expect(allReason.contains("not scoped"))

    // Card selector mismatch is rejected.
    let (wrongCardsResult, _) = try await retrieveRecall(selector: .cards([eid("101")]))
    let wrongCardsReport = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots,
      recall: .retrieved(result: wrongCardsResult, retrievedAt: fixedNow, binding: binding),
      now: fixedNow)
    guard case .outOfDate(let cardReason, _) = wrongCardsReport.recall else {
      Issue.record("Expected out-of-date recall for mismatched cards, got \(wrongCardsReport.recall)")
      return
    }
    #expect(cardReason.contains("card scope"))

    // Evidence from a different collection session is rejected.
    let (otherSessionResult, _) = try await retrieveRecall(selector: mcatCardSelector, session: "sess-B")
    let otherSessionReport = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots,
      recall: .retrieved(result: otherSessionResult, retrievedAt: fixedNow, binding: binding),
      now: fixedNow)
    guard case .outOfDate(let sessionReason, _) = otherSessionReport.recall else {
      Issue.record("Expected out-of-date recall for another session, got \(otherSessionReport.recall)")
      return
    }
    #expect(sessionReason.contains("different collection session"))

    // Changing the confirmed selection makes prior evidence out of date.
    var changed = state
    let removed = changed.setDraftClassification(.unclassified, for: mcatChem.id)
    #expect(removed)
    let reconfirmed = changed.confirmDraft()
    #expect(reconfirmed)
    let changedReport = assembleAnkiDeckDashboard(
      state: changed, snapshots: fixtureSnapshots,
      recall: .retrieved(result: freshResult, retrievedAt: fixedNow, binding: binding),
      now: fixedNow)
    guard case .outOfDate(let revisionReason, _) = changedReport.recall else {
      Issue.record("Expected out-of-date recall after selection change, got \(changedReport.recall)")
      return
    }
    #expect(revisionReason.contains("Deck selection or catalog changed"))

    // A same-identity catalog change also invalidates prior evidence.
    var reconciled = state
    let renamed = deck("1700000000103", "MCAT::Chemistry and Physics")
    reconciled.reconcile(with: try AnkiDeckCatalog(
      identity: catalogIdentity,
      decks: fixtureDecks.map { $0.id == mcatChem.id ? renamed : $0 }))
    let reconciledReport = assembleAnkiDeckDashboard(
      state: reconciled, snapshots: fixtureSnapshots,
      recall: .retrieved(result: freshResult, retrievedAt: fixedNow, binding: binding),
      now: fixedNow)
    guard case .outOfDate(let catalogReason, _) = reconciledReport.recall else {
      Issue.record("Expected out-of-date recall after catalog change, got \(reconciledReport.recall)")
      return
    }
    #expect(catalogReason.contains("Deck selection or catalog changed"))
  }

  @Test func movedChildAndCatalogChangesEvictIncompatibleSnapshots() throws {
    var state = try confirmedState([
      (mcatParent, .mcat),
      (mcatBiology, .mcat),
    ], decks: [mcatParent, mcatBiology])
    let initialSnapshots: [AnkiEntityID: AnkiDeckSnapshotState] = [
      mcatParent.id: AnkiDeckSnapshotState(
        snapshot: snapshot("1700000000100", mcatParent.name, counts(18, 4, 57, 79))),
      mcatBiology.id: AnkiDeckSnapshotState(
        snapshot: snapshot("1700000000101", mcatBiology.name, counts(12, 4, 38, 54))),
    ]
    let before = assembleAnkiDeckDashboard(state: state, snapshots: initialSnapshots, now: fixedNow)
    #expect(before.resolvedScope.countedMCATDecks == [mcatParent.id])
    #expect(before.mcatCardScope.freshCounts == counts(18, 4, 57, 79))

    let movedBiology = deck("1700000000101", "University::Biology")
    state.reconcile(with: try AnkiDeckCatalog(identity: catalogIdentity, decks: [mcatParent, movedBiology]))
    let movedRevision = state.catalogRevision
    #expect(movedRevision == 1)
    #expect(state.confirmedClassification(for: mcatBiology.id) == .mcat)

    // Reusing pre-move snapshots is rejected instead of summing old and new coverage.
    let retained = assembleAnkiDeckDashboard(state: state, snapshots: initialSnapshots, now: fixedNow)
    #expect(retained.resolvedScope.countedMCATDecks == [mcatParent.id, mcatBiology.id])
    #expect(retained.mcatCardScope.freshCounts == nil)
    #expect(retained.mcatCardScope.lastKnownCounts == nil)
    #expect(retained.mcatCardScope.unavailableDeckIDs == [mcatParent.id, mcatBiology.id])
    #expect(retained.rows.first { $0.deckID == mcatParent.id }?.freshness == .unavailable(reason: "Snapshot belongs to a different deck catalog revision."))

    var mixed = initialSnapshots
    mixed[mcatBiology.id] = AnkiDeckSnapshotState(
      snapshot: snapshot("1700000000101", movedBiology.name, counts(12, 4, 38, 54)),
      catalogRevision: movedRevision)
    let onlyChild = assembleAnkiDeckDashboard(state: state, snapshots: mixed, now: fixedNow)
    #expect(onlyChild.mcatCardScope.freshCounts == nil)
    #expect(onlyChild.mcatCardScope.freshDeckIDs == [mcatBiology.id])
    #expect(onlyChild.mcatCardScope.unavailableDeckIDs == [mcatParent.id])
    #expect(onlyChild.mcatCardScope.lastKnownCounts == counts(12, 4, 38, 54))
    #expect(onlyChild.mcatCardScope.lastKnownIsPartial)
    #expect(!onlyChild.mcatCardScope.isComplete)

    // An old-revision snapshot and its failure summary are both evicted.
    mixed[mcatParent.id] = AnkiDeckSnapshotState(
      snapshot: snapshot("1700000000100", mcatParent.name, counts(18, 4, 57, 79)),
      failureSummary: "Synthetic failure from the old catalog.",
      catalogRevision: 0)
    let oldRevisionFailed = assembleAnkiDeckDashboard(state: state, snapshots: mixed, now: fixedNow)
    #expect(oldRevisionFailed.mcatCardScope.lastKnownCounts == counts(12, 4, 38, 54))
    #expect(oldRevisionFailed.mcatCardScope.lastKnownIsPartial)
    let oldParentRow = oldRevisionFailed.rows.first { $0.deckID == mcatParent.id }
    #expect(oldParentRow?.freshness == .unavailable(reason: "Snapshot belongs to a different deck catalog revision."))
    #expect(oldParentRow?.failureSummary == nil)
    #expect(oldParentRow?.counts == nil)

    // A current-revision parent failure keeps the child subtotal explicitly partial.
    mixed[mcatParent.id] = AnkiDeckSnapshotState(
      failureSummary: "Synthetic Anki RPC error.",
      catalogRevision: movedRevision)
    let parentFailed = assembleAnkiDeckDashboard(state: state, snapshots: mixed, now: fixedNow)
    #expect(parentFailed.mcatCardScope.freshCounts == nil)
    #expect(parentFailed.mcatCardScope.lastKnownCounts == counts(12, 4, 38, 54))
    #expect(parentFailed.mcatCardScope.lastKnownIsPartial)
    #expect(parentFailed.mcatCardScope.lastKnownIncludesStale == false)
    #expect(parentFailed.mcatCardScope.unavailableDeckIDs == [mcatParent.id])

    // Recovery with both current-revision snapshots conserves the 79-card inventory.
    mixed[mcatParent.id] = AnkiDeckSnapshotState(
      snapshot: snapshot("1700000000100", mcatParent.name, counts(6, 0, 19, 25)),
      catalogRevision: movedRevision)
    let recovered = assembleAnkiDeckDashboard(state: state, snapshots: mixed, now: fixedNow)
    #expect(recovered.mcatCardScope.freshCounts == counts(18, 4, 57, 79))
    #expect(recovered.mcatCardScope.isComplete)

    // Deleting a nested deck also changes coverage and evicts prior snapshots.
    state.reconcile(with: try AnkiDeckCatalog(identity: catalogIdentity, decks: [mcatParent]))
    let deletedRevision = state.catalogRevision
    #expect(deletedRevision == movedRevision + 1)
    let retainedAfterDelete = assembleAnkiDeckDashboard(state: state, snapshots: mixed, now: fixedNow)
    #expect(retainedAfterDelete.mcatCardScope.countedDeckIDs == [mcatParent.id])
    #expect(retainedAfterDelete.mcatCardScope.freshCounts == nil)
    #expect(retainedAfterDelete.mcatCardScope.lastKnownCounts == nil)
    #expect(retainedAfterDelete.mcatCardScope.unavailableDeckIDs == [mcatParent.id])
  }

  @Test func movedChildUnderAnotherSelectedAncestorDoesNotDoubleCount() throws {
    let otherParent = deck("1700000000200", "University::Sciences")
    var state = try confirmedState([
      (mcatParent, .mcat),
      (mcatBiology, .mcat),
      (otherParent, .mcat),
    ], decks: [mcatParent, mcatBiology, otherParent])
    let beforeSnapshots: [AnkiEntityID: AnkiDeckSnapshotState] = [
      mcatParent.id: AnkiDeckSnapshotState(
        snapshot: snapshot("1700000000100", mcatParent.name, counts(18, 4, 57, 79))),
      mcatBiology.id: AnkiDeckSnapshotState(
        snapshot: snapshot("1700000000101", mcatBiology.name, counts(12, 4, 38, 54))),
      otherParent.id: AnkiDeckSnapshotState(
        snapshot: snapshot("1700000000200", otherParent.name, counts(2, 1, 4, 7))),
    ]
    let before = assembleAnkiDeckDashboard(state: state, snapshots: beforeSnapshots, now: fixedNow)
    #expect(before.resolvedScope.countedMCATDecks == [mcatParent.id, otherParent.id])
    #expect(before.resolvedScope.coveredNestedDecks == [mcatBiology.id])
    #expect(before.mcatCardScope.freshCounts == counts(20, 5, 61, 86))

    let movedBiology = deck("1700000000101", "University::Sciences::Biology")
    state.reconcile(with: try AnkiDeckCatalog(
      identity: catalogIdentity, decks: [mcatParent, otherParent, movedBiology]))
    let revision = state.catalogRevision
    #expect(revision == 1)
    let resolvedAfterMove = resolveAnkiDeckScope(selection: state.confirmed, catalog: state.catalog)
    #expect(resolvedAfterMove.countedMCATDecks == [mcatParent.id, otherParent.id])

    // Both selected ancestors' old snapshots are incompatible and evicted.
    let retained = assembleAnkiDeckDashboard(state: state, snapshots: beforeSnapshots, now: fixedNow)
    #expect(retained.mcatCardScope.freshCounts == nil)
    #expect(retained.mcatCardScope.lastKnownCounts == nil)
    #expect(retained.mcatCardScope.unavailableDeckIDs == [mcatParent.id, otherParent.id])

    // The moved child is now covered by its new selected ancestor and is not counted separately.
    var partial = beforeSnapshots
    partial[mcatBiology.id] = AnkiDeckSnapshotState(
      snapshot: snapshot("1700000000101", movedBiology.name, counts(12, 4, 38, 54)),
      catalogRevision: revision)
    let onlyChild = assembleAnkiDeckDashboard(state: state, snapshots: partial, now: fixedNow)
    #expect(onlyChild.resolvedScope.countedMCATDecks == [mcatParent.id, otherParent.id])
    #expect(onlyChild.resolvedScope.coveredNestedDecks == [mcatBiology.id])
    #expect(onlyChild.mcatCardScope.freshCounts == nil)
    #expect(onlyChild.mcatCardScope.lastKnownCounts == nil)

    // One ancestor refreshed is a partial subtotal; the old other ancestor remains excluded.
    partial[otherParent.id] = AnkiDeckSnapshotState(
      snapshot: snapshot("1700000000200", otherParent.name, counts(14, 5, 42, 61)),
      catalogRevision: revision)
    let oneAncestor = assembleAnkiDeckDashboard(state: state, snapshots: partial, now: fixedNow)
    #expect(oneAncestor.mcatCardScope.freshCounts == nil)
    #expect(oneAncestor.mcatCardScope.freshDeckIDs == [otherParent.id])
    #expect(oneAncestor.mcatCardScope.unavailableDeckIDs == [mcatParent.id])
    #expect(oneAncestor.mcatCardScope.lastKnownCounts == counts(14, 5, 42, 61))
    #expect(oneAncestor.mcatCardScope.lastKnownIsPartial)

    // Refreshing both ancestors conserves the same 86-card inventory without double counting.
    partial[mcatParent.id] = AnkiDeckSnapshotState(
      snapshot: snapshot("1700000000100", mcatParent.name, counts(6, 0, 19, 25)),
      catalogRevision: revision)
    let recovered = assembleAnkiDeckDashboard(state: state, snapshots: partial, now: fixedNow)
    #expect(recovered.mcatCardScope.countedDeckIDs == [mcatParent.id, otherParent.id])
    #expect(recovered.mcatCardScope.freshCounts == counts(20, 5, 61, 86))
    #expect(recovered.mcatCardScope.isComplete)
  }

  @Test func collectionIdentityInvalidationWithoutNewIdentityClearsState() throws {
    var state = try confirmedState([
      (mcatBiology, .mcat),
      (universityOrganic, .otherActive),
    ])
    let existingCatalog = state.catalog
    let oldConfirmedRevision = state.confirmedRevision
    let oldCatalogRevision = state.catalogRevision
    let draftEdit = state.setDraftClassification(.mcat, for: universityOrganic.id)
    #expect(draftEdit)

    state.invalidateForCollectionIdentityChange()
    #expect(state.status == .invalidatedCollectionChange)
    #expect(state.confirmed == nil)
    #expect(state.draft.isEmpty)
    #expect(!state.isDrafting)
    #expect(state.hasUnconfirmedChanges)
    #expect(state.catalog == existingCatalog)
    #expect(state.confirmedRevision == oldConfirmedRevision + 1)
    #expect(state.catalogRevision == oldCatalogRevision + 1)

    let report = assembleAnkiDeckDashboard(state: state, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(report.state == .invalidatedCollectionChange)
    #expect(report.mcatCardScope.empty)
    #expect(report.mcatCardScope.freshCounts == nil)
    #expect(report.unclassifiedDeckIDs.count == fixtureDecks.count)
    #expect(report.rows.allSatisfy { $0.role == .unclassified })
    #expect(report.rows.allSatisfy { row in
      if case .unavailable = row.freshness { return row.counts == nil }
      return false
    })

    // Re-reading the unchanged catalog does not restore selection or clear invalidation.
    state.reconcile(with: existingCatalog)
    #expect(state.status == .invalidatedCollectionChange)
    #expect(state.confirmedRevision == oldConfirmedRevision + 1)
    #expect(state.catalogRevision == oldCatalogRevision + 1)

    // Explicit reconfirmation still works after a consistent refresh supplies new evidence.
    state.beginDraft()
    let reconfirmDraft = state.setDraftClassification(.mcat, for: mcatBiology.id)
    #expect(reconfirmDraft)
    let reconfirmed = state.confirmDraft()
    #expect(reconfirmed)
    #expect(state.status == .confirmed)
    #expect(state.confirmedRevision == oldConfirmedRevision + 2)
  }

  @Test func recallRequiresMatchingEligibleMCATScopeBinding() async throws {
    let pair = [mcatParent, mcatBiology]
    let state = try confirmedState([
      (mcatParent, .mcat),
      (mcatBiology, .mcat),
    ], decks: pair)
    let (result, _) = try await retrieveRecall(selector: mcatCardSelector)
    let binding = scopeBinding(for: state)
    #expect(binding.mcatDeckIDs == [mcatParent.id])
    let availableReport = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots,
      recall: .retrieved(result: result, retrievedAt: fixedNow, binding: binding),
      now: fixedNow)
    guard case .available(let availableView) = availableReport.recall else {
      Issue.record("Expected available recall for matching MCAT scope, got \(availableReport.recall)")
      return
    }
    #expect(availableView.report.firstPerCardPerDay.all.passRate == 0.75)

    // Recreated state with the same revisions and selector but no MCAT decks is rejected.
    let otherOnly = try confirmedState([
      (mcatParent, .otherActive),
      (mcatBiology, .otherActive),
    ], decks: pair)
    #expect(otherOnly.confirmedRevision == state.confirmedRevision)
    #expect(otherOnly.catalogRevision == state.catalogRevision)
    let otherOnlyReport = assembleAnkiDeckDashboard(
      state: otherOnly, snapshots: fixtureSnapshots,
      recall: .retrieved(result: result, retrievedAt: fixedNow, binding: binding),
      now: fixedNow)
    guard case .outOfDate(let emptyReason, let emptyLast) = otherOnlyReport.recall else {
      Issue.record("Expected out-of-date recall for zero MCAT decks, got \(otherOnlyReport.recall)")
      return
    }
    #expect(emptyReason.contains("No confirmed MCAT decks"))
    #expect(emptyLast == nil)

    // A binding without an MCAT deck set cannot validate a nonempty confirmed scope.
    let unbound = AnkiRecallScopeBinding(
      confirmedRevision: state.confirmedRevision,
      catalogRevision: state.catalogRevision,
      cardIDs: mcatCardIDs)
    let unboundReport = assembleAnkiDeckDashboard(
      state: state, snapshots: fixtureSnapshots,
      recall: .retrieved(result: result, retrievedAt: fixedNow, binding: unbound),
      now: fixedNow)
    guard case .outOfDate(let unboundReason, _) = unboundReport.recall else {
      Issue.record("Expected out-of-date recall for an unbound MCAT scope, got \(unboundReport.recall)")
      return
    }
    #expect(unboundReason.contains("different confirmed MCAT deck scope"))

    // Another nonempty selection at the same revision must not accept this evidence.
    let differentSelection = try confirmedState([(mcatBiology, .mcat)], decks: pair)
    #expect(differentSelection.confirmedRevision == state.confirmedRevision)
    let differentReport = assembleAnkiDeckDashboard(
      state: differentSelection, snapshots: fixtureSnapshots,
      recall: .retrieved(result: result, retrievedAt: fixedNow, binding: binding),
      now: fixedNow)
    guard case .outOfDate(let scopeReason, _) = differentReport.recall else {
      Issue.record("Expected out-of-date recall for a different MCAT selection, got \(differentReport.recall)")
      return
    }
    #expect(scopeReason.contains("different confirmed MCAT deck scope"))

    // An excluded overlapping MCAT ancestor leaves an empty eligible MCAT scope.
    let overlap = try confirmedState([
      (mcatParent, .mcat),
      (mcatBiology, .otherActive),
    ], decks: pair)
    let overlapBinding = AnkiRecallScopeBinding(
      confirmedRevision: overlap.confirmedRevision,
      catalogRevision: overlap.catalogRevision,
      cardIDs: mcatCardIDs,
      mcatDeckIDs: [mcatParent.id])
    let overlapReport = assembleAnkiDeckDashboard(
      state: overlap, snapshots: fixtureSnapshots,
      recall: .retrieved(result: result, retrievedAt: fixedNow, binding: overlapBinding),
      now: fixedNow)
    guard case .outOfDate(let overlapReason, _) = overlapReport.recall else {
      Issue.record("Expected out-of-date recall for an excluded overlap, got \(overlapReport.recall)")
      return
    }
    #expect(overlapReason.contains("No confirmed MCAT decks"))

    // A nonempty but incomplete MCAT scope caused by overlap is also unverifiable.
    let incompleteOverlap = try confirmedState([
      (mcatParent, .mcat),
      (mcatBiology, .otherActive),
      (mcatChem, .mcat),
    ])
    let incompleteBinding = AnkiRecallScopeBinding(
      confirmedRevision: incompleteOverlap.confirmedRevision,
      catalogRevision: incompleteOverlap.catalogRevision,
      cardIDs: mcatCardIDs,
      mcatDeckIDs: [mcatChem.id])
    let incompleteReport = assembleAnkiDeckDashboard(
      state: incompleteOverlap, snapshots: fixtureSnapshots,
      recall: .retrieved(result: result, retrievedAt: fixedNow, binding: incompleteBinding),
      now: fixedNow)
    guard case .outOfDate(let incompleteReason, _) = incompleteReport.recall else {
      Issue.record("Expected out-of-date recall for an incomplete overlap scope, got \(incompleteReport.recall)")
      return
    }
    #expect(incompleteReason.contains("unresolved nested overlap"))
  }

  @Test func catalogValidationDeterminismAndReadOnlyBoundary() throws {
    // Invalid names are rejected.
    #expect(AnkiDeckDescriptor(id: eid("1"), name: "") == nil)
    #expect(AnkiDeckDescriptor(id: eid("1"), name: "::MCAT") == nil)
    #expect(AnkiDeckDescriptor(id: eid("1"), name: "MCAT::") == nil)
    #expect(AnkiDeckDescriptor(id: eid("1"), name: "MCAT::::Biology") == nil)
    #expect(AnkiDeckDescriptor(id: eid("1"), name: "MCAT::Biology & Biochemistry") != nil)

    #expect(throws: AnkiDeckCatalogError.duplicateDeckID("1700000000100")) {
      try AnkiDeckCatalog(identity: catalogIdentity, decks: [mcatParent, deck("1700000000100", "Other")])
    }
    #expect(throws: AnkiDeckCatalogError.duplicateDeckName("MCAT")) {
      try AnkiDeckCatalog(identity: catalogIdentity, decks: [mcatParent, deck("1700000000101", "MCAT")])
    }

    // Catalog order is deterministic regardless of input order.
    let forward = try AnkiDeckCatalog(identity: catalogIdentity, decks: fixtureDecks)
    let reversed = try AnkiDeckCatalog(identity: catalogIdentity, decks: Array(fixtureDecks.reversed()))
    #expect(forward == reversed)
    #expect(forward.decks.map(\.name) == forward.decks.map(\.name).sorted())

    let state = try confirmedState([
      (mcatBiology, .mcat),
      (universityOrganic, .otherActive),
      (universityOld, .ignoredInactive),
    ])
    let reportA = assembleAnkiDeckDashboard(state: state, snapshots: fixtureSnapshots, now: fixedNow)
    let reportB = assembleAnkiDeckDashboard(state: state, snapshots: fixtureSnapshots, now: fixedNow)
    #expect(reportA == reportB)
    #expect(reportA.rows.map(\.name) == forward.decks.map(\.name))

    // The existing live transport allowlist is unchanged.
    #expect(AnkiMethod.allCases.map(\.rawValue) == [
      "api.describe", "collection.get", "decks.list", "decks.getCounts",
    ])
    #expect(AnkiMethod.allCases.contains { $0.rawValue == "reviews.list" } == false)
    #expect(AnkiMethod.allCases.contains { $0.rawValue.contains("note") || $0.rawValue.contains("card") || $0.rawValue.contains("suspend") || $0.rawValue.contains("delete") } == false)
  }
}

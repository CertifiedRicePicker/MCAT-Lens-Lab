import Foundation

// Synthetic-only, in-memory Anki deck classification and dashboard projection.
// It reuses accepted ANKI-02 observed-recall analytics and ANKI-03 review-history
// outcomes. It performs no network requests, persistence, scheduling or FSRS work,
// and it never changes Anki cards or decks.

public enum AnkiDeckClassification: String, Equatable, Sendable, CaseIterable {
    case mcat
    case otherActive
    case ignoredInactive
    case unclassified

    // Only MCAT contributes to MCAT analytics.
    public var includesInMCATAnalytics: Bool { self == .mcat }
    // MCAT and other active decks are eligible for later workload accounting.
    public var isEligibleForWorkloadAccounting: Bool { self == .mcat || self == .otherActive }
}

// Identity of the Anki collection that a classification belongs to. Values are not
// meant for display; report text never includes raw profile or session identifiers.
public struct AnkiDeckCatalogIdentity: Equatable, Sendable {
    public let profile: String
    public let session: String
    public let scheduler: AnkiScheduler

    public init?(profile: String, session: String, scheduler: AnkiScheduler) {
        guard !profile.isEmpty, !session.isEmpty else { return nil }
        self.profile = profile
        self.session = session
        self.scheduler = scheduler
    }

    public init?(_ snapshot: AnkiSnapshot) {
        self.init(profile: snapshot.profile, session: snapshot.session, scheduler: snapshot.scheduler)
    }

    public init?(_ result: AnkiReviewHistoryResult) {
        self.init(profile: result.profile, session: result.session, scheduler: result.scheduler)
    }
}

public struct AnkiDeckDescriptor: Equatable, Sendable {
    public let id: AnkiEntityID
    public let name: String

    public init?(id: AnkiEntityID, name: String) {
        guard Self.isValidName(name) else { return nil }
        self.id = id
        self.name = name
    }

    // Anki deck names use "::" between non-empty path components.
    public static func isValidName(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        let parts = name.components(separatedBy: "::")
        return parts.allSatisfy { !$0.isEmpty }
    }
}

public enum AnkiDeckCatalogError: Error, Equatable, Sendable {
    case duplicateDeckID(String)
    case duplicateDeckName(String)
}

public struct AnkiDeckCatalog: Equatable, Sendable {
    public let identity: AnkiDeckCatalogIdentity
    // Sorted by name and then stable ID so output does not depend on input order.
    public let decks: [AnkiDeckDescriptor]

    public init(identity: AnkiDeckCatalogIdentity, decks: [AnkiDeckDescriptor]) throws {
        var ids = Set<AnkiEntityID>()
        var names = Set<String>()
        for deck in decks {
            guard ids.insert(deck.id).inserted else {
                throw AnkiDeckCatalogError.duplicateDeckID(deck.id.rawValue)
            }
            guard names.insert(deck.name).inserted else {
                throw AnkiDeckCatalogError.duplicateDeckName(deck.name)
            }
        }
        self.identity = identity
        self.decks = decks.sorted { ($0.name, $0.id.rawValue) < ($1.name, $1.id.rawValue) }
    }

    public var isEmpty: Bool { decks.isEmpty }

    public func deck(id: AnkiEntityID) -> AnkiDeckDescriptor? {
        decks.first { $0.id == id }
    }

    public func deck(named name: String) -> AnkiDeckDescriptor? {
        decks.first { $0.name == name }
    }

    // Ancestors are resolved from current deck names only.
    func ancestorIDs(of deck: AnkiDeckDescriptor) -> [AnkiEntityID] {
        let parts = deck.name.components(separatedBy: "::")
        guard parts.count > 1 else { return [] }
        var result: [AnkiEntityID] = []
        var prefix = parts[0]
        for index in 1..<parts.count {
            if let ancestor = self.deck(named: prefix) {
                result.append(ancestor.id)
            }
            if index < parts.count - 1 {
                prefix += "::" + parts[index]
            }
        }
        return result
    }

    func descendantIDs(of deck: AnkiDeckDescriptor) -> [AnkiEntityID] {
        let prefix = deck.name + "::"
        return decks.filter { $0.name.hasPrefix(prefix) }.map(\.id)
    }
}

// A confirmed selection is bound to one collection identity. Decks absent from
// `classifications` are unclassified. Draft state is kept separately by the state machine.
public struct AnkiDeckSelection: Equatable, Sendable {
    public let identity: AnkiDeckCatalogIdentity
    public let classifications: [AnkiEntityID: AnkiDeckClassification]

    public init(identity: AnkiDeckCatalogIdentity, classifications: [AnkiEntityID: AnkiDeckClassification]) {
        self.identity = identity
        self.classifications = classifications.filter { $0.value != .unclassified }
    }

    public func classification(for id: AnkiEntityID) -> AnkiDeckClassification {
        classifications[id] ?? .unclassified
    }
}

public enum AnkiDeckCatalogChange: Equatable, Sendable {
    case renamedDeck(id: AnkiEntityID, oldName: String, newName: String)
    case removedDeck(id: AnkiEntityID, name: String)
    case discoveredDeck(id: AnkiEntityID, name: String)
}

public enum AnkiDeckSelectionStatus: Equatable, Sendable {
    case notConfirmed
    case confirmed
    case invalidatedProfileOrSessionChange
    case invalidatedSchedulerChange
    // A collection identity check failed during a read without supplying a new identity.
    case invalidatedCollectionChange
}

// In-memory draft and confirmed selection state for one workspace session.
// No state is persisted. Confirmation is always explicit.
public struct AnkiDeckSelectionState: Equatable, Sendable {
    public private(set) var catalog: AnkiDeckCatalog
    public private(set) var confirmed: AnkiDeckSelection?
    // Monotonic counters bind retrieved recall evidence to the confirmed scope and catalog.
    public private(set) var confirmedRevision: Int = 0
    public private(set) var catalogRevision: Int = 0
    public private(set) var draft: [AnkiEntityID: AnkiDeckClassification] = [:]
    public private(set) var isDrafting = false
    public private(set) var status: AnkiDeckSelectionStatus = .notConfirmed
    public private(set) var catalogChanges: [AnkiDeckCatalogChange] = []

    public init(catalog: AnkiDeckCatalog) {
        self.catalog = catalog
    }

    public func confirmedClassification(for id: AnkiEntityID) -> AnkiDeckClassification {
        confirmed?.classification(for: id) ?? .unclassified
    }

    public func draftClassification(for id: AnkiEntityID) -> AnkiDeckClassification {
        draft[id] ?? .unclassified
    }

    public var hasUnconfirmedChanges: Bool {
        guard let confirmed else { return true }
        return draft != confirmed.classifications
    }

    // Starts a draft from the confirmed selection, discarding any unconfirmed draft edits.
    public mutating func beginDraft() {
        draft = confirmed?.classifications ?? [:]
        isDrafting = true
    }

    // Draft edits never affect the confirmed selection. Returns false for an unknown deck.
    @discardableResult
    public mutating func setDraftClassification(
        _ classification: AnkiDeckClassification,
        for id: AnkiEntityID
    ) -> Bool {
        guard catalog.deck(id: id) != nil else { return false }
        if !isDrafting {
            draft = confirmed?.classifications ?? [:]
            isDrafting = true
        }
        if classification == .unclassified {
            draft.removeValue(forKey: id)
        } else {
            draft[id] = classification
        }
        return true
    }

    public mutating func cancelDraft() {
        draft = confirmed?.classifications ?? [:]
        isDrafting = false
    }

    // Explicitly commits the current draft for decks in the current catalog.
    // Unclassified decks stay unclassified and are never counted as MCAT or zero workload.
    @discardableResult
    public mutating func confirmDraft() -> Bool {
        var next: [AnkiEntityID: AnkiDeckClassification] = [:]
        for deck in catalog.decks {
            if let classification = draft[deck.id], classification != .unclassified {
                next[deck.id] = classification
            }
        }
        confirmed = AnkiDeckSelection(identity: catalog.identity, classifications: next)
        draft = next
        isDrafting = false
        status = .confirmed
        confirmedRevision += 1
        return true
    }

    // Reconciles the confirmed and draft selections with a refreshed catalog.
    // A profile, session or scheduler change invalidates the confirmed selection.
    // Same-identity catalog changes keep classifications by stable deck ID, remove
    // deleted decks from the active selection, and leave newly discovered decks unclassified.
    public mutating func reconcile(with newCatalog: AnkiDeckCatalog) {
        catalogChanges = []
        let oldCatalog = catalog
        if newCatalog.identity != oldCatalog.identity {
            let profileOrSessionChanged =
                newCatalog.identity.profile != oldCatalog.identity.profile
                || newCatalog.identity.session != oldCatalog.identity.session
            catalog = newCatalog
            confirmed = nil
            draft = [:]
            isDrafting = false
            status = profileOrSessionChanged
                ? .invalidatedProfileOrSessionChange
                : .invalidatedSchedulerChange
            confirmedRevision += 1
            catalogRevision += 1
            return
        }

        let oldByID = Dictionary(uniqueKeysWithValues: oldCatalog.decks.map { ($0.id, $0) })
        let newByID = Dictionary(uniqueKeysWithValues: newCatalog.decks.map { ($0.id, $0) })
        var changes: [AnkiDeckCatalogChange] = []
        for old in oldCatalog.decks where newByID[old.id] == nil {
            changes.append(.removedDeck(id: old.id, name: old.name))
        }
        for new in newCatalog.decks {
            if let old = oldByID[new.id] {
                if old.name != new.name {
                    changes.append(.renamedDeck(id: new.id, oldName: old.name, newName: new.name))
                }
            } else {
                changes.append(.discoveredDeck(id: new.id, name: new.name))
            }
        }
        catalog = newCatalog
        guard !changes.isEmpty else { return }
        catalogChanges = changes
        catalogRevision += 1
        if let confirmed {
            let surviving = confirmed.classifications.filter { newByID[$0.key] != nil }
            self.confirmed = AnkiDeckSelection(identity: confirmed.identity, classifications: surviving)
        }
        draft = draft.filter { newByID[$0.key] != nil }
    }

    // Invalidates the confirmed and draft selections after a collection identity
    // consistency failure during a read. No replacement identity is fabricated:
    // the catalog remains unchanged until a consistent refresh establishes one.
    // Both revisions advance so cached snapshots and recall bindings cannot survive.
    public mutating func invalidateForCollectionIdentityChange() {
        catalogChanges = []
        confirmed = nil
        draft = [:]
        isDrafting = false
        status = .invalidatedCollectionChange
        confirmedRevision += 1
        catalogRevision += 1
    }
}

public struct AnkiDeckOverlap: Equatable, Sendable {
    public let ancestorID: AnkiEntityID
    public let classification: AnkiDeckClassification
    public let differentlyClassifiedDescendantIDs: [AnkiEntityID]
    public let unclassifiedDescendantIDs: [AnkiEntityID]
}

// Result of applying explicit, non-inheriting deck classifications to the current catalog.
// A classified deck is excluded when a nested deck is unclassified or classified differently,
// because Anki include-children counts cannot separate those nested cards. Same-class nested
// decks are covered by their counted ancestor, so they are never added twice.
public struct AnkiResolvedDeckScope: Equatable, Sendable {
    public let identityMatched: Bool
    public let countedMCATDecks: [AnkiEntityID]
    public let countedOtherActiveDecks: [AnkiEntityID]
    public let coveredNestedDecks: [AnkiEntityID]
    public let excludedOverlapAncestorDecks: [AnkiEntityID]
    public let unclassifiedDecks: [AnkiEntityID]
    public let ignoredDecks: [AnkiEntityID]
    public let overlaps: [AnkiDeckOverlap]
    public let classifications: [AnkiEntityID: AnkiDeckClassification]
}

public func resolveAnkiDeckScope(
    selection: AnkiDeckSelection?,
    catalog: AnkiDeckCatalog
) -> AnkiResolvedDeckScope {
    let catalogIDs = catalog.decks.map(\.id)
    guard let selection, selection.identity == catalog.identity else {
        return AnkiResolvedDeckScope(
            identityMatched: false,
            countedMCATDecks: [],
            countedOtherActiveDecks: [],
            coveredNestedDecks: [],
            excludedOverlapAncestorDecks: [],
            unclassifiedDecks: catalogIDs,
            ignoredDecks: [],
            overlaps: [],
            classifications: [:]
        )
    }

    let applied = selection.classifications.filter { catalog.deck(id: $0.key) != nil }
    var overlaps: [AnkiDeckOverlap] = []
    var excluded = Set<AnkiEntityID>()
    for deck in catalog.decks {
        guard let classification = applied[deck.id] else { continue }
        let descendantIDs = catalog.descendantIDs(of: deck)
        let different = descendantIDs.filter {
            guard let other = applied[$0] else { return false }
            return other != classification
        }
        let unclassified = descendantIDs.filter { applied[$0] == nil }
        if !different.isEmpty || !unclassified.isEmpty {
            excluded.insert(deck.id)
            overlaps.append(
                AnkiDeckOverlap(
                    ancestorID: deck.id,
                    classification: classification,
                    differentlyClassifiedDescendantIDs: different,
                    unclassifiedDescendantIDs: unclassified
                )
            )
        }
    }

    var countedMCAT: [AnkiEntityID] = []
    var countedOtherActive: [AnkiEntityID] = []
    var covered: [AnkiEntityID] = []
    for deck in catalog.decks {
        guard let classification = applied[deck.id], !excluded.contains(deck.id) else { continue }
        let ancestors = catalog.ancestorIDs(of: deck)
        let isCovered = ancestors.contains { ancestorID in
            guard !excluded.contains(ancestorID), let ancestorClass = applied[ancestorID] else {
                return false
            }
            return ancestorClass == classification
        }
        if isCovered {
            covered.append(deck.id)
        } else if classification == .mcat {
            countedMCAT.append(deck.id)
        } else if classification == .otherActive {
            countedOtherActive.append(deck.id)
        }
    }

    let unclassified = catalog.decks.filter { applied[$0.id] == nil }.map(\.id)
    let ignored = catalog.decks.filter { applied[$0.id] == .ignoredInactive }.map(\.id)
    return AnkiResolvedDeckScope(
        identityMatched: true,
        countedMCATDecks: countedMCAT,
        countedOtherActiveDecks: countedOtherActive,
        coveredNestedDecks: covered,
        excludedOverlapAncestorDecks: catalog.decks.filter { excluded.contains($0.id) }.map(\.id),
        unclassifiedDecks: unclassified,
        ignoredDecks: ignored,
        overlaps: overlaps,
        classifications: applied
    )
}

public enum AnkiDashboardFreshness: Equatable, Sendable {
    case unavailable(reason: String)
    case current(retrievedAt: Date)
    case staleAged(retrievedAt: Date)
    case staleRefreshFailed(retrievedAt: Date, summary: String)

    public var isCurrent: Bool {
        if case .current = self { return true }
        return false
    }

    public var retrievedAt: Date? {
        switch self {
        case .unavailable: return nil
        case .current(let date), .staleAged(let date), .staleRefreshFailed(let date, _): return date
        }
    }
}

// Last snapshot and latest failure summary for one deck. A failure summary must be UI-safe text.
// `catalogRevision` records the catalog hierarchy under which the snapshot was collected.
// Snapshots and failures from another revision are incompatible with current coverage and evicted.
public struct AnkiDeckSnapshotState: Equatable, Sendable {
    public let snapshot: AnkiSnapshot?
    public let failureSummary: String?
    public let catalogRevision: Int

    public init(
        snapshot: AnkiSnapshot? = nil,
        failureSummary: String? = nil,
        catalogRevision: Int = 0
    ) {
        self.snapshot = snapshot
        self.failureSummary = failureSummary
        self.catalogRevision = catalogRevision
    }
}

public enum AnkiDeckDashboardRole: String, Equatable, Sendable {
    case countedMCAT
    case countedOtherActive
    case coveredNested
    case excludedOverlap
    case unclassified
    case ignoredInactive
}

public struct AnkiDeckDashboardRow: Equatable, Sendable {
    public let deckID: AnkiEntityID
    public let name: String
    public let confirmedClassification: AnkiDeckClassification
    public let draftClassification: AnkiDeckClassification
    public let role: AnkiDeckDashboardRole
    public let freshness: AnkiDashboardFreshness
    // Available last snapshot counts, including stale values. Nil when unavailable or mismatched.
    public let counts: AnkiDeckCounts?
    public let failureSummary: String?
}

public struct AnkiDeckCardScopeReport: Equatable, Sendable {
    public let countedDeckIDs: [AnkiEntityID]
    public let empty: Bool
    // Present only when every counted deck has a current snapshot and sums do not overflow.
    public let freshCounts: AnkiDeckCounts?
    // Sum of available snapshots (current or stale), never presented as current.
    public let lastKnownCounts: AnkiDeckCounts?
    public let freshDeckIDs: [AnkiEntityID]
    public let staleDeckIDs: [AnkiEntityID]
    public let unavailableDeckIDs: [AnkiEntityID]
    public let lastKnownIsPartial: Bool
    public let lastKnownIncludesStale: Bool
    public let overflowed: Bool
    public let isComplete: Bool
}

public struct AnkiRecallScopeBinding: Equatable, Sendable {
    public let confirmedRevision: Int
    public let catalogRevision: Int
    public let cardIDs: Set<Int64>
    // Resolved counted MCAT deck IDs for the confirmed selection. Must match current scope.
    public let mcatDeckIDs: Set<AnkiEntityID>

    public init(
        confirmedRevision: Int,
        catalogRevision: Int,
        cardIDs: Set<Int64>,
        mcatDeckIDs: Set<AnkiEntityID> = []
    ) {
        self.confirmedRevision = confirmedRevision
        self.catalogRevision = catalogRevision
        self.cardIDs = cardIDs
        self.mcatDeckIDs = mcatDeckIDs
    }
}

public enum AnkiRecallEvidence: Equatable, Sendable {
    case unavailable(reason: String)
    case failed(summary: String)
    case retrieved(result: AnkiReviewHistoryResult, retrievedAt: Date, binding: AnkiRecallScopeBinding)
}

public struct AnkiRecallDisclosure: Equatable, Sendable {
    public let status: AnkiReviewHistoryStatus
    public let limitations: [AnkiReviewHistoryLimitation]
    public let studyDayCoverage: AnkiReviewHistoryStudyDayCoverage
    public let disclosureSummary: String
    public let diagnostics: AnkiReviewHistoryDiagnostics
    public let cardScopeCount: Int
}

// Carries accepted ANKI-02 values without recomputing rates, denominators or intervals.
public struct AnkiRecallEvidenceView: Equatable, Sendable {
    public let freshness: AnkiDashboardFreshness
    public let report: AnkiObservedRecallReport
    public let disclosure: AnkiRecallDisclosure
    public let selector: AnkiReviewHistorySelector
}

public enum AnkiDashboardRecallReport: Equatable, Sendable {
    case unavailable(reason: String)
    case failed(summary: String)
    // Evidence from a different session, scope or unconfirmed state is never shown as current.
    case outOfDate(reason: String, lastKnown: AnkiRecallEvidenceView?)
    case available(AnkiRecallEvidenceView)
}

public struct AnkiDeckDashboardReport: Equatable, Sendable {
    public let isSyntheticDemo: Bool
    public let state: AnkiDeckSelectionStatus
    public let confirmedRevision: Int
    public let catalogRevision: Int
    public let catalogEmpty: Bool
    public let resolvedScope: AnkiResolvedDeckScope
    public let rows: [AnkiDeckDashboardRow]
    public let mcatCardScope: AnkiDeckCardScopeReport
    public let otherActiveWorkload: AnkiDeckCardScopeReport
    public let unclassifiedDeckIDs: [AnkiEntityID]
    public let overlaps: [AnkiDeckOverlap]
    public let catalogChanges: [AnkiDeckCatalogChange]
    public let recall: AnkiDashboardRecallReport
    public let limitations: [String]
}

public enum AnkiDeckDashboardLimitations {
    public static let syntheticDemo = "Synthetic demonstration data only; no live Anki connection is used."
    public static let ankiAuthoritative = "Anki remains authoritative for cards, scheduling, suspension and FSRS; this report is read-only."
    public static let currentMembership = "Deck membership is current, not historical. Moved cards follow their current deck and deleted-card history is incomplete."
    public static let snapshotCounts = "Card counts come from the last deck snapshot; they are not study-time estimates, due forecasts or workload minutes."
    public static let recallNotFSRS = "Observed recall is descriptive, not FSRS predicted retrievability or desired retention."
    public static let noIntervals = AnkiRecallUncertainty.repeatedCardDependenceReason
    public static let noPlannerChanges = "No planner changes are made automatically."
    public static let explicitNesting = "Nested decks are not classified automatically; a parent with nested unclassified or differently classified decks is excluded from totals."
    public static let callerSuppliedCardScope = "Review-history card IDs are supplied by the caller; this synthetic engine checks selector and revision agreement but cannot independently verify card-to-deck membership."

    public static let all: [String] = [
        syntheticDemo,
        ankiAuthoritative,
        currentMembership,
        snapshotCounts,
        recallNotFSRS,
        noIntervals,
        explicitNesting,
        callerSuppliedCardScope,
        noPlannerChanges,
    ]
}

// Pure assembly of the synthetic dashboard. No requests, persistence or mutations occur here.
public func assembleAnkiDeckDashboard(
    state: AnkiDeckSelectionState,
    snapshots: [AnkiEntityID: AnkiDeckSnapshotState],
    recall: AnkiRecallEvidence = .unavailable(reason: "No review-history evidence has been retrieved."),
    now: Date,
    staleAfter: TimeInterval = 300
) -> AnkiDeckDashboardReport {
    let catalog = state.catalog
    let confirmedActive = state.status == .confirmed ? state.confirmed : nil
    let resolved = resolveAnkiDeckScope(selection: confirmedActive, catalog: catalog)
    let identity = catalog.identity

    var rowsByID: [AnkiEntityID: AnkiDeckDashboardRow] = [:]
    var rows: [AnkiDeckDashboardRow] = []
    let countedMCAT = Set(resolved.countedMCATDecks)
    let countedOther = Set(resolved.countedOtherActiveDecks)
    let covered = Set(resolved.coveredNestedDecks)
    let excluded = Set(resolved.excludedOverlapAncestorDecks)
    for deck in catalog.decks {
        let freshnessAndCounts = snapshotDetails(
            deckID: deck.id,
            snapshotState: snapshots[deck.id],
            identity: identity,
            catalogRevision: state.catalogRevision,
            now: now,
            staleAfter: staleAfter
        )
        let confirmedClass = confirmedActive?.classification(for: deck.id) ?? .unclassified
        let role: AnkiDeckDashboardRole
        if confirmedActive == nil {
            role = .unclassified
        } else if countedMCAT.contains(deck.id) {
            role = .countedMCAT
        } else if countedOther.contains(deck.id) {
            role = .countedOtherActive
        } else if covered.contains(deck.id) {
            role = .coveredNested
        } else if excluded.contains(deck.id) {
            role = .excludedOverlap
        } else if confirmedClass == .ignoredInactive {
            role = .ignoredInactive
        } else {
            role = .unclassified
        }
        let row = AnkiDeckDashboardRow(
            deckID: deck.id,
            name: deck.name,
            confirmedClassification: confirmedClass,
            draftClassification: state.draftClassification(for: deck.id),
            role: role,
            freshness: freshnessAndCounts.freshness,
            counts: freshnessAndCounts.counts,
            failureSummary: freshnessAndCounts.failureSummary
        )
        rowsByID[deck.id] = row
        rows.append(row)
    }

    let mcatHasOverlap = resolved.overlaps.contains { $0.classification == .mcat }
    let otherHasOverlap = resolved.overlaps.contains { $0.classification == .otherActive }
    let mcatScope = makeCardScope(
        countedIDs: resolved.countedMCATDecks,
        rowsByID: rowsByID,
        hasOverlap: mcatHasOverlap
    )
    let otherScope = makeCardScope(
        countedIDs: resolved.countedOtherActiveDecks,
        rowsByID: rowsByID,
        hasOverlap: otherHasOverlap
    )

    return AnkiDeckDashboardReport(
        isSyntheticDemo: true,
        state: state.status,
        confirmedRevision: state.confirmedRevision,
        catalogRevision: state.catalogRevision,
        catalogEmpty: catalog.isEmpty,
        resolvedScope: resolved,
        rows: rows,
        mcatCardScope: mcatScope,
        otherActiveWorkload: otherScope,
        unclassifiedDeckIDs: resolved.unclassifiedDecks,
        overlaps: resolved.overlaps,
        catalogChanges: state.catalogChanges,
        recall: makeRecallReport(
            evidence: recall,
            state: state,
            resolvedScope: resolved,
            identity: identity,
            now: now,
            staleAfter: staleAfter
        ),
        limitations: AnkiDeckDashboardLimitations.all
    )
}

private func snapshotDetails(
    deckID: AnkiEntityID,
    snapshotState: AnkiDeckSnapshotState?,
    identity: AnkiDeckCatalogIdentity,
    catalogRevision: Int,
    now: Date,
    staleAfter: TimeInterval
) -> (freshness: AnkiDashboardFreshness, counts: AnkiDeckCounts?, failureSummary: String?) {
    guard let snapshotState else {
        return (.unavailable(reason: "No snapshot has been retrieved for this deck."), nil, nil)
    }
    guard snapshotState.catalogRevision == catalogRevision else {
        return (
            .unavailable(reason: "Snapshot belongs to a different deck catalog revision."),
            nil,
            nil
        )
    }
    if let snapshot = snapshotState.snapshot {
        guard snapshot.deckID == deckID else {
            return (.unavailable(reason: "Snapshot deck identity did not match."), nil, snapshotState.failureSummary)
        }
        guard snapshot.profile == identity.profile,
              snapshot.session == identity.session,
              snapshot.scheduler == identity.scheduler
        else {
            return (.unavailable(reason: "Snapshot belongs to a different collection session."), nil, snapshotState.failureSummary)
        }
        if let failure = snapshotState.failureSummary {
            return (
                .staleRefreshFailed(retrievedAt: snapshot.retrievedAt, summary: failure),
                snapshot.counts,
                failure
            )
        }
        let age = now.timeIntervalSince(snapshot.retrievedAt)
        if age >= staleAfter {
            return (.staleAged(retrievedAt: snapshot.retrievedAt), snapshot.counts, nil)
        }
        return (.current(retrievedAt: snapshot.retrievedAt), snapshot.counts, nil)
    }
    let reason = snapshotState.failureSummary ?? "No snapshot has been retrieved for this deck."
    return (.unavailable(reason: reason), nil, snapshotState.failureSummary)
}

private func makeCardScope(
    countedIDs: [AnkiEntityID],
    rowsByID: [AnkiEntityID: AnkiDeckDashboardRow],
    hasOverlap: Bool
) -> AnkiDeckCardScopeReport {
    var freshIDs: [AnkiEntityID] = []
    var staleIDs: [AnkiEntityID] = []
    var unavailableIDs: [AnkiEntityID] = []
    var lastKnown: AnkiDeckCounts? = AnkiDeckCounts(new: 0, learning: 0, review: 0, total: 0)
    var freshTotal: AnkiDeckCounts? = AnkiDeckCounts(new: 0, learning: 0, review: 0, total: 0)
    var addedLastKnown = false
    var freshMissingCounts = false
    var overflowed = false
    var allFresh = !countedIDs.isEmpty

    for id in countedIDs {
        guard let row = rowsByID[id] else {
            unavailableIDs.append(id)
            allFresh = false
            continue
        }
        switch row.freshness {
        case .current:
            freshIDs.append(id)
        case .staleAged, .staleRefreshFailed:
            staleIDs.append(id)
            allFresh = false
        case .unavailable:
            unavailableIDs.append(id)
            allFresh = false
        }
        guard let counts = row.counts else {
            if row.freshness.isCurrent { freshMissingCounts = true }
            continue
        }
        if let current = lastKnown, let sum = addingCounts(current, counts) {
            lastKnown = sum
            addedLastKnown = true
        } else {
            overflowed = true
            lastKnown = nil
        }
        if row.freshness.isCurrent {
            if let current = freshTotal, let sum = addingCounts(current, counts) {
                freshTotal = sum
            } else {
                overflowed = true
                freshTotal = nil
            }
        }
    }

    let freshCounts: AnkiDeckCounts?
    if allFresh, !freshMissingCounts, !overflowed, let freshTotal,
       freshIDs.count == countedIDs.count, !freshIDs.isEmpty
    {
        freshCounts = freshTotal
    } else {
        freshCounts = nil
    }
    let lastKnownCounts = (!countedIDs.isEmpty && !overflowed && addedLastKnown) ? lastKnown : nil
    let empty = countedIDs.isEmpty
    return AnkiDeckCardScopeReport(
        countedDeckIDs: countedIDs,
        empty: empty,
        freshCounts: freshCounts,
        lastKnownCounts: lastKnownCounts,
        freshDeckIDs: freshIDs,
        staleDeckIDs: staleIDs,
        unavailableDeckIDs: unavailableIDs,
        lastKnownIsPartial: !empty && (!unavailableIDs.isEmpty || lastKnownCounts == nil),
        lastKnownIncludesStale: !staleIDs.isEmpty,
        overflowed: overflowed,
        isComplete: !empty && freshCounts != nil && !hasOverlap
    )
}

private func addingCounts(_ lhs: AnkiDeckCounts, _ rhs: AnkiDeckCounts) -> AnkiDeckCounts? {
    let (new, newOverflow) = lhs.new.addingReportingOverflow(rhs.new)
    let (learning, learningOverflow) = lhs.learning.addingReportingOverflow(rhs.learning)
    let (review, reviewOverflow) = lhs.review.addingReportingOverflow(rhs.review)
    let (total, totalOverflow) = lhs.total.addingReportingOverflow(rhs.total)
    guard !newOverflow, !learningOverflow, !reviewOverflow, !totalOverflow else { return nil }
    return AnkiDeckCounts(new: new, learning: learning, review: review, total: total)
}

private func makeRecallReport(
    evidence: AnkiRecallEvidence,
    state: AnkiDeckSelectionState,
    resolvedScope: AnkiResolvedDeckScope,
    identity: AnkiDeckCatalogIdentity,
    now: Date,
    staleAfter: TimeInterval
) -> AnkiDashboardRecallReport {
    switch evidence {
    case .unavailable(let reason):
        return .unavailable(reason: reason)
    case .failed(let summary):
        return .failed(summary: summary)
    case .retrieved(let result, let retrievedAt, let binding):
        guard let confirmed = state.confirmed, state.status == .confirmed else {
            return .outOfDate(
                reason: "Deck selection is not confirmed for the current collection session.",
                lastKnown: nil
            )
        }
        guard confirmed.identity == identity,
              result.profile == identity.profile,
              result.session == identity.session,
              result.scheduler == identity.scheduler
        else {
            return .outOfDate(
                reason: "Review-history evidence belongs to a different collection session.",
                lastKnown: nil
            )
        }
        guard binding.confirmedRevision == state.confirmedRevision,
              binding.catalogRevision == state.catalogRevision
        else {
            return .outOfDate(
                reason: "Deck selection or catalog changed after review history was retrieved.",
                lastKnown: nil
            )
        }
        guard case .cards(let ids) = result.selector, !ids.isEmpty else {
            return .outOfDate(
                reason: "Review-history evidence is not scoped to confirmed current MCAT cards.",
                lastKnown: nil
            )
        }
        let selectorIDs = Set(ids.compactMap { Int64($0.rawValue) })
        guard selectorIDs == binding.cardIDs, result.report.diagnostics.cardScopeApplied else {
            return .outOfDate(
                reason: "Review-history evidence card scope does not match the confirmed MCAT scope.",
                lastKnown: nil
            )
        }
        let eligibleMCATDeckIDs = Set(resolvedScope.countedMCATDecks)
        guard resolvedScope.identityMatched, !eligibleMCATDeckIDs.isEmpty else {
            return .outOfDate(
                reason: "No confirmed MCAT decks are eligible for observed recall.",
                lastKnown: nil
            )
        }
        guard !resolvedScope.overlaps.contains(where: { $0.classification == .mcat }) else {
            return .outOfDate(
                reason: "Confirmed MCAT deck scope has unresolved nested overlap; observed recall requires a complete MCAT scope.",
                lastKnown: nil
            )
        }
        guard binding.mcatDeckIDs == eligibleMCATDeckIDs else {
            return .outOfDate(
                reason: "Review-history evidence is bound to a different confirmed MCAT deck scope.",
                lastKnown: nil
            )
        }
        let age = now.timeIntervalSince(retrievedAt)
        let freshness: AnkiDashboardFreshness = age >= staleAfter
            ? .staleAged(retrievedAt: retrievedAt)
            : .current(retrievedAt: retrievedAt)
        let disclosure = AnkiRecallDisclosure(
            status: result.status,
            limitations: result.limitations,
            studyDayCoverage: result.studyDayCoverage,
            disclosureSummary: result.disclosureSummary,
            diagnostics: result.diagnostics,
            cardScopeCount: binding.cardIDs.count
        )
        return .available(
            AnkiRecallEvidenceView(
                freshness: freshness,
                report: result.report,
                disclosure: disclosure,
                selector: result.selector
            )
        )
    }
}

import Foundation

// Deterministic, pure-Swift analytics over synthetic/validated Anki review records.
// This file does not perform network access, persistence, scheduling, or FSRS work.
// Upstream contract verified against FooSoft/anki-connect API v1 at commit
// 97979f0a0629fedca75748874742c481af98958a (release 26.12.7.0):
//   https://github.com/FooSoft/anki-connect/blob/97979f0a0629fedca75748874742c481af98958a/API_V1.md#reviewslist
//   https://github.com/FooSoft/anki-connect/blob/97979f0a0629fedca75748874742c481af98958a/api-v1.schema.json
// The wire records are not decoded here. An adapter must validate and map the v1 fields
// (including parsing the RFC 3339 answeredAt timestamp to epoch milliseconds).
// Upstream review mapping passes raw revlog.time to elapsedMs without a read-side cap;
// revlog.type 0...5 maps to learning/review/relearning/filtered/manual/rescheduled;
// rating maps ease 1...4 to again/hard/good/easy and other ease values to nil;
// signed revlog intervals map negative values to seconds and zero/positive values to days;
// factor is emitted with encoding "unknown"; syncSequence is the raw revlog.usn.
// See docs/ANKI-OBSERVED-RECALL.md for the definition reconciliation and unresolved gaps.

// The upstream AnkiConnect v1 Review type has ten required fields: id, cardId,
// answeredAt, rating (nullable), interval, previousInterval, factor, elapsedMs, kind,
// and syncSequence. Analytic inputs can be missing or malformed, so optional fields are
// represented explicitly here and excluded or diagnosed rather than defaulted to zero.
public struct AnkiReviewRecord: Equatable, Sendable {
    public let id: Int64
    public let cardID: Int64
    public let answeredAtMilliseconds: Int64?
    public let rating: AnkiReviewRating?
    public let interval: AnkiReviewInterval?
    public let previousInterval: AnkiReviewInterval?
    // Opaque upstream factor value. The v1 read mapping emits encoding "unknown".
    // It is preserved for duplicate-conflict detection, not interpreted analytically.
    public let factorValue: Int64?
    public let elapsedMilliseconds: Int64?
    public let kind: AnkiReviewKind?
    // Opaque upstream revlog.usn/sync sequence. Not interpreted analytically.
    public let syncSequence: Int64?

    public init(
        id: Int64,
        cardID: Int64,
        answeredAtMilliseconds: Int64? = nil,
        rating: AnkiReviewRating? = nil,
        interval: AnkiReviewInterval? = nil,
        previousInterval: AnkiReviewInterval? = nil,
        factorValue: Int64? = nil,
        elapsedMilliseconds: Int64? = nil,
        kind: AnkiReviewKind? = nil,
        syncSequence: Int64? = nil
    ) {
        self.id = id
        self.cardID = cardID
        self.answeredAtMilliseconds = answeredAtMilliseconds
        self.rating = rating
        self.interval = interval
        self.previousInterval = previousInterval
        self.factorValue = factorValue
        self.elapsedMilliseconds = elapsedMilliseconds
        self.kind = kind
        self.syncSequence = syncSequence
    }
}

public enum AnkiReviewRating: String, Equatable, Sendable, CaseIterable {
    case again, hard, good, easy

    public var isPass: Bool { self != .again }
}

public enum AnkiReviewKind: String, Equatable, Sendable, CaseIterable {
    case learning, review, relearning, filtered, manual, rescheduled
}

public enum AnkiReviewIntervalUnit: String, Equatable, Sendable {
    case seconds, days
}

public struct AnkiReviewInterval: Equatable, Sendable {
    public let value: Int64
    public let unit: AnkiReviewIntervalUnit

    public init(value: Int64, unit: AnkiReviewIntervalUnit) {
        self.value = value
        self.unit = unit
    }

    public var isValid: Bool { value >= 0 }

    // Exact comparison without floating point. Negative values are invalid and return false.
    public func isAtLeast(days: Int64) -> Bool {
        guard value >= 0, days >= 0 else { return false }
        switch unit {
        case .days:
            return value >= days
        case .seconds:
            let (threshold, overflow) = days.multipliedReportingOverflow(by: 86_400)
            return !overflow && value >= threshold
        }
    }
}

// Half-open epoch-millisecond window: start is inclusive, end is exclusive.
public struct AnkiRecallWindow: Equatable, Sendable {
    public let startMilliseconds: Int64
    public let endMilliseconds: Int64

    public init?(startMilliseconds: Int64, endMilliseconds: Int64) {
        guard startMilliseconds >= 0, endMilliseconds > startMilliseconds else { return nil }
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
    }
}

// Anki's study day starts at a configurable local hour (default 4 AM) in the user's
// time zone. The time-zone identifier is explicit so results do not depend on the host.
public struct AnkiDayBoundary: Equatable, Sendable {
    public let rolloverHour: Int
    public let timeZoneIdentifier: String

    public init?(rolloverHour: Int = 4, timeZoneIdentifier: String) {
        guard (0...23).contains(rolloverHour),
              TimeZone(identifier: timeZoneIdentifier) != nil
        else { return nil }
        self.rolloverHour = rolloverHour
        self.timeZoneIdentifier = timeZoneIdentifier
    }
}

public enum AnkiRecallMetricDefinition: String, Equatable, Sendable {
    case reviewRecallFirstPerDayAll = "review-recall-first-per-card-per-study-day-all-v1"
    case documentedTrueRetentionMatureFirstPerDay = "documented-true-retention-mature-first-per-card-per-study-day-v1"
    case reviewRecallFirstPerDayYoung = "review-recall-first-per-card-per-study-day-young-v1"
    case reviewRecallFirstPerDayUnclassifiedMaturity = "review-recall-first-per-card-per-study-day-unclassified-maturity-v1"
    case anki2611RetentionGraphAll = "anki-26.11-retention-graph-all-compatibility-v1"
    case anki2611RetentionGraphMature = "anki-26.11-retention-graph-mature-compatibility-v1"
    case anki2611RetentionGraphYoung = "anki-26.11-retention-graph-young-compatibility-v1"
    case anki2611RetentionGraphUnclassifiedMaturity = "anki-26.11-retention-graph-unclassified-maturity-compatibility-v1"
}

public enum AnkiElapsedTimeDefinition: String, Equatable, Sendable {
    case recordedElapsedMsInIncludedEvents = "sum-and-median-recorded-elapsed-ms-in-included-events-v1"
}

public struct AnkiElapsedTimeSummary: Equatable, Sendable {
    public let definition: AnkiElapsedTimeDefinition
    public let eventsWithUsableTime: Int
    public let eventsWithoutUsableTime: Int
    // Nil only when the sum overflowed Int64. An empty set has total 0 and median nil.
    public let totalMilliseconds: Int64?
    public let totalOverflowed: Bool
    public let medianMilliseconds: Double?
}

// Numerator, denominator, unique-card count, window, and definition stay together.
// passRate uses existing Counts.rate semantics. No Wilson interval is exposed:
// repeated reviews within cards are dependent and make binomial intervals uncalibrated.
public struct AnkiRecallMetric: Equatable, Sendable {
    public let definition: AnkiRecallMetricDefinition
    public let window: AnkiRecallWindow
    public let numerator: Int
    public let denominator: Int
    public let uniqueCardCount: Int
    public let elapsedTime: AnkiElapsedTimeSummary

    public var passRate: Double? {
        Counts(numerator, denominator)?.rate
    }
}

public struct AnkiFirstPerDayRecallReport: Equatable, Sendable {
    public let all: AnkiRecallMetric
    public let mature: AnkiRecallMetric
    public let young: AnkiRecallMetric
    public let maturityUnclassified: AnkiRecallMetric
}

public struct Anki2611RetentionGraphReport: Equatable, Sendable {
    public let all: AnkiRecallMetric
    public let mature: AnkiRecallMetric
    public let young: AnkiRecallMetric
    public let maturityUnclassified: AnkiRecallMetric
}

// Accepted records grouped by their upstream review kind after identity, window, and
// card-scope checks. Missing rating/interval/time fields do not silently become zero.
public struct AnkiEventCategoryCounts: Equatable, Sendable {
    public let learning: Int
    public let review: Int
    public let relearning: Int
    public let filtered: Int
    public let manual: Int
    public let rescheduled: Int
    public let missingKind: Int

    public var total: Int {
        learning + review + relearning + filtered + manual + rescheduled + missingKind
    }
}

public struct AnkiLapseSummary: Equatable, Sendable {
    public let definition: String
    public let window: AnkiRecallWindow
    public let eventCount: Int
    public let uniqueCardCount: Int
    public let matureEventCount: Int
    public let youngEventCount: Int
    public let unclassifiedMaturityEventCount: Int
}

public struct AnkiRecallDiagnostics: Equatable, Sendable {
    public let inputRecordCount: Int
    public let invalidIdentityRecords: Int
    public let exactDuplicateRecordsSuppressed: Int
    public let conflictingReviewIDs: Int
    public let recordsInConflictingIDs: Int
    public let missingOrInvalidTimestampRecords: Int
    public let outOfWindowRecords: Int
    public let unattributedCardRecords: Int
    public let cardScopeApplied: Bool
    public let missingRatingRecords: Int
    public let missingIntervalRecords: Int
    public let missingPreviousIntervalRecords: Int
    public let negativeIntervalRecords: Int
    public let missingElapsedTimeRecords: Int
    public let negativeElapsedTimeRecords: Int
    public let firstPerCardPerDaySuppressedEvents: Int
}

public enum AnkiRecallUncertainty: Equatable, Sendable {
    public static let repeatedCardDependenceReason =
        "Repeated reviews of the same card are dependent; binomial Wilson intervals are not calibrated for this cohort."
    case notEstimated(reason: String)
}

public struct AnkiObservedRecallReport: Equatable, Sendable {
    public let algorithmVersion: String
    public let window: AnkiRecallWindow
    public let dayBoundary: AnkiDayBoundary
    public let firstPerCardPerDay: AnkiFirstPerDayRecallReport
    public let anki2611RetentionGraph: Anki2611RetentionGraphReport
    public let categories: AnkiEventCategoryCounts
    public let lapses: AnkiLapseSummary
    public let diagnostics: AnkiRecallDiagnostics
    public let uncertainty: AnkiRecallUncertainty
}

public let ankiObservedRecallAlgorithmVersion = "anki-observed-recall-v1"

// Pure deterministic aggregation. Input order does not affect the result.
// Processing order:
// 1. Reject non-positive review/card IDs.
// 2. Deduplicate exact review-ID repeats; exclude every record sharing a conflicting ID.
// 3. Reject missing/negative timestamps, then apply the half-open time window.
// 4. If currentCardIDs is supplied, exclude records for cards outside that set
//    (deleted or unattributed card history) and count them separately.
// 5. Classify accepted records by kind, compute first-per-card-per-study-day recall
//    (earliest answeredAt, then lowest review ID), lapses, elapsed time, and a separate
//    Anki 26.11 retention-graph compatibility view.
public func aggregateAnkiObservedRecall(
    records: [AnkiReviewRecord],
    window: AnkiRecallWindow,
    dayBoundary: AnkiDayBoundary,
    currentCardIDs: Set<Int64>? = nil
) -> AnkiObservedRecallReport {
    let timeZone = TimeZone(identifier: dayBoundary.timeZoneIdentifier) ?? TimeZone(secondsFromGMT: 0)!

    var invalidIdentityRecords = 0
    var groups: [Int64: (record: AnkiReviewRecord, count: Int, conflicted: Bool)] = [:]

    for record in records {
        guard record.id > 0, record.cardID > 0 else {
            invalidIdentityRecords += 1
            continue
        }
        if var existing = groups[record.id] {
            existing.count += 1
            if existing.record != record {
                existing.conflicted = true
            }
            groups[record.id] = existing
        } else {
            groups[record.id] = (record, 1, false)
        }
    }

    var exactDuplicateRecordsSuppressed = 0
    var conflictingReviewIDs = 0
    var recordsInConflictingIDs = 0
    var uniqueRecords: [AnkiReviewRecord] = []
    uniqueRecords.reserveCapacity(groups.count)
    for group in groups.values {
        if group.conflicted {
            conflictingReviewIDs += 1
            recordsInConflictingIDs += group.count
        } else {
            exactDuplicateRecordsSuppressed += group.count - 1
            uniqueRecords.append(group.record)
        }
    }

    var missingOrInvalidTimestampRecords = 0
    var outOfWindowRecords = 0
    var unattributedCardRecords = 0
    var accepted: [AcceptedEvent] = []
    accepted.reserveCapacity(uniqueRecords.count)

    for record in uniqueRecords {
        guard let timestamp = record.answeredAtMilliseconds, timestamp >= 0 else {
            missingOrInvalidTimestampRecords += 1
            continue
        }
        guard timestamp >= window.startMilliseconds, timestamp < window.endMilliseconds else {
            outOfWindowRecords += 1
            continue
        }
        if let currentCardIDs, !currentCardIDs.contains(record.cardID) {
            unattributedCardRecords += 1
            continue
        }
        accepted.append(AcceptedEvent(record: record, timestamp: timestamp))
    }

    // Deterministic chronological order: answeredAt first, then unique review ID.
    accepted.sort {
        if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
        return $0.record.id < $1.record.id
    }

    var learningCount = 0
    var reviewCount = 0
    var relearningCount = 0
    var filteredCount = 0
    var manualCount = 0
    var rescheduledCount = 0
    var missingKindCount = 0
    var missingRatingRecords = 0
    var missingIntervalRecords = 0
    var missingPreviousIntervalRecords = 0
    var negativeIntervalRecords = 0
    var missingElapsedTimeRecords = 0
    var negativeElapsedTimeRecords = 0

    for event in accepted {
        let record = event.record
        switch record.kind {
        case .learning: learningCount += 1
        case .review: reviewCount += 1
        case .relearning: relearningCount += 1
        case .filtered: filteredCount += 1
        case .manual: manualCount += 1
        case .rescheduled: rescheduledCount += 1
        case nil: missingKindCount += 1
        }
        if record.kind != .manual, record.kind != .rescheduled, record.rating == nil {
            missingRatingRecords += 1
        }
        if record.interval == nil { missingIntervalRecords += 1 }
        if record.previousInterval == nil { missingPreviousIntervalRecords += 1 }
        if (record.interval?.value ?? 0) < 0 || (record.previousInterval?.value ?? 0) < 0 {
            negativeIntervalRecords += 1
        }
        if let elapsed = record.elapsedMilliseconds {
            if elapsed < 0 { negativeElapsedTimeRecords += 1 }
        } else {
            missingElapsedTimeRecords += 1
        }
    }

    // First eligible review (kind == review with a rating) per card and local study day.
    var firstPerDaySuppressed = 0
    var seenCardDays = Set<CardDayKey>()
    var firstPerDayEvents: [AcceptedEvent] = []
    firstPerDayEvents.reserveCapacity(min(accepted.count, 1000))

    for event in accepted {
        let record = event.record
        guard record.kind == .review, record.rating != nil else { continue }
        let day = studyDayIndex(
            milliseconds: event.timestamp,
            rolloverHour: dayBoundary.rolloverHour,
            timeZone: timeZone
        )
        if seenCardDays.insert(CardDayKey(cardID: record.cardID, dayIndex: day)).inserted {
            firstPerDayEvents.append(event)
        } else {
            firstPerDaySuppressed += 1
        }
    }

    var firstAll: [AcceptedEvent] = []
    var firstMature: [AcceptedEvent] = []
    var firstYoung: [AcceptedEvent] = []
    var firstUnclassified: [AcceptedEvent] = []
    firstAll.reserveCapacity(firstPerDayEvents.count)
    for event in firstPerDayEvents {
        firstAll.append(event)
        switch semanticMaturity(event.record.previousInterval) {
        case .mature: firstMature.append(event)
        case .young: firstYoung.append(event)
        case .unclassified: firstUnclassified.append(event)
        }
    }

    let firstReport = AnkiFirstPerDayRecallReport(
        all: makeMetric(
            definition: .reviewRecallFirstPerDayAll,
            window: window,
            events: firstAll
        ),
        mature: makeMetric(
            definition: .documentedTrueRetentionMatureFirstPerDay,
            window: window,
            events: firstMature
        ),
        young: makeMetric(
            definition: .reviewRecallFirstPerDayYoung,
            window: window,
            events: firstYoung
        ),
        maturityUnclassified: makeMetric(
            definition: .reviewRecallFirstPerDayUnclassifiedMaturity,
            window: window,
            events: firstUnclassified
        )
    )

    // Anki 26.11 retention-graph compatibility view (documented approximation):
    // rated, non-manual/rescheduled/filtered events where kind == review or the
    // pre-review interval is at least one day. All filtered/cram events are kept in
    // the separate filtered category because the v1 factor encoding is "unknown".
    // No per-card/day deduplication, matching the checked 26.11 implementation.
    // Maturity mirrors the raw signed lastIvl comparison: days >= 21 are mature;
    // seconds-encoded pre-intervals are treated as young.
    var compatibilityAll: [AcceptedEvent] = []
    var compatibilityMature: [AcceptedEvent] = []
    var compatibilityYoung: [AcceptedEvent] = []
    var compatibilityUnclassified: [AcceptedEvent] = []
    for event in accepted {
        let record = event.record
        guard let kind = record.kind, record.rating != nil else { continue }
        let eligible: Bool
        switch kind {
        case .manual, .rescheduled, .filtered:
            eligible = false
        case .review:
            eligible = true
        case .learning, .relearning:
            if let previous = record.previousInterval, previous.isValid {
                eligible = previous.isAtLeast(days: 1)
            } else {
                eligible = false
            }
        }
        guard eligible else { continue }
        compatibilityAll.append(event)
        switch compatibilityMaturity(record.previousInterval) {
        case .mature: compatibilityMature.append(event)
        case .young: compatibilityYoung.append(event)
        case .unclassified: compatibilityUnclassified.append(event)
        }
    }

    let compatibilityReport = Anki2611RetentionGraphReport(
        all: makeMetric(
            definition: .anki2611RetentionGraphAll,
            window: window,
            events: compatibilityAll
        ),
        mature: makeMetric(
            definition: .anki2611RetentionGraphMature,
            window: window,
            events: compatibilityMature
        ),
        young: makeMetric(
            definition: .anki2611RetentionGraphYoung,
            window: window,
            events: compatibilityYoung
        ),
        maturityUnclassified: makeMetric(
            definition: .anki2611RetentionGraphUnclassifiedMaturity,
            window: window,
            events: compatibilityUnclassified
        )
    )

    // Lapses: every accepted review-kind Again event, including same-day events that
    // the first-per-card-per-day recall cohort suppresses. Learning Again is not a lapse.
    var lapseEvents: [AcceptedEvent] = []
    for event in accepted where event.record.kind == .review && event.record.rating == .again {
        lapseEvents.append(event)
    }
    var lapseMature = 0
    var lapseYoung = 0
    var lapseUnclassified = 0
    for event in lapseEvents {
        switch semanticMaturity(event.record.previousInterval) {
        case .mature: lapseMature += 1
        case .young: lapseYoung += 1
        case .unclassified: lapseUnclassified += 1
        }
    }
    let lapseSummary = AnkiLapseSummary(
        definition: "review-card-again-events-all-accepted-v1",
        window: window,
        eventCount: lapseEvents.count,
        uniqueCardCount: Set(lapseEvents.map { $0.record.cardID }).count,
        matureEventCount: lapseMature,
        youngEventCount: lapseYoung,
        unclassifiedMaturityEventCount: lapseUnclassified
    )

    let categories = AnkiEventCategoryCounts(
        learning: learningCount,
        review: reviewCount,
        relearning: relearningCount,
        filtered: filteredCount,
        manual: manualCount,
        rescheduled: rescheduledCount,
        missingKind: missingKindCount
    )

    let diagnostics = AnkiRecallDiagnostics(
        inputRecordCount: records.count,
        invalidIdentityRecords: invalidIdentityRecords,
        exactDuplicateRecordsSuppressed: exactDuplicateRecordsSuppressed,
        conflictingReviewIDs: conflictingReviewIDs,
        recordsInConflictingIDs: recordsInConflictingIDs,
        missingOrInvalidTimestampRecords: missingOrInvalidTimestampRecords,
        outOfWindowRecords: outOfWindowRecords,
        unattributedCardRecords: unattributedCardRecords,
        cardScopeApplied: currentCardIDs != nil,
        missingRatingRecords: missingRatingRecords,
        missingIntervalRecords: missingIntervalRecords,
        missingPreviousIntervalRecords: missingPreviousIntervalRecords,
        negativeIntervalRecords: negativeIntervalRecords,
        missingElapsedTimeRecords: missingElapsedTimeRecords,
        negativeElapsedTimeRecords: negativeElapsedTimeRecords,
        firstPerCardPerDaySuppressedEvents: firstPerDaySuppressed
    )

    return AnkiObservedRecallReport(
        algorithmVersion: ankiObservedRecallAlgorithmVersion,
        window: window,
        dayBoundary: dayBoundary,
        firstPerCardPerDay: firstReport,
        anki2611RetentionGraph: compatibilityReport,
        categories: categories,
        lapses: lapseSummary,
        diagnostics: diagnostics,
        uncertainty: .notEstimated(reason: AnkiRecallUncertainty.repeatedCardDependenceReason)
    )
}

private struct CardDayKey: Hashable {
    let cardID: Int64
    let dayIndex: Int64
}

private enum MaturityClass {
    case mature, young, unclassified
}

private func semanticMaturity(_ interval: AnkiReviewInterval?) -> MaturityClass {
    guard let interval, interval.isValid else { return .unclassified }
    return interval.isAtLeast(days: 21) ? .mature : .young
}

// Reproduces the raw signed lastIvl comparison in Anki 26.11 retention.rs as
// exposed through AnkiConnect v1's normalized intervals: positive legacy values
// are days; negative legacy values become seconds. Raw negative values compare
// below 21, so seconds-encoded pre-intervals are young.
private func compatibilityMaturity(_ interval: AnkiReviewInterval?) -> MaturityClass {
    guard let interval, interval.isValid else { return .unclassified }
    switch interval.unit {
    case .days:
        return interval.value >= 21 ? .mature : .young
    case .seconds:
        return .young
    }
}

private struct AcceptedEvent {
    let record: AnkiReviewRecord
    let timestamp: Int64
}

// Only compiled helpers below are file-private to keep the public surface small.
private func makeMetric(
    definition: AnkiRecallMetricDefinition,
    window: AnkiRecallWindow,
    events: [AcceptedEvent]
) -> AnkiRecallMetric {
    var passes = 0
    var cards = Set<Int64>()
    var elapsedValues: [Int64] = []
    elapsedValues.reserveCapacity(events.count)
    var eventsWithoutUsableTime = 0
    for event in events {
        if event.record.rating?.isPass == true { passes += 1 }
        cards.insert(event.record.cardID)
        if let elapsed = event.record.elapsedMilliseconds, elapsed >= 0 {
            elapsedValues.append(elapsed)
        } else {
            eventsWithoutUsableTime += 1
        }
    }
    var total: Int64 = 0
    var overflowed = false
    for value in elapsedValues {
        let (sum, overflow) = total.addingReportingOverflow(value)
        if overflow {
            overflowed = true
        } else if !overflowed {
            total = sum
        }
    }
    var median: Double?
    if !elapsedValues.isEmpty {
        let sorted = elapsedValues.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 1 {
            median = Double(sorted[middle])
        } else {
            median = (Double(sorted[middle - 1]) + Double(sorted[middle])) / 2
        }
    }
    let elapsed = AnkiElapsedTimeSummary(
        definition: .recordedElapsedMsInIncludedEvents,
        eventsWithUsableTime: elapsedValues.count,
        eventsWithoutUsableTime: eventsWithoutUsableTime,
        totalMilliseconds: overflowed ? nil : total,
        totalOverflowed: overflowed,
        medianMilliseconds: median
    )
    return AnkiRecallMetric(
        definition: definition,
        window: window,
        numerator: passes,
        denominator: events.count,
        uniqueCardCount: cards.count,
        elapsedTime: elapsed
    )
}

private func studyDayIndex(
    milliseconds: Int64,
    rolloverHour: Int,
    timeZone: TimeZone
) -> Int64 {
    let seconds = milliseconds / 1000
    let offset = Int64(timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(milliseconds) / 1000)))
    let localSeconds = seconds + offset
    let daySeconds: Int64 = 86_400
    var day = floorDiv(localSeconds, daySeconds)
    let secondOfDay = localSeconds - day * daySeconds
    let localHour = secondOfDay / 3600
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

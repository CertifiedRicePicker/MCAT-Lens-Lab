import Foundation
import Testing

@testable import LensCore

private let utcMidnight = AnkiDayBoundary(rolloverHour: 0, timeZoneIdentifier: "UTC")!
private let tenDayWindow = AnkiRecallWindow(startMilliseconds: 0, endMilliseconds: 10 * 86_400_000)!

private func intervalDays(_ value: Int64) -> AnkiReviewInterval {
  AnkiReviewInterval(value: value, unit: .days)
}

private func intervalSeconds(_ value: Int64) -> AnkiReviewInterval {
  AnkiReviewInterval(value: value, unit: .seconds)
}

// Timestamp helper for the arithmetic fixture: local UTC day and hour.
private func at(day: Int, hour: Int, minute: Int = 0) -> Int64 {
  (Int64(day) * 86_400 + Int64(hour) * 3_600 + Int64(minute) * 60) * 1000
}

private func record(
  id: Int64,
  card: Int64,
  at milliseconds: Int64?,
  rating: AnkiReviewRating? = nil,
  interval: AnkiReviewInterval? = nil,
  previous: AnkiReviewInterval? = nil,
  factor: Int64? = 2500,
  elapsed: Int64? = nil,
  kind: AnkiReviewKind? = nil,
  sync: Int64? = 0
) -> AnkiReviewRecord {
  AnkiReviewRecord(
    id: id, cardID: card, answeredAtMilliseconds: milliseconds, rating: rating,
    interval: interval, previousInterval: previous, factorValue: factor,
    elapsedMilliseconds: elapsed, kind: kind, syncSequence: sync)
}

// Hand-calculated fixture with 21 review records across seven cards.
// Expected values are listed in the test that consumes it.
private func handCalculatedFixture() -> [AnkiReviewRecord] {
  [
    // Card 10: two reviews on day 0 (second suppressed), review on days 1 and 2,
    // plus learning, relearning, filtered, manual and rescheduled events.
    record(id: 1, card: 10, at: at(day: 0, hour: 10), rating: .good, interval: intervalDays(40), previous: intervalDays(30), elapsed: 4000, kind: .review),
    record(id: 2, card: 10, at: at(day: 0, hour: 11), rating: .again, interval: intervalDays(1), previous: intervalDays(30), elapsed: 6000, kind: .review),
    record(id: 3, card: 10, at: at(day: 1, hour: 9), rating: .again, interval: intervalDays(1), previous: intervalDays(25), elapsed: 3000, kind: .review),
    record(id: 4, card: 10, at: at(day: 2, hour: 9), rating: .easy, interval: intervalDays(10), previous: intervalDays(20), elapsed: 2000, kind: .review),
    record(id: 5, card: 10, at: at(day: 2, hour: 10), rating: .good, interval: intervalDays(1), previous: intervalDays(1), elapsed: 1000, kind: .learning),
    record(id: 6, card: 10, at: at(day: 3, hour: 9), rating: .again, interval: intervalDays(1), previous: intervalDays(2), elapsed: nil, kind: .relearning),
    record(id: 7, card: 10, at: at(day: 4, hour: 9), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 5000, kind: .filtered),
    record(id: 8, card: 10, at: at(day: 4, hour: 10), rating: nil, interval: intervalDays(0), previous: nil, elapsed: 7000, kind: .manual),
    record(id: 9, card: 10, at: at(day: 4, hour: 11), rating: .good, interval: nil, previous: nil, elapsed: nil, kind: .rescheduled),
    // Card 20: missing prior interval and second-encoded prior intervals.
    record(id: 10, card: 20, at: at(day: 0, hour: 12), rating: .good, interval: intervalDays(4), previous: nil, elapsed: 8000, kind: .review),
    record(id: 11, card: 20, at: at(day: 1, hour: 9), rating: .hard, interval: intervalDays(2), previous: intervalSeconds(86_400), elapsed: 9000, kind: .review),
    record(id: 12, card: 20, at: at(day: 4, hour: 9), rating: .good, interval: intervalDays(2), previous: intervalDays(0), elapsed: 10_000, kind: .review),
    // Card 30: exact 21-day mature boundary and just-below-21-day seconds boundary.
    record(id: 13, card: 30, at: at(day: 0, hour: 12), rating: .good, interval: intervalDays(40), previous: intervalDays(21), elapsed: 11_000, kind: .review),
    record(id: 14, card: 30, at: at(day: 5, hour: 9), rating: .good, interval: intervalDays(22), previous: intervalSeconds(1_814_399), elapsed: 12_000, kind: .review),
    // Card 40: seconds-encoded prior interval equal to exactly 21 days.
    record(id: 15, card: 40, at: at(day: 0, hour: 12), rating: .good, interval: intervalDays(40), previous: intervalSeconds(1_814_400), elapsed: 13_000, kind: .review),
    // Card 50: learning event with a long prior interval, eligible only in compatibility view.
    record(id: 16, card: 50, at: at(day: 0, hour: 12), rating: .good, interval: intervalDays(10), previous: intervalDays(30), elapsed: 14_000, kind: .learning),
    // Card 60: relearning just below one day and filtered with a long prior interval.
    record(id: 17, card: 60, at: at(day: 0, hour: 12), rating: .good, interval: intervalDays(1), previous: intervalSeconds(86_399), elapsed: 15_000, kind: .relearning),
    record(id: 18, card: 60, at: at(day: 0, hour: 13), rating: .good, interval: intervalDays(1), previous: intervalDays(30), elapsed: 16_000, kind: .filtered),
    // Card 70: same-day again then good; the again stays a lapse but is the first review.
    record(id: 19, card: 70, at: at(day: 0, hour: 8), rating: .again, interval: intervalDays(1), previous: intervalDays(30), elapsed: 17_000, kind: .review),
    record(id: 20, card: 70, at: at(day: 0, hour: 9), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 18_000, kind: .review),
    record(id: 21, card: 70, at: at(day: 1, hour: 9), rating: .good, interval: intervalDays(5), previous: intervalDays(1), elapsed: 19_000, kind: .review),
  ]
}

private func checkMetric(
  _ metric: AnkiRecallMetric,
  definition: AnkiRecallMetricDefinition,
  window: AnkiRecallWindow = tenDayWindow,
  numerator: Int,
  denominator: Int,
  cards: Int,
  sourceLocation: SourceLocation = #_sourceLocation
) {
  #expect(metric.definition == definition, sourceLocation: sourceLocation)
  #expect(metric.numerator == numerator, sourceLocation: sourceLocation)
  #expect(metric.denominator == denominator, sourceLocation: sourceLocation)
  #expect(metric.uniqueCardCount == cards, sourceLocation: sourceLocation)
  #expect(metric.window == window, sourceLocation: sourceLocation)
  let expectedRate: Double? = denominator == 0 ? nil : Double(numerator) / Double(denominator)
  if let expectedRate {
    #expect(metric.passRate != nil, sourceLocation: sourceLocation)
    #expect(abs((metric.passRate ?? -1) - expectedRate) <= 1e-12, sourceLocation: sourceLocation)
  } else {
    #expect(metric.passRate == nil, sourceLocation: sourceLocation)
  }
}

struct AnkiObservedRecallTests {
  @Test func testEmptyInputHasNilRatesAndNoIntervals() {
    let report = aggregateAnkiObservedRecall(
      records: [], window: tenDayWindow, dayBoundary: utcMidnight)
    #expect(report.algorithmVersion == "anki-observed-recall-v1")
    for metric in [
      report.firstPerCardPerDay.all, report.firstPerCardPerDay.mature,
      report.firstPerCardPerDay.young, report.firstPerCardPerDay.maturityUnclassified,
      report.anki2611RetentionGraph.all, report.anki2611RetentionGraph.mature,
      report.anki2611RetentionGraph.young, report.anki2611RetentionGraph.maturityUnclassified,
    ] {
      #expect(metric.numerator == 0)
      #expect(metric.denominator == 0)
      #expect(metric.uniqueCardCount == 0)
      #expect(metric.passRate == nil)
      #expect(metric.elapsedTime.eventsWithUsableTime == 0)
      #expect(metric.elapsedTime.eventsWithoutUsableTime == 0)
      #expect(metric.elapsedTime.totalMilliseconds == 0)
      #expect(metric.elapsedTime.totalOverflowed == false)
      #expect(metric.elapsedTime.medianMilliseconds == nil)
    }
    #expect(report.categories.total == 0)
    #expect(report.lapses.eventCount == 0)
    #expect(report.lapses.uniqueCardCount == 0)
    #expect(report.diagnostics.inputRecordCount == 0)
    #expect(report.diagnostics.cardScopeApplied == false)
    #expect(
      report.uncertainty
        == .notEstimated(reason: AnkiRecallUncertainty.repeatedCardDependenceReason))
  }

  @Test func testHandCalculatedFirstPerDayAndCompatibilityViews() {
    let records = handCalculatedFixture()
    let report = aggregateAnkiObservedRecall(
      records: records, window: tenDayWindow, dayBoundary: utcMidnight)
    let first = report.firstPerCardPerDay
    let compat = report.anki2611RetentionGraph

    // First eligible review-kind rated record per card and study day:
    // 11 events, 9 passes, 5 unique cards; 2 same-day reviews suppressed.
    checkMetric(first.all, definition: .reviewRecallFirstPerDayAll, numerator: 9, denominator: 11, cards: 5)
    // Mature (prior interval >= 21 days semantically): ids 1, 3, 13, 15, 19.
    checkMetric(first.mature, definition: .documentedTrueRetentionMatureFirstPerDay, numerator: 3, denominator: 5, cards: 4)
    // Young: ids 4, 11, 12, 14, 21.
    checkMetric(first.young, definition: .reviewRecallFirstPerDayYoung, numerator: 5, denominator: 5, cards: 4)
    // Unclassified: id 10 has a missing prior interval.
    checkMetric(first.maturityUnclassified, definition: .reviewRecallFirstPerDayUnclassifiedMaturity, numerator: 1, denominator: 1, cards: 1)

    // Elapsed time for first-per-day events: 108000 ms total, median 10000 ms.
    #expect(first.all.elapsedTime.definition == .recordedElapsedMsInIncludedEvents)
    #expect(first.all.elapsedTime.eventsWithUsableTime == 11)
    #expect(first.all.elapsedTime.eventsWithoutUsableTime == 0)
    #expect(first.all.elapsedTime.totalMilliseconds == 108_000)
    #expect(first.all.elapsedTime.medianMilliseconds == 10_000)
    #expect(first.mature.elapsedTime.totalMilliseconds == 48_000)
    #expect(first.mature.elapsedTime.medianMilliseconds == 11_000)
    #expect(first.young.elapsedTime.totalMilliseconds == 52_000)
    #expect(first.young.elapsedTime.medianMilliseconds == 10_000)
    #expect(first.maturityUnclassified.elapsedTime.totalMilliseconds == 8000)
    #expect(first.maturityUnclassified.elapsedTime.medianMilliseconds == 8000)

    // Anki 26.11 compatibility approximation: no per-day dedup; learning with
    // prior interval >= 1 day included; filtered/manual/rescheduled excluded;
    // seconds-encoded prior intervals are young even at 21 days.
    checkMetric(compat.all, definition: .anki2611RetentionGraphAll, numerator: 12, denominator: 16, cards: 6)
    // Mature: ids 1, 2, 3, 13, 16, 19, 20 (7 events, 4 passes).
    checkMetric(compat.mature, definition: .anki2611RetentionGraphMature, numerator: 4, denominator: 7, cards: 4)
    // Young: ids 4, 5, 6, 11, 12, 14, 15, 21 (8 events, 7 passes).
    checkMetric(compat.young, definition: .anki2611RetentionGraphYoung, numerator: 7, denominator: 8, cards: 5)
    // Unclassified: id 10 (missing prior interval).
    checkMetric(compat.maturityUnclassified, definition: .anki2611RetentionGraphUnclassifiedMaturity, numerator: 1, denominator: 1, cards: 1)
    #expect(compat.all.elapsedTime.eventsWithUsableTime == 15)
    #expect(compat.all.elapsedTime.eventsWithoutUsableTime == 1)
    #expect(compat.all.elapsedTime.totalMilliseconds == 147_000)
    #expect(compat.all.elapsedTime.medianMilliseconds == 10_000)
    #expect(compat.mature.elapsedTime.totalMilliseconds == 73_000)
    #expect(compat.mature.elapsedTime.medianMilliseconds == 11_000)
    #expect(compat.young.elapsedTime.eventsWithUsableTime == 7)
    #expect(compat.young.elapsedTime.eventsWithoutUsableTime == 1)
    #expect(compat.young.elapsedTime.totalMilliseconds == 66_000)
    #expect(compat.young.elapsedTime.medianMilliseconds == 10_000)

    // Categories of all accepted records.
    #expect(report.categories.learning == 2)
    #expect(report.categories.review == 13)
    #expect(report.categories.relearning == 2)
    #expect(report.categories.filtered == 2)
    #expect(report.categories.manual == 1)
    #expect(report.categories.rescheduled == 1)
    #expect(report.categories.missingKind == 0)
    #expect(report.categories.total == 21)

    // Lapses: review-kind Again ids 2, 3, 19; id 2 is suppressed from recall but
    // remains a lapse; learning again in the compatibility view is not a lapse.
    #expect(report.lapses.definition == "review-card-again-events-all-accepted-v1")
    #expect(report.lapses.window == tenDayWindow)
    #expect(report.lapses.eventCount == 3)
    #expect(report.lapses.uniqueCardCount == 2)
    #expect(report.lapses.matureEventCount == 3)
    #expect(report.lapses.youngEventCount == 0)
    #expect(report.lapses.unclassifiedMaturityEventCount == 0)

    let d = report.diagnostics
    #expect(d.inputRecordCount == 21)
    #expect(d.invalidIdentityRecords == 0)
    #expect(d.exactDuplicateRecordsSuppressed == 0)
    #expect(d.conflictingReviewIDs == 0)
    #expect(d.recordsInConflictingIDs == 0)
    #expect(d.missingOrInvalidTimestampRecords == 0)
    #expect(d.outOfWindowRecords == 0)
    #expect(d.unattributedCardRecords == 0)
    #expect(d.cardScopeApplied == false)
    #expect(d.missingRatingRecords == 0)
    #expect(d.missingIntervalRecords == 1)  // id 9
    #expect(d.missingPreviousIntervalRecords == 3)  // ids 8, 9, 10
    #expect(d.negativeIntervalRecords == 0)
    #expect(d.missingElapsedTimeRecords == 2)  // ids 6, 9
    #expect(d.negativeElapsedTimeRecords == 0)
    #expect(d.firstPerCardPerDaySuppressedEvents == 2)

    // Invariant: maturity cohorts partition the all cohort in both views.
    #expect(first.all.denominator == first.mature.denominator + first.young.denominator + first.maturityUnclassified.denominator)
    #expect(first.all.numerator == first.mature.numerator + first.young.numerator + first.maturityUnclassified.numerator)
    #expect(compat.all.denominator == compat.mature.denominator + compat.young.denominator + compat.maturityUnclassified.denominator)
    #expect(compat.all.numerator == compat.mature.numerator + compat.young.numerator + compat.maturityUnclassified.numerator)
    #expect(
      report.uncertainty
        == .notEstimated(reason: AnkiRecallUncertainty.repeatedCardDependenceReason))
  }

  @Test func testInputOrderIndependenceAndTimestampTieBreak() {
    let records = handCalculatedFixture()
    let baseline = aggregateAnkiObservedRecall(
      records: records, window: tenDayWindow, dayBoundary: utcMidnight)
    #expect(
      aggregateAnkiObservedRecall(
        records: Array(records.reversed()), window: tenDayWindow, dayBoundary: utcMidnight) == baseline)
    let rotated = Array(records[7...] + records[..<7])
    #expect(
      aggregateAnkiObservedRecall(
        records: rotated, window: tenDayWindow, dayBoundary: utcMidnight) == baseline)

    // Same card and timestamp: lower review ID wins the first-per-day slot,
    // regardless of input order. The suppressed Again stays a lapse.
    let again = record(id: 9, card: 1, at: at(day: 0, hour: 8), rating: .again, interval: intervalDays(1), previous: intervalDays(30), elapsed: 100, kind: .review)
    let good = record(id: 4, card: 1, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 200, kind: .review)
    for input in [[again, good], [good, again]] {
      let report = aggregateAnkiObservedRecall(
        records: input, window: tenDayWindow, dayBoundary: utcMidnight)
      #expect(report.firstPerCardPerDay.all.denominator == 1)
      #expect(report.firstPerCardPerDay.all.numerator == 1)  // id 4 (good) is first
      #expect(report.firstPerCardPerDay.all.elapsedTime.totalMilliseconds == 200)
      #expect(report.diagnostics.firstPerCardPerDaySuppressedEvents == 1)
      #expect(report.lapses.eventCount == 1)  // id 9 remains a review lapse
      #expect(report.lapses.uniqueCardCount == 1)
    }
  }

  @Test func testDuplicateSuppressionAndConflictingIdentityExclusion() {
    let a = record(id: 1, card: 10, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review)
    let b1 = record(id: 4, card: 30, at: at(day: 0, hour: 9), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 200, kind: .review)
    let conflict2Good = record(id: 2, card: 10, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review)
    let conflict2Again = record(id: 2, card: 10, at: at(day: 0, hour: 8), rating: .again, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review)
    // Conflict that differs only in an opaque optional field, with one exact repeat.
    let conflict3A = record(id: 3, card: 20, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), factor: 2500, elapsed: 100, kind: .review)
    let conflict3B = record(id: 3, card: 20, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), factor: 2501, elapsed: 100, kind: .review)
    // Conflicts that differ only in card ID or answer timestamp.
    let conflict6A = record(id: 6, card: 20, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review)
    let conflict6B = record(id: 6, card: 21, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review)
    let conflict7A = record(id: 7, card: 22, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review)
    let conflict7B = record(id: 7, card: 22, at: at(day: 0, hour: 9), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review)
    let invalidCard = record(id: 5, card: 0, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review)
    let invalidID = record(id: 0, card: 10, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review)
    let input = [a, a, conflict2Good, conflict2Again, conflict3A, conflict3B, conflict3A, conflict6A, conflict6B, conflict7A, conflict7B, b1, invalidCard, invalidID]
    #expect(input.count == 14)
    let report = aggregateAnkiObservedRecall(
      records: input, window: tenDayWindow, dayBoundary: utcMidnight)
    let d = report.diagnostics
    #expect(d.inputRecordCount == 14)
    #expect(d.invalidIdentityRecords == 2)
    #expect(d.exactDuplicateRecordsSuppressed == 1)
    #expect(d.conflictingReviewIDs == 4)
    #expect(d.recordsInConflictingIDs == 9)
    #expect(report.categories.review == 2)
    #expect(report.categories.total == 2)
    #expect(report.firstPerCardPerDay.all.numerator == 2)
    #expect(report.firstPerCardPerDay.all.denominator == 2)
    #expect(report.firstPerCardPerDay.all.uniqueCardCount == 2)
    #expect(report.firstPerCardPerDay.all.elapsedTime.totalMilliseconds == 300)
    #expect(report.lapses.eventCount == 0)
    // Accounting invariant: every input record is either accepted or diagnosed once.
    #expect(
      d.inputRecordCount
        == report.categories.total + d.invalidIdentityRecords + d.exactDuplicateRecordsSuppressed
        + d.recordsInConflictingIDs + d.missingOrInvalidTimestampRecords + d.outOfWindowRecords
        + d.unattributedCardRecords)
  }

  @Test func testMalformedFieldsMissingInformationAndHalfOpenWindow() {
    let window = AnkiRecallWindow(startMilliseconds: 1000, endMilliseconds: 2000)!
    let input: [AnkiReviewRecord] = [
      // Start is inclusive; 1999 is inside; 999 and 2000 (end) are outside.
      record(id: 1, card: 1, at: 1000, rating: .good, interval: intervalDays(1), previous: intervalDays(21), elapsed: 100, kind: .review),
      record(id: 2, card: 2, at: 1999, rating: .good, interval: intervalDays(1), previous: intervalDays(21), elapsed: 200, kind: .review),
      record(id: 3, card: 3, at: 2000, rating: .good, interval: intervalDays(1), previous: intervalDays(21), elapsed: 100, kind: .review),
      record(id: 4, card: 4, at: 999, rating: .good, interval: intervalDays(1), previous: intervalDays(21), elapsed: 100, kind: .review),
      record(id: 5, card: 5, at: -5, rating: .good, interval: intervalDays(1), previous: intervalDays(21), elapsed: 100, kind: .review),
      record(id: 6, card: 6, at: nil, rating: .good, interval: intervalDays(1), previous: intervalDays(21), elapsed: 100, kind: .review),
      record(id: 7, card: 7, at: 1500, rating: nil, interval: intervalDays(1), previous: intervalDays(21), elapsed: 50, kind: .review),
      record(id: 8, card: 8, at: 1501, rating: nil, interval: intervalDays(1), previous: intervalDays(0), elapsed: 50, kind: .learning),
      record(id: 9, card: 9, at: 1502, rating: .good, interval: intervalDays(1), previous: nil, elapsed: -10, kind: nil),
      record(id: 10, card: 10, at: 1503, rating: .good, interval: intervalDays(1), previous: intervalDays(-5), elapsed: nil, kind: .review),
      record(id: 11, card: 11, at: 1504, rating: .good, interval: nil, previous: nil, elapsed: 300, kind: .review),
    ]
    let report = aggregateAnkiObservedRecall(
      records: input, window: window, dayBoundary: utcMidnight)
    let d = report.diagnostics
    #expect(d.inputRecordCount == 11)
    #expect(d.missingOrInvalidTimestampRecords == 2)  // ids 5, 6
    #expect(d.outOfWindowRecords == 2)  // ids 3, 4
    #expect(d.invalidIdentityRecords == 0)
    #expect(d.missingRatingRecords == 2)  // ids 7, 8
    #expect(d.missingIntervalRecords == 1)  // id 11
    #expect(d.missingPreviousIntervalRecords == 2)  // ids 9, 11
    #expect(d.negativeIntervalRecords == 1)  // id 10
    #expect(d.missingElapsedTimeRecords == 1)  // id 10
    #expect(d.negativeElapsedTimeRecords == 1)  // id 9
    #expect(d.firstPerCardPerDaySuppressedEvents == 0)

    #expect(report.categories.review == 5)  // ids 1, 2, 7, 10, 11
    #expect(report.categories.learning == 1)
    #expect(report.categories.missingKind == 1)
    #expect(report.categories.total == 7)

    // Missing rating excludes id 7 from recall. Negative prior interval (id 10)
    // and missing prior interval (id 11) remain in the all cohort as unclassified.
    let first = report.firstPerCardPerDay
    checkMetric(first.all, definition: .reviewRecallFirstPerDayAll, window: window, numerator: 4, denominator: 4, cards: 4)
    checkMetric(first.mature, definition: .documentedTrueRetentionMatureFirstPerDay, window: window, numerator: 2, denominator: 2, cards: 2)
    checkMetric(first.young, definition: .reviewRecallFirstPerDayYoung, window: window, numerator: 0, denominator: 0, cards: 0)
    checkMetric(first.maturityUnclassified, definition: .reviewRecallFirstPerDayUnclassifiedMaturity, window: window, numerator: 2, denominator: 2, cards: 2)
    // Elapsed time for ids 1, 2, 10 (missing), 11: usable 3, total 600, median 200.
    #expect(first.all.elapsedTime.eventsWithUsableTime == 3)
    #expect(first.all.elapsedTime.eventsWithoutUsableTime == 1)
    #expect(first.all.elapsedTime.totalMilliseconds == 600)
    #expect(first.all.elapsedTime.medianMilliseconds == 200)

    // Compatibility view: review-kind id 10 with an invalid prior interval stays
    // eligible (kind review) and unclassified; id 11 has missing prior interval.
    let compat = report.anki2611RetentionGraph
    #expect(compat.all.numerator == 4)
    #expect(compat.all.denominator == 4)
    #expect(compat.all.window == window)
    #expect(compat.mature.numerator == 2)
    #expect(compat.mature.denominator == 2)
    #expect(compat.maturityUnclassified.denominator == 2)
  }

  @Test func testWindowAppliedBeforeFirstPerDaySelection() {
    let window = AnkiRecallWindow(startMilliseconds: 1000, endMilliseconds: 5000)!
    let input: [AnkiReviewRecord] = [
      // Earlier review on the same card and study day, but outside the window.
      record(id: 1, card: 1, at: 500, rating: .again, interval: intervalDays(1), previous: intervalDays(30), elapsed: 100, kind: .review),
      // First in-window review is the first-per-day event, despite id 1 earlier that day.
      record(id: 2, card: 1, at: 1500, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 200, kind: .review),
      // Later in-window review on the same card and study day is suppressed.
      record(id: 3, card: 1, at: 2500, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 300, kind: .review),
    ]
    let report = aggregateAnkiObservedRecall(
      records: input, window: window, dayBoundary: utcMidnight)
    #expect(report.diagnostics.outOfWindowRecords == 1)
    #expect(report.diagnostics.firstPerCardPerDaySuppressedEvents == 1)
    #expect(report.firstPerCardPerDay.all.denominator == 1)
    #expect(report.firstPerCardPerDay.all.numerator == 1)
    #expect(report.firstPerCardPerDay.all.elapsedTime.totalMilliseconds == 200)
    #expect(report.lapses.eventCount == 0)  // out-of-window Again is not a lapse
  }

  @Test func testRatedManualAndRescheduledExcludedByKind() {
    let input: [AnkiReviewRecord] = [
      record(id: 1, card: 1, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review),
      record(id: 2, card: 2, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 200, kind: .manual),
      record(id: 3, card: 3, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 300, kind: .rescheduled),
    ]
    let report = aggregateAnkiObservedRecall(
      records: input, window: tenDayWindow, dayBoundary: utcMidnight)
    #expect(report.categories.review == 1)
    #expect(report.categories.manual == 1)
    #expect(report.categories.rescheduled == 1)
    #expect(report.firstPerCardPerDay.all.denominator == 1)
    #expect(report.firstPerCardPerDay.all.numerator == 1)
    #expect(report.anki2611RetentionGraph.all.denominator == 1)
    #expect(report.anki2611RetentionGraph.all.numerator == 1)
    #expect(report.diagnostics.missingRatingRecords == 0)
    #expect(report.lapses.eventCount == 0)
  }

  @Test func testNegativeOffsetNonWholeHourZoneAndPreEpochLocalInstant() {
    // Timestamp 0 is 1969-12-31 19:00 in America/New_York (negative local seconds).
    // Rollover 04:00 puts 19:00 and the next local 03:00 in the same study day,
    // while local 04:00 starts a new study day.
    let newYork = AnkiDayBoundary(rolloverHour: 4, timeZoneIdentifier: "America/New_York")!
    let earlyWindow = AnkiRecallWindow(startMilliseconds: 0, endMilliseconds: 86_400_000)!
    let earlyInput: [AnkiReviewRecord] = [
      record(id: 1, card: 1, at: 0, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review),
      record(id: 2, card: 1, at: 8 * 3_600_000, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 200, kind: .review),
      record(id: 3, card: 1, at: 9 * 3_600_000, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 300, kind: .review),
    ]
    let earlyReport = aggregateAnkiObservedRecall(
      records: earlyInput, window: earlyWindow, dayBoundary: newYork)
    #expect(earlyReport.firstPerCardPerDay.all.denominator == 2)
    #expect(earlyReport.firstPerCardPerDay.all.numerator == 2)
    #expect(earlyReport.diagnostics.firstPerCardPerDaySuppressedEvents == 1)
    #expect(earlyReport.firstPerCardPerDay.all.elapsedTime.totalMilliseconds == 400)

    // Asia/Kathmandu is UTC+05:45. 03:45 and 04:00 local on Jan 1 2026 are on
    // different study days; 04:05 is on the same study day as 04:00.
    let kathmandu = AnkiDayBoundary(rolloverHour: 4, timeZoneIdentifier: "Asia/Kathmandu")!
    let lateWindow = AnkiRecallWindow(
      startMilliseconds: 1_767_200_000_000, endMilliseconds: 1_798_761_600_000)!
    let lateInput: [AnkiReviewRecord] = [
      record(id: 1, card: 1, at: 1_767_218_400_000, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review),
      record(id: 2, card: 1, at: 1_767_219_300_000, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 200, kind: .review),
      record(id: 3, card: 1, at: 1_767_219_600_000, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 300, kind: .review),
    ]
    let lateReport = aggregateAnkiObservedRecall(
      records: lateInput, window: lateWindow, dayBoundary: kathmandu)
    #expect(lateReport.firstPerCardPerDay.all.denominator == 2)
    #expect(lateReport.firstPerCardPerDay.all.numerator == 2)
    #expect(lateReport.diagnostics.firstPerCardPerDaySuppressedEvents == 1)
    #expect(lateReport.firstPerCardPerDay.all.elapsedTime.totalMilliseconds == 300)
  }

  @Test func testDSTSpringForwardAndFallBackWithExplicitRollover() {
    let dayMs: Int64 = 86_400_000
    let window = AnkiRecallWindow(
      startMilliseconds: 1_767_225_600_000, endMilliseconds: 1_798_761_600_000)!  // 2026 UTC year
    let newYork = AnkiDayBoundary(rolloverHour: 4, timeZoneIdentifier: "America/New_York")!
    let utc = AnkiDayBoundary(rolloverHour: 4, timeZoneIdentifier: "UTC")!
    // All timestamps are UTC milliseconds; comments give America/New_York local time.
    let input: [AnkiReviewRecord] = [
      // 2026-11-01: fall back at 02:00 local.
      // 08:30Z = 03:30 EST (before 04:00 rollover) -> study day Oct 31.
      record(id: 1, card: 1, at: 1_793_521_800_000, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review),
      // 09:30Z = 04:30 EST -> study day Nov 1. Same card, different study day.
      record(id: 2, card: 1, at: 1_793_525_400_000, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review),
      // 2026-03-08: spring forward at 02:00 local.
      // 06:30Z = 01:30 EST (before rollover) -> study day Mar 7.
      record(id: 3, card: 2, at: 1_772_951_400_000, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review),
      // 08:30Z = 04:30 EDT -> study day Mar 8.
      record(id: 4, card: 2, at: 1_772_958_600_000, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review),
      // 08:45Z = 04:45 EDT -> same study day Mar 8; suppressed.
      record(id: 5, card: 2, at: 1_772_959_500_000, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review),
      // Repeated local hour on fall-back day: 05:30Z = 01:30 EDT and 06:30Z = 01:30 EST.
      // Both are before rollover on the same study day Oct 31; second suppressed.
      record(id: 6, card: 3, at: 1_793_511_000_000, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review),
      record(id: 7, card: 3, at: 1_793_514_600_000, rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 100, kind: .review),
    ]
    let report = aggregateAnkiObservedRecall(
      records: input, window: window, dayBoundary: newYork)
    #expect(report.firstPerCardPerDay.all.denominator == 5)
    #expect(report.firstPerCardPerDay.all.numerator == 5)
    #expect(report.firstPerCardPerDay.all.uniqueCardCount == 3)
    #expect(report.diagnostics.firstPerCardPerDaySuppressedEvents == 2)
    #expect(report.diagnostics.outOfWindowRecords == 0)
    #expect(dayMs == 86_400_000)

    // Same instant records with UTC rollover group differently: only the earliest
    // review per card in UTC study days survives -> 3 events, 4 suppressed.
    let utcReport = aggregateAnkiObservedRecall(
      records: input, window: window, dayBoundary: utc)
    #expect(utcReport.firstPerCardPerDay.all.denominator == 3)
    #expect(utcReport.firstPerCardPerDay.all.numerator == 3)
    #expect(utcReport.diagnostics.firstPerCardPerDaySuppressedEvents == 4)
  }

  @Test func testDeletedCardAttributionWhenCurrentCardSetIsSupplied() {
    let input: [AnkiReviewRecord] = [
      record(id: 1, card: 1, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 1000, kind: .review),
      record(id: 2, card: 2, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 2000, kind: .review),
      record(id: 3, card: 3, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(5), previous: intervalDays(30), elapsed: 3000, kind: .review),
      record(id: 4, card: 4, at: at(day: 0, hour: 8), rating: .again, interval: intervalDays(1), previous: intervalDays(30), elapsed: 4000, kind: .review),
    ]
    let scoped = aggregateAnkiObservedRecall(
      records: input, window: tenDayWindow, dayBoundary: utcMidnight,
      currentCardIDs: [1, 2, 4])
    #expect(scoped.diagnostics.cardScopeApplied == true)
    #expect(scoped.diagnostics.unattributedCardRecords == 1)
    #expect(scoped.categories.review == 3)
    #expect(scoped.categories.total == 3)
    #expect(scoped.firstPerCardPerDay.all.denominator == 3)
    #expect(scoped.firstPerCardPerDay.all.numerator == 2)
    #expect(scoped.firstPerCardPerDay.all.uniqueCardCount == 3)
    #expect(scoped.firstPerCardPerDay.all.elapsedTime.totalMilliseconds == 7000)
    #expect(scoped.lapses.eventCount == 1)
    #expect(scoped.lapses.uniqueCardCount == 1)

    // Nil scope keeps available orphan history and reports the scope as not applied.
    let unscoped = aggregateAnkiObservedRecall(
      records: input, window: tenDayWindow, dayBoundary: utcMidnight)
    #expect(unscoped.diagnostics.cardScopeApplied == false)
    #expect(unscoped.diagnostics.unattributedCardRecords == 0)
    #expect(unscoped.firstPerCardPerDay.all.denominator == 4)
    #expect(unscoped.firstPerCardPerDay.all.numerator == 3)
    #expect(unscoped.firstPerCardPerDay.all.uniqueCardCount == 4)

    // Empty current-card set excludes every accepted record without inventing data.
    let emptyScope = aggregateAnkiObservedRecall(
      records: input, window: tenDayWindow, dayBoundary: utcMidnight, currentCardIDs: [])
    #expect(emptyScope.diagnostics.unattributedCardRecords == 4)
    #expect(emptyScope.firstPerCardPerDay.all.denominator == 0)
    #expect(emptyScope.firstPerCardPerDay.all.passRate == nil)
    #expect(emptyScope.categories.total == 0)
  }

  @Test func testElapsedTimeSummaryMedianZeroAndOverflow() {
    let input: [AnkiReviewRecord] = [
      record(id: 1, card: 1, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(1), previous: intervalDays(30), elapsed: 0, kind: .review),
      record(id: 2, card: 2, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(1), previous: intervalDays(30), elapsed: 100, kind: .review),
      record(id: 3, card: 3, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(1), previous: intervalDays(30), elapsed: 300, kind: .review),
      record(id: 4, card: 4, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(1), previous: intervalDays(30), elapsed: 500, kind: .review),
      record(id: 5, card: 5, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(1), previous: intervalDays(30), elapsed: nil, kind: .review),
      record(id: 6, card: 6, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(1), previous: intervalDays(30), elapsed: -50, kind: .review),
    ]
    let report = aggregateAnkiObservedRecall(
      records: input, window: tenDayWindow, dayBoundary: utcMidnight)
    let metric = report.firstPerCardPerDay.all
    #expect(metric.denominator == 6)
    #expect(metric.elapsedTime.eventsWithUsableTime == 4)
    #expect(metric.elapsedTime.eventsWithoutUsableTime == 2)
    #expect(metric.elapsedTime.totalMilliseconds == 900)
    #expect(metric.elapsedTime.totalOverflowed == false)
    #expect(metric.elapsedTime.medianMilliseconds == 200)  // (100 + 300) / 2; zero included
    #expect(report.diagnostics.missingElapsedTimeRecords == 1)
    #expect(report.diagnostics.negativeElapsedTimeRecords == 1)

    let overflowInput: [AnkiReviewRecord] = [
      record(id: 10, card: 10, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(1), previous: intervalDays(30), elapsed: Int64.max, kind: .review),
      record(id: 11, card: 11, at: at(day: 0, hour: 8), rating: .good, interval: intervalDays(1), previous: intervalDays(30), elapsed: 1, kind: .review),
    ]
    let overflowReport = aggregateAnkiObservedRecall(
      records: overflowInput, window: tenDayWindow, dayBoundary: utcMidnight)
    let overflowMetric = overflowReport.firstPerCardPerDay.all
    #expect(overflowMetric.elapsedTime.eventsWithUsableTime == 2)
    #expect(overflowMetric.elapsedTime.eventsWithoutUsableTime == 0)
    #expect(overflowMetric.elapsedTime.totalOverflowed == true)
    #expect(overflowMetric.elapsedTime.totalMilliseconds == nil)
    #expect((overflowMetric.elapsedTime.medianMilliseconds ?? 0) > 4.6e18)
    // Overflowing the sum must not corrupt the recorded pass rate.
    #expect(overflowMetric.numerator == 2)
    #expect(overflowMetric.denominator == 2)
    #expect(overflowMetric.passRate == 1)
  }

  @Test func testIntervalMaturityBoundariesAndValidatedInputTypes() {
    // Exact comparison without floating point.
    #expect(intervalDays(21).isAtLeast(days: 21))
    #expect(!intervalDays(20).isAtLeast(days: 21))
    #expect(intervalSeconds(1_814_400).isAtLeast(days: 21))
    #expect(!intervalSeconds(1_814_399).isAtLeast(days: 21))
    #expect(intervalSeconds(86_400).isAtLeast(days: 1))
    #expect(!intervalSeconds(86_399).isAtLeast(days: 1))
    #expect(!intervalDays(-1).isAtLeast(days: 21))
    #expect(!intervalDays(21).isAtLeast(days: -1))
    #expect(intervalDays(0).isAtLeast(days: 0))
    #expect(!intervalSeconds(Int64.max).isAtLeast(days: Int64.max))  // overflow guard
    #expect(intervalDays(Int64.max).isAtLeast(days: Int64.max))
    #expect(intervalDays(-5).isValid == false)
    #expect(intervalSeconds(-1).isValid == false)
    #expect(intervalSeconds(0).isValid == true)

    #expect(AnkiRecallWindow(startMilliseconds: -1, endMilliseconds: 10) == nil)
    #expect(AnkiRecallWindow(startMilliseconds: 10, endMilliseconds: 10) == nil)
    #expect(AnkiRecallWindow(startMilliseconds: 11, endMilliseconds: 10) == nil)
    #expect(AnkiRecallWindow(startMilliseconds: 0, endMilliseconds: 1) != nil)

    #expect(AnkiDayBoundary(rolloverHour: -1, timeZoneIdentifier: "UTC") == nil)
    #expect(AnkiDayBoundary(rolloverHour: 24, timeZoneIdentifier: "UTC") == nil)
    #expect(AnkiDayBoundary(timeZoneIdentifier: "Not/A_Real_Zone") == nil)
    #expect(AnkiDayBoundary(rolloverHour: 0, timeZoneIdentifier: "UTC") != nil)
    #expect(AnkiDayBoundary(rolloverHour: 23, timeZoneIdentifier: "Asia/Kathmandu") != nil)

    // Rating pass semantics: only Again fails.
    #expect(AnkiReviewRating.again.isPass == false)
    #expect(AnkiReviewRating.hard.isPass == true)
    #expect(AnkiReviewRating.good.isPass == true)
    #expect(AnkiReviewRating.easy.isPass == true)
  }
}

// Deterministic generator for the 7,000-card synthetic history.
private struct SplitMix64 {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
  mutating func int(_ upperBound: Int) -> Int {
    Int(next() % UInt64(upperBound))
  }
}

private func makeSynthetic7000CardHistory() -> [AnkiReviewRecord] {
  let cardCount = 7000
  let dayMs: Int64 = 86_400_000
  let start: Int64 = 1_767_225_600_000  // 2026-01-01T00:00:00Z
  var rng = SplitMix64(state: 0x5EED_A11C_E002)
  var records: [AnkiReviewRecord] = []
  records.reserveCapacity(cardCount * 16)
  var duplicates: [AnkiReviewRecord] = []
  var nextID: Int64 = 1

  for card in 1...cardCount {
    let cardID = Int64(card)
    var day = card % 28
    var priorDays: Int64 = Int64(1 + (card % 7))
    let reviewCount = 12 + (card % 5)
    for step in 0..<reviewCount {
      day = min(day + 1 + ((card + step) % 3), 160)
      let hour = 5 + rng.int(17)
      let minute = rng.int(60)
      let ms = start + Int64(day) * dayMs + Int64(hour) * 3_600_000 + Int64(minute) * 60_000
      let passRoll = rng.int(100)
      let rating: AnkiReviewRating
      if passRoll < 14 {
        rating = .again
      } else if passRoll < 24 {
        rating = .hard
      } else if passRoll < 84 {
        rating = .good
      } else {
        rating = .easy
      }
      let previous = AnkiReviewInterval(value: priorDays, unit: .days)
      let nextInterval: Int64 = rating == .again ? 1 : max(1, priorDays + Int64(1 + rng.int(5)))
      let elapsed: Int64? = nextID % 97 == 0 ? nil : Int64(900 + rng.int(35_000))
      let review = AnkiReviewRecord(
        id: nextID, cardID: cardID, answeredAtMilliseconds: ms, rating: rating,
        interval: AnkiReviewInterval(value: min(nextInterval, 365), unit: .days),
        previousInterval: previous, factorValue: Int64(2100 + rng.int(700)),
        elapsedMilliseconds: elapsed, kind: .review, syncSequence: Int64(-1 + rng.int(4)))
      records.append(review)
      nextID += 1
      if card % 113 == 0 && step == 3 {
        duplicates.append(review)
      }

      // Same-day second review for one in five cards exercises suppression.
      if card % 5 == 0 && step == reviewCount / 2 {
        records.append(
          AnkiReviewRecord(
            id: nextID, cardID: cardID, answeredAtMilliseconds: ms + 45 * 60_000,
            rating: .hard, interval: AnkiReviewInterval(value: priorDays, unit: .days),
            previousInterval: previous, factorValue: 2350,
            elapsedMilliseconds: Int64(1500 + rng.int(5000)), kind: .review,
            syncSequence: 0))
        nextID += 1
      }
      // Relearning step on some lapsed cards keeps the previous review interval.
      if rating == .again && card % 3 == 0 {
        records.append(
          AnkiReviewRecord(
            id: nextID, cardID: cardID, answeredAtMilliseconds: ms + 20 * 60_000,
            rating: .good, interval: AnkiReviewInterval(value: 1, unit: .days),
            previousInterval: AnkiReviewInterval(value: min(priorDays, 365), unit: .days),
            factorValue: 1800, elapsedMilliseconds: Int64(2000 + rng.int(3000)),
            kind: .relearning, syncSequence: 0))
        nextID += 1
      }
      priorDays = min(max(nextInterval, 1), 60)
    }

    let baseDay = Int64(card % 28)
    if card % 53 == 0 {
      records.append(
        AnkiReviewRecord(
          id: nextID, cardID: cardID,
          answeredAtMilliseconds: start + baseDay * dayMs + 9 * 3_600_000,
          rating: .good, interval: AnkiReviewInterval(value: 1, unit: .days),
          previousInterval: AnkiReviewInterval(value: 0, unit: .days), factorValue: 2500,
          elapsedMilliseconds: Int64(2500 + rng.int(4000)), kind: .learning, syncSequence: 0))
      nextID += 1
    }
    if card % 71 == 0 {
      records.append(
        AnkiReviewRecord(
          id: nextID, cardID: cardID,
          answeredAtMilliseconds: start + baseDay * dayMs + 18 * 3_600_000,
          rating: .good, interval: AnkiReviewInterval(value: 2, unit: .days),
          previousInterval: AnkiReviewInterval(value: 30, unit: .days), factorValue: 2500,
          elapsedMilliseconds: Int64(3000 + rng.int(4000)), kind: .filtered, syncSequence: 0))
      nextID += 1
    }
    if card % 97 == 0 {
      records.append(
        AnkiReviewRecord(
          id: nextID, cardID: cardID,
          answeredAtMilliseconds: start + baseDay * dayMs + 19 * 3_600_000,
          previousInterval: nil, kind: .manual, syncSequence: 0))
      nextID += 1
    }
    if card % 101 == 0 {
      records.append(
        AnkiReviewRecord(
          id: nextID, cardID: cardID,
          answeredAtMilliseconds: start + baseDay * dayMs + 19 * 3_600_000 + 60_000,
          interval: AnkiReviewInterval(value: 5, unit: .days), previousInterval: nil,
          kind: .rescheduled, syncSequence: 0))
      nextID += 1
    }
  }
  records.append(contentsOf: duplicates)
  return records
}

struct AnkiObservedRecallScaleTests {
  @Test func testSynthetic7000CardHistoryInvariantsAndDeterminism() {
    let records = makeSynthetic7000CardHistory()
    // Pinned fixture identity (also recorded as FNV-1a 64 hash 0ebdbf57e9a61ddf
    // by the retained release benchmark).
    #expect(records.count == 104_335)
    let window = AnkiRecallWindow(
      startMilliseconds: 1_767_225_600_000, endMilliseconds: 1_798_761_600_000)!
    let boundary = AnkiDayBoundary(rolloverHour: 4, timeZoneIdentifier: "UTC")!
    let cards = Set(Int64(1)...Int64(7000))

    let report = aggregateAnkiObservedRecall(
      records: records, window: window, dayBoundary: boundary, currentCardIDs: cards)
    let d = report.diagnostics
    #expect(d.inputRecordCount == records.count)
    #expect(d.invalidIdentityRecords == 0)
    #expect(d.exactDuplicateRecordsSuppressed == 61)  // floor(7000 / 113)
    #expect(d.conflictingReviewIDs == 0)
    #expect(d.recordsInConflictingIDs == 0)
    #expect(d.missingOrInvalidTimestampRecords == 0)
    #expect(d.outOfWindowRecords == 0)
    #expect(d.unattributedCardRecords == 0)
    #expect(d.cardScopeApplied == true)
    #expect(report.categories.missingKind == 0)
    #expect(report.categories.manual == 72)  // floor(7000 / 97)
    #expect(report.categories.rescheduled == 69)  // floor(7000 / 101)
    #expect(report.categories.learning == 132)  // floor(7000 / 53)
    #expect(report.categories.filtered == 98)  // floor(7000 / 71)
    #expect(d.missingRatingRecords == 0)
    #expect(d.missingIntervalRecords == 72)  // manual events have no interval
    #expect(d.missingPreviousIntervalRecords == 141)  // manual + rescheduled
    #expect(d.negativeIntervalRecords == 0)
    #expect(d.negativeElapsedTimeRecords == 0)
    #expect(d.firstPerCardPerDaySuppressedEvents > 0)
    #expect(
      d.inputRecordCount
        == report.categories.total + d.invalidIdentityRecords + d.exactDuplicateRecordsSuppressed
        + d.recordsInConflictingIDs + d.missingOrInvalidTimestampRecords + d.outOfWindowRecords
        + d.unattributedCardRecords)

    let first = report.firstPerCardPerDay
    #expect(first.all.denominator == 98_000)
    #expect(first.all.numerator == 84_342)
    #expect(report.anki2611RetentionGraph.all.denominator == 103_903)
    #expect(report.lapses.eventCount == 13_658)
    #expect(first.all.denominator <= report.categories.review)
    #expect(first.all.uniqueCardCount <= 7000)
    #expect(first.all.uniqueCardCount > 6000)
    #expect(first.all.denominator == first.mature.denominator + first.young.denominator + first.maturityUnclassified.denominator)
    #expect(first.all.numerator == first.mature.numerator + first.young.numerator + first.maturityUnclassified.numerator)
    #expect(first.mature.denominator > 0)
    #expect(first.young.denominator > 0)
    #expect(first.maturityUnclassified.denominator == 0)  // every review has a prior interval
    #expect(report.categories.review - first.all.denominator == d.firstPerCardPerDaySuppressedEvents)

    let compat = report.anki2611RetentionGraph
    #expect(compat.all.denominator == compat.mature.denominator + compat.young.denominator + compat.maturityUnclassified.denominator)
    #expect(compat.all.numerator == compat.mature.numerator + compat.young.numerator + compat.maturityUnclassified.numerator)
    #expect(compat.all.denominator <= report.categories.review + report.categories.learning + report.categories.relearning)
    #expect(compat.all.denominator > first.all.denominator)

    for metric in [
      first.all, first.mature, first.young, first.maturityUnclassified,
      compat.all, compat.mature, compat.young, compat.maturityUnclassified,
    ] {
      #expect(
        metric.elapsedTime.eventsWithUsableTime + metric.elapsedTime.eventsWithoutUsableTime
          == metric.denominator)
      #expect(metric.elapsedTime.totalOverflowed == false)
      #expect(metric.elapsedTime.totalMilliseconds != nil)
      #expect((metric.elapsedTime.totalMilliseconds ?? 0) >= 0)
      if metric.elapsedTime.eventsWithUsableTime == 0 {
        #expect(metric.elapsedTime.medianMilliseconds == nil)
      } else {
        #expect(metric.elapsedTime.medianMilliseconds != nil)
      }
      if metric.denominator == 0 {
        #expect(metric.passRate == nil)
      } else {
        #expect(metric.passRate != nil)
        #expect(metric.passRate! >= 0 && metric.passRate! <= 1)
      }
    }

    #expect(report.lapses.eventCount > 0)
    #expect(report.lapses.uniqueCardCount <= report.lapses.eventCount)
    #expect(report.lapses.matureEventCount + report.lapses.youngEventCount + report.lapses.unclassifiedMaturityEventCount == report.lapses.eventCount)
    #expect(
      report.uncertainty
        == .notEstimated(reason: AnkiRecallUncertainty.repeatedCardDependenceReason))

    // Input order must not affect any output field.
    let reversed = aggregateAnkiObservedRecall(
      records: Array(records.reversed()), window: window, dayBoundary: boundary, currentCardIDs: cards)
    #expect(reversed == report)
  }
}

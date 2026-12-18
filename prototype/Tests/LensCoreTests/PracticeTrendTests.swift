import Testing

@testable import LensCore

struct PracticeTrendTests {
    private func scope(
        _ provider: String, _ topic: String? = "bio",
        _ attempt: PracticeAttempt = .first, _ timing: PracticeTiming = .untimed
    ) -> PracticeScope {
        PracticeScope(provider: provider, topic: topic, attempt: attempt, timing: timing)
    }
    private func rec(_ id: String, _ day: Int, _ s: PracticeScope, _ c: Int, _ n: Int) -> PracticeRecord {
        PracticeRecord(id: id, day: day, scope: s, counts: Counts(c, n)!)
    }
    private let prev = PracticePeriod(firstDay: 0, lastDay: 6)!
    private let curr = PracticePeriod(firstDay: 7, lastDay: 13)!

    private func outcome(_ trends: [PracticeScopeTrend], _ s: PracticeScope) -> PracticeTrendOutcome? {
        trends.first { $0.scope == s }?.outcome
    }

    @Test func counterexampleCombinedIncreaseIsNotPerScopeImprovement() throws {
        let a = scope("A"), b = scope("B")
        let records = [
            rec("a1", 1, a, 60, 100), rec("b1", 2, b, 18, 20),
            rec("a2", 8, a, 12, 20), rec("b2", 9, b, 90, 100),
        ]
        let trends = try practiceTrend(records: records, previous: prev, current: curr)
        #expect(outcome(trends, a) == .unchanged)
        #expect(outcome(trends, b) == .unchanged)
        #expect(trends.first { $0.scope == a }?.percentagePointChange == 0)
        #expect(trends.first { $0.scope == b }?.percentagePointChange == 0)
        #expect(trends.first { $0.scope == b }?.previous == Counts(18, 20))
        #expect(trends.first { $0.scope == b }?.current == Counts(90, 100))
    }

    @Test func nativeRecordFormatWithUnspecifiedTopicAndUnknownTimingIsDescriptive() throws {
        let s = scope("Native", nil, .first, .unknown)
        let trends = try practiceTrend(
            records: [rec("n1", 0, s, 5, 10), rec("n2", 8, s, 7, 10)], previous: prev, current: curr)
        #expect(trends.count == 1)
        #expect(trends[0].outcome == .increased)
        #expect(abs(trends[0].percentagePointChange! - 20) <= 1e-9)
        #expect(trends[0].scope.timing == .unknown)
        #expect(trends[0].scope.topic == nil)
        #expect(trends[0].previous == Counts(5, 10))
        #expect(trends[0].current == Counts(7, 10))
    }

    @Test func unspecifiedAndNamedTopicsStaySeparate() throws {
        let none = scope("A", nil), bio = scope("A", "bio")
        let records = [
            rec("n1", 0, none, 5, 10), rec("n2", 8, none, 7, 10),
            rec("b1", 0, bio, 9, 10), rec("b2", 8, bio, 1, 10),
        ]
        let trends = try practiceTrend(records: records, previous: prev, current: curr)
        #expect(trends.count == 2)
        #expect(outcome(trends, none) == .increased)
        #expect(outcome(trends, bio) == .decreased)
        #expect(trends.first { $0.scope == none }?.previous == Counts(5, 10))
        #expect(trends.first { $0.scope == bio }?.previous == Counts(9, 10))
    }

    @Test func unknownTimingNeverMergesWithKnownTiming() throws {
        let timed = scope("A", "bio", .first, .timed)
        let untimed = scope("A", "bio", .first, .untimed)
        let unknown = scope("A", "bio", .first, .unknown)
        let records = [
            rec("t1", 0, timed, 5, 10), rec("t2", 8, timed, 5, 10),
            rec("u1", 0, untimed, 5, 10), rec("u2", 8, untimed, 6, 10),
            rec("k1", 0, unknown, 1, 10), rec("k2", 8, unknown, 9, 10),
        ]
        let trends = try practiceTrend(records: records, previous: prev, current: curr)
        #expect(trends.count == 3)
        #expect(outcome(trends, timed) == .unchanged)
        #expect(outcome(trends, untimed) == .increased)
        #expect(outcome(trends, unknown) == .increased)
        #expect(trends.first { $0.scope == unknown }?.previous == Counts(1, 10))
        #expect(trends.first { $0.scope == timed }?.current == Counts(5, 10))
    }

    @Test func withinScopeIncreaseAndDecrease() throws {
        let a = scope("A"), b = scope("B")
        let records = [
            rec("a1", 0, a, 50, 100), rec("a2", 7, a, 70, 100),
            rec("b1", 3, b, 80, 100), rec("b2", 10, b, 60, 100),
        ]
        let trends = try practiceTrend(records: records, previous: prev, current: curr)
        #expect(outcome(trends, a) == .increased)
        #expect(outcome(trends, b) == .decreased)
        #expect(abs(trends.first { $0.scope == a }!.percentagePointChange! - 20) <= 1e-9)
        #expect(abs(trends.first { $0.scope == b }!.percentagePointChange! + 20) <= 1e-9)
    }

    @Test func aggregatesCountsNotPercentages() throws {
        let a = scope("A")
        let records = [
            rec("p1", 0, a, 1, 1), rec("p2", 1, a, 0, 9),
            rec("c1", 7, a, 5, 10), rec("c2", 8, a, 5, 10),
        ]
        let trends = try practiceTrend(records: records, previous: prev, current: curr)
        let t = trends[0]
        #expect(t.previous == Counts(1, 10))
        #expect(t.current == Counts(10, 20))
        #expect(abs(t.percentagePointChange! - 40) <= 1e-9)
    }

    @Test func changingProviderCompositionProducesNoClaimForOneSidedScope() throws {
        let a = scope("A"), c = scope("C")
        let records = [rec("a1", 0, a, 5, 10), rec("c1", 8, c, 9, 10)]
        let trends = try practiceTrend(records: records, previous: prev, current: curr)
        #expect(outcome(trends, a) == .unavailable)
        #expect(outcome(trends, c) == .unavailable)
        #expect(trends.allSatisfy { $0.percentagePointChange == nil })
        #expect(trends.first { $0.scope == a }?.current == nil)
        #expect(trends.first { $0.scope == c }?.previous == nil)
    }

    @Test func firstRepeatedAndUnknownAttemptsAreSeparateScopes() throws {
        let first = scope("A", "bio", .first), repeated = scope("A", "bio", .repeated)
        let unknown = scope("A", "bio", .unknown)
        let records = [
            rec("f1", 0, first, 5, 10), rec("f2", 8, first, 9, 10),
            rec("r1", 0, repeated, 9, 10), rec("r2", 8, repeated, 2, 10),
            rec("u1", 0, unknown, 1, 10), rec("u2", 8, unknown, 9, 10),
        ]
        let trends = try practiceTrend(records: records, previous: prev, current: curr)
        #expect(trends.count == 3)
        #expect(outcome(trends, first) == .increased)
        #expect(outcome(trends, repeated) == .decreased)
        #expect(outcome(trends, unknown) == .notComparable)
        #expect(trends.first { $0.scope == unknown }?.percentagePointChange == nil)
    }

    @Test func missingEvidenceIsDistinctFromZeroAccuracy() throws {
        let a = scope("A"), b = scope("B")
        let records = [
            rec("a1", 0, a, 0, 10), rec("a2", 8, a, 0, 10),
            rec("b1", 0, b, 0, 0), rec("b2", 8, b, 5, 10),
        ]
        let trends = try practiceTrend(records: records, previous: prev, current: curr)
        #expect(outcome(trends, a) == .unchanged)
        #expect(trends.first { $0.scope == a }?.previous == Counts(0, 10))
        #expect(outcome(trends, b) == .unavailable)
        #expect(trends.first { $0.scope == b }?.previous == Counts(0, 0))
    }

    @Test func zeroCorrectIsAGenuineDeclineNotMissingEvidence() throws {
        let a = scope("A")
        let trends = try practiceTrend(
            records: [rec("1", 0, a, 3, 10), rec("2", 8, a, 0, 10)], previous: prev, current: curr)
        #expect(trends.first?.outcome == .decreased)
        #expect(trends.first?.current == Counts(0, 10))
    }

    @Test func recordsOutsideBothPeriodsAreIgnored() throws {
        let a = scope("A")
        let trends = try practiceTrend(
            records: [rec("1", 0, a, 1, 10), rec("2", 8, a, 9, 10), rec("3", 50, a, 0, 100)],
            previous: prev, current: curr)
        #expect(trends.first?.current == Counts(9, 10))
        #expect(trends.first?.previous == Counts(1, 10))
    }

    @Test func wilsonIntervalsQualifyChangesByEvidenceStrength() throws {
        let trends = try practiceTrend(
            records: [
                rec("a-prev", 2, scope("A"), 0, 1), rec("a-curr", 8, scope("A"), 1, 1),
                rec("b-prev", 0, scope("B"), 10, 100), rec("b-curr", 9, scope("B"), 90, 100),
                rec("c-prev", 1, scope("C"), 3, 4),
            ],
            previous: prev, current: curr)
        #expect(trends.first { $0.scope == scope("A") }?.evidence == .overlappingIntervals)
        #expect(trends.first { $0.scope == scope("B") }?.evidence == .separatedIntervals)
        // One-sided evidence is not compared, so no interval qualifier applies.
        #expect(trends.first { $0.scope == scope("C") }?.evidence == .notEvaluated)
    }

    @Test func noNumericChangeHasNotEvaluatedEvidence() throws {
        let s = scope("N")
        let trends = try practiceTrend(
            records: [rec("n-prev", 3, s, 2, 5), rec("n-unknown", 9, scope("U", "bio", .unknown), 1, 2)],
            previous: prev, current: curr)
        #expect(trends.allSatisfy { $0.evidence == .notEvaluated })
    }

    @Test func identicalRepeatedIdentityIsCountedOnce() throws {
        let a = scope("A")
        let records = [rec("1", 0, a, 5, 10), rec("1", 0, a, 5, 10), rec("2", 8, a, 5, 10)]
        let trends = try practiceTrend(records: records, previous: prev, current: curr)
        #expect(trends.first?.previous == Counts(5, 10))
    }

    @Test func conflictingDuplicateIdentityIsRejected() {
        let a = scope("A")
        #expect(throws: PracticeTrendError.conflictingDuplicate(id: "1")) {
            try practiceTrend(
                records: [rec("1", 0, a, 5, 10), rec("1", 0, a, 6, 10), rec("2", 8, a, 5, 10)],
                previous: prev, current: curr)
        }
    }

    @Test func invalidRecordMetadataIsRejected() {
        #expect(throws: PracticeTrendError.invalidRecord(id: "x")) {
            try practiceTrend(
                records: [rec("x", 0, scope(""), 1, 10)], previous: prev, current: curr)
        }
        #expect(throws: PracticeTrendError.invalidRecord(id: "y")) {
            try practiceTrend(
                records: [rec("y", 0, scope("A", ""), 1, 10)], previous: prev, current: curr)
        }
    }

    @Test func periodValidation() {
        #expect(PracticePeriod(firstDay: -1, lastDay: 3) == nil)
        #expect(PracticePeriod(firstDay: 5, lastDay: 4) == nil)
        #expect(throws: PracticeTrendError.unequalPeriods) {
            try practiceTrend(
                records: [], previous: prev, current: PracticePeriod(firstDay: 7, lastDay: 10)!)
        }
        #expect(throws: PracticeTrendError.overlappingPeriods) {
            try practiceTrend(
                records: [], previous: prev, current: PracticePeriod(firstDay: 6, lastDay: 12)!)
        }
        #expect(throws: PracticeTrendError.overlappingPeriods) {
            try practiceTrend(
                records: [], previous: prev, current: PracticePeriod(firstDay: 0, lastDay: 6)!)
        }
    }

    @Test func reversedPeriodPairIsRejected() {
        #expect(throws: PracticeTrendError.reversedPeriods) {
            try practiceTrend(records: [], previous: curr, current: prev)
        }
    }

    @Test func arithmeticOverflowIsReportedNotWrapped() {
        let a = scope("A")
        #expect(throws: PracticeTrendError.arithmeticOverflow) {
            try practiceTrend(
                records: [rec("1", 0, a, 1, Int.max), rec("2", 1, a, 1, 2)],
                previous: prev, current: curr)
        }
    }

    @Test func outputIsDeterministicUnderPermutedInputs() throws {
        let a = scope("A"), b = scope("B", "chem"), c = scope("A", "bio", .repeated)
        let d = scope("A", nil), e = scope("A", "bio", .first, .unknown)
        let records = [
            rec("1", 0, a, 3, 10), rec("2", 8, a, 7, 10), rec("3", 2, b, 1, 4),
            rec("4", 9, b, 4, 4), rec("5", 1, c, 2, 5), rec("6", 10, c, 1, 5),
            rec("7", 0, d, 2, 4), rec("8", 9, d, 3, 4), rec("9", 1, e, 1, 2),
        ]
        let forward = try practiceTrend(records: records, previous: prev, current: curr)
        let reversed = try practiceTrend(records: Array(records.reversed()), previous: prev, current: curr)
        let rotated = try practiceTrend(
            records: Array(records.dropFirst(2) + records.prefix(2)), previous: prev, current: curr)
        #expect(forward == reversed)
        #expect(forward == rotated)
    }
}

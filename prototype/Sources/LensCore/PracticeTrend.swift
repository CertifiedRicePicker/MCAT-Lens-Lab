import Foundation

// Describes observed accuracy changes between two equal-length, nonoverlapping periods,
// per scope. It does not establish equal difficulty, independent observations, learning
// gains or causality. Pooled accuracy across scopes is intentionally not exposed: mixing
// providers, topics, attempt kinds or timing conditions can reverse the apparent direction.

public enum PracticeAttempt: String, Equatable, Sendable { case first, repeated, unknown }
public enum PracticeTiming: String, Equatable, Sendable { case timed, untimed, unknown }

public struct PracticeScope: Hashable, Sendable {
    public let provider: String
    // nil means the topic was not specified; it is a distinct scope, never merged with a named topic.
    public let topic: String?
    public let attempt: PracticeAttempt
    // .unknown timing is kept as its own scope so it never merges with timed or untimed records.
    public let timing: PracticeTiming
    public init(provider: String, topic: String?, attempt: PracticeAttempt, timing: PracticeTiming) {
        self.provider = provider; self.topic = topic; self.attempt = attempt; self.timing = timing
    }
    // A numerical comparison requires known attempt classification; timing may be unknown.
    var isComparable: Bool { attempt != .unknown }
}

// `id` identifies one observation. Re-sending an identical record is ignored;
// reusing an id with different contents is rejected.
public struct PracticeRecord: Equatable, Sendable {
    public let id: String
    public let day: Int
    public let scope: PracticeScope
    public let counts: Counts
    public init(id: String, day: Int, scope: PracticeScope, counts: Counts) {
        self.id = id; self.day = day; self.scope = scope; self.counts = counts
    }
}

public struct PracticePeriod: Equatable, Sendable {
    public let firstDay: Int
    public let lastDay: Int
    public init?(firstDay: Int, lastDay: Int) {
        guard 0 <= firstDay, firstDay <= lastDay else { return nil }
        self.firstDay = firstDay; self.lastDay = lastDay
    }
    func contains(_ day: Int) -> Bool { firstDay <= day && day <= lastDay }
    var length: Int { lastDay - firstDay }
}

public enum PracticeTrendOutcome: String, Equatable, Sendable {
    // Observed accuracy in the current period is higher, lower or equal to the previous period.
    case increased, decreased, unchanged
    // Evidence is absent or has zero attempts in at least one period.
    case unavailable
    // Attempt kind is unknown, so no numerical comparison is reported.
    case notComparable
}

// Describes the relation between the two periods' Wilson 95% intervals. It is descriptive only:
// overlap does not establish that a change is absent, and separation is not a significance test.
// Wilson intervals assume approximately independent trials; repeated records can violate that.
public enum PracticeEvidence: String, Equatable, Sendable {
    // Both periods have attempts and their Wilson 95% intervals do not overlap.
    case separatedIntervals
    // Both periods have attempts and the Wilson 95% intervals overlap; this comparison alone does not establish a reliable change.
    case overlappingIntervals
    // No numerical comparison was made: missing evidence, zero attempts or an unknown attempt type.
    case notEvaluated
}

public struct PracticeScopeTrend: Equatable, Sendable {
    public let scope: PracticeScope
    // nil means no records for the scope in that period; Counts(0, 0) means records with no attempts.
    public let previous: Counts?
    public let current: Counts?
    public let percentagePointChange: Double?
    public let outcome: PracticeTrendOutcome
    public let evidence: PracticeEvidence
}

public enum PracticeTrendError: Error, Equatable, Sendable {
    case invalidRecord(id: String)
    case unequalPeriods
    case reversedPeriods
    case overlappingPeriods
    case conflictingDuplicate(id: String)
    case arithmeticOverflow
}

// `previous` must end before `current` begins; reversed pairs are rejected rather than sign-flipped.
public func practiceTrend(
    records: [PracticeRecord],
    previous: PracticePeriod,
    current: PracticePeriod
) throws -> [PracticeScopeTrend] {
    guard previous.length == current.length else { throw PracticeTrendError.unequalPeriods }
    guard current.lastDay >= previous.firstDay else { throw PracticeTrendError.reversedPeriods }
    guard previous.lastDay < current.firstDay else { throw PracticeTrendError.overlappingPeriods }

    for record in records {
        let s = record.scope
        guard !record.id.isEmpty, !s.provider.isEmpty, s.topic != "" else {
            throw PracticeTrendError.invalidRecord(id: record.id)
        }
    }

    var byID: [String: PracticeRecord] = [:]
    var conflicts = Set<String>()
    for record in records {
        if let existing = byID[record.id] {
            if existing != record { conflicts.insert(record.id) }
        } else {
            byID[record.id] = record
        }
    }
    if let id = conflicts.min() { throw PracticeTrendError.conflictingDuplicate(id: id) }

    var previousTotals: [PracticeScope: Counts] = [:]
    var currentTotals: [PracticeScope: Counts] = [:]
    for record in byID.values {
        let inPrevious = previous.contains(record.day)
        let inCurrent = current.contains(record.day)
        guard inPrevious || inCurrent else { continue }
        let key = record.scope
        if inPrevious {
            try add(record.counts, to: &previousTotals, key: key)
        } else {
            try add(record.counts, to: &currentTotals, key: key)
        }
    }

    let scopes = Set(previousTotals.keys).union(currentTotals.keys).sorted(by: scopeOrder)
    return scopes.map { (scope: PracticeScope) -> PracticeScopeTrend in
        let before = previousTotals[scope]
        let after = currentTotals[scope]
        guard scope.isComparable else {
            return PracticeScopeTrend(
                scope: scope, previous: before, current: after,
                percentagePointChange: nil, outcome: .notComparable, evidence: .notEvaluated)
        }
        guard let before, let after, let change = percentagePointChange(previous: before, current: after) else {
            return PracticeScopeTrend(
                scope: scope, previous: before, current: after,
                percentagePointChange: nil, outcome: .unavailable, evidence: .notEvaluated)
        }
        let outcome: PracticeTrendOutcome = change > 0 ? .increased : change < 0 ? .decreased : .unchanged
        return PracticeScopeTrend(
            scope: scope, previous: before, current: after,
            percentagePointChange: change, outcome: outcome, evidence: wilsonEvidence(before, after))
    }
}

private func wilsonEvidence(_ before: Counts, _ after: Counts) -> PracticeEvidence {
    guard let a = before.wilson95, let b = after.wilson95 else { return .notEvaluated }
    return a.upperBound < b.lowerBound || b.upperBound < a.lowerBound ? .separatedIntervals : .overlappingIntervals
}

private func add(_ counts: Counts, to totals: inout [PracticeScope: Counts], key: PracticeScope) throws {
    guard let existing = totals[key] else { totals[key] = counts; return }
    guard let sum = existing.combined(with: counts) else { throw PracticeTrendError.arithmeticOverflow }
    totals[key] = sum
}

// Named topics are never empty, so "" sorts unspecified topics first and uniquely.
private func scopeOrder(_ a: PracticeScope, _ b: PracticeScope) -> Bool {
    (a.provider, a.topic ?? "", a.attempt.rawValue, a.timing.rawValue)
        < (b.provider, b.topic ?? "", b.attempt.rawValue, b.timing.rawValue)
}

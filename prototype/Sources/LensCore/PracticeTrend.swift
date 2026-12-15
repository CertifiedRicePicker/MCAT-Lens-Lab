import Foundation

// Compares per-scope accuracy across two equal-length, nonoverlapping periods.
// Pooled accuracy across scopes is intentionally not exposed: mixing providers,
// attempt kinds or timing conditions can reverse the apparent direction.

public enum PracticeAttempt: String, Equatable, Sendable { case first, repeated, unknown }
public enum PracticeTiming: String, Equatable, Sendable { case timed, untimed, unknown }

public struct PracticeScope: Hashable, Sendable {
    public let provider: String
    public let topic: String
    public let attempt: PracticeAttempt
    public let timing: PracticeTiming
    public init(provider: String, topic: String, attempt: PracticeAttempt, timing: PracticeTiming) {
        self.provider = provider; self.topic = topic; self.attempt = attempt; self.timing = timing
    }
    // Trends are claimed only when attempt kind and timing are both known.
    var isComparable: Bool { attempt != .unknown && timing != .unknown }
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
    case improved, declined, unchanged
    // Evidence is absent or has zero attempts in at least one period.
    case unavailable
    // Attempt kind or timing is unknown, so no comparable trend is claimed.
    case notComparable
}

public struct PracticeScopeTrend: Equatable, Sendable {
    public let scope: PracticeScope
    // nil means no records for the scope in that period; Counts(0, 0) means records with no attempts.
    public let previous: Counts?
    public let current: Counts?
    public let percentagePointChange: Double?
    public let outcome: PracticeTrendOutcome
}

public enum PracticeTrendError: Error, Equatable, Sendable {
    case invalidRecord(id: String)
    case unequalPeriods
    case overlappingPeriods
    case conflictingDuplicate(id: String)
    case arithmeticOverflow
}

public func practiceTrend(
    records: [PracticeRecord],
    previous: PracticePeriod,
    current: PracticePeriod
) throws -> [PracticeScopeTrend] {
    guard previous.length == current.length else { throw PracticeTrendError.unequalPeriods }
    guard previous.lastDay < current.firstDay || current.lastDay < previous.firstDay else {
        throw PracticeTrendError.overlappingPeriods
    }

    for record in records {
        let s = record.scope
        guard !record.id.isEmpty, !s.provider.isEmpty, !s.topic.isEmpty else {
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
                percentagePointChange: nil, outcome: .notComparable)
        }
        guard let before, let after, let change = percentagePointChange(previous: before, current: after) else {
            return PracticeScopeTrend(
                scope: scope, previous: before, current: after,
                percentagePointChange: nil, outcome: .unavailable)
        }
        let outcome: PracticeTrendOutcome = change > 0 ? .improved : change < 0 ? .declined : .unchanged
        return PracticeScopeTrend(
            scope: scope, previous: before, current: after,
            percentagePointChange: change, outcome: outcome)
    }
}

private func add(_ counts: Counts, to totals: inout [PracticeScope: Counts], key: PracticeScope) throws {
    guard let existing = totals[key] else { totals[key] = counts; return }
    guard let sum = existing.combined(with: counts) else { throw PracticeTrendError.arithmeticOverflow }
    totals[key] = sum
}

private func scopeOrder(_ a: PracticeScope, _ b: PracticeScope) -> Bool {
    (a.provider, a.topic, a.attempt.rawValue, a.timing.rawValue)
        < (b.provider, b.topic, b.attempt.rawValue, b.timing.rawValue)
}

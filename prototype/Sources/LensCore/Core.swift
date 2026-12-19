import Foundation

// Pure reference logic. No IO, timers, AI, or external dependencies.
public struct Counts: Equatable, Sendable {
    public let correct: Int
    public let total: Int
    public init?(_ correct: Int, _ total: Int) {
        guard total >= 0, correct >= 0, correct <= total else { return nil }
        self.correct = correct; self.total = total
    }
    public var rate: Double? { total == 0 ? nil : Double(correct) / Double(total) }
    public func combined(with other: Counts) -> Counts? {
        let (c, co) = correct.addingReportingOverflow(other.correct)
        let (n, no) = total.addingReportingOverflow(other.total)
        return co || no ? nil : Counts(c, n)
    }
    // Appropriate only for approximately independent, comparable trials.
    public var wilson95: ClosedRange<Double>? {
        guard let p = rate else { return nil }
        let n = Double(total), z = 1.95996398454, zz = z*z
        let d = 1+zz/n, mid = (p+zz/(2*n))/d
        let half = z * sqrt(p*(1-p)/n+zz/(4*n*n))/d
        let lower = correct == 0 ? 0 : max(0, min(1, mid - half))
        let upper = correct == total ? 1 : max(0, min(1, mid + half))
        return lower...upper
    }
}
public func percentagePointChange(previous: Counts, current: Counts) -> Double? {
    guard let a = previous.rate, let b = current.rate else { return nil }; return 100*(b-a)
}
public func relativeChange(previous: Double, current: Double) -> Double? {
    guard previous.isFinite, current.isFinite, previous > 0, current >= 0 else { return nil }
    let change = 100*(current/previous-1)
    return change.isFinite ? change : nil
}
public func nextDurationEstimate(previous: Double, observed: Double, alpha: Double = 0.25) -> Double? {
    guard previous.isFinite, observed.isFinite, alpha.isFinite,
          previous > 0, observed > 0, (0...1).contains(alpha)
    else { return nil }

    let lower = min(previous, observed)
    let upper = max(previous, observed)
    let weighted = previous*(1-alpha)+observed*alpha
    return min(max(weighted, lower), upper)
}
public struct Exam: Sendable {
    public let id: String; public let day: Int; public let sections: [Int]
    public let official: Bool; public let firstAttempt: Bool; public let standardConditions: Bool
    public init(id: String, day: Int, sections: [Int], official: Bool, firstAttempt: Bool, standardConditions: Bool) {
        self.id=id; self.day=day; self.sections=sections; self.official=official; self.firstAttempt=firstAttempt; self.standardConditions=standardConditions
    }
    public var total: Int? { sections.count == 4 && sections.allSatisfy({(118...132).contains($0)}) ? sections.reduce(0,+) : nil }
}
public struct Benchmark: Equatable, Sendable {
    public let median: Double; public let observedRange: ClosedRange<Int>; public let count: Int
}
// Descriptive benchmark only, NEVER a test-day prediction interval.
// Eligible records sharing (id, day) but disagreeing on total cannot establish one sitting;
// the whole group is excluded so no score is favored and output never depends on input order.
public func benchmark(_ exams: [Exam], asOf: Int, maxAge: Int = 42) -> Benchmark? {
    guard asOf >= 0, maxAge >= 0 else { return nil }
    let eligible = exams.filter { $0.day >= 0 && $0.day <= asOf && asOf-$0.day <= maxAge && !$0.id.isEmpty && $0.total != nil && $0.official && $0.firstAttempt && $0.standardConditions }
    let reconciled = Dictionary(grouping: eligible) { $0.id }.values.flatMap { records in Dictionary(grouping: records) { $0.day }.values.flatMap { group in Set(group.compactMap { $0.total }).count <= 1 ? group : [] } }
    let ordered = reconciled.sorted { ($0.day,$0.id) > ($1.day,$1.id) }
    var seen = Set<String>(), scores = [Int]()
    for e in ordered where seen.insert(e.id).inserted { if let score = e.total { scores.append(score) }; if scores.count == 3 { break } }
    guard scores.count >= 2 else { return nil }
    scores.sort(); let n = scores.count
    let center = n % 2 == 1 ? Double(scores[n/2]) : (Double(scores[n/2-1])+Double(scores[n/2]))/2
    return Benchmark(median:center, observedRange:scores[0]...scores[n-1], count:n)
}
public enum Intervention: String, Sendable { case gatherEvidence, investigateFoundation, applicationPractice, recallSupport, maintenance, investigateMixedEvidence }
// Example policy, NOT validated MCAT cutoffs. Feed comparable counts, not mixed providers.
public func intervention(recall: Counts, practice: Counts, minimumRecall: Int = 30, minimumPractice: Int = 20, recallTarget: Double = 0.85, practiceTarget: Double = 0.70) -> Intervention {
    interventionAssessment(recall: recall, practice: practice, minimumRecall: minimumRecall, minimumPractice: minimumPractice, recallTarget: recallTarget, practiceTarget: practiceTarget).intervention
}
// How strongly one component's evidence supports a judgment. `notEvaluated` means invalid policy settings.
public enum ComponentEvidence: String, Equatable, Sendable {
    case insufficientSample, belowTarget, atOrAboveTarget, uncertain, notEvaluated
}
public struct InterventionAssessment: Equatable, Sendable {
    public let intervention: Intervention
    public let recall: ComponentEvidence
    public let practice: ComponentEvidence
    // Deterministic explanation of the category, including components that were too uncertain or small to use.
    public let reasons: [String]
}
public func interventionAssessment(recall: Counts, practice: Counts, minimumRecall: Int = 30, minimumPractice: Int = 20, recallTarget: Double = 0.85, practiceTarget: Double = 0.70) -> InterventionAssessment {
    guard minimumRecall > 0, minimumPractice > 0, (0...1).contains(recallTarget), (0...1).contains(practiceTarget) else {
        return InterventionAssessment(intervention: .gatherEvidence, recall: .notEvaluated, practice: .notEvaluated,
                                      reasons: ["Policy settings are invalid, so no recommendation was generated."])
    }
    let recallEvidence = componentEvidence(recall, minimum: minimumRecall, target: recallTarget)
    let practiceEvidence = componentEvidence(practice, minimum: minimumPractice, target: practiceTarget)
    let category: Intervention
    switch (recallEvidence, practiceEvidence) {
    case (.insufficientSample, _), (_, .insufficientSample): category = .gatherEvidence
    case (.belowTarget, .belowTarget): category = .investigateFoundation
    case (.atOrAboveTarget, .belowTarget): category = .applicationPractice
    case (.belowTarget, .atOrAboveTarget): category = .recallSupport
    case (.atOrAboveTarget, .atOrAboveTarget): category = .maintenance
    default: category = .investigateMixedEvidence
    }
    return InterventionAssessment(
        intervention: category, recall: recallEvidence, practice: practiceEvidence,
        reasons: [
            componentReason("Recall", recall, minimum: minimumRecall, target: recallTarget, recallEvidence),
            componentReason("Practice", practice, minimum: minimumPractice, target: practiceTarget, practiceEvidence),
            "Thresholds are example policy, not validated MCAT cutoffs; the category describes these observed counts only."
        ])
}
private func componentEvidence(_ counts: Counts, minimum: Int, target: Double) -> ComponentEvidence {
    guard counts.total >= minimum, let interval = counts.wilson95 else { return .insufficientSample }
    if interval.upperBound < target { return .belowTarget }
    if interval.lowerBound >= target { return .atOrAboveTarget }
    return .uncertain
}
private func componentReason(_ name: String, _ counts: Counts, minimum: Int, target: Double, _ evidence: ComponentEvidence) -> String {
    let targetText = String(format: "%.1f%%", target * 100)
    guard evidence != .insufficientSample, let rate = counts.rate, let interval = counts.wilson95 else {
        return "\(name): \(counts.total) attempts, below the minimum of \(minimum), so evidence is insufficient."
    }
    let position = evidence == .belowTarget ? "entirely below" : evidence == .atOrAboveTarget ? "entirely at or above" : "straddles"
    return "\(name): \(counts.correct)/\(counts.total) (\(String(format: "%.1f%%", rate * 100))), 95% interval "
        + String(format: "%.1f–%.1f%%", interval.lowerBound * 100, interval.upperBound * 100)
        + ", \(position) the \(targetText) target."
}
public struct Day: Codable, Equatable, Sendable {
    public let index: Int; public let capacity: Int; public let reserved: Int; public let rest: Bool
    public init(index: Int, capacity: Int, reserved: Int = 0, rest: Bool = false) { self.index=index; self.capacity=capacity; self.reserved=reserved; self.rest=rest }
}
public struct Task: Codable, Equatable, Sendable {
    public let id: String; public let minutes: Int; public let earliest: Int; public let deadline: Int; public let priority: Int; public let splittable: Bool
    public init(id: String, minutes: Int, earliest: Int, deadline: Int, priority: Int, splittable: Bool = true) { self.id=id; self.minutes=minutes; self.earliest=earliest; self.deadline=deadline; self.priority=priority; self.splittable=splittable }
}
public struct Allocation: Codable, Equatable, Sendable { public let task: String; public let day: Int; public let minutes: Int }
public struct Remainder: Codable, Equatable, Sendable { public let task: String; public let minutes: Int }
public struct Plan: Codable, Equatable, Sendable { public let allocations: [Allocation]; public let unplaced: [Remainder]; public let warnings: [String] }
public enum PlanError: Error { case invalidInput }
// Deadline-aware greedy BASELINE, not a complete constraint solver. Reserve protected work first.
// Input tasks are outstanding work only; pin completed/current commitments outside the solver.
// An empty day list is valid: nothing can be placed, so every task is reported as unplaced.
// If the baseline leaves work unplaced, a fixed set of alternate orderings is tried. One is kept only if
// no task has more unplaced minutes than under the baseline and at least one task has fewer.
// A final bounded repair can move one placed atomic block to make room for one unplaced atomic block.
func dayConflictWarnings(_ day: Day) -> [String] {
    var warnings = [String]()
    if day.rest && day.reserved > 0 { warnings.append("Day \(day.index): protected rest conflicts with reserved work; review manually.") }
    if day.reserved > day.capacity { warnings.append("Day \(day.index): reserved work exceeds capacity by \(day.reserved-day.capacity) minutes.") }
    return warnings
}
public func plan(days: [Day], tasks: [Task]) throws -> Plan {
    guard Set(days.map(\.index)).count == days.count, Set(tasks.map(\.id)).count == tasks.count,
          days.allSatisfy({$0.index >= 0 && $0.capacity >= 0 && $0.reserved >= 0}),
          tasks.allSatisfy({ !$0.id.isEmpty && $0.minutes > 0 && $0.earliest >= 0 && $0.deadline >= $0.earliest }) else { throw PlanError.invalidInput }
    let sortedDays = days.sorted {$0.index < $1.index}
    var warnings = [String](), initialCapacity = [Int:Int]()
    for d in sortedDays {
        warnings.append(contentsOf: dayConflictWarnings(d))
        initialCapacity[d.index] = d.rest ? 0 : max(0,d.capacity-d.reserved)
    }
    var chosen = greedy(sortedDays: sortedDays, capacity: initialCapacity, tasks: tasks, order: baselineOrder)
    if !chosen.unplaced.isEmpty {
        let baseline = unplacedByTask(chosen.unplaced)
        let alternates: [(Task, Task) -> Bool] = [deadlineAtomicPriorityOrder, deadlineAtomicLargestOrder, atomicDeadlineOrder]
        for order in alternates {
            let candidate = greedy(sortedDays: sortedDays, capacity: initialCapacity, tasks: tasks, order: order)
            let unplacedNow = unplacedByTask(candidate.unplaced)
            let noRegression = tasks.allSatisfy { unplacedNow[$0.id, default: 0] <= baseline[$0.id, default: 0] }
            let improves = tasks.contains { unplacedNow[$0.id, default: 0] < baseline[$0.id, default: 0] }
            if noRegression && improves { chosen = candidate; break }
        }
    }
    if let repair = findAtomicRelocation(
        days: sortedDays, tasks: tasks, capacity: initialCapacity,
        allocations: chosen.allocations, unplaced: chosen.unplaced
    ) {
        let blocker = chosen.allocations[repair.blockerIndex]
        let rescued = chosen.unplaced.remove(at: repair.remainderIndex)
        chosen.allocations[repair.blockerIndex] = Allocation(
            task: blocker.task, day: repair.destination, minutes: blocker.minutes)
        chosen.allocations.append(Allocation(task: rescued.task, day: blocker.day, minutes: rescued.minutes))
    }
    if !chosen.unplaced.isEmpty { warnings.append("Greedy baseline left work unplaced. Review constraints, reorder tasks or use a solver; this does not prove infeasibility.") }
    return Plan(allocations:chosen.allocations,unplaced:chosen.unplaced,warnings:warnings)
}

private struct AtomicRelocation {
    let remainderIndex: Int
    let blockerIndex: Int
    let destination: Int
}

private func findAtomicRelocation(
    days: [Day], tasks: [Task], capacity: [Int: Int],
    allocations: [Allocation], unplaced: [Remainder]
) -> AtomicRelocation? {
    guard !unplaced.isEmpty, !allocations.isEmpty, days.count > 1 else { return nil }
    let atomic = Dictionary(uniqueKeysWithValues: tasks.lazy.filter { !$0.splittable }.map { ($0.id, $0) })
    let requests = unplaced.enumerated().compactMap { index, remainder in
        atomic[remainder.task].map { (index: index, task: $0) }
    }.sorted { baselineOrder($0.task, $1.task) }
    guard !requests.isEmpty else { return nil }

    var free = capacity
    for row in allocations { free[row.day, default: 0] -= row.minutes }
    let mostFree = free.values.max() ?? 0
    // Test the smallest viable move first. A block sized to exactly fill a day is valid.
    let blockers = allocations.enumerated().compactMap { index, row in
        atomic[row.task].flatMap { task in
            row.minutes <= mostFree ? (index: index, row: row, task: task) : nil
        }
    }.sorted {
        ($0.row.minutes, $0.row.day, $0.row.task) < ($1.row.minutes, $1.row.day, $1.row.task)
    }
    // Count both blocker and destination inspections, including rejected windows. Commit at most one move.
    var remainingChecks = 4_096
    for request in requests {
        for blocker in blockers {
            guard remainingChecks > 0 else { return nil }
            remainingChecks -= 1
            let source = blocker.row.day
            guard (request.task.earliest...request.task.deadline).contains(source),
                  request.task.minutes - free[source, default: 0] <= blocker.row.minutes
            else { continue }
            for day in days {
                guard remainingChecks > 0 else { return nil }
                remainingChecks -= 1
                guard day.index != source,
                      (blocker.task.earliest...blocker.task.deadline).contains(day.index),
                      free[day.index, default: 0] >= blocker.row.minutes
                else { continue }
                return AtomicRelocation(remainderIndex: request.index, blockerIndex: blocker.index,
                                        destination: day.index)
            }
        }
    }
    return nil
}

private func greedy(sortedDays: [Day], capacity initialCapacity: [Int:Int], tasks: [Task], order: (Task, Task) -> Bool) -> (allocations: [Allocation], unplaced: [Remainder]) {
    var capacity = initialCapacity, allocations = [Allocation](), unplaced = [Remainder]()
    for task in tasks.sorted(by: order) {
        var remaining = task.minutes
        for d in sortedDays where d.index >= task.earliest && d.index <= task.deadline && remaining > 0 {
            let free = capacity[d.index, default: 0]
            if !task.splittable && free < remaining { continue }
            let used = min(remaining,free)
            if used > 0 { allocations.append(Allocation(task:task.id,day:d.index,minutes:used)); capacity[d.index]=free-used; remaining -= used }
        }
        if remaining > 0 { unplaced.append(Remainder(task:task.id,minutes:remaining)) }
    }
    return (allocations, unplaced)
}

private func unplacedByTask(_ remainders: [Remainder]) -> [String: Int] {
    Dictionary(uniqueKeysWithValues: remainders.map { ($0.task, $0.minutes) })
}

private func baselineOrder(_ a: Task, _ b: Task) -> Bool {
    if a.deadline != b.deadline { return a.deadline < b.deadline }
    if a.priority != b.priority { return a.priority > b.priority }
    if a.splittable != b.splittable { return !a.splittable }
    return a.id < b.id
}

private func deadlineAtomicPriorityOrder(_ a: Task, _ b: Task) -> Bool {
    if a.deadline != b.deadline { return a.deadline < b.deadline }
    if a.splittable != b.splittable { return !a.splittable }
    if a.priority != b.priority { return a.priority > b.priority }
    return a.id < b.id
}

private func deadlineAtomicLargestOrder(_ a: Task, _ b: Task) -> Bool {
    if a.deadline != b.deadline { return a.deadline < b.deadline }
    if a.splittable != b.splittable { return !a.splittable }
    if a.minutes != b.minutes { return a.minutes > b.minutes }
    if a.priority != b.priority { return a.priority > b.priority }
    return a.id < b.id
}

private func atomicDeadlineOrder(_ a: Task, _ b: Task) -> Bool {
    if a.splittable != b.splittable { return !a.splittable }
    if a.deadline != b.deadline { return a.deadline < b.deadline }
    if a.priority != b.priority { return a.priority > b.priority }
    return a.id < b.id
}

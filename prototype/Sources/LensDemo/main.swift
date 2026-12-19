import LensCore
import Foundation

// All values are synthetic. The report describes observed counts; it does not measure learning.

func describe(_ counts: Counts?) -> String {
    guard let counts else { return "no records" }
    guard let rate = counts.rate else { return "0 attempts, accuracy not defined" }
    return "\(counts.correct)/\(counts.total) (" + String(format: "%.1f%%", rate * 100) + ")"
}

func describeChange(_ trend: PracticeScopeTrend) -> String {
    if let change = trend.percentagePointChange {
        let qualifier = trend.evidence == .overlappingIntervals ? "; confidence intervals overlap, so this comparison alone does not establish a reliable change" : ""
        return "change " + String(format: "%+.1f", change) + " pp (\(trend.outcome.rawValue))" + qualifier
    }
    switch trend.outcome {
    case .notComparable: return "change not reported: attempt type unknown, so records are not comparable"
    default: return "change not reported: needs attempts in both periods"
    }
}

print("MCAT Lens — synthetic weekly practice report (NOT personal data)")
print("Descriptive only: observed counts in two equal 7-day windows. Not a learning gain, cause, mastery estimate, score prediction, or FSRS result.")

// MARK: Practice evidence

let previous = PracticePeriod(firstDay: 0, lastDay: 6)!
let current = PracticePeriod(firstDay: 7, lastDay: 13)!

let scopeA = PracticeScope(provider: "QBankA", topic: "Biochem", attempt: .first, timing: .timed)
let scopeB = PracticeScope(provider: "QBankB", topic: "Biochem", attempt: .first, timing: .timed)
let aPrev = Counts(45, 50)!, aCur = Counts(10, 10)!
let bPrev = Counts(3, 10)!, bCur = Counts(16, 40)!

let records = [
    PracticeRecord(id: "a-prev-1", day: 2, scope: scopeA, counts: Counts(20, 25)!),
    PracticeRecord(id: "a-prev-2", day: 5, scope: scopeA, counts: Counts(25, 25)!),
    PracticeRecord(id: "a-curr-1", day: 8, scope: scopeA, counts: aCur),
    PracticeRecord(id: "b-prev-1", day: 4, scope: scopeB, counts: bPrev),
    PracticeRecord(id: "b-curr-1", day: 9, scope: scopeB, counts: Counts(10, 25)!),
    PracticeRecord(id: "b-curr-2", day: 12, scope: scopeB, counts: Counts(6, 15)!),
    // Attempted in the earlier period only: missing current evidence, not zero accuracy.
    PracticeRecord(id: "m-prev-1", day: 3,
                   scope: PracticeScope(provider: "QBankA", topic: "Biochem", attempt: .repeated, timing: .untimed),
                   counts: Counts(8, 12)!),
    // Zero correct is a real observation, distinct from missing evidence.
    PracticeRecord(id: "z-prev-1", day: 6,
                   scope: PracticeScope(provider: "QBankB", topic: "Physics", attempt: .first, timing: .timed),
                   counts: Counts(0, 8)!),
    PracticeRecord(id: "z-curr-1", day: 10,
                   scope: PracticeScope(provider: "QBankB", topic: "Physics", attempt: .first, timing: .timed),
                   counts: Counts(2, 8)!),
    // Unspecified topic and unknown timing stay separate scopes; this one has zero attempts.
    PracticeRecord(id: "u-curr-1", day: 13,
                   scope: PracticeScope(provider: "SelfQuiz", topic: nil, attempt: .first, timing: .unknown),
                   counts: Counts(0, 0)!),
    // Unknown attempt type: counts are shown, but no numerical change is reported.
    PracticeRecord(id: "n-prev-1", day: 1,
                   scope: PracticeScope(provider: "PaperSet", topic: "CARS", attempt: .unknown, timing: .timed),
                   counts: Counts(5, 10)!),
    PracticeRecord(id: "n-curr-1", day: 9,
                   scope: PracticeScope(provider: "PaperSet", topic: "CARS", attempt: .unknown, timing: .timed),
                   counts: Counts(6, 10)!),
]

print("\n1. Practice evidence, days 0–6 vs days 7–13 (per scope)")
for trend in try practiceTrend(records: records, previous: previous, current: current) {
    print("• \(trend.scope.provider) · \(trend.scope.topic ?? "topic unspecified") · attempt: \(trend.scope.attempt.rawValue) · timing: \(trend.scope.timing.rawValue)")
    print("    days 0–6: \(describe(trend.previous)); days 7–13: \(describe(trend.current))")
    print("    \(describeChange(trend))")
}

// Shows why the report never pools providers: each provider improves, yet pooled accuracy falls.
let pooledPrev = aPrev.combined(with: bPrev)!, pooledCur = aCur.combined(with: bCur)!
print("\nWhy no pooled total: QBankA and QBankB each improved by +10.0 pp, but combined counts fell from \(describe(pooledPrev)) to \(describe(pooledCur)) because the attempt mix shifted toward QBankB. The combined figure is shown only to explain this counterexample; it is not a trend.")

// MARK: Next-study suggestion

let assessment = interventionAssessment(recall: Counts(470, 500)!, practice: Counts(26, 50)!)
print("\n2. Next-study suggestion (fabricated scenario, not derived from the data above)")
print("Recall 470/500, practice 26/50 → category: \(assessment.intervention.rawValue)")
for reason in assessment.reasons { print("• \(reason)") }
print("This is a suggestion requiring investigation or your judgment, not a conclusion.")

// MARK: Exam benchmark

let exams = [
    Exam(id: "FL1", day: 80, sections: [129, 128, 129, 130], official: true, firstAttempt: true, standardConditions: true),
    Exam(id: "FL2", day: 87, sections: [130, 129, 130, 131], official: true, firstAttempt: true, standardConditions: true),
]
if let summary = benchmark(exams, asOf: 90) {
    print(String(format: "Recent official exam benchmark: median %.1f, observed range %ld–%ld, n=%ld", summary.median,
                 summary.observedRange.lowerBound, summary.observedRange.upperBound, summary.count))
    print("Descriptive only: not a prediction interval or score prediction.")
}

// MARK: Study allocation

let tasks = [
    Task(id: "Kaplan circuits", minutes: 120, earliest: 0, deadline: 3, priority: 2),
    Task(id: "Remediation", minutes: 60, earliest: 0, deadline: 4, priority: 4),
    Task(id: "Passage drills", minutes: 40, earliest: 2, deadline: 4, priority: 3),
    Task(id: "Physics review", minutes: 40, earliest: 3, deadline: 3, priority: 1),
]
// Protected commitments are fixed inputs; each day's reserved minutes must equal their sum.
let commitments = [
    StudyCommitment(id: "review-d0", day: 0, minutes: 30, kind: .review),
    StudyCommitment(id: "cars-d2", day: 2, minutes: 45, kind: .cars),
    StudyCommitment(id: "practice-d3", day: 3, minutes: 60, kind: .practice),
]
let days = [
    Day(index: 0, capacity: 150, reserved: 30),
    Day(index: 1, capacity: 150, reserved: 0, rest: true),
    Day(index: 2, capacity: 150, reserved: 45),
    Day(index: 3, capacity: 150, reserved: 60),
    Day(index: 4, capacity: 150, reserved: 0),
]
let accepted = try plan(days: days, tasks: tasks)

print("\n3. Study allocation for days 0–4 (protected work + planner output)")
for day in days.sorted(by: { $0.index < $1.index }) {
    let protected = commitments.filter { $0.day == day.index }.map { "\($0.id) \($0.minutes)m (protected)" }
    let flexible = accepted.allocations.filter { $0.day == day.index }.map { "\($0.task) \($0.minutes)m" }
    let label = day.rest ? "rest day" : "\(day.capacity)m capacity"
    let items = (protected + flexible).joined(separator: "; ")
    print("Day \(day.index) (\(label)): \(items.isEmpty ? "nothing scheduled" : items)")
}
for remainder in accepted.unplaced { print("Unplaced: \(remainder.task), \(remainder.minutes)m") }
for warning in accepted.warnings { print("Warning:", warning) }

// What-if: shortening day 3 below its protected practice block.
let preview = try previewStudyDayChange(
    days: days, tasks: tasks, accepted: accepted, commitments: commitments,
    change: StudyDayChange(day: 3, capacity: 50))
print("\nWhat-if: cut day 3 to 50 minutes")
for conflict in preview.conflicts {
    switch conflict {
    case let .protectedWorkOnRestDay(day, minutes):
        print("Conflict: \(minutes)m protected work on rest day \(day)")
    case let .protectedWorkOverCapacity(day, excessMinutes):
        print("Conflict: day \(day) protected work exceeds capacity by \(excessMinutes)m")
    }
}
for allocation in preview.proposed.allocations.filter({ $0.day >= 3 }) {
    print("Proposed: day \(allocation.day) — \(allocation.task) \(allocation.minutes)m")
}
for remainder in preview.proposed.unplaced { print("Proposed unplaced: \(remainder.task), \(remainder.minutes)m") }
print("Decision for you: move or keep the practice block, or accept the shortfall. This is a planner suggestion, not a verified schedule.")
for limitation in preview.limitations { print("Limitation:", limitation) }

print("\n4. Study priorities from the what-if (fabricated areas; unplaced work from the preview)")
let guidance = try studyPriorities(
    areas: [
        StudyArea(id: "application", recall: Counts(470, 500)!, practice: Counts(26, 50)!),
        StudyArea(id: "passage drills", recall: Counts(195, 200)!, practice: Counts(95, 100)!),
    ],
    unplaced: preview.proposed.unplaced)
for priority in guidance {
    print("\(priority.kind): \(priority.id)")
    for reason in priority.reasons { print("  - \(reason)") }
}

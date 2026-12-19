import Testing

@testable import LensCore

// Seeded regression suite for the deterministic planner and study-day preview.
//
// Every case is generated from (suiteSeed, caseIndex). To reproduce a failure, rerun the same
// case: the failure message includes the seed in hex, the case index and the exact inputs.
// Invariants are checked independently from the production code where practical.

private let plannerSeed: UInt64 = 0xE06_2026_1221
private let previewSeed: UInt64 = 0xE06_2026_1222

private struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }

    mutating func coin(odds: Int) -> Bool {
        int(1...odds) == 1
    }

    mutating func shuffle<T>(_ items: [T]) -> [T] {
        var out = items
        guard out.count > 1 else { return out }
        for i in stride(from: out.count - 1, through: 1, by: -1) {
            out.swapAt(i, int(0...i))
        }
        return out
    }
}

private func caseSeed(_ seed: UInt64, _ index: Int) -> UInt64 {
    seed &+ UInt64(index) &* 0x9E37_79B9_7F4A_7C15
}

private struct PlannerScenario {
    let days: [Day]
    let tasks: [Task]
    let commitments: [StudyCommitment]

    var description: String {
        let dayText = days.map {
            "Day(index:\($0.index),capacity:\($0.capacity),reserved:\($0.reserved),rest:\($0.rest))"
        }.joined(separator: ",")
        let taskText = tasks.map {
            "Task(id:\($0.id),minutes:\($0.minutes),earliest:\($0.earliest),deadline:\($0.deadline),priority:\($0.priority),splittable:\($0.splittable))"
        }.joined(separator: ",")
        return "days:[\(dayText)] tasks:[\(taskText)]"
    }
}

private func makeCommitments(days: [Day]) -> [StudyCommitment] {
    let kinds: [StudyCommitment.Kind] = [.completed, .locked, .review, .cars, .practice]
    var result: [StudyCommitment] = []
    for (offset, day) in days.enumerated() where day.reserved > 0 {
        result.append(
            StudyCommitment(
                id: "C-\(day.index)-0", day: day.index, minutes: day.reserved,
                kind: kinds[offset % kinds.count]))
    }
    return result
}

private func makeScenario(seed: UInt64, index: Int, minDays: Int = 0) -> PlannerScenario {
    var rng = SplitMix64(seed: caseSeed(seed, index))
    let dayCount = rng.int(minDays...8)
    let chosenIndices = rng.shuffle(Array(0...12)).prefix(dayCount)
    var days: [Day] = []
    for dayIndex in chosenIndices {
        let capacity = rng.int(0...180)
        let rest = rng.coin(odds: 5)
        let reserved: Int
        switch rng.int(0...4) {
        case 0:
            reserved = rng.int(capacity...(capacity + 30))
        case 1 where !rest:
            reserved = 0
        default:
            reserved = rest ? rng.int(0...min(capacity + 30, 90)) : rng.int(0...capacity)
        }
        days.append(Day(index: dayIndex, capacity: capacity, reserved: reserved, rest: rest))
    }
    let taskCount = rng.int(0...6)
    var tasks: [Task] = []
    for taskOffset in 0..<taskCount {
        let earliest = rng.int(0...10)
        let deadline = earliest + rng.int(0...4)
        tasks.append(
            Task(
                id: "T\(taskOffset)", minutes: rng.int(1...180), earliest: earliest,
                deadline: deadline, priority: rng.int(0...3),
                splittable: rng.int(0...2) != 0))
    }
    return PlannerScenario(days: days, tasks: tasks, commitments: makeCommitments(days: days))
}

private func makeChange(days: [Day], seed: UInt64, index: Int) -> StudyDayChange {
    var rng = SplitMix64(seed: caseSeed(seed, index) ^ 0xA11C_E5EE_D00D)
    let target = days[rng.int(0...days.count - 1)].index
    let capacity = rng.int(0...220)
    let rest: Bool?
    switch rng.int(0...3) {
    case 0: rest = true
    case 1: rest = false
    default: rest = nil
    }
    return StudyDayChange(day: target, capacity: capacity, rest: rest)
}

private func revisedDays(_ days: [Day], change: StudyDayChange) -> [Day] {
    days.map { day in
        day.index == change.day
            ? Day(index: day.index, capacity: change.capacity, reserved: day.reserved, rest: change.rest ?? day.rest)
            : day
    }.sorted { $0.index < $1.index }
}

// Independent legality check computed from the public contract, not from the allocator.
private func legalityViolations(
    allocations: [Allocation], unplaced: [Remainder], days: [Day], tasks: [Task]
) -> [String] {
    var issues: [String] = []
    let dayByIndex = Dictionary(uniqueKeysWithValues: days.map { ($0.index, $0) })
    let taskByID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })

    var usedByDay: [Int: Int] = [:]
    var placedByTask: [String: Int] = [:]
    var rowsByTask: [String: [Allocation]] = [:]
    for row in allocations {
        guard row.minutes > 0 else {
            issues.append("non-positive allocation \(row)")
            continue
        }
        guard let day = dayByIndex[row.day] else {
            issues.append("allocation on unknown day \(row)")
            continue
        }
        guard let task = taskByID[row.task] else {
            issues.append("allocation for unknown task \(row)")
            continue
        }
        guard (task.earliest...task.deadline).contains(row.day) else {
            issues.append("allocation outside task window \(row)")
            continue
        }
        guard !day.rest else {
            issues.append("allocation on rest day \(row)")
            continue
        }
        usedByDay[row.day, default: 0] += row.minutes
        placedByTask[row.task, default: 0] += row.minutes
        rowsByTask[row.task, default: []].append(row)
    }

    for day in days {
        let available = day.rest ? 0 : max(0, day.capacity - day.reserved)
        let used = usedByDay[day.index, default: 0]
        if used > available {
            issues.append("day \(day.index) uses \(used) over available \(available)")
        }
    }
    for row in unplaced {
        guard row.minutes > 0 else {
            issues.append("non-positive unplaced remainder \(row)")
            continue
        }
        guard taskByID[row.task] != nil else {
            issues.append("unplaced remainder for unknown task \(row)")
            continue
        }
    }
    let unplacedCounts = Dictionary(grouping: unplaced, by: \.task).mapValues(\.count)
    for (taskID, count) in unplacedCounts where count > 1 {
        issues.append("task \(taskID) has \(count) unplaced remainders")
    }
    for task in tasks {
        let placed = placedByTask[task.id, default: 0]
        let remaining = unplaced.first { $0.task == task.id }?.minutes ?? 0
        if placed + remaining != task.minutes {
            issues.append(
                "task \(task.id) placed \(placed) + unplaced \(remaining) != requested \(task.minutes)")
        }
        if !task.splittable {
            let rows = rowsByTask[task.id, default: []]
            if rows.count > 1 {
                issues.append("atomic task \(task.id) split across \(rows.count) rows")
            }
            if let row = rows.first, row.minutes != task.minutes {
                issues.append("atomic task \(task.id) placed partially as \(row.minutes) minutes")
            }
            if !rows.isEmpty && remaining > 0 {
                issues.append("atomic task \(task.id) is both placed and unplaced")
            }
        }
    }
    return issues
}

private func warningViolations(_ plan: Plan, days: [Day]) -> [String] {
    var issues: [String] = []
    let lowered = plan.warnings.map { $0.lowercased() }
    let unplacedWarningCount = lowered.filter { $0.contains("does not prove infeasibility") }.count
    if plan.unplaced.isEmpty && unplacedWarningCount != 0 {
        issues.append("unplaced warning present with no unplaced work")
    }
    if !plan.unplaced.isEmpty && unplacedWarningCount != 1 {
        issues.append("expected one unplaced warning, got \(unplacedWarningCount)")
    }
    var expectedCount = plan.unplaced.isEmpty ? 0 : 1
    for day in days {
        if day.rest && day.reserved > 0 {
            expectedCount += 1
            let found = lowered.contains {
                $0.contains("day \(day.index):") && $0.contains("rest") && $0.contains("reserved")
            }
            if !found { issues.append("missing rest/reserved warning for day \(day.index)") }
        }
        if day.reserved > day.capacity {
            expectedCount += 1
            let excess = day.reserved - day.capacity
            let found = lowered.contains {
                $0.contains("day \(day.index):") && $0.contains("exceeds capacity")
                    && $0.contains("\(excess) minutes")
            }
            if !found { issues.append("missing over-reservation warning for day \(day.index)") }
        }
    }
    if plan.warnings.count != expectedCount {
        issues.append("expected \(expectedCount) warnings, got \(plan.warnings.count): \(plan.warnings)")
    }
    return issues
}

struct PlannerReliabilityPropertyTests {
    @Test func plannerConservesWorkAndRespectsConstraintsAcrossSeededCases() throws {
        let caseCount = 500
        let seedText = String(plannerSeed, radix: 16)
        for index in 0..<caseCount {
            let scenario = makeScenario(seed: plannerSeed, index: index)
            let context = "planner seed=\(seedText) case=\(index) \(scenario.description)"
            let result: Plan
            do {
                result = try plan(days: scenario.days, tasks: scenario.tasks)
            } catch {
                Issue.record("\(context): plan threw \(error)")
                continue
            }

            let issues = legalityViolations(
                allocations: result.allocations, unplaced: result.unplaced,
                days: scenario.days, tasks: scenario.tasks)
            #expect(issues.isEmpty, "\(context): \(issues)")

            let warningIssues = warningViolations(result, days: scenario.days)
            #expect(warningIssues.isEmpty, "\(context): \(warningIssues)")

            do {
                try validateStudyPlan(
                    days: scenario.days, tasks: scenario.tasks, accepted: result,
                    commitments: scenario.commitments)
            } catch {
                Issue.record("\(context): produced plan failed validation: \(error)")
            }

            var shuffleRng = SplitMix64(seed: caseSeed(plannerSeed, index) ^ 0x5EED)
            let reordered: Plan
            do {
                reordered = try plan(
                    days: shuffleRng.shuffle(scenario.days),
                    tasks: shuffleRng.shuffle(scenario.tasks))
            } catch {
                Issue.record("\(context): reordered plan threw \(error)")
                continue
            }
            #expect(reordered == result, "\(context): output depends on input order")
        }
    }

    @Test func plannerRejectsMutatedInvalidInputsAcrossSeededCases() {
        let caseCount = 100
        let seedText = String(plannerSeed, radix: 16)
        for index in 0..<caseCount {
            let scenario = makeScenario(seed: plannerSeed, index: index)
            let context = "invalid seed=\(seedText) case=\(index) \(scenario.description)"

            var invalidDays: [[Day]] = [
                scenario.days + [Day(index: (scenario.days.map(\.index).max() ?? 0) + 1, capacity: -1)],
                scenario.days + [Day(index: -1, capacity: 60)],
                scenario.days + [Day(index: 99, capacity: 60, reserved: -1)],
            ]
            if let duplicate = scenario.days.first {
                invalidDays.append(scenario.days + [Day(index: duplicate.index, capacity: 60)])
            }
            for days in invalidDays {
                do {
                    _ = try plan(days: days, tasks: scenario.tasks)
                    Issue.record("\(context): accepted invalid days \(days)")
                } catch PlanError.invalidInput {
                } catch {
                    Issue.record("\(context): unexpected error \(error)")
                }
            }

            var invalidTasks: [[Task]] = [
                scenario.tasks + [Task(id: "zero", minutes: 0, earliest: 0, deadline: 0, priority: 1)],
                scenario.tasks + [Task(id: "neg", minutes: -5, earliest: 0, deadline: 0, priority: 1)],
                scenario.tasks + [Task(id: "", minutes: 10, earliest: 0, deadline: 0, priority: 1)],
                scenario.tasks + [Task(id: "early", minutes: 10, earliest: -1, deadline: 0, priority: 1)],
                scenario.tasks + [Task(id: "reversed", minutes: 10, earliest: 2, deadline: 1, priority: 1)],
            ]
            if let existing = scenario.tasks.first {
                invalidTasks.append(
                    scenario.tasks + [Task(id: existing.id, minutes: 10, earliest: 0, deadline: 0, priority: 1)])
            }
            for tasks in invalidTasks {
                do {
                    _ = try plan(days: scenario.days, tasks: tasks)
                    Issue.record("\(context): accepted invalid tasks \(tasks)")
                } catch PlanError.invalidInput {
                } catch {
                    Issue.record("\(context): unexpected error \(error)")
                }
            }
        }
    }

    @Test func previewPreservesEarlierWorkAndConservesMinutesAcrossSeededCases() throws {
        let caseCount = 250
        let seedText = String(previewSeed, radix: 16)
        for index in 0..<caseCount {
            let scenario = makeScenario(seed: previewSeed, index: index, minDays: 1)
            let change = makeChange(days: scenario.days, seed: previewSeed, index: index)
            let context =
                "preview seed=\(seedText) case=\(index) change=\(change) \(scenario.description)"
            let accepted: Plan
            do {
                accepted = try plan(days: scenario.days, tasks: scenario.tasks)
            } catch {
                Issue.record("\(context): accepted plan threw \(error)")
                continue
            }
            let preview: StudyDayPreview
            do {
                preview = try previewStudyDayChange(
                    days: scenario.days, tasks: scenario.tasks, accepted: accepted,
                    commitments: scenario.commitments, change: change)
            } catch {
                Issue.record("\(context): preview threw \(error)")
                continue
            }

            #expect(preview.original == accepted, "\(context): original was altered")

            let expectedCommitments = scenario.commitments.sorted { ($0.day, $0.id) < ($1.day, $1.id) }
            #expect(preview.commitments == expectedCommitments, "\(context): commitments changed")

            let revised = revisedDays(scenario.days, change: change)
            var expectedConflicts: [StudyDayPreview.Conflict] = []
            for day in revised {
                if day.rest && day.reserved > 0 {
                    expectedConflicts.append(.protectedWorkOnRestDay(day: day.index, minutes: day.reserved))
                }
                if day.reserved > day.capacity {
                    expectedConflicts.append(
                        .protectedWorkOverCapacity(day: day.index, excessMinutes: day.reserved - day.capacity))
                }
            }
            #expect(preview.conflicts == expectedConflicts, "\(context): conflicts mismatch")

            let earlier = accepted.allocations.filter { $0.day < change.day }
            #expect(
                Array(preview.proposed.allocations.prefix(earlier.count)) == earlier,
                "\(context): earlier accepted allocations were not preserved unchanged")

            let issues = legalityViolations(
                allocations: preview.proposed.allocations, unplaced: preview.proposed.unplaced,
                days: revised, tasks: scenario.tasks)
            #expect(issues.isEmpty, "\(context): \(issues)")

            do {
                try validateStudyPlan(
                    days: revised, tasks: scenario.tasks, accepted: preview.proposed,
                    commitments: scenario.commitments)
            } catch {
                Issue.record("\(context): proposed plan failed validation: \(error)")
            }

            // Warning propagation covers protected conflicts on every revised day plus unplaced work.
            let warningIssues = warningViolations(preview.proposed, days: revised)
            #expect(warningIssues.isEmpty, "\(context): \(warningIssues)")

            var shuffleRng = SplitMix64(seed: caseSeed(previewSeed, index) ^ 0x5EED)
            do {
                let replay = try previewStudyDayChange(
                    days: shuffleRng.shuffle(scenario.days),
                    tasks: shuffleRng.shuffle(scenario.tasks),
                    accepted: accepted,
                    commitments: shuffleRng.shuffle(scenario.commitments),
                    change: change)
                #expect(replay == preview, "\(context): preview depends on input order")
            } catch {
                Issue.record("\(context): reordered preview threw \(error)")
            }
        }
    }
}


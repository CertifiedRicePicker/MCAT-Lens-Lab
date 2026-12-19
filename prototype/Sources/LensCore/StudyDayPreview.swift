public struct StudyCommitment: Codable, Equatable, Sendable {
    public enum Kind: Codable, Equatable, Sendable {
        case completed, locked, review, cars, practice
    }

    public let id: String
    public let day: Int
    public let minutes: Int
    public let kind: Kind

    public init(id: String, day: Int, minutes: Int, kind: Kind) {
        self.id = id
        self.day = day
        self.minutes = minutes
        self.kind = kind
    }
}

public struct StudyDayChange: Equatable, Sendable {
    public let day: Int
    public let capacity: Int
    public let rest: Bool?

    /// The confirmed total capacity. A nil rest value preserves the day's existing rest setting.
    public init(day: Int, capacity: Int, rest: Bool? = nil) {
        self.day = day
        self.capacity = capacity
        self.rest = rest
    }
}

public struct StudyDayPreview: Equatable, Sendable {
    public enum Conflict: Codable, Equatable, Sendable {
        case protectedWorkOnRestDay(day: Int, minutes: Int)
        case protectedWorkOverCapacity(day: Int, excessMinutes: Int)
    }

    public let original: Plan
    public let proposed: Plan
    /// These commitments are fixed on both sides of the preview.
    public let commitments: [StudyCommitment]
    public let conflicts: [Conflict]
    /// Inclusive synthetic day indices covering the supplied plan, which may omit days.
    public let inputWindow: ClosedRange<Int>
    public let change: StudyDayChange
    public let reasons: [String]
    public let limitations = [
        "The allocator uses daily totals and the supplied day indices and task windows.",
        "Greedy placement can leave work unplaced even when another ordering would fit."
    ]
    public let policyVersion = 1
}

/// Check a stored or proposed placement without running the allocator.
///
/// Accepts the same inputs as `plan(days:tasks:)`, including an empty day list: with no days
/// nothing can be placed, so a valid snapshot has no allocations, no reconcilable commitments
/// and every task fully unplaced.
public func validateStudyPlan(
    days: [Day], tasks: [Task], accepted: Plan, commitments: [StudyCommitment]
) throws {
    guard Set(days.map(\.index)).count == days.count,
          Set(tasks.map(\.id)).count == tasks.count,
          days.allSatisfy({ $0.index >= 0 && $0.capacity >= 0 && $0.reserved >= 0 }),
          tasks.allSatisfy({ !$0.id.isEmpty && $0.minutes > 0 && $0.earliest >= 0 && $0.deadline >= $0.earliest })
    else { throw PlanError.invalidInput }

    let taskByID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
    var unaccountedReserved = Dictionary(uniqueKeysWithValues: days.map { ($0.index, $0.reserved) })
    var commitmentIDs = Set<String>()
    for commitment in commitments {
        guard !commitment.id.isEmpty, commitmentIDs.insert(commitment.id).inserted,
              taskByID[commitment.id] == nil,
              let unaccounted = unaccountedReserved[commitment.day],
              commitment.minutes > 0, commitment.minutes <= unaccounted
        else { throw PlanError.invalidInput }
        unaccountedReserved[commitment.day] = unaccounted - commitment.minutes
    }
    guard unaccountedReserved.values.allSatisfy({ $0 == 0 }) else { throw PlanError.invalidInput }

    // Check the accepted snapshot against the old capacity and task totals before replanning.
    var free = Dictionary(uniqueKeysWithValues: days.map {
        ($0.index, $0.rest ? 0 : max(0, $0.capacity - $0.reserved))
    })
    var unaccountedWork = taskByID.mapValues(\.minutes)
    // The allocator emits one daily total per task. Day identifies its row within that task.
    var placedDays = [String: Set<Int>]()
    for allocation in accepted.allocations {
        guard let task = taskByID[allocation.task],
              placedDays[allocation.task, default: []].insert(allocation.day).inserted,
              let taskMinutes = unaccountedWork[allocation.task],
              let dayMinutes = free[allocation.day],
              (task.earliest...task.deadline).contains(allocation.day),
              allocation.minutes > 0, allocation.minutes <= dayMinutes,
              allocation.minutes <= taskMinutes, task.splittable || allocation.minutes == task.minutes
        else { throw PlanError.invalidInput }
        free[allocation.day] = dayMinutes - allocation.minutes
        unaccountedWork[allocation.task] = taskMinutes - allocation.minutes
    }
    for remainder in accepted.unplaced {
        guard remainder.minutes > 0, unaccountedWork[remainder.task] == remainder.minutes
        else { throw PlanError.invalidInput }
        unaccountedWork[remainder.task] = 0
    }
    guard unaccountedWork.values.allSatisfy({ $0 == 0 }) else { throw PlanError.invalidInput }
}

/// Preview from the effective day forward. `Day.reserved` already includes exactly the listed
/// commitments. `tasks` describe only flexible work, including prior flexible allocations in
/// `accepted` and its unplaced work. For a split task with completed or locked minutes already
/// recorded as a commitment, supply only the flexible portion under a separate stable ID.
/// Dropping the returned value rejects the preview.
public func previewStudyDayChange(
    days: [Day], tasks: [Task], accepted: Plan, commitments: [StudyCommitment],
    change: StudyDayChange
) throws -> StudyDayPreview {
    let orderedDays = days.sorted { $0.index < $1.index }
    guard let first = orderedDays.first, let last = orderedDays.last,
          let changedDay = days.first(where: { $0.index == change.day }), change.capacity >= 0
    else { throw PlanError.invalidInput }
    try validateStudyPlan(days: days, tasks: tasks, accepted: accepted, commitments: commitments)
    var outstanding = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.minutes) })
    let earlierAllocations = accepted.allocations.filter { $0.day < change.day }
    for allocation in earlierAllocations {
        outstanding[allocation.task, default: 0] -= allocation.minutes
    }

    var conflicts: [StudyDayPreview.Conflict] = []
    let revisedDays = orderedDays.map { day in
        let revised = day.index == change.day
            ? Day(index: day.index, capacity: change.capacity, reserved: day.reserved, rest: change.rest ?? day.rest)
            : day
        if revised.rest && revised.reserved > 0 {
            conflicts.append(.protectedWorkOnRestDay(day: revised.index, minutes: revised.reserved))
        }
        if revised.reserved > revised.capacity {
            conflicts.append(.protectedWorkOverCapacity(day: revised.index, excessMinutes: revised.reserved - revised.capacity))
        }
        return revised
    }
    let remainingTasks = tasks.compactMap { task -> Task? in
        guard let minutes = outstanding[task.id], minutes > 0 else { return nil }
        return Task(id: task.id, minutes: minutes, earliest: task.earliest, deadline: task.deadline,
                    priority: task.priority, splittable: task.splittable)
    }
    let allocation = try plan(days: revisedDays.filter { $0.index >= change.day }, tasks: remainingTasks)
    let earlierWarnings = revisedDays.filter { $0.index < change.day }.flatMap { dayConflictWarnings($0) }
    let proposed = Plan(allocations: earlierAllocations + allocation.allocations,
                        unplaced: allocation.unplaced, warnings: earlierWarnings + allocation.warnings)
    let reasons = [
        "Confirmed day \(change.day): capacity \(changedDay.capacity) → \(change.capacity) minutes, full rest \(changedDay.rest) → \(change.rest ?? changedDay.rest).",
        "Kept earlier allocations and protected commitments. Replanned flexible work from day \(change.day) within the remaining daily capacity."
    ]
    return StudyDayPreview(
        original: accepted, proposed: proposed,
        commitments: commitments.sorted { ($0.day, $0.id) < ($1.day, $1.id) },
        conflicts: conflicts, inputWindow: first.index...last.index, change: change, reasons: reasons
    )
}

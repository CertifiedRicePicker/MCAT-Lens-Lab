import Testing

@testable import LensCore

struct StudyDayPreviewTests {
    @Test func capacityReductionPreservesProtectedWorkAndReportsShortfall() throws {
        let days = [Day(index: 3, capacity: 100, reserved: 60)]
        let commitments = [
            StudyCommitment(id: "completed", day: 3, minutes: 10, kind: .completed),
            StudyCommitment(id: "exam-review", day: 3, minutes: 10, kind: .locked),
            StudyCommitment(id: "anki", day: 3, minutes: 15, kind: .review),
            StudyCommitment(id: "cars", day: 3, minutes: 15, kind: .cars),
            StudyCommitment(id: "practice", day: 3, minutes: 10, kind: .practice)
        ]
        let tasks = [Task(id: "chapter-remaining", minutes: 40, earliest: 3, deadline: 3, priority: 1)]
        let accepted = try plan(days: days, tasks: tasks)
        let change = StudyDayChange(day: 3, capacity: 75)

        let preview = try previewStudyDayChange(
            days: days, tasks: tasks, accepted: accepted, commitments: commitments, change: change)

        #expect(preview.original.allocations == [Allocation(task: "chapter-remaining", day: 3, minutes: 40)])
        #expect(preview.original.unplaced.isEmpty)
        #expect(preview.proposed.allocations == [Allocation(task: "chapter-remaining", day: 3, minutes: 15)])
        #expect(preview.proposed.unplaced == [Remainder(task: "chapter-remaining", minutes: 25)])
        #expect(preview.commitments == commitments.sorted { $0.id < $1.id })
        #expect(preview.conflicts.isEmpty)
        #expect(preview.inputWindow == 3...3)
        #expect(preview.change == change)
        #expect(preview.policyVersion == 1)
        #expect(!preview.reasons.isEmpty)
        #expect(!preview.limitations.isEmpty)

        // Rejection discards the proposed value. The accepted plan still has its original placement.
        #expect(accepted == preview.original)
        #expect(accepted.allocations == [Allocation(task: "chapter-remaining", day: 3, minutes: 40)])
    }

    @Test func fullRestAndOverReservationKeepCommitmentsAndReportDatedConflicts() throws {
        let days = [Day(index: 4, capacity: 100, reserved: 60), Day(index: 6, capacity: 25)]
        let tasks = [Task(id: "flex", minutes: 45, earliest: 4, deadline: 6, priority: 1)]
        let commitments = [StudyCommitment(id: "review", day: 4, minutes: 60, kind: .review)]
        let accepted = try plan(days: days, tasks: tasks)
        let preview = try previewStudyDayChange(
            days: days, tasks: tasks, accepted: accepted, commitments: commitments,
            change: StudyDayChange(day: 4, capacity: 40, rest: true))

        #expect(preview.conflicts == [
            .protectedWorkOnRestDay(day: 4, minutes: 60),
            .protectedWorkOverCapacity(day: 4, excessMinutes: 20)
        ])
        #expect(preview.commitments == commitments)
        #expect(preview.proposed.allocations == [Allocation(task: "flex", day: 6, minutes: 25)])
        #expect(preview.proposed.unplaced == [Remainder(task: "flex", minutes: 20)])
    }

    @Test func proposedWarningsIncludeEarlierDayConflicts() throws {
        let days = [Day(index: 1, capacity: 40, reserved: 60), Day(index: 3, capacity: 100)]
        let tasks = [Task(id: "flex", minutes: 20, earliest: 3, deadline: 3, priority: 1)]
        let commitments = [StudyCommitment(id: "review", day: 1, minutes: 60, kind: .review)]
        let accepted = try plan(days: days, tasks: tasks)
        #expect(accepted.warnings == ["Day 1: reserved work exceeds capacity by 20 minutes."])

        let preview = try previewStudyDayChange(
            days: days, tasks: tasks, accepted: accepted, commitments: commitments,
            change: StudyDayChange(day: 3, capacity: 10))

        #expect(preview.conflicts == [.protectedWorkOverCapacity(day: 1, excessMinutes: 20)])
        #expect(preview.proposed.unplaced == [Remainder(task: "flex", minutes: 10)])
        #expect(preview.proposed.warnings == [
            "Day 1: reserved work exceeds capacity by 20 minutes.",
            "Greedy baseline left work unplaced. Review constraints, reorder tasks or use a solver; this does not prove infeasibility."
        ])
    }

    @Test func proposedWarningsIncludeEarlierDayRestConflict() throws {
        let days = [Day(index: 1, capacity: 60, reserved: 30, rest: true), Day(index: 3, capacity: 50)]
        let tasks = [Task(id: "flex", minutes: 30, earliest: 3, deadline: 3, priority: 1)]
        let commitments = [StudyCommitment(id: "review", day: 1, minutes: 30, kind: .review)]
        let accepted = try plan(days: days, tasks: tasks)
        #expect(accepted.warnings == ["Day 1: protected rest conflicts with reserved work; review manually."])

        let preview = try previewStudyDayChange(
            days: days, tasks: tasks, accepted: accepted, commitments: commitments,
            change: StudyDayChange(day: 3, capacity: 40))

        #expect(preview.conflicts == [.protectedWorkOnRestDay(day: 1, minutes: 30)])
        #expect(preview.proposed.warnings == [
            "Day 1: protected rest conflicts with reserved work; review manually."
        ])
    }

    @Test func capacityEditsPreserveExistingFullRest() throws {
        let days = [Day(index: 4, capacity: 100, rest: true)]
        let tasks = [Task(id: "flex", minutes: 20, earliest: 4, deadline: 4, priority: 1)]
        let accepted = try plan(days: days, tasks: tasks)
        let preview = try previewStudyDayChange(
            days: days, tasks: tasks, accepted: accepted, commitments: [],
            change: StudyDayChange(day: 4, capacity: 75))

        #expect(preview.proposed == accepted)
        #expect(preview.conflicts.isEmpty)
    }

    @Test func previewKeepsEarlierAllocationsAndConservesEachTask() throws {
        let days = [Day(index: 1, capacity: 25), Day(index: 3, capacity: 50), Day(index: 5, capacity: 30)]
        let tasks = [
            Task(id: "flex", minutes: 100, earliest: 1, deadline: 5, priority: 1),
            Task(id: "atomic", minutes: 50, earliest: 3, deadline: 5, priority: 2, splittable: false)
        ]
        let baseline = try plan(days: days, tasks: tasks)
        // A valid snapshot can list a later allocation before an earlier one for the same task.
        let accepted = Plan(allocations: baseline.allocations.reversed(),
                            unplaced: baseline.unplaced, warnings: baseline.warnings)
        let preview = try previewStudyDayChange(
            days: days, tasks: tasks, accepted: accepted, commitments: [],
            change: StudyDayChange(day: 3, capacity: 35))

        #expect(preview.original == accepted)
        #expect(preview.inputWindow == 1...5)
        #expect(preview.proposed.allocations == [
            Allocation(task: "flex", day: 1, minutes: 25),
            Allocation(task: "flex", day: 3, minutes: 35),
            Allocation(task: "flex", day: 5, minutes: 30)
        ])
        #expect(preview.proposed.unplaced == [
            Remainder(task: "atomic", minutes: 50), Remainder(task: "flex", minutes: 10)
        ])
        #expect(preview.proposed.warnings.contains { $0.contains("does not prove infeasibility") })
    }

    @Test func previewMovesAtomicWorkAsAWholeWhenCapacityShrinks() throws {
        let days = [
            Day(index: 1, capacity: 20),
            Day(index: 3, capacity: 110, reserved: 20),
            Day(index: 5, capacity: 90)
        ]
        let tasks = [
            Task(id: "full-length-exam", minutes: 90, earliest: 3, deadline: 5, priority: 2, splittable: false),
            Task(id: "recall", minutes: 20, earliest: 1, deadline: 5, priority: 1)
        ]
        let commitments = [StudyCommitment(id: "locked-review", day: 3, minutes: 20, kind: .locked)]
        let accepted = try plan(days: days, tasks: tasks)
        #expect(accepted.allocations == [
            Allocation(task: "full-length-exam", day: 3, minutes: 90),
            Allocation(task: "recall", day: 1, minutes: 20)
        ])

        let preview = try previewStudyDayChange(
            days: days, tasks: tasks, accepted: accepted, commitments: commitments,
            change: StudyDayChange(day: 3, capacity: 100))

        #expect(preview.proposed.allocations == [
            Allocation(task: "recall", day: 1, minutes: 20),
            Allocation(task: "full-length-exam", day: 5, minutes: 90)
        ])
        #expect(preview.proposed.unplaced.isEmpty)
        #expect(preview.commitments == commitments)
        #expect(preview.conflicts.isEmpty)
        try validateStudyPlan(
            days: [Day(index: 1, capacity: 20), Day(index: 3, capacity: 100, reserved: 20),
                   Day(index: 5, capacity: 90)],
            tasks: tasks, accepted: preview.proposed, commitments: commitments)
    }

    @Test func previewRecoversAnExamByMovingOneTimedSection() throws {
        let days = [
            Day(index: 0, capacity: 100, reserved: 40),
            Day(index: 1, capacity: 565, reserved: 25),
            Day(index: 2, capacity: 135, reserved: 45),
            Day(index: 3, capacity: 600, rest: true)
        ]
        let tasks = [
            Task(id: "content-review", minutes: 60, earliest: 0, deadline: 0, priority: 1),
            Task(id: "timed-section", minutes: 90, earliest: 1, deadline: 2, priority: 1, splittable: false),
            Task(id: "full-length", minutes: 450, earliest: 1, deadline: 3, priority: 2, splittable: false)
        ]
        let commitments = [
            StudyCommitment(id: "cars", day: 0, minutes: 40, kind: .cars),
            StudyCommitment(id: "anki-1", day: 1, minutes: 25, kind: .review),
            StudyCommitment(id: "anki-2", day: 2, minutes: 45, kind: .review)
        ]
        let accepted = try plan(days: days, tasks: tasks)
        let originalRows = [
            Allocation(task: "content-review", day: 0, minutes: 60),
            Allocation(task: "timed-section", day: 1, minutes: 90),
            Allocation(task: "full-length", day: 1, minutes: 450)
        ]
        #expect(accepted.allocations == originalRows)
        let change = StudyDayChange(day: 1, capacity: 475)
        let preview = try previewStudyDayChange(
            days: days, tasks: tasks, accepted: accepted, commitments: commitments, change: change)
        #expect(preview.proposed.allocations == [
            originalRows[0],
            Allocation(task: "timed-section", day: 2, minutes: 90),
            originalRows[2]
        ])
        #expect(preview.proposed.unplaced.isEmpty)
        #expect(preview.commitments == commitments)
        #expect(preview.conflicts.isEmpty)
        #expect(preview.original == accepted)
        #expect(accepted.allocations == originalRows)
        try validateStudyPlan(
            days: [days[0], Day(index: 1, capacity: 475, reserved: 25), days[2], days[3]],
            tasks: tasks, accepted: preview.proposed, commitments: commitments)

        let replay = try previewStudyDayChange(
            days: days.reversed(), tasks: tasks.reversed(), accepted: accepted,
            commitments: commitments.reversed(), change: change)
        #expect(replay == preview)
    }

    @Test func replayIsIdenticalWithPermutedInputs() throws {
        let days = [Day(index: 2, capacity: 70, reserved: 40), Day(index: 5, capacity: 40)]
        let tasks = [
            Task(id: "a", minutes: 40, earliest: 2, deadline: 5, priority: 1),
            Task(id: "b", minutes: 30, earliest: 2, deadline: 5, priority: 1)
        ]
        let commitments = [
            StudyCommitment(id: "review", day: 2, minutes: 20, kind: .review),
            StudyCommitment(id: "cars", day: 2, minutes: 20, kind: .cars)
        ]
        let accepted = try plan(days: days, tasks: tasks)
        let change = StudyDayChange(day: 2, capacity: 30)
        let first = try previewStudyDayChange(
            days: days, tasks: tasks, accepted: accepted, commitments: commitments, change: change)
        let replay = try previewStudyDayChange(
            days: days.reversed(), tasks: tasks.reversed(), accepted: accepted,
            commitments: commitments.reversed(), change: change)

        #expect(replay == first)
        #expect(replay.conflicts == [.protectedWorkOverCapacity(day: 2, excessMinutes: 10)])
    }

    @Test func rejectsDuplicateAndUnreconciledCommitments() throws {
        let days = [Day(index: 1, capacity: 60, reserved: 20)]
        let tasks = [Task(id: "flex", minutes: 30, earliest: 1, deadline: 1, priority: 1)]
        let accepted = try plan(days: days, tasks: tasks)
        let change = StudyDayChange(day: 1, capacity: 50)
        let review = StudyCommitment(id: "review", day: 1, minutes: 10, kind: .review)
        let overlapsTask = StudyCommitment(id: "flex", day: 1, minutes: 20, kind: .locked)
        let overflow = StudyCommitment(id: "practice", day: 1, minutes: Int.max, kind: .practice)
        let unknownDay = StudyCommitment(id: "review", day: 2, minutes: 20, kind: .review)

        for invalid in [[review, review], [review], [overlapsTask], [review, overflow], [unknownDay]] {
            #expect(throws: PlanError.invalidInput) {
                try previewStudyDayChange(
                    days: days, tasks: tasks, accepted: accepted, commitments: invalid, change: change)
            }
        }
    }

    @Test func emptyDaysAcceptAllocatorOutputAndRejectImpossibleSnapshots() throws {
        let tasks = [Task(id: "solo", minutes: 45, earliest: 0, deadline: 3, priority: 1)]
        let empty = Plan(allocations: [], unplaced: [], warnings: [])

        // Round trip: the validator accepts exactly what the allocator produces without days.
        try validateStudyPlan(days: [], tasks: [], accepted: empty, commitments: [])
        let produced = try plan(days: [], tasks: tasks)
        try validateStudyPlan(days: [], tasks: tasks, accepted: produced, commitments: [])

        // Nothing can be placed without days.
        #expect(throws: PlanError.invalidInput) {
            try validateStudyPlan(
                days: [], tasks: tasks,
                accepted: Plan(
                    allocations: [Allocation(task: "solo", day: 0, minutes: 45)],
                    unplaced: [], warnings: []),
                commitments: [])
        }
        // Protected commitments need a day to reconcile against.
        #expect(throws: PlanError.invalidInput) {
            try validateStudyPlan(
                days: [], tasks: [], accepted: empty,
                commitments: [StudyCommitment(id: "review", day: 0, minutes: 15, kind: .review)])
        }
        // Work cannot silently vanish.
        #expect(throws: PlanError.invalidInput) {
            try validateStudyPlan(days: [], tasks: tasks, accepted: empty, commitments: [])
        }
        // Preview still requires a concrete day to change.
        #expect(throws: PlanError.invalidInput) {
            try previewStudyDayChange(
                days: [], tasks: [], accepted: empty, commitments: [],
                change: StudyDayChange(day: 0, capacity: 30))
        }
    }

    @Test func rejectsInvalidChangesAndInconsistentAcceptedWork() throws {
        let days = [Day(index: 1, capacity: 30)]
        let tasks = [Task(id: "flex", minutes: 40, earliest: 1, deadline: 1, priority: 1)]
        let accepted = try plan(days: days, tasks: tasks)
        for invalid in [StudyDayChange(day: 1, capacity: -1), StudyDayChange(day: 2, capacity: 40)] {
            #expect(throws: PlanError.invalidInput) {
                try previewStudyDayChange(
                    days: days, tasks: tasks, accepted: accepted, commitments: [], change: invalid)
            }
        }
        let inconsistent = Plan(allocations: accepted.allocations, unplaced: [], warnings: [])
        #expect(throws: PlanError.invalidInput) {
            try previewStudyDayChange(
                days: days, tasks: tasks, accepted: inconsistent, commitments: [],
                change: StudyDayChange(day: 1, capacity: 20))
        }
    }

    @Test func alternateOrderingSurvivesPreviewAndValidation() throws {
        let days = [
            Day(index: 0, capacity: 20),
            Day(index: 1, capacity: 140, reserved: 20),
            Day(index: 2, capacity: 40),
        ]
        let tasks = [
            Task(id: "flex", minutes: 60, earliest: 0, deadline: 2, priority: 2),
            Task(id: "atomic", minutes: 60, earliest: 1, deadline: 2, priority: 1, splittable: false),
        ]
        let commitments = [StudyCommitment(id: "lab-block", day: 1, minutes: 20, kind: .locked)]
        let accepted = try plan(days: days, tasks: tasks)
        #expect(accepted.unplaced.isEmpty)
        let change = StudyDayChange(day: 1, capacity: 80)
        let revisedDays = [
            Day(index: 0, capacity: 20),
            Day(index: 1, capacity: 80, reserved: 20),
            Day(index: 2, capacity: 40),
        ]

        let preview = try previewStudyDayChange(
            days: days, tasks: tasks, accepted: accepted, commitments: commitments, change: change)

        #expect(preview.original == accepted)
        #expect(preview.commitments == commitments)
        #expect(preview.conflicts.isEmpty)
        #expect(
            preview.proposed.allocations == [
                Allocation(task: "flex", day: 0, minutes: 20),
                Allocation(task: "atomic", day: 1, minutes: 60),
                Allocation(task: "flex", day: 2, minutes: 40),
            ])
        #expect(preview.proposed.unplaced.isEmpty)
        let flexMinutes = preview.proposed.allocations.filter { $0.task == "flex" }.map(\.minutes)
        #expect(flexMinutes.reduce(0, +) == 60)
        try validateStudyPlan(
            days: revisedDays, tasks: tasks, accepted: preview.proposed, commitments: commitments)
        let repeated = try previewStudyDayChange(
            days: days, tasks: tasks, accepted: accepted, commitments: commitments, change: change)
        #expect(repeated == preview)
    }
}

import Testing

@testable import LensCore

struct StudyPrioritiesTests {
  @Test func testCategoriesMapToActionKinds() throws {
    let priorities = try studyPriorities(
      areas: [
        StudyArea(id: "application", recall: Counts(470, 500)!, practice: Counts(26, 50)!),
        StudyArea(id: "maintain", recall: Counts(195, 200)!, practice: Counts(95, 100)!),
        StudyArea(id: "recall", recall: Counts(100, 200)!, practice: Counts(95, 100)!),
        StudyArea(id: "mixed", recall: Counts(25, 30)!, practice: Counts(20, 50)!),
        StudyArea(id: "thin", recall: Counts(2, 2)!, practice: Counts(0, 1)!),
      ], unplaced: [])
    let kinds = Dictionary(uniqueKeysWithValues: priorities.map { ($0.id, $0.kind) })
    #expect(kinds["application"] == .reviewWeakArea)
    #expect(kinds["recall"] == .reviewWeakArea)
    #expect(kinds["maintain"] == .maintain)
    #expect(kinds["mixed"] == .reviewMixedEvidence)
    #expect(kinds["thin"] == .gatherEvidence)

    let byID = Dictionary(uniqueKeysWithValues: priorities.map { ($0.id, $0) })
    #expect(byID["application"]?.reasons.first?.contains("clearly classified") == true)
    #expect(byID["mixed"]?.reasons.first?.contains("entirely below its example target") == true)
    #expect(byID["mixed"]?.reasons.first?.contains("uncertain") == true)

    let purelyUncertain = try studyPriorities(
      areas: [StudyArea(id: "borderline", recall: Counts(26, 30)!, practice: Counts(19, 20)!)],
      unplaced: [])
    #expect(purelyUncertain.first?.kind == .reviewMixedEvidence)
    #expect(purelyUncertain.first?.reasons.first?.contains("none lies entirely below") == true)
  }

  @Test func testMissingEvidenceIsNotRankedAsWeakness() throws {
    let priorities = try studyPriorities(
      areas: [
        StudyArea(id: "no-attempts", recall: Counts(0, 0)!, practice: Counts(0, 0)!),
        StudyArea(id: "just-short", recall: Counts(29, 29)!, practice: Counts(0, 19)!),
      ], unplaced: [])
    #expect(priorities.allSatisfy { $0.kind == .gatherEvidence })
    #expect(priorities.allSatisfy { $0.reasons.first?.contains("collect more practice") == true })
  }

  @Test func testOrderingIsCategoricalAndDeterministic() throws {
    let areas = [
      StudyArea(id: "b-maintain", recall: Counts(195, 200)!, practice: Counts(95, 100)!),
      StudyArea(id: "a-weak", recall: Counts(470, 500)!, practice: Counts(26, 50)!),
      StudyArea(id: "c-thin", recall: Counts(2, 2)!, practice: Counts(0, 1)!),
    ]
    let unplaced = [
      Remainder(task: "z-task", minutes: 30),
      Remainder(task: "a-task", minutes: 60),
    ]
    let forward = try studyPriorities(areas: areas, unplaced: unplaced)
    let reversed = try studyPriorities(areas: Array(areas.reversed()), unplaced: Array(unplaced.reversed()))
    #expect(forward == reversed)
    #expect(forward.map(\.id) == ["a-task", "z-task", "a-weak", "c-thin", "b-maintain"])
    #expect(forward.map(\.kind) == [.unplacedWork, .unplacedWork, .reviewWeakArea, .gatherEvidence, .maintain])
  }

  @Test func testUnplacedWorkIsAggregatedAndLabelledHeuristic() throws {
    let priorities = try studyPriorities(
      areas: [], unplaced: [Remainder(task: "Kaplan circuits", minutes: 40), Remainder(task: "Kaplan circuits", minutes: 20)])
    #expect(priorities.count == 1)
    #expect(priorities.first?.id == "Kaplan circuits")
    #expect(priorities.first?.kind == .unplacedWork)
    #expect(priorities.first?.reasons.first?.contains("60 minutes") == true)
    #expect(priorities.first?.reasons.last?.contains("not proof") == true)
  }

  @Test func testUnplacedMinutesOverflowIsRejected() throws {
    #expect(throws: StudyPriorityError.invalidInput) {
      _ = try studyPriorities(areas: [], unplaced: [
        Remainder(task: "t", minutes: Int.max), Remainder(task: "t", minutes: 1),
      ])
    }
    let largest = try studyPriorities(areas: [], unplaced: [
      Remainder(task: "t", minutes: Int.max - 1), Remainder(task: "t", minutes: 1),
    ])
    #expect(largest.first?.reasons.first?.contains("\(Int.max) minutes") == true)
  }

  @Test func testInvalidInputIsRejected() {
    #expect(throws: StudyPriorityError.invalidInput) {
      _ = try studyPriorities(areas: [
        StudyArea(id: "dup", recall: Counts(1, 1)!, practice: Counts(1, 1)!),
        StudyArea(id: "dup", recall: Counts(1, 1)!, practice: Counts(1, 1)!),
      ], unplaced: [])
    }
    #expect(throws: StudyPriorityError.invalidInput) {
      _ = try studyPriorities(areas: [StudyArea(id: "", recall: Counts(1, 1)!, practice: Counts(1, 1)!)], unplaced: [])
    }
    #expect(throws: StudyPriorityError.invalidInput) {
      _ = try studyPriorities(areas: [], unplaced: [Remainder(task: "t", minutes: 0)])
    }
  }

  @Test func plannerShortfallFlowsIntoPrioritiesWithoutChangingMinutes() throws {
    let days = [Day(index: 0, capacity: 60), Day(index: 1, capacity: 60)]
    let tasks = [Task(id: "Passage drills", minutes: 150, earliest: 0, deadline: 1, priority: 3)]
    let accepted = try plan(days: days, tasks: tasks)
    let allocated = accepted.allocations.reduce(0) { $0 + $1.minutes }
    let unplaced = accepted.unplaced.reduce(0) { $0 + $1.minutes }
    #expect(allocated + unplaced == 150)
    #expect(unplaced > 0)

    let priorities = try studyPriorities(areas: [], unplaced: accepted.unplaced)
    #expect(priorities.map(\.id) == ["Passage drills"])
    #expect(priorities.map(\.kind) == [.unplacedWork])
  }

  @Test func previewShortfallFlowsIntoPrioritiesAndConservesMinutes() throws {
    let days = [Day(index: 3, capacity: 100, reserved: 60)]
    let commitments = [StudyCommitment(id: "review", day: 3, minutes: 60, kind: .review)]
    let tasks = [Task(id: "Chapter remaining", minutes: 40, earliest: 3, deadline: 3, priority: 1)]
    let accepted = try plan(days: days, tasks: tasks)
    let preview = try previewStudyDayChange(
      days: days, tasks: tasks, accepted: accepted, commitments: commitments,
      change: StudyDayChange(day: 3, capacity: 75))

    let placed = preview.proposed.allocations.reduce(0) { $0 + $1.minutes }
    let unplaced = preview.proposed.unplaced.reduce(0) { $0 + $1.minutes }
    #expect(placed == 15 && unplaced == 25)

    let priorities = try studyPriorities(
      areas: [StudyArea(id: "application", recall: Counts(470, 500)!, practice: Counts(26, 50)!)],
      unplaced: preview.proposed.unplaced)
    #expect(priorities.map(\.kind) == [.unplacedWork, .reviewWeakArea])
    #expect(priorities.first?.id == "Chapter remaining")
    #expect(priorities.first?.reasons.first?.contains("25 minutes") == true)
    #expect(priorities.first?.reasons.last?.contains("not proof") == true)
  }
}

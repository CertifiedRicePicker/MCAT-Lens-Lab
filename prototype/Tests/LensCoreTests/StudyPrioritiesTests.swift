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
    #expect(byID["application"]?.reasons.first?.contains("applicationPractice") == true)
    #expect(byID["recall"]?.reasons.first?.contains("recallSupport") == true)
    #expect(byID["mixed"]?.reasons.first?.contains("entirely below its example target") == true)
    #expect(byID["mixed"]?.reasons.first?.contains("uncertain") == true)

    let foundation = try studyPriorities(
      areas: [StudyArea(id: "foundation", recall: Counts(100, 200)!, practice: Counts(20, 100)!)],
      unplaced: [])
    #expect(foundation.first?.kind == .reviewWeakArea)
    #expect(foundation.first?.reasons.first?.contains("investigateFoundation") == true)

    let purelyUncertain = try studyPriorities(
      areas: [StudyArea(id: "borderline", recall: Counts(26, 30)!, practice: Counts(19, 20)!)],
      unplaced: [])
    #expect(purelyUncertain.first?.kind == .reviewMixedEvidence)
    #expect(purelyUncertain.first?.reasons.first?.contains("none lies entirely below") == true)
  }

  @Test func testGatherEvidenceNamesUnderSampledComponentAndFlagsBelowTarget() throws {
    let areas = [
      StudyArea(id: "recall-short-practice-weak", recall: Counts(2, 2)!, practice: Counts(26, 50)!),
      StudyArea(id: "practice-short-recall-weak", recall: Counts(10, 50)!, practice: Counts(5, 10)!),
      StudyArea(id: "recall-short-practice-strong", recall: Counts(2, 2)!, practice: Counts(95, 100)!),
      StudyArea(id: "practice-short-recall-strong", recall: Counts(95, 100)!, practice: Counts(5, 10)!),
      StudyArea(id: "both-short", recall: Counts(0, 0)!, practice: Counts(0, 0)!),
    ]
    let priorities = try studyPriorities(areas: areas, unplaced: [])
    #expect(priorities.allSatisfy { $0.kind == .gatherEvidence })
    let byID = Dictionary(uniqueKeysWithValues: priorities.map { ($0.id, $0) })

    let recallShortWeak = byID["recall-short-practice-weak"]!.reasons[0]
    #expect(recallShortWeak.contains("Recall has fewer attempts"))
    #expect(recallShortWeak.contains("review practice"))
    #expect(recallShortWeak.contains("collect more recall evidence"))

    let practiceShortWeak = byID["practice-short-recall-weak"]!.reasons[0]
    #expect(practiceShortWeak.contains("Practice has fewer attempts"))
    #expect(practiceShortWeak.contains("review recall"))
    #expect(practiceShortWeak.contains("collect more practice evidence"))

    let recallShortStrong = byID["recall-short-practice-strong"]!.reasons[0]
    #expect(recallShortStrong.contains("collect more recall evidence"))
    #expect(!recallShortStrong.contains("collect more practice"))

    let practiceShortStrong = byID["practice-short-recall-strong"]!.reasons[0]
    #expect(practiceShortStrong.contains("collect more practice evidence"))
    #expect(!practiceShortStrong.contains("collect more recall"))

    let bothShort = byID["both-short"]!.reasons[0]
    #expect(bothShort.contains("Both recall and practice"))
    #expect(bothShort.contains("collect more practice and recall evidence"))
  }

  @Test func testWithinKindOrderingPrioritizesConfirmedBelowTarget() throws {
    let areas = [
      StudyArea(id: "a-untouched", recall: Counts(0, 0)!, practice: Counts(0, 0)!),
      StudyArea(id: "z-partial-below", recall: Counts(2, 2)!, practice: Counts(26, 50)!),
      StudyArea(id: "a-borderline", recall: Counts(26, 30)!, practice: Counts(19, 20)!),
      StudyArea(id: "z-mixed-below", recall: Counts(25, 30)!, practice: Counts(20, 50)!),
    ]
    let forward = try studyPriorities(areas: areas, unplaced: [])
    let reversed = try studyPriorities(areas: Array(areas.reversed()), unplaced: [])
    #expect(forward == reversed)
    #expect(forward.map(\.kind) == [.gatherEvidence, .gatherEvidence, .reviewMixedEvidence, .reviewMixedEvidence])
    #expect(forward.map(\.id) == ["z-partial-below", "a-untouched", "z-mixed-below", "a-borderline"])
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

  @Test func testAreaAndTaskIdentifiersMayOverlap() throws {
    let priorities = try studyPriorities(
      areas: [StudyArea(id: "biochem", recall: Counts(100, 200)!, practice: Counts(20, 100)!)],
      unplaced: [Remainder(task: "biochem", minutes: 30)])
    #expect(priorities.count == 2)
    #expect(priorities.map(\.id) == ["biochem", "biochem"])
    #expect(priorities.map(\.kind) == [.unplacedWork, .reviewWeakArea])
    #expect(priorities[0].reasons.first?.contains("30 minutes") == true)
    #expect(priorities[1].reasons.first?.contains("investigateFoundation") == true)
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

  @Test func realisticWeekShortfallProducesActionableConsistentGuidance() throws {
    let days = [
      Day(index: 0, capacity: 150, reserved: 45),
      Day(index: 1, capacity: 150, reserved: 60),
    ]
    let commitments = [
      StudyCommitment(id: "anki-d0", day: 0, minutes: 45, kind: .review),
      StudyCommitment(id: "cars-d1", day: 1, minutes: 60, kind: .cars),
    ]
    let tasks = [
      Task(id: "Biochem passages", minutes: 120, earliest: 0, deadline: 1, priority: 2),
      Task(id: "Circuits drill", minutes: 60, earliest: 1, deadline: 1, priority: 1),
    ]
    let accepted = try plan(days: days, tasks: tasks)
    let preview = try previewStudyDayChange(
      days: days, tasks: tasks, accepted: accepted, commitments: commitments,
      change: StudyDayChange(day: 1, capacity: 50))
    #expect(preview.conflicts == [.protectedWorkOverCapacity(day: 1, excessMinutes: 10)])
    #expect(preview.proposed.allocations.reduce(0) { $0 + $1.minutes }
      + preview.proposed.unplaced.reduce(0) { $0 + $1.minutes } == 180)

    let priorities = try studyPriorities(
      areas: [
        StudyArea(id: "electrostatics", recall: Counts(470, 500)!, practice: Counts(20, 50)!),
        StudyArea(id: "a-untouched", recall: Counts(0, 0)!, practice: Counts(0, 0)!),
        StudyArea(id: "z-metabolism", recall: Counts(4, 5)!, practice: Counts(12, 40)!),
        StudyArea(id: "a-borderline", recall: Counts(26, 30)!, practice: Counts(19, 20)!),
        StudyArea(id: "z-kinetics", recall: Counts(25, 30)!, practice: Counts(20, 50)!),
        StudyArea(id: "amino-acids", recall: Counts(195, 200)!, practice: Counts(95, 100)!),
      ],
      unplaced: preview.proposed.unplaced)

    #expect(priorities.map(\.id) == [
      "Biochem passages", "Circuits drill",
      "electrostatics",
      "z-metabolism", "a-untouched",
      "z-kinetics", "a-borderline",
      "amino-acids",
    ])
    #expect(priorities[2].reasons[0].contains("applicationPractice"))
    #expect(priorities[3].reasons[0].contains("review practice"))
    #expect(priorities[3].reasons[0].contains("collect more recall evidence"))
    #expect(priorities[4].reasons[0].contains("Both recall and practice"))
    #expect(priorities[5].reasons[0].contains("entirely below its example target"))
    #expect(priorities[6].reasons[0].contains("none lies entirely below"))
  }
}

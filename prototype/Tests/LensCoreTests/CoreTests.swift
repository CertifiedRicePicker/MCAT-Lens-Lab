import Testing

@testable import LensCore

struct CoreTests {
  @Test func testCountsAndWeightedTotals() {
    #expect(Counts(5, 4) == nil)
    #expect(Counts(-1, 0) == nil)
    #expect(Counts(0, 0)?.rate == nil)
    #expect(Counts(1, 1)!.combined(with: Counts(0, 9)!)?.rate == 0.1)
    #expect(Counts(Int.max, Int.max)!.combined(with: Counts(1, 1)!) == nil)
  }
  @Test func testIntervals() {
    let a = Counts(8, 10)!.wilson95!
    let b = Counts(80, 100)!.wilson95!
    #expect(b.upperBound - b.lowerBound < a.upperBound - a.lowerBound)
    #expect(Counts(0, 0)!.wilson95 == nil)
    #expect(abs(Counts(0, 10)!.wilson95!.lowerBound - 0) <= 1e-9)
    #expect(abs(Counts(10, 10)!.wilson95!.upperBound - 1) <= 1e-9)
    #expect(Counts(0, 10)!.wilson95!.lowerBound == 0)
    #expect(Counts(10, 10)!.wilson95!.upperBound == 1)
    #expect(Counts(0, 20)!.wilson95!.lowerBound == 0)
    #expect(Counts(20, 20)!.wilson95!.upperBound == 1)
  }
  @Test func testDelta() {
    #expect(
      abs(percentagePointChange(previous: Counts(70, 100)!, current: Counts(80, 100)!)! - 10)
        <= 1e-9)
    #expect(relativeChange(previous: 0, current: 10) == nil)
  }
  @Test func testNextDurationEstimateOrdinaryAndAlphaBoundaries() {
    #expect(abs(nextDurationEstimate(previous: 60, observed: 100)! - 70) <= 1e-9)
    #expect(abs(nextDurationEstimate(previous: 100, observed: 60)! - 90) <= 1e-9)
    #expect(nextDurationEstimate(previous: 60, observed: 100, alpha: 0) == 60)
    #expect(nextDurationEstimate(previous: 60, observed: 100, alpha: 1) == 100)
    #expect(nextDurationEstimate(previous: 42, observed: 42, alpha: 0.6) == 42)
  }
  @Test func testNextDurationEstimateRejectsInvalidInputs() {
    #expect(nextDurationEstimate(previous: 0, observed: 10) == nil)
    #expect(nextDurationEstimate(previous: -1, observed: 10) == nil)
    #expect(nextDurationEstimate(previous: .infinity, observed: 10) == nil)
    #expect(nextDurationEstimate(previous: .nan, observed: 10) == nil)
    #expect(nextDurationEstimate(previous: 10, observed: 0) == nil)
    #expect(nextDurationEstimate(previous: 10, observed: -1) == nil)
    #expect(nextDurationEstimate(previous: 10, observed: .infinity) == nil)
    #expect(nextDurationEstimate(previous: 10, observed: .nan) == nil)
    #expect(nextDurationEstimate(previous: 10, observed: 20, alpha: -0.1) == nil)
    #expect(nextDurationEstimate(previous: 10, observed: 20, alpha: 1.1) == nil)
    #expect(nextDurationEstimate(previous: 10, observed: 20, alpha: .infinity) == nil)
    #expect(nextDurationEstimate(previous: 10, observed: 20, alpha: .nan) == nil)
  }
  @Test func testNextDurationEstimateExtremeAndSubnormalValues() {
    let largest = Double.greatestFiniteMagnitude
    let extreme = nextDurationEstimate(previous: largest, observed: largest / 2, alpha: 0.5)!
    #expect(extreme.isFinite && extreme > 0)
    #expect(extreme >= largest / 2 && extreme <= largest)

    let least = Double.leastNonzeroMagnitude
    let subnormal = nextDurationEstimate(previous: least, observed: least, alpha: 0.5)!
    #expect(subnormal == least)
    #expect(subnormal.isFinite && subnormal > 0)
  }
  @Test func testRelativeChangeOrdinaryAndValidation() {
    #expect(abs(relativeChange(previous: 50, current: 75)! - 50) <= 1e-9)
    #expect(abs(relativeChange(previous: 100, current: 50)! + 50) <= 1e-9)
    #expect(relativeChange(previous: 100, current: 100)! == 0)
    #expect(abs(relativeChange(previous: 100, current: 0)! + 100) <= 1e-9)
    #expect(relativeChange(previous: 0, current: 10) == nil)
    #expect(relativeChange(previous: -10, current: 10) == nil)
    #expect(relativeChange(previous: 10, current: -10) == nil)
    #expect(relativeChange(previous: .infinity, current: 10) == nil)
    #expect(relativeChange(previous: 10, current: .infinity) == nil)
    #expect(relativeChange(previous: .nan, current: 10) == nil)
    #expect(relativeChange(previous: 10, current: .nan) == nil)
  }
  @Test func testRelativeChangeOverflow() {
    #expect(
      relativeChange(previous: 1e-300, current: .greatestFiniteMagnitude) == nil)
    #expect(relativeChange(previous: 10, current: 1.79e308) == nil)
    let large = relativeChange(previous: 100, current: 1.79e307)!
    #expect(large.isFinite && large > 1e307)
  }
  @Test func testInterventions() {
    #expect(
      intervention(recall: Counts(470, 500)!, practice: Counts(26, 50)!) == .applicationPractice)
    #expect(intervention(recall: Counts(2, 2)!, practice: Counts(0, 1)!) == .gatherEvidence)
    #expect(
      intervention(recall: Counts(100, 200)!, practice: Counts(20, 100)!) == .investigateFoundation)
    #expect(intervention(recall: Counts(195, 200)!, practice: Counts(95, 100)!) == .maintenance)
  }

  @Test func testInterventionAssessmentExplainsComponentEvidence() {
    let uncertain = interventionAssessment(
      recall: Counts(17, 20)!, practice: Counts(14, 20)!, minimumRecall: 10, minimumPractice: 10)
    #expect(uncertain.intervention == .investigateMixedEvidence)
    #expect(uncertain.recall == .uncertain && uncertain.practice == .uncertain)
    #expect(uncertain.reasons.count == 3)

    let thinRecall = interventionAssessment(recall: Counts(2, 2)!, practice: Counts(26, 50)!)
    #expect(thinRecall.intervention == .gatherEvidence)
    #expect(thinRecall.recall == .insufficientSample)
    #expect(thinRecall.practice == .belowTarget)
    #expect(thinRecall.reasons[0].contains("insufficient"))

    // The minimum sample is inclusive: 29 attempts is too few, 30 is enough to classify.
    #expect(interventionAssessment(recall: Counts(29, 29)!, practice: Counts(26, 50)!).recall == .insufficientSample)
    #expect(interventionAssessment(recall: Counts(30, 30)!, practice: Counts(26, 50)!).recall != .insufficientSample)

    let invalid = interventionAssessment(recall: Counts(1, 1)!, practice: Counts(1, 1)!, minimumRecall: 0)
    #expect(invalid.intervention == .gatherEvidence)
    #expect(invalid.recall == .notEvaluated && invalid.practice == .notEvaluated)
    #expect(invalid.reasons.count == 1)

    let invalidPolicies: [(Int, Int, Double, Double)] = [
      (30, 0, 0.85, 0.70),
      (-1, 20, 0.85, 0.70),
      (30, -1, 0.85, 0.70),
      (30, 20, -0.01, 0.70),
      (30, 20, 1.01, 0.70),
      (30, 20, .nan, 0.70),
      (30, 20, 0.85, .infinity),
      (30, 20, 0.85, -.infinity),
    ]
    for (minRecall, minPractice, recallTarget, practiceTarget) in invalidPolicies {
      let result = interventionAssessment(
        recall: Counts(30, 30)!, practice: Counts(20, 20)!,
        minimumRecall: minRecall, minimumPractice: minPractice,
        recallTarget: recallTarget, practiceTarget: practiceTarget)
      #expect(result.intervention == .gatherEvidence)
      #expect(result.recall == .notEvaluated && result.practice == .notEvaluated)
      #expect(result.reasons.count == 1)
    }

    // Exact endpoint bounds prevent 100% observed accuracy from reading as below a 100% target.
    let perfectAtUnitTarget = interventionAssessment(
      recall: Counts(30, 30)!, practice: Counts(20, 20)!,
      recallTarget: 0.85, practiceTarget: 1.0)
    #expect(perfectAtUnitTarget.recall == .atOrAboveTarget)
    #expect(perfectAtUnitTarget.practice == .uncertain)
    #expect(perfectAtUnitTarget.intervention == .investigateMixedEvidence)
  }

  @Test func testCustomFractionalTargetExplanationMatchesDisplayedInterval() {
    // 0.854 rounds to 85% at whole-percent precision, which contradicted the displayed 85.3% upper bound.
    let assessment = interventionAssessment(
      recall: Counts(470, 500)!, practice: Counts(34000, 40000)!,
      recallTarget: 0.85, practiceTarget: 0.854)
    #expect(assessment.practice == .belowTarget)
    #expect(
      assessment.reasons[0]
        == "Recall: 470/500 (94.0%), 95% interval 91.6–95.8%, entirely at or above the 85.0% target.")
    #expect(
      assessment.reasons[1]
        == "Practice: 34000/40000 (85.0%), 95% interval 84.6–85.3%, entirely below the 85.4% target.")

    let second = interventionAssessment(
      recall: Counts(23, 32)!, practice: Counts(26, 50)!, recallTarget: 0.845)
    #expect(second.recall == .belowTarget)
    #expect(
      second.reasons[0]
        == "Recall: 23/32 (71.9%), 95% interval 54.6–84.4%, entirely below the 84.5% target.")
  }

  @Test func testBenchmarkExclusions() {
    let e = [
      Exam(
        id: "one", day: 5, sections: [129, 129, 129, 129], official: true, firstAttempt: true,
        standardConditions: true),
      Exam(
        id: "two", day: 6, sections: [130, 130, 130, 130], official: true, firstAttempt: true,
        standardConditions: true),
      Exam(
        id: "repeat", day: 7, sections: [132, 132, 132, 132], official: true, firstAttempt: false,
        standardConditions: true),
      Exam(
        id: "third", day: 8, sections: [132, 132, 132, 132], official: false, firstAttempt: true,
        standardConditions: true),
    ]
    #expect(benchmark(e, asOf: 10) == Benchmark(median: 518, observedRange: 516...520, count: 2))
    #expect(benchmark(e, asOf: 100) == nil)
    #expect(benchmark([e[0], e[0]], asOf: 10) == nil)
    #expect(
      Exam(
        id: "bad", day: 1, sections: [118, 133, 118, 118], official: true, firstAttempt: true,
        standardConditions: true
      ).total == nil)
  }
  private func exam(_ id: String, _ day: Int, _ total: Int) -> Exam {
    let remainder = total - 472, quotient = remainder / 4, rem = remainder % 4
    return Exam(
      id: id, day: day,
      sections: (0..<4).map { 118 + quotient + ($0 < rem ? 1 : 0) },
      official: true, firstAttempt: true, standardConditions: true)
  }
  @Test func testBenchmarkFixtureTotals() {
    for total in 472...528 {
      #expect(exam("fixture", 0, total).total == total)
    }
  }
  @Test func testBenchmarkIdenticalDuplicates() {
    let single = [exam("a", 10, 508), exam("b", 9, 500)]
    let expected = Benchmark(median: 504, observedRange: 500...508, count: 2)
    #expect(benchmark(single, asOf: 20) == expected)
    #expect(benchmark(single + [exam("a", 10, 508)], asOf: 20) == expected)
    #expect(benchmark([exam("a", 10, 508), exam("a", 10, 508), exam("a", 10, 508)], asOf: 20) == nil)
  }
  @Test func testBenchmarkConflictingSameDayDuplicatesAreExcluded() {
    let conflicting = [
      exam("a", 10, 508), exam("a", 10, 512), exam("b", 9, 500), exam("c", 8, 496),
    ]
    let expected = Benchmark(median: 498, observedRange: 496...500, count: 2)
    let permutations = [
      conflicting,
      Array(conflicting.reversed()),
      [conflicting[2], conflicting[0], conflicting[3], conflicting[1]],
      [conflicting[1], conflicting[3], conflicting[0], conflicting[2]],
      [conflicting[3], conflicting[2], conflicting[1], conflicting[0]],
    ]
    for permutation in permutations {
      #expect(benchmark(permutation, asOf: 20) == expected)
    }
    #expect(benchmark([exam("a", 10, 508), exam("a", 10, 512)], asOf: 20) == nil)
    #expect(
      benchmark([exam("a", 10, 508), exam("a", 10, 512), exam("b", 9, 500)], asOf: 20) == nil)
  }
  @Test func testBenchmarkConflictScopeRecencyAndWindow() {
    let ineligibleDuplicate = Exam(
      id: "a", day: 10, sections: [128, 128, 128, 128], official: true, firstAttempt: false,
      standardConditions: true)
    #expect(
      benchmark([exam("a", 10, 508), ineligibleDuplicate, exam("b", 9, 500)], asOf: 20)
        == Benchmark(median: 504, observedRange: 500...508, count: 2))
    #expect(
      benchmark(
        [exam("a", 10, 508), exam("a", 10, 512), exam("a", 5, 500), exam("b", 5, 490)], asOf: 20)
        == Benchmark(median: 495, observedRange: 490...500, count: 2))
    let window = [
      exam("a", 12, 520), exam("a", 12, 524), exam("b", 11, 516), exam("c", 10, 512),
      exam("d", 9, 508),
    ]
    #expect(
      benchmark(window, asOf: 20) == Benchmark(median: 512, observedRange: 508...516, count: 3))
    #expect(
      benchmark(Array(window.reversed()), asOf: 20)
        == Benchmark(median: 512, observedRange: 508...516, count: 3))
  }
  @Test func testRestAndReservedCapacity() throws {
    let result = try plan(
      days: [
        Day(index: 0, capacity: 120, reserved: 60), Day(index: 1, capacity: 120, rest: true),
        Day(index: 2, capacity: 120, reserved: 60),
      ], tasks: [Task(id: "A", minutes: 120, earliest: 0, deadline: 2, priority: 1)])
    #expect(
      result.allocations == [
        Allocation(task: "A", day: 0, minutes: 60), Allocation(task: "A", day: 2, minutes: 60),
      ])
    #expect(result.unplaced.isEmpty)
  }
  @Test func testAtomicDeadlineAndOverflow() throws {
    let result = try plan(
      days: [Day(index: 0, capacity: 90), Day(index: 1, capacity: 90)],
      tasks: [
        Task(id: "exam", minutes: 120, earliest: 0, deadline: 1, priority: 2, splittable: false),
        Task(id: "past", minutes: 100, earliest: 0, deadline: 0, priority: 1),
      ])
    #expect(result.unplaced.map(\.minutes).sorted() == [10, 120])
    #expect(!result.warnings.isEmpty)
  }
  @Test func testEmptyDaysConserveTasks() throws {
    #expect(try plan(days: [], tasks: []) == Plan(allocations: [], unplaced: [], warnings: []))
    let tasks = [Task(id: "solo", minutes: 45, earliest: 0, deadline: 3, priority: 1)]
    let result = try plan(days: [], tasks: tasks)
    #expect(result.allocations.isEmpty)
    #expect(result.unplaced == [Remainder(task: "solo", minutes: 45)])
    #expect(!result.warnings.isEmpty)
  }

  @Test func testInvalidAndConflict() throws {
    #expect(throws: (any Error).self) { try plan(days: [Day(index: 1, capacity: -1)], tasks: []) }
    #expect(throws: (any Error).self) {
      try plan(days: [Day(index: 1, capacity: 10), Day(index: 1, capacity: 20)], tasks: [])
    }
    #expect(
      try plan(days: [Day(index: 0, capacity: 10, reserved: 20, rest: true)], tasks: []).warnings
        .count == 2)
    let validDay = [Day(index: 0, capacity: 60)]
    let invalidPlans: [([Day], [Task])] = [
      ([Day(index: -1, capacity: 60)], []),
      ([Day(index: 0, capacity: 60, reserved: -1)], []),
      (validDay, [
        Task(id: "dup", minutes: 20, earliest: 0, deadline: 0, priority: 1),
        Task(id: "dup", minutes: 10, earliest: 0, deadline: 0, priority: 1),
      ]),
      (validDay, [Task(id: "", minutes: 20, earliest: 0, deadline: 0, priority: 1)]),
      (validDay, [Task(id: "zero", minutes: 0, earliest: 0, deadline: 0, priority: 1)]),
      (validDay, [Task(id: "neg", minutes: -5, earliest: 0, deadline: 0, priority: 1)]),
      (validDay, [Task(id: "early", minutes: 20, earliest: -1, deadline: 0, priority: 1)]),
      (validDay, [Task(id: "reversed", minutes: 20, earliest: 2, deadline: 1, priority: 1)]),
    ]
    for (days, tasks) in invalidPlans {
      #expect(throws: PlanError.invalidInput) { try plan(days: days, tasks: tasks) }
    }
  }
  @Test func test120DayCapacityAndConservation() throws {
    let days = (0..<120).map {
      Day(index: $0, capacity: 420, reserved: $0 % 7 == 6 ? 0 : 150, rest: $0 % 7 == 6)
    }
    let tasks = (0..<250).map {
      Task(
        id: "T\($0)", minutes: 45 + $0 % 90, earliest: $0 % 30, deadline: 45 + $0 % 75,
        priority: $0 % 5)
    }
    let p = try plan(days: days, tasks: tasks)
    let allocated = p.allocations.map(\.minutes).reduce(0, +)
    let unplaced = p.unplaced.map(\.minutes).reduce(0, +)
    let requested = tasks.map(\.minutes).reduce(0, +)
    #expect(allocated + unplaced == requested)
    for d in days {
      let sum = p.allocations.filter { $0.day == d.index }.map(\.minutes).reduce(0, +)
      let available = d.rest ? 0 : d.capacity - d.reserved
      #expect(sum <= available)
    }
    for a in p.allocations {
      let t = tasks.first { $0.id == a.task }!
      #expect((t.earliest...t.deadline).contains(a.day))
    }
  }

  private func isLegalPlacement(
    _ allocations: [Allocation], days: [Day], tasks: [Task], unplaced: [Remainder] = []
  ) -> Bool {
    let dayByIndex = Dictionary(uniqueKeysWithValues: days.map { ($0.index, $0) })
    let taskByID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })

    for allocation in allocations {
      guard allocation.minutes > 0,
        let day = dayByIndex[allocation.day],
        let task = taskByID[allocation.task],
        (task.earliest...task.deadline).contains(allocation.day),
        !day.rest
      else { return false }
    }

    guard Set(unplaced.map(\.task)).count == unplaced.count,
      unplaced.allSatisfy({ $0.minutes > 0 && taskByID[$0.task] != nil })
    else { return false }

    for day in days {
      let available = day.rest ? 0 : max(0, day.capacity - day.reserved)
      let used = allocations.filter { $0.day == day.index }.map(\.minutes).reduce(0, +)
      if used > available { return false }
    }

    for task in tasks {
      let taskAllocations = allocations.filter { $0.task == task.id }
      let placed = taskAllocations.map(\.minutes).reduce(0, +)
      let remaining = unplaced.first { $0.task == task.id }?.minutes ?? 0
      if placed + remaining != task.minutes { return false }
      if !task.splittable && (taskAllocations.count > 1 || (placed > 0 && remaining > 0)) {
        return false
      }
    }

    return true
  }

  @Test func testProtectedReservationsRestNonadjacentAndDeterminism() throws {
    // Remaining-only tasks; protected commitments (e.g., Anki 25 + CARS 20 + review 15 = 60)
    // are modeled via daily reserved capacity rather than injected as completed work.
    let days = [
      Day(index: 2, capacity: 100, reserved: 60),
      Day(index: 5, capacity: 100, reserved: 0, rest: true),
      Day(index: 9, capacity: 100, reserved: 60),
      Day(index: 12, capacity: 80, reserved: 30),
    ]
    let tasks = [
      Task(id: "bio-passage", minutes: 55, earliest: 2, deadline: 9, priority: 1),
      Task(id: "chem-drill", minutes: 60, earliest: 2, deadline: 12, priority: 2),
    ]

    let result = try plan(days: days, tasks: tasks)
    #expect(result.unplaced.isEmpty)
    #expect(result.warnings.isEmpty)

    #expect(isLegalPlacement(result.allocations, days: days, tasks: tasks))

    // Deterministic output regardless of input array order.
    let permuted = try plan(
      days: [days[3], days[1], days[0], days[2]],
      tasks: [tasks[1], tasks[0]])
    #expect(permuted.allocations == result.allocations)
    #expect(permuted.unplaced == result.unplaced)
    #expect(permuted.warnings == result.warnings)
  }

  @Test func testProtectedShortfallAndRestReservationWarnings() throws {
    let days = [
      Day(index: 0, capacity: 45, reserved: 70),
      Day(index: 1, capacity: 90, reserved: 30, rest: true),
      Day(index: 2, capacity: 60, reserved: 20),
    ]
    let tasks = [
      Task(id: "psych-review", minutes: 75, earliest: 0, deadline: 2, priority: 1)
    ]

    let result = try plan(days: days, tasks: tasks)

    #expect(result.unplaced == [Remainder(task: "psych-review", minutes: 35)])
    #expect(
      isLegalPlacement(result.allocations, days: days, tasks: tasks, unplaced: result.unplaced))

    let warnings = result.warnings.map { $0.lowercased() }
    #expect(warnings.contains { $0.contains("day 0") && $0.contains("exceeds") && $0.contains("25") })
    #expect(
      warnings.contains {
        $0.contains("day 1") && $0.contains("rest") && $0.contains("reserved")
      })
    #expect(warnings.contains { $0.contains("unplaced") })
  }

  @Test func testGreedyUnplacedDoesNotClaimInfeasibilityWhenWitnessExists() throws {
    let days = [Day(index: 0, capacity: 60), Day(index: 1, capacity: 40)]
    let tasks = [
      Task(id: "flex", minutes: 40, earliest: 0, deadline: 1, priority: 2, splittable: true),
      Task(id: "atomic", minutes: 60, earliest: 0, deadline: 1, priority: 1, splittable: false),
    ]

    // Independently verify that a complete legal placement exists.
    let witness = [
      Allocation(task: "atomic", day: 0, minutes: 60),
      Allocation(task: "flex", day: 1, minutes: 40),
    ]
    #expect(isLegalPlacement(witness, days: days, tasks: tasks))

    let result = try plan(days: days, tasks: tasks)

    #expect(
      isLegalPlacement(result.allocations, days: days, tasks: tasks, unplaced: result.unplaced))

    let infeasibilityWarnings = result.warnings.map { $0.lowercased() }.filter {
      $0.contains("infeasib") || $0.contains("impossib")
    }
    if !result.unplaced.isEmpty {
      #expect(infeasibilityWarnings.contains { $0.contains("unplaced") })
    }
    #expect(infeasibilityWarnings.allSatisfy { $0.contains("does not prove infeasibility") })
  }

  @Test func testAlternateOrderingPlacesWhatBaselineStrands() throws {
    let cases: [([Day], [Task])] = [
      (
        [Day(index: 0, capacity: 60), Day(index: 1, capacity: 40)],
        [
          Task(id: "flex", minutes: 40, earliest: 0, deadline: 1, priority: 2, splittable: true),
          Task(id: "atomic", minutes: 60, earliest: 0, deadline: 1, priority: 1, splittable: false),
        ]
      ),
      (
        [Day(index: 0, capacity: 60), Day(index: 1, capacity: 0), Day(index: 2, capacity: 30)],
        [
          Task(id: "U1", minutes: 30, earliest: 0, deadline: 2, priority: 1, splittable: false),
          Task(id: "U2", minutes: 60, earliest: 0, deadline: 2, priority: 0, splittable: false),
        ]
      ),
      (
        [Day(index: 0, capacity: 60), Day(index: 1, capacity: 30), Day(index: 2, capacity: 0)],
        [
          Task(id: "S", minutes: 30, earliest: 0, deadline: 1, priority: 1, splittable: true),
          Task(id: "U", minutes: 60, earliest: 0, deadline: 2, priority: 1, splittable: false),
        ]
      ),
    ]
    for (days, tasks) in cases {
      let result = try plan(days: days, tasks: tasks)
      #expect(result.unplaced.isEmpty)
      #expect(
        isLegalPlacement(result.allocations, days: days, tasks: tasks, unplaced: result.unplaced))
      #expect(try plan(days: Array(days.reversed()), tasks: Array(tasks.reversed())) == result)
    }
  }

  @Test func testAlternateOrderingRejectedWhenAnotherTaskRegresses() throws {
    let days = [Day(index: 0, capacity: 60), Day(index: 1, capacity: 60)]
    let tasks = [
      Task(id: "X", minutes: 60, earliest: 0, deadline: 0, priority: 1),
      Task(id: "Y", minutes: 60, earliest: 0, deadline: 1, priority: 2, splittable: false),
      Task(id: "W", minutes: 60, earliest: 0, deadline: 1, priority: 1, splittable: false),
    ]
    let result = try plan(days: days, tasks: tasks)
    #expect(
      result.allocations == [
        Allocation(task: "X", day: 0, minutes: 60), Allocation(task: "Y", day: 1, minutes: 60),
      ])
    #expect(result.unplaced == [Remainder(task: "W", minutes: 60)])
  }

  @Test func testFullyPlacedBaselineIsUnchanged() throws {
    let bestFit = try plan(
      days: [Day(index: 0, capacity: 60), Day(index: 1, capacity: 30)],
      tasks: [
        Task(id: "A", minutes: 30, earliest: 0, deadline: 1, priority: 1, splittable: false),
        Task(id: "B", minutes: 30, earliest: 1, deadline: 1, priority: 1, splittable: false),
      ])
    #expect(
      bestFit.allocations == [
        Allocation(task: "A", day: 0, minutes: 30), Allocation(task: "B", day: 1, minutes: 30),
      ])
    #expect(bestFit.unplaced.isEmpty)

    let atomicFirst = try plan(
      days: [Day(index: 0, capacity: 60), Day(index: 1, capacity: 60)],
      tasks: [
        Task(id: "S", minutes: 60, earliest: 0, deadline: 0, priority: 1),
        Task(id: "U", minutes: 60, earliest: 0, deadline: 1, priority: 1, splittable: false),
      ])
    #expect(
      atomicFirst.allocations == [
        Allocation(task: "S", day: 0, minutes: 60), Allocation(task: "U", day: 1, minutes: 60),
      ])
    #expect(atomicFirst.unplaced.isEmpty)
  }

  @Test func testAtomicRepairMovesOnlyTheSmallestSufficientBlock() throws {
    let days = [Day(index: 0, capacity: 140), Day(index: 1, capacity: 60), Day(index: 2, capacity: 0)]
    let tasks = [
      Task(id: "long", minutes: 60, earliest: 0, deadline: 1, priority: 2, splittable: false),
      Task(id: "short", minutes: 30, earliest: 0, deadline: 1, priority: 1, splittable: false),
      Task(id: "target", minutes: 80, earliest: 0, deadline: 2, priority: 1, splittable: false)
    ]
    let result = try plan(days: days, tasks: tasks)
    #expect(result.allocations == [
      Allocation(task: "long", day: 0, minutes: 60),
      Allocation(task: "short", day: 1, minutes: 30),
      Allocation(task: "target", day: 0, minutes: 80)
    ])
    #expect(result.unplaced.isEmpty)
    #expect(isLegalPlacement(result.allocations, days: days, tasks: tasks))

    let reducedDays = [days[0], Day(index: 1, capacity: 29), days[2]]
    let overloaded = try plan(days: reducedDays, tasks: tasks)
    #expect(overloaded.unplaced == [Remainder(task: "target", minutes: 80)])
    #expect(isLegalPlacement(overloaded.allocations, days: reducedDays, tasks: tasks,
                             unplaced: overloaded.unplaced))
  }

  @Test func testSevenDaySchedulePlacementIsLegalAndOrderIndependent() throws {
    let days = (0..<7).map { index in
      Day(index: index, capacity: 120, reserved: index == 2 ? 30 : 0, rest: index == 3)
    }
    let tasks = [
      Task(id: "passage", minutes: 150, earliest: 0, deadline: 6, priority: 2),
      Task(id: "cars", minutes: 120, earliest: 0, deadline: 2, priority: 3, splittable: false),
      Task(id: "recall", minutes: 90, earliest: 1, deadline: 4, priority: 1),
      Task(id: "review", minutes: 60, earliest: 4, deadline: 6, priority: 1),
    ]
    let result = try plan(days: days, tasks: tasks)
    #expect(
      isLegalPlacement(result.allocations, days: days, tasks: tasks, unplaced: result.unplaced))
    #expect(try plan(days: Array(days.reversed()), tasks: Array(tasks.reversed())) == result)
  }
}

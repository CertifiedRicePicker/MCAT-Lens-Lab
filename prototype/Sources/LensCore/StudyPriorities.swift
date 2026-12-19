// Orders study actions from existing intervention categories and planner leftovers.
// Ordering is categorical, never a weighted score. It is an illustrative heuristic, not a validated
// educational optimum or a deadline-aware ranking. Within gatherEvidence and reviewMixedEvidence,
// areas with one component entirely below its example target precede areas without one. Missing
// evidence is not a weakness, and unplaced work is a heuristic result: it does not prove that the
// work cannot fit.
// Callers must supply comparable, appropriately scoped evidence (one provider, topic, attempt type and
// timing condition per area). This function does not validate provider comparability.

public struct StudyArea: Equatable, Sendable {
    public let id: String
    public let recall: Counts
    public let practice: Counts
    public init(id: String, recall: Counts, practice: Counts) {
        self.id = id; self.recall = recall; self.practice = practice
    }
}

// Raw values define the ordering: earlier kinds are listed first.
public enum StudyPriorityKind: Int, Equatable, Sendable {
    case unplacedWork, reviewWeakArea, gatherEvidence, reviewMixedEvidence, maintain
}

public struct StudyPriority: Equatable, Sendable {
    // An area id for evidence-based items, or a task id for unplaced work.
    // Area and task identifiers occupy separate namespaces and may share the same value.
    // Within one returned list, (kind, id) distinguishes entries. For persistent identity
    // across assessments, use the source namespace (area or task) and id, because an area's
    // priority kind can change.
    public let id: String
    public let kind: StudyPriorityKind
    public let reasons: [String]
}

public enum StudyPriorityError: Error, Equatable, Sendable { case invalidInput }

public func studyPriorities(areas: [StudyArea], unplaced: [Remainder]) throws -> [StudyPriority] {
    guard Set(areas.map(\.id)).count == areas.count, areas.allSatisfy({ !$0.id.isEmpty }),
          unplaced.allSatisfy({ !$0.task.isEmpty && $0.minutes > 0 })
    else { throw StudyPriorityError.invalidInput }

    var minutesByTask: [String: Int] = [:]
    for remainder in unplaced {
        let (sum, overflow) = minutesByTask[remainder.task, default: 0].addingReportingOverflow(remainder.minutes)
        guard !overflow else { throw StudyPriorityError.invalidInput }
        minutesByTask[remainder.task] = sum
    }
    var entries: [(priority: StudyPriority, hasBelowTarget: Bool)] = minutesByTask.map { entry in
        (StudyPriority(id: entry.key, kind: .unplacedWork, reasons: [
            "\(entry.value) minutes of flexible work could not be placed within the supplied days and windows by the baseline planner.",
            "This is a heuristic result, not proof that the work cannot fit; review deadlines or reorder tasks."
        ]), false)
    }
    for area in areas {
        let assessment = interventionAssessment(recall: area.recall, practice: area.practice)
        let kind: StudyPriorityKind
        let summary: String
        switch assessment.intervention {
        case .gatherEvidence:
            kind = .gatherEvidence
            switch (assessment.recall, assessment.practice) {
            case (.insufficientSample, .insufficientSample):
                summary = "Both recall and practice have fewer attempts than their minimums; collect more practice and recall evidence before judging this area."
            case (.insufficientSample, .belowTarget):
                summary = "Recall has fewer attempts than its minimum while practice lies entirely below its example target; review practice and collect more recall evidence."
            case (.belowTarget, .insufficientSample):
                summary = "Practice has fewer attempts than its minimum while recall lies entirely below its example target; review recall and collect more practice evidence."
            case (.insufficientSample, _):
                summary = "Recall has fewer attempts than its minimum; collect more recall evidence before judging this area."
            case (_, .insufficientSample):
                summary = "Practice has fewer attempts than its minimum; collect more practice evidence before judging this area."
            default:
                summary = "Evidence could not be evaluated; check policy settings before judging this area."
            }
        case .investigateFoundation:
            kind = .reviewWeakArea
            summary = "Both components are clearly classified and lie entirely below their example targets (investigateFoundation); review foundational concepts and practice."
        case .applicationPractice:
            kind = .reviewWeakArea
            summary = "Both components are clearly classified: recall is at or above target while practice lies entirely below its example target (applicationPractice); focus on application practice."
        case .recallSupport:
            kind = .reviewWeakArea
            summary = "Both components are clearly classified: practice is at or above target while recall lies entirely below its example target (recallSupport); strengthen recall."
        case .investigateMixedEvidence:
            kind = .reviewMixedEvidence
            if assessment.recall == .belowTarget || assessment.practice == .belowTarget {
                summary = "One component lies entirely below its example target while the other is uncertain; review the below-target component and gather more evidence for the uncertain one."
            } else {
                summary = "At least one component straddles its example target and none lies entirely below it; gather more evidence before changing the plan."
            }
        case .maintenance:
            kind = .maintain
            summary = "Both components lie at or above their example targets; maintain current practice."
        }
        let hasBelowTarget = assessment.recall == .belowTarget || assessment.practice == .belowTarget
        entries.append((StudyPriority(id: area.id, kind: kind, reasons: [summary] + assessment.reasons), hasBelowTarget))
    }
    return entries
        .sorted { ($0.priority.kind.rawValue, $0.hasBelowTarget ? 0 : 1, $0.priority.id)
                < ($1.priority.kind.rawValue, $1.hasBelowTarget ? 0 : 1, $1.priority.id) }
        .map(\.priority)
}

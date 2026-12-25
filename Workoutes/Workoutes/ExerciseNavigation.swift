import SwiftUI
import SwiftData

enum AppTab: Hashable {
    case summary, workouts, exercises, settings
}

struct ExerciseRevealRequest: Equatable {
    let id = UUID()
    let exerciseID: PersistentIdentifier
}

struct ExerciseRevealPosition: Equatable {
    let request: ExerciseRevealRequest
    let frame: CGRect
}

struct ExerciseRevealPositionKey: PreferenceKey {
    static let defaultValue: ExerciseRevealPosition? = nil

    static func reduce(value: inout ExerciseRevealPosition?, nextValue: () -> ExerciseRevealPosition?) {
        value = nextValue() ?? value
    }
}

@MainActor
@Observable
final class ExerciseNavigation {
    var selectedTab: AppTab = .summary
    var selectedGroup: TagGroup?
    var isManagingTags = false
    var showsTraining = false
    var shouldOpenGroupFilter = false
    var isGroupFilterExpanded = false
    var groupFilterFrame: CGRect?

    var selectedGroupTagIDs: Set<PersistentIdentifier>? {
        guard let selectedGroup, !selectedGroup.isDeleted else { return nil }
        return selectedGroup.tagIDs
    }
    var revealRequest: ExerciseRevealRequest?

    func showExerciseCatalog(openGroupFilter: Bool = false) {
        shouldOpenGroupFilter = openGroupFilter
        selectedGroup = nil
        revealRequest = nil
        isManagingTags = false
        selectedTab = .exercises
    }

    func showExercises(in group: TagGroup) {
        guard !group.isDeleted else { return }
        shouldOpenGroupFilter = false
        selectedGroup = group
        revealRequest = nil
        isManagingTags = false
        selectedTab = .exercises
    }

    func reveal(_ exercise: WorkoutExercise) {
        guard !exercise.isDeleted else { return }
        shouldOpenGroupFilter = false
        if let tagIDs = selectedGroupTagIDs,
           !exercise.tags.contains(where: { tagIDs.contains($0.persistentModelID) }) {
            selectedGroup = nil
        }
        // A fresh token also handles repeated taps on the same active exercise.
        revealRequest = ExerciseRevealRequest(exerciseID: exercise.persistentModelID)
        isManagingTags = false
        isGroupFilterExpanded = false
        selectedTab = .exercises
        showsTraining = false
    }
}

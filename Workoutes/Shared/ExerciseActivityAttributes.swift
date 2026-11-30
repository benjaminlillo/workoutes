import ActivityKit
import Foundation

nonisolated struct ExerciseActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var exerciseID: String
        var title: String
        var subtitle: String
        var numberOfSets: Int
        var reps: Int
        var weight: Double
        var increaseLoadNextTime: Bool
        var details: String? = nil
        var tagColors: [String]? = nil
        // Aligned with tagColors; older activities without icons keep their colored dots.
        var tagIconNames: [String?]? = nil
        var accentColorHex: String? = nil
        var displayedWeight: Double? = nil
        var weightUnitSymbol: String? = nil
        var status: ExerciseStatus? = nil
        var sessionID: String? = nil
        var startedAt: Date? = nil
        var elapsedSeconds: Double? = nil
        var isQueued: Bool? = nil
        var queuedExerciseNumber: Int? = nil
        var training: TrainingActivityState? = nil
    }
}

extension ExerciseActivityAttributes.ContentState {
    nonisolated init(trainingSession: TrainingActivityState) {
        self.init(exerciseID: "", title: "", subtitle: "", numberOfSets: 0, reps: 0, weight: 0,
                  increaseLoadNextTime: false, training: trainingSession)
    }
}

nonisolated enum ExerciseStatus: String, Codable {
    case empty
    case playing
    case done
}

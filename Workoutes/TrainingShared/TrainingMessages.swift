import Foundation

struct TrainingCommand: Codable, Sendable {
    enum Action: String, Codable, Sendable {
        case start, selectExercise, updateExercise, clearQueuedExercise
        case advance, advanceAndBump, previousBlock, pause, undo, finish, retrySave, keepLocalRecord
    }
    static let phoneStartTimeout: TimeInterval = 15
    var id = UUID()
    var createdAt = Date()
    var action: Action
    var runID: UUID?
    var revision: Int?
    var plan: TrainingPlan?
    var exercise: TrainingExercise?
    var effort: Int?
    var exerciseBlockIDs: [UUID]?
}

struct PhoneWorkoutEnd: Codable, Sendable {
    let runID: UUID
    let date: Date
    let effort: Int?

    init?(_ run: TrainingRun) {
        guard run.isPhoneOwned == true, let date = run.endedAt else { return nil }
        self.runID = run.id
        self.date = date
        self.effort = run.effort
    }
}

struct WatchHealthResult: Codable, Sendable {
    let runID: UUID
    let workoutID: UUID
    let metrics: TrainingMetrics
    let effortSaved: Bool
}

struct TrainingEnvelope: Codable, Sendable {
    enum Kind: String, Codable, Sendable { case snapshot, phoneState, watchHealth, command, requestSnapshot, plan, failure }
    var kind: Kind
    var sentAt = Date()
    var run: TrainingRun?
    var command: TrainingCommand?
    var plan: TrainingPlan?
    var error: String?
    var phoneWorkoutEnd: PhoneWorkoutEnd?
    var watchHealthResult: WatchHealthResult?
}

import Foundation

nonisolated struct TrainingActivityState: Codable, Hashable {
    enum Phase: String, Codable, Hashable {
        case choosingExercise, series, seriesRest, blockRest, readyToFinish, finished
    }

    enum Action: String {
        case chooseExercise, finishSeries, skipRest, resume, openTraining
    }

    struct Exercise: Codable, Hashable {
        let name: String
        let weight: String
        let repetitions: Int
        let sets: Int
        var subtitle: String? = nil
    }

    struct IconHighlight: Codable, Hashable {
        let iconName: String
        let colorHex: String
    }

    let sessionID: UUID
    let revision: Int
    let phase: Phase
    let exercise: Exercise?
    let queued: Exercise?
    let exerciseNumber: Int
    let exerciseCount: Int
    let setNumber: Int
    let clockStart: Date?
    let restDeadline: Date?
    let pausedAt: Date?
    let elapsedAtFinish: TimeInterval?
    let accentColorHex: String
    var exerciseIcon: [IconHighlight]? = nil
    var nextPhase: Phase? = nil
    var queuedExerciseIcon: [IconHighlight]? = nil

    var restInterval: ClosedRange<Date>? {
        // Older activities carry only the deadline and can still show the countdown.
        guard let clockStart, let restDeadline, clockStart < restDeadline else { return nil }
        return clockStart...restDeadline
    }

    var action: Action? {
        if pausedAt != nil { return .resume }
        switch phase {
        case .choosingExercise: return .chooseExercise
        case .series: return .finishSeries
        case .seriesRest, .blockRest: return .skipRest
        case .readyToFinish: return .openTraining
        case .finished: return nil
        }
    }

    func route(restHasEnded: Bool) -> TrainingActivityRoute {
        if action == .chooseExercise || (restHasEnded && nextPhase == .choosingExercise) {
            return .exercises
        }
        return .training
    }
}

nonisolated enum TrainingActivityRoute: String {
    case training = "/session"
    case exercises = "/exercises"

    var url: URL { URL(string: "workoutes://training\(rawValue)")! }

    init?(url: URL) {
        guard url.scheme == "workoutes", url.host == "training" else { return nil }
        self.init(rawValue: url.path)
    }
}

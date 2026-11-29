import Foundation

extension TrainingActivityState {
    init(run: TrainingRun, weightUnit: WeightUnit, accentColorHex: String) {
        let result = run.currentResult.flatMap { $0.isComplete ? nil : $0 }
        let phase: Phase = switch run.progress.stage {
        case .choosingExercise: .choosingExercise
        case .series: .series
        case .seriesRest: .seriesRest
        case .blockRest: .blockRest
        case .readyToFinish: .readyToFinish
        case .finished: .finished
        }
        self.init(
            sessionID: run.id, revision: run.revision, phase: phase,
            exercise: run.isActive ? result.map { Exercise($0.exercise, unit: weightUnit) } : nil,
            queued: run.queuedExercise.map { Exercise($0, unit: weightUnit) },
            exerciseNumber: run.exerciseNumber, exerciseCount: run.plan.exerciseCount, setNumber: run.seriesNumber,
            clockStart: phase == .series ? run.progress.phaseStartedAt :
                (phase == .readyToFinish ? run.startedAt.addingTimeInterval(run.pausedSeconds) : nil),
            restDeadline: run.restDeadline, pausedAt: run.pausedAt,
            elapsedAtFinish: run.endedAt.map { run.elapsed(at: $0) }, accentColorHex: accentColorHex
        )
    }
}

private extension TrainingActivityState.Exercise {
    init(_ exercise: TrainingExercise, unit: WeightUnit) {
        self.init(name: exercise.name, weight: unit.label(for: exercise.weightKilograms),
                  repetitions: exercise.repetitions, sets: exercise.sets)
    }
}

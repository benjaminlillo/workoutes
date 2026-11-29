import Foundation

extension TrainingActivityState {
    init(run: TrainingRun, weightUnit: WeightUnit, accentColorHex: String) {
        let activeExercise = run.isActive ? run.currentResult.flatMap { $0.isComplete ? nil : $0.exercise } : nil
        let queuedExercise = run.queuedExercise
        let phase = Phase(run.progress.stage)
        let nextPhase: Phase? = {
            guard run.canAdvance else { return nil }
            var next = run
            guard (try? next.advance(at: run.progress.phaseStartedAt)) != nil else { return nil }
            return Phase(next.progress.stage)
        }()
        self.init(
            sessionID: run.id, revision: run.revision, phase: phase,
            exercise: activeExercise.map {
                Exercise($0, unit: weightUnit, subtitle: $0.historySnapshot.map { String($0.subtitle.prefix(160)) })
            },
            queued: queuedExercise.map { Exercise($0, unit: weightUnit) },
            exerciseNumber: run.exerciseNumber, exerciseCount: run.plan.exerciseCount, setNumber: run.seriesNumber,
            clockStart: phase == .series ? run.progress.phaseStartedAt :
                (phase == .readyToFinish ? run.startedAt.addingTimeInterval(run.pausedSeconds) : nil),
            restDeadline: run.restDeadline, pausedAt: run.pausedAt,
            elapsedAtFinish: run.endedAt.map { run.elapsed(at: $0) }, accentColorHex: accentColorHex,
            exerciseIcon: Self.iconHighlights(for: activeExercise), nextPhase: nextPhase,
            queuedExerciseIcon: phase == .blockRest ? Self.iconHighlights(for: queuedExercise) : nil
        )
    }

    private static func iconHighlights(for exercise: TrainingExercise?) -> [IconHighlight]? {
        let highlights = exercise?.historySnapshot?.tags.prefix(12).compactMap { tag -> IconHighlight? in
            guard let icon = tag.iconName.flatMap(MuscleIcon.init(rawValue:)) else { return nil }
            return IconHighlight(iconName: icon.rawValue, colorHex: String(tag.colorHex.prefix(8)))
        }
        return highlights.flatMap { $0.isEmpty ? nil : $0 }
    }
}

private extension TrainingActivityState.Exercise {
    init(_ exercise: TrainingExercise, unit: WeightUnit, subtitle: String? = nil) {
        self.init(name: exercise.name, weight: unit.label(for: exercise.weightKilograms),
                  repetitions: exercise.repetitions, sets: exercise.sets, subtitle: subtitle)
    }
}

private extension TrainingActivityState.Phase {
    init(_ stage: TrainingProgress.Stage) {
        switch stage {
        case .choosingExercise: self = .choosingExercise
        case .series: self = .series
        case .seriesRest: self = .seriesRest
        case .blockRest: self = .blockRest
        case .readyToFinish: self = .readyToFinish
        case .finished: self = .finished
        }
    }
}

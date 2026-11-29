import ActivityKit
import Foundation
import SwiftUI
import WidgetKit

@main
struct WorkoutesWidgetBundle: WidgetBundle {
    var body: some Widget {
        ExerciseLiveActivity()
    }
}

struct ExerciseLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ExerciseActivityAttributes.self) { context in
            summary(context.state, isStale: context.isStale)
                .widgetURL(context.state.training.map { route(for: $0, isStale: context.isStale).url })
                .activityBackgroundTint(context.state.training == nil
                    ? Color(uiColor: UIColor.secondarySystemGroupedBackground.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark)))
                    : Color(hex: "202126"))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    summary(context.state, isStale: context.isStale)
                        .padding(.horizontal, 4)
                        .padding(.bottom, 6)
                }
            } compactLeading: {
                icon(context.state, isStale: context.isStale)
            } compactTrailing: {
                Group {
                    if let training = context.state.training {
                        if training.restDeadline != nil || training.clockStart != nil || training.elapsedAtFinish != nil {
                            TrainingSessionClock(state: training).monospacedDigit().frame(maxWidth: 54)
                        } else if training.phase == .choosingExercise {
                            Text("\(training.exerciseNumber)/\(training.exerciseCount)").monospacedDigit()
                        }
                    } else {
                        Text("\(context.state.numberOfSets) x \(context.state.reps) • \((context.state.displayedWeight ?? context.state.weight).formatted(.number.precision(.fractionLength(0...2))))\(context.state.weightUnitSymbol ?? "kg")")
                    }
                }
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(.white)
            } minimal: {
                icon(context.state, isStale: context.isStale)
            }
            .widgetURL(context.state.training.map { route(for: $0, isStale: context.isStale).url })
        }
    }

    private func route(for training: TrainingActivityState, isStale: Bool) -> TrainingActivityRoute {
        training.route(restHasEnded: isStale && training.restDeadline != nil && training.pausedAt == nil)
    }

    private func icon(_ state: ExerciseActivityAttributes.ContentState, isStale: Bool) -> some View {
        let symbol = state.training.map { training in
            if training.pausedAt != nil { return "pause.fill" }
            if isStale, training.restDeadline != nil { return "checkmark" }
            return training.phase.symbol
        } ?? (state.isQueued == true ? "clock" : "dumbbell.fill")
        return Image(systemName: symbol).foregroundStyle(.white)
    }

    @ViewBuilder
    private func summary(_ state: ExerciseActivityAttributes.ContentState, isStale: Bool) -> some View {
        if let training = state.training {
            let restHasEnded = isStale && training.restDeadline != nil && training.pausedAt == nil
            TrainingSessionCard(state: training, restHasEnded: restHasEnded) { pill in
                if let action = restHasEnded ? TrainingActivityState.Action.openTraining : training.action {
                    switch action {
                    case .chooseExercise, .openTraining:
                        Link(destination: route(for: training, isStale: isStale).url) {
                            pill
                        }
                        .buttonStyle(.plain)
                    case .finishSeries, .skipRest, .resume:
                        Button(intent: TrainingLiveActivityIntent(state: training, action: action)) {
                            pill
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    pill
                }
            }
        } else {
            ExerciseActivitySummary(state: state)
        }
    }
}

#Preview("Training · All States", as: .content, using: ExerciseActivityAttributes()) {
    ExerciseLiveActivity()
} contentStates: {
    trainingPreview(.choosingExercise)
    trainingPreview(.series)
    trainingPreview(.seriesRest, queued: true)
    trainingPreview(.blockRest)
    trainingPreview(.blockRest, queued: true)
    trainingPreview(.seriesRest, paused: true)
    trainingPreview(.readyToFinish)
    trainingPreview(.finished)
}

private func trainingPreview(_ phase: TrainingActivityState.Phase, queued: Bool = false,
                             paused: Bool = false) -> ExerciseActivityAttributes.ContentState {
    let exercise = TrainingActivityState.Exercise(name: "Bench Press", weight: "42.5 kg", repetitions: 10, sets: 3,
                                                  subtitle: "Medium grip")
    let next = TrainingActivityState.Exercise(name: "Dumbbell Row", weight: "24 kg", repetitions: 12, sets: 4)
    let hasActiveExercise = phase == .series || phase == .seriesRest
    let resting = phase == .seriesRest || phase == .blockRest
    let nextPhase: TrainingActivityState.Phase? = switch phase {
    case .series: .seriesRest
    case .seriesRest: .series
    case .blockRest: queued ? .series : .choosingExercise
    default: nil
    }
    return .init(trainingSession: .init(
        sessionID: UUID(), revision: 0, phase: phase,
        exercise: hasActiveExercise ? exercise : nil, queued: queued ? next : nil,
        exerciseNumber: 1, exerciseCount: 4, setNumber: 2,
        clockStart: phase == .series || phase == .readyToFinish ? Date.now.addingTimeInterval(-38) : nil,
        restDeadline: resting ? Date.now.addingTimeInterval(84) : nil, pausedAt: paused ? .now : nil,
        elapsedAtFinish: phase == .finished ? 2_487 : nil, accentColorHex: "B8A9FF",
        exerciseIcon: hasActiveExercise ? [.init(iconName: MuscleIcon.chest.rawValue, colorHex: "FF8800")] : nil,
        nextPhase: nextPhase,
        queuedExerciseIcon: phase == .blockRest && queued
            ? [.init(iconName: MuscleIcon.back.rawValue, colorHex: "B8A9FF")] : nil
    ))
}

#Preview("Active Exercise", as: .content, using: ExerciseActivityAttributes()) {
    ExerciseLiveActivity()
} contentStates: {
    ExerciseActivityAttributes.ContentState(
        exerciseID: "preview", title: "Bench Press", subtitle: "Controlled movement",
        numberOfSets: 3, reps: 10, weight: 32.5, increaseLoadNextTime: false,
        accentColorHex: "B784E8", displayedWeight: 32.5, weightUnitSymbol: "kg", status: .empty, isQueued: true
    )
    ExerciseActivityAttributes.ContentState(
        exerciseID: "preview", title: "Bench Press", subtitle: "Controlled movement",
        numberOfSets: 3, reps: 10, weight: 32.5, increaseLoadNextTime: true,
        details: "Pause at the bottom", tagColors: ["FF8800", "5599FF"],
        tagIconNames: [MuscleIcon.chest.rawValue, nil],
        accentColorHex: "B784E8", displayedWeight: 32.5, weightUnitSymbol: "kg", status: .playing
    )
    ExerciseActivityAttributes.ContentState(
        exerciseID: "preview", title: "Bench Press", subtitle: "Controlled movement",
        numberOfSets: 3, reps: 10, weight: 32.5, increaseLoadNextTime: true,
        accentColorHex: "B784E8", displayedWeight: 32.5, weightUnitSymbol: "kg", status: .done
    )
    ExerciseActivityAttributes.ContentState(
        exerciseID: "preview", title: "Bench Press", subtitle: "Controlled movement",
        numberOfSets: 3, reps: 10, weight: 32.5, increaseLoadNextTime: false,
        accentColorHex: "B784E8", displayedWeight: 32.5, weightUnitSymbol: "kg", status: .empty
    )
}

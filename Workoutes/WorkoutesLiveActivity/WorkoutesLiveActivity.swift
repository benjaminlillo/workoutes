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
                .widgetURL(context.state.training.map { _ in TrainingActivityRoute.training.url })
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
            .widgetURL(context.state.training.map { _ in TrainingActivityRoute.training.url })
        }
    }

    private func route(for training: TrainingActivityState, isStale: Bool) -> TrainingActivityRoute {
        training.route(restHasEnded: isStale && training.restDeadline != nil && training.pausedAt == nil)
    }

    @ViewBuilder
    private func icon(_ state: ExerciseActivityAttributes.ContentState, isStale: Bool) -> some View {
        if let training = state.training, let interval = training.restInterval {
            RestProgressIcon(interval: interval, pausedAt: training.pausedAt, isStale: isStale)
        } else {
            let symbol = state.training.map { training in
                if training.pausedAt != nil { return "pause.fill" }
                if isStale, training.restDeadline != nil { return "checkmark" }
                return training.phase.symbol
            } ?? (state.isQueued == true ? "clock" : "dumbbell.fill")
            Image(systemName: symbol).foregroundStyle(.white)
        }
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

private struct RestProgressIcon: View {
    let interval: ClosedRange<Date>
    let pausedAt: Date?
    let isStale: Bool

    private var color: Color { Color(hex: pausedAt == nil ? "F6C77E" : "C8C6D1") }

    var body: some View {
        Group {
            if let pausedAt {
                let elapsed = pausedAt.timeIntervalSince(interval.lowerBound)
                let duration = interval.upperBound.timeIntervalSince(interval.lowerBound)
                ProgressView(value: min(max(elapsed / duration, 0), 1))
                    .accessibilityLabel("Rest Paused")
            } else if isStale {
                ProgressView(value: 1.0)
                    .accessibilityLabel("Rest Complete")
            } else {
                ProgressView(timerInterval: interval, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .accessibilityLabel("Rest")
            }
        }
        .progressViewStyle(.circular)
        .tint(color)
        .frame(width: 24, height: 24)
        .overlay {
            Image(systemName: pausedAt != nil ? "pause.fill" : (isStale ? "checkmark" : "hourglass"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color)
                .accessibilityHidden(true)
        }
    }
}

#Preview("Rest · Compact", as: .dynamicIsland(.compact), using: ExerciseActivityAttributes()) {
    ExerciseLiveActivity()
} contentStates: {
    trainingPreview(.seriesRest)
    trainingPreview(.blockRest, queued: true)
    trainingPreview(.blockRest, paused: true)
}

#Preview("Rest · Minimal", as: .dynamicIsland(.minimal), using: ExerciseActivityAttributes()) {
    ExerciseLiveActivity()
} contentStates: {
    trainingPreview(.blockRest)
    trainingPreview(.seriesRest, paused: true)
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
    let now = Date.now
    let restDuration: TimeInterval? = switch phase {
    case .seriesRest: 120
    case .blockRest: 300
    default: nil
    }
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
        clockStart: restDuration.map { now.addingTimeInterval(84 - $0) }
            ?? (phase == .series || phase == .readyToFinish ? now.addingTimeInterval(-38) : nil),
        restDeadline: restDuration.map { _ in now.addingTimeInterval(84) }, pausedAt: paused ? now : nil,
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

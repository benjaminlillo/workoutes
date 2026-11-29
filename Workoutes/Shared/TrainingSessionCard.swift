import Foundation
import SwiftUI

struct TrainingSessionCard<Action: View>: View {
    let state: TrainingActivityState
    var restHasEnded = false
    @ViewBuilder var action: () -> Action
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var accent: Color { Color(hex: state.accentColorHex) }
    private var phaseColor: Color { state.restDeadline == nil ? accent : Color(hex: "F6C77E") }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            let layout = dynamicType.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) :
                AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
            layout {
                Label {
                    if restHasEnded { Text("Rest Complete") }
                    else if state.pausedAt != nil { Text("Paused · \(Text(state.phase.label))") }
                    else { Text(state.phase.label) }
                } icon: {
                    Image(systemName: restHasEnded ? "checkmark" : (state.pausedAt == nil ? state.phase.symbol : "pause.fill"))
                        .accessibilityHidden(true)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(phaseColor)
                .layoutPriority(1)

                if !dynamicType.isAccessibilitySize { Spacer(minLength: 0) }

                if state.restDeadline != nil || state.clockStart != nil || state.elapsedAtFinish != nil {
                    TrainingSessionClock(state: state)
                        .font(.system(.title2, design: .rounded, weight: .semibold).monospacedDigit())
                        .foregroundStyle(state.restDeadline == nil ? .white : phaseColor)
                        .frame(maxWidth: 96, alignment: .trailing)
                }
            }

            if let exercise = state.displayedExercise {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if state.phase == .blockRest {
                            Text("Queued").font(.caption.weight(.semibold)).foregroundStyle(accent)
                        }
                        Text(exercise.name).font(.headline).lineLimit(dynamicType.isAccessibilitySize ? 2 : 1)
                    }
                    exerciseDetails(exercise)
                }
            } else if state.phase == .choosingExercise {
                Text("Exercise \(state.exerciseNumber) of \(state.exerciseCount)")
                    .font(.subheadline).foregroundStyle(.secondary)
            }

            if state.phase != .blockRest, let next = state.queued {
                Label {
                    Text("Queued · \(next.name)").lineLimit(1)
                } icon: {
                    Image(systemName: "text.line.first.and.arrowtriangle.forward").accessibilityHidden(true)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            action()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .background(Color(hex: "202126"), in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain)
    }

    private func exerciseDetails(_ exercise: TrainingActivityState.Exercise) -> some View {
        let series = switch state.phase {
        case .seriesRest: String(localized: "Next Series \(state.setNumber) of \(exercise.sets)")
        case .series: String(localized: "Series \(state.setNumber) of \(exercise.sets)")
        default: String(localized: "\(exercise.sets) sets")
        }
        let reps = String(localized: "\(exercise.repetitions) reps")
        return Text(verbatim: [series, reps, exercise.weight].joined(separator: " · "))
            .font(.subheadline).foregroundStyle(.secondary)
            .lineLimit(dynamicType.isAccessibilitySize ? 2 : 1)
    }
}

struct TrainingSessionClock: View {
    let state: TrainingActivityState
    var body: some View {
        if let finished = state.elapsedAtFinish {
            Text(verbatim: Self.label(finished))
        } else if let pausedAt = state.pausedAt {
            if let deadline = state.restDeadline {
                Text(verbatim: Self.label(deadline.timeIntervalSince(pausedAt)))
            } else if let start = state.clockStart {
                Text(verbatim: Self.label(pausedAt.timeIntervalSince(start)))
            }
        } else if let deadline = state.restDeadline {
            let start = min(Date.now, deadline)
            Text(timerInterval: start...deadline, countsDown: true)
        } else if let start = state.clockStart {
            Text(start, style: .timer)
        }
    }

    private static func label(_ time: TimeInterval) -> String {
        let seconds = Int(max(0, time.isFinite ? time : 0).rounded(.up))
        if seconds >= 3_600 {
            return String(format: "%d:%02d:%02d", seconds / 3_600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

struct TrainingCardActionLabel: View {
    let action: TrainingActivityState.Action
    let accentColorHex: String

    var body: some View {
        Label(action.label, systemImage: action.symbol)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .foregroundStyle(Color(hex: accentColorHex))
            .background(.white.opacity(0.08), in: .capsule)
    }
}

extension TrainingActivityState.Phase {
    var label: LocalizedStringKey {
        switch self {
        case .choosingExercise: "Choose an Exercise"
        case .series: "Series in Progress"
        case .seriesRest: "Rest Between Sets"
        case .blockRest: "Rest Between Exercises"
        case .readyToFinish: "All Blocks Complete"
        case .finished: "Training Complete"
        }
    }

    var symbol: String {
        switch self {
        case .choosingExercise: "dumbbell"
        case .series: "dumbbell.fill"
        case .seriesRest, .blockRest: "timer"
        case .readyToFinish, .finished: "checkmark.circle.fill"
        }
    }
}

private extension TrainingActivityState.Action {
    var label: LocalizedStringKey {
        switch self {
        case .chooseExercise: "Exercises"
        case .finishSeries: "Finish Series"
        case .skipRest: "Skip Rest"
        case .resume: "Resume Training"
        case .openTraining: "Review Training"
        }
    }

    var symbol: String {
        switch self {
        case .chooseExercise: "plus"
        case .finishSeries: "checkmark"
        case .skipRest: "forward.end.fill"
        case .resume: "play.fill"
        case .openTraining: "arrow.right"
        }
    }
}

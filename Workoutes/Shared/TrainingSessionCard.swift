import Foundation
import SwiftUI

enum TrainingSessionCardLayout {
    static let height: CGFloat = 168
    static let cornerRadius: CGFloat = 20
}

struct TrainingSessionCard<Control: View>: View {
    var state: TrainingActivityState? = nil
    var planName = ""
    var restHasEnded = false
    var idleAccentColorHex = "B8A9FF"
    var clockPresentation: TrainingStagePill.Presentation = .action
    @ViewBuilder var control: (TrainingStagePill) -> Control

    private var accent: Color { Color(hex: state?.accentColorHex ?? idleAccentColorHex) }
    private let cardBackground = Color(hex: "202126")

    private var queuedExercise: TrainingActivityState.Exercise? {
        guard let state, state.phase == .blockRest, state.exercise == nil else { return nil }
        return state.queued
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: state == nil ? .center : .top, spacing: 9) {
                exerciseArt
                    .frame(width: 44, height: 44)
                    .overlay(alignment: .bottomTrailing) {
                        if queuedExercise != nil {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(accent)
                                .frame(width: 18, height: 18)
                                .background(cardBackground, in: .circle)
                        }
                    }
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    title
                        .font(.title3.bold())
                        .lineLimit(caption == nil ? 2 : 1)
                        .minimumScaleFactor(0.85)
                    if let subtitle {
                        subtitle.font(.footnote).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                    if let caption {
                        caption.font(.caption2.weight(.semibold))
                            .foregroundStyle(clock.color)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                control(clock)
            }
            .frame(maxHeight: .infinity, alignment: state == nil ? .leading : .topLeading)

            if state != nil {
                Divider()

                let exercise = state?.exercise ?? queuedExercise
                ExerciseCardMetrics {
                    metric("Weight", icon: "dumbbell.fill", value: exercise?.weight)
                } sets: {
                    metric(queuedExercise == nil ? "Sets" : "Queued", icon: "square.stack.3d.up.fill",
                           value: seriesCount, labelColor: queuedExercise == nil ? nil : accent)
                } repetitions: {
                    metric("Repetitions", icon: "repeat", value: exercise?.repetitions.formatted())
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .frame(height: TrainingSessionCardLayout.height)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .background(cardBackground, in: .rect(cornerRadius: TrainingSessionCardLayout.cornerRadius))
        .accessibilityElement(children: .contain)
    }

    private var title: Text {
        if let exercise = state?.exercise { return Text(verbatim: exercise.name) }
        guard let state else { return Text("Start Training") }
        if restHasEnded { return Text("Rest Complete") }
        if state.pausedAt != nil {
            return state.restDeadline == nil ? Text("Paused") : Text("Rest Paused")
        }
        if state.phase == .blockRest || state.phase == .seriesRest { return Text("Rest") }
        if state.phase == .readyToFinish { return Text("Blocks Complete") }
        return Text(state.phase.label)
    }

    private var subtitle: Text? {
        guard let state else { return Text(verbatim: planName) }
        if let exercise = state.exercise {
            return exercise.subtitle.flatMap { $0.isEmpty ? nil : Text(verbatim: $0) }
        }
        switch state.phase {
        case .choosingExercise:
            return Text("Exercise \(state.exerciseNumber) of \(state.exerciseCount)")
        case .blockRest:
            if let queuedExercise { return Text(verbatim: queuedExercise.name) }
            return state.exerciseNumber < state.exerciseCount ? Text("Queue an Exercise") : nil
        case .readyToFinish:
            return Text("\(state.exerciseCount) of \(state.exerciseCount) exercises")
        case .finished:
            return Text("Total Duration")
        case .series, .seriesRest:
            return nil
        }
    }

    private var caption: Text? {
        guard let state, state.exercise != nil else { return nil }
        if restHasEnded { return Text("Rest Complete") }
        if state.pausedAt != nil {
            return state.restDeadline == nil ? Text("Paused") : Text("Rest Paused")
        }
        if state.phase == .seriesRest { return Text("Rest Between Sets") }
        return state.queued.map { Text("Queued · \($0.name)") }
    }

    private var seriesCount: String? {
        if let queuedExercise { return String(localized: "\(queuedExercise.sets) sets") }
        guard let state, let exercise = state.exercise else { return nil }
        return String(localized: "\(state.setNumber) of \(exercise.sets)")
    }

    private var clock: TrainingStagePill {
        TrainingStagePill(state: state, accent: accent, restHasEnded: restHasEnded, presentation: clockPresentation)
    }

    @ViewBuilder
    private var exerciseArt: some View {
        let icon = queuedExercise == nil ? state?.exerciseIcon : state?.queuedExerciseIcon
        let highlights = icon?.compactMap { tag -> MuscleComposition.Highlight? in
            guard let icon = MuscleIcon(rawValue: tag.iconName) else { return nil }
            return .init(icon: icon, colorHex: tag.colorHex)
        } ?? []
        if !highlights.isEmpty {
            ComposedMuscleIcon(composition: MuscleComposition(highlights: highlights), size: CGSize(width: 44, height: 44))
        } else {
            Image(systemName: placeholderSymbol)
                .font(.title3.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    private var placeholderSymbol: String {
        if queuedExercise != nil { return "dumbbell" }
        guard let state else { return "dumbbell" }
        if state.pausedAt != nil, state.exercise == nil { return "pause" }
        if state.phase == .readyToFinish { return "flag" }
        return state.phase.symbol
    }

    private func metric(_ label: LocalizedStringResource, icon: String, value: String?, labelColor: Color? = nil) -> some View {
        ExerciseMetricView(systemImage: icon, value: value ?? "—", label: String(localized: label),
                           compact: true, labelColor: labelColor)
            .foregroundStyle(value == nil ? .secondary : .primary)
            .frame(height: 44)
    }
}

struct TrainingStagePill: View {
    enum Presentation { case action, details, clock }

    let state: TrainingActivityState?
    let accent: Color
    var restHasEnded = false
    var presentation: Presentation = .action

    var color: Color {
        if state?.pausedAt != nil || state?.phase == .finished { return Color(hex: "C8C6D1") }
        return state?.restDeadline == nil ? accent : Color(hex: "F6C77E")
    }

    var body: some View {
        HStack(spacing: 5) {
            TrainingSessionClock(state: restHasEnded ? nil : state)
                .font(.system(.footnote, design: .rounded, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)

            if presentation != .clock {
                Image(systemName: presentation == .details ? "chevron.up" : symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 14)
                    .accessibilityLabel(presentation == .details ? Text("Review Training") : actionLabel)
            }
        }
        .padding(.horizontal, 9)
        .frame(width: 82, height: 36)
        .foregroundStyle(color)
        .background(color.opacity(0.13), in: .capsule)
        .frame(height: 44, alignment: state == nil ? .center : .top)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    var symbol: String {
        guard let state else { return "play.fill" }
        if state.route(restHasEnded: restHasEnded) == .exercises { return "plus" }
        return state.action == nil ? "checkmark" : "forward.end.fill"
    }

    private var actionLabel: Text {
        guard let state else { return Text("Start Training") }
        if restHasEnded {
            return state.route(restHasEnded: true) == .exercises ? Text("Exercises") : Text("Review Training")
        }
        switch state.action {
        case .chooseExercise: return Text("Exercises")
        case .finishSeries: return Text("Finish Series")
        case .skipRest: return Text("Skip Rest")
        case .resume: return Text("Resume Training")
        case .openTraining: return Text("Review Training")
        case nil: return Text("Training Complete")
        }
    }
}

struct TrainingSessionClock: View {
    let state: TrainingActivityState?

    var body: some View {
        if let finished = state?.elapsedAtFinish {
            Text(verbatim: Self.label(finished))
        } else if let state, let pausedAt = state.pausedAt {
            let time = state.restDeadline?.timeIntervalSince(pausedAt)
                ?? state.clockStart.map { pausedAt.timeIntervalSince($0) }
                ?? 0
            Text(verbatim: Self.label(time))
        } else if let deadline = state?.restDeadline {
            let start = min(Date.now, deadline)
            Text(timerInterval: start...deadline, countsDown: true)
        } else if let start = state?.clockStart {
            Text(start, style: .timer)
        } else {
            Text(verbatim: "00:00")
        }
    }

    private static func label(_ time: TimeInterval) -> String {
        let seconds = Int(max(0, time.isFinite ? time : 0).rounded(.up))
        if seconds >= 3_600 {
            return String(format: "%d:%02d:%02d", seconds / 3_600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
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

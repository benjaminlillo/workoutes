import SwiftUI

struct WatchActiveTrainingView: View {
    let run: TrainingRun
    let isBusy: Bool
    var onAction: (TrainingCommand.Action) -> Void
    var onFinish: () -> Void
    @State private var screen = 1
    @State private var page = 0

    var body: some View {
        TabView(selection: $screen) {
            controls.tag(0)
            TabView(selection: $page) {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    WatchTrainingProgressPage(run: run, date: timeline.date)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { advance() }
                        .accessibilityAction(named: Text(String(localized: "Advance"))) { advance() }
                }
                .accessibilityIdentifier("watchTrainingProgress")
                .tag(0)
                WatchTrainingDetailsPage(run: run)
                    .accessibilityIdentifier("watchTrainingDetails")
                    .tag(1)
            }
            .tabViewStyle(.verticalPage(transitionStyle: .identity))
            .tag(1)
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
    }

    private var controls: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text(String(localized: "Controls")).font(.headline).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
                    control(run.pausedAt == nil ? String(localized: "Pause") : String(localized: "Resume"),
                            symbol: run.pausedAt == nil ? "pause.fill" : "play.fill", color: .yellow) {
                        onAction(.pause)
                        showProgress()
                    }
                    control(String(localized: "Finish"), symbol: "xmark", color: .red, action: onFinish)
                    control(String(localized: "Previous Block"), symbol: "backward.end.fill", enabled: run.canReturnToPreviousBlock) {
                        onAction(.previousBlock)
                        showProgress()
                    }
                    .accessibilityIdentifier("watchPreviousBlock")
                    control(run.progress.stage == .series ? String(localized: "Finish Series") : String(localized: "Skip Rest"),
                            symbol: "forward.end.fill", enabled: run.canAdvance) {
                        advance()
                        showProgress()
                    }
                }
                Button(String(localized: "Undo Last Transition"), systemImage: "arrow.uturn.backward") {
                    onAction(.undo)
                    showProgress()
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(run.undo == nil || run.pausedAt != nil)
            }
            .disabled(isBusy)
            .padding(.horizontal, 4)
        }
        .accessibilityIdentifier("watchTrainingControls")
    }

    private func control(_ title: String, symbol: String, color: Color = .white,
                         enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 54, height: 54)
                    .background(color.opacity(0.18), in: Circle())
                Text(title).font(.system(size: 13, weight: .medium))
                    .multilineTextAlignment(.center).lineLimit(2)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(title)
    }

    private func showProgress() {
        page = 0
        screen = 1
    }

    private func advance() {
        if run.canAdvance && !isBusy { onAction(.advance) }
    }
}

private struct WatchTrainingProgressPage: View {
    let run: TrainingRun
    let date: Date

    private var isResting: Bool { [.seriesRest, .blockRest].contains(run.progress.stage) }
    private var phaseColor: Color { isResting ? .yellow : .green }
    private var showsQueuedExercise: Bool { run.progress.stage == .blockRest && run.queuedExercise != nil }
    private var displayedExercise: TrainingExercise? {
        showsQueuedExercise ? run.queuedExercise : run.currentResult?.exercise
    }
    private var stageTime: String {
        if let remaining = run.remaining(at: date) { return TrainingClock.label(remaining) }
        if run.isPhoneOwned != true { return TrainingClock.label(run.phaseElapsed(at: date)) }
        guard let start = run.sessionCardClockStart else { return "00:00" }
        return TrainingClock.label((run.pausedAt ?? date).timeIntervalSince(start))
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 210
            VStack(alignment: .leading, spacing: compact ? 4 : 7) {
                exerciseSummary(compact: compact)
                HStack(alignment: .center, spacing: 6) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(run.pausedAt != nil ? String(localized: "Paused") : (isResting ? String(localized: "Rest") : String(localized: "Training")))
                            .font(.system(size: compact ? 13 : 14, weight: .medium))
                        Text(verbatim: stageTime)
                            .font(.system(size: compact ? 46 : 52, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.65)
                    }
                    .foregroundStyle(phaseColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(spacing: 2) {
                        Image(systemName: "heart.fill").foregroundStyle(.red)
                        Text(run.metrics.heartRate.map { "\(Int($0))" } ?? "—")
                            .font(.system(size: compact ? 21 : 23, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Text(String(localized: "BPM")).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .font(.caption2)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(String(localized: "Heart Rate"))
                    .accessibilityValue(run.metrics.heartRate.map { String(localized: "\(Int($0)) BPM") } ?? String(localized: "Unavailable"))
                }
                HStack {
                    Text(String(localized: "Total")).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text(TrainingClock.label(run.elapsed(at: date))).monospacedDigit()
                }
                .font(.system(size: compact ? 15 : 16, weight: .medium))
                .padding(.horizontal, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 18)
    }

    private func exerciseSummary(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 4) {
            HStack(spacing: 4) {
                Text(showsQueuedExercise ? "Next · \(run.queuedExerciseNumber ?? 0) / \(run.plan.exerciseCount)"
                     : "Exercise \(run.exerciseNumber) / \(run.plan.exerciseCount)")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if run.isSimulatorPreview == true {
                    Text(String(localized: "Preview")).foregroundStyle(.orange)
                }
            }
            .font(.system(size: compact ? 12 : 13, weight: .medium))
            .lineLimit(1).minimumScaleFactor(0.8)
            Text(displayedExercise?.name ?? (run.progress.stage == .blockRest ? String(localized: "Rest") :
                 (run.progress.stage == .readyToFinish ? String(localized: "All Blocks Complete") : String(localized: "Choose an Exercise"))))
                .font(.system(size: compact ? 20 : 22, weight: .semibold))
                .lineLimit(2).minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let exercise = displayedExercise {
                HStack(spacing: 4) {
                    Text(exercise.weightLabel)
                    Text("·").foregroundStyle(.secondary)
                    Text("\(exercise.repetitions) reps")
                }
                .font(.system(size: compact ? 14 : 16)).lineLimit(1).minimumScaleFactor(0.8)
                Text(showsQueuedExercise ? String(localized: "Queued · \(exercise.sets) series") : run.phaseTitle)
                    .font(.system(size: compact ? 13 : 14, weight: .medium)).foregroundStyle(phaseColor)
                    .lineLimit(1).minimumScaleFactor(0.8)
            } else if run.progress.stage == .choosingExercise {
                Text(String(localized: "Select on iPhone")).font(.system(size: 14)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct WatchTrainingDetailsPage: View {
    let run: TrainingRun

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(String(localized: "Details")).font(.headline)
                if let queued = run.queuedExercise, let number = run.queuedExerciseNumber {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Up Next · Exercise \(number)").font(.subheadline).foregroundStyle(.secondary)
                        Text(queued.name).font(.headline)
                        Text("\(queued.weightLabel) · \(queued.repetitions) reps · \(queued.sets) series")
                            .font(.subheadline)
                    }
                    Divider()
                }
                metric(String(localized: "Active Calories"), value: run.metrics.activeCalories, unit: "kcal", symbol: "flame.fill", color: .pink)
                metric(String(localized: "Total Calories"), value: run.metrics.totalCalories, unit: "kcal", symbol: "flame", color: .pink)
                metric(String(localized: "Average Heart Rate"), value: run.metrics.averageHeartRate, unit: String(localized: "BPM"), symbol: "heart.fill", color: .red)
                metric(String(localized: "Maximum Heart Rate"), value: run.metrics.maximumHeartRate, unit: String(localized: "BPM"), symbol: "heart.fill", color: .red)
                if let zone = run.metrics.currentZone {
                    Label("Zone \(zone + 1)", systemImage: "heart.text.clipboard")
                        .font(.subheadline)
                }
                ForEach(run.metrics.zones.sorted(by: { $0.id < $1.id })) { zone in
                    HStack {
                        Text("Zone \(zone.id + 1)")
                        Spacer()
                        Text(TrainingClock.label(zone.seconds)).monospacedDigit()
                    }
                    .font(.subheadline)
                }
                Text("Block \(min(run.progress.blockIndex + 1, run.plan.blocks.count)) / \(run.plan.blocks.count)")
                    .font(.subheadline).foregroundStyle(.secondary)
                if run.isSimulatorPreview == true {
                    Text(String(localized: "Simulator Preview · No Health recording")).font(.caption2).foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 18)
        }
    }

    private func metric(_ title: String, value: Double?, unit: String, symbol: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Label(value.map { "\(Int($0)) \(unit)" } ?? "— \(unit)", systemImage: symbol)
                .font(.system(.title2, design: .rounded, weight: .medium))
                .foregroundStyle(color).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

import SwiftUI
import SwiftData

struct CurrentTrainingView: View {
    let controller: PhoneTrainingController
    let run: TrainingRun
    let exercises: [WorkoutExercise]

    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .metric
    @AppStorage("appAccentColor") private var accentColorRawValue = ThemeColor.indigo.rawValue
    @Environment(ExerciseNavigation.self) private var navigation: ExerciseNavigation?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var finishingRun: TrainingRun?

    private var theme: ThemeColor { ThemeColor.resolve(accentColorRawValue) }

    var body: some View {
        let state = TrainingActivityState(run: run, weightUnit: weightUnit, accentColorHex: theme.hex(for: .dark))
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                TrainingSessionCard(state: state, clockPresentation: .clock) { $0 }
                    .contentShape(.rect)
                    .simultaneousGesture(
                        LongPressGesture().onEnded { _ in controller.advanceAndBump() },
                        isEnabled: run.canAdvanceAndBump && controller.canControl
                    )
                    .accessibilityIdentifier("currentTrainingCard")

                controls

                roadmap
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .navigationTitle(run.plan.localizedName)
        .navigationBarTitleDisplayMode(.inline)
        .defaultScreenBackground()
        .accessibilityIdentifier("currentTraining")
        .sheet(item: $finishingRun) { session in
            TrainingFinishSheet(isSimulatorPreview: session.isSimulatorPreview == true,
                                isPhoneOwned: session.isPhoneOwned == true) { effort in
                if controller.run?.id == session.id { controller.finish(effort: effort) }
                finishingRun = nil
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if let navigation {
                exerciseLinks(navigation: navigation)
            }

            if !controller.canControl {
                HStack {
                    Label("Watch Controls Unavailable", systemImage: "applewatch")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise", action: controller.refresh)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                }
            }

            VStack(spacing: 12) {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 8),
                                    count: dynamicTypeSize.isAccessibilitySize ? 2 : 4)
                LazyVGrid(columns: columns, alignment: .center, spacing: 12) {
                    TrainingControlButton(kind: .previousBlock, run: run, action: controller.previousBlock)
                        .accessibilityIdentifier("trainingPreviousBlock")
                    TrainingControlButton(kind: .pause, run: run, action: controller.pause)
                        .accessibilityIdentifier("trainingPause")
                    TrainingControlButton(kind: .advance, run: run, action: controller.advance)
                        .accessibilityIdentifier("trainingAdvance")
                    TrainingControlButton(kind: .finish, run: run) {
                        if run.plan.asksForEffortRating { finishingRun = run }
                        else { controller.finish(effort: nil) }
                    }
                    .accessibilityIdentifier("trainingFinish")
                }

                if run.canAdvanceAndBump {
                    TrainingBumpButton(action: controller.advanceAndBump)
                        .accessibilityIdentifier("trainingAdvanceAndBump")
                }

                if run.canSelectExercise, let navigation {
                    Button {
                        navigation.showsTraining = false
                        navigation.showExerciseCatalog(openGroupFilter: run.progress.stage != .choosingExercise)
                    } label: {
                        Label(run.progress.stage == .choosingExercise ? "Choose an Exercise" : "Queue an Exercise",
                              systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .accessibilityIdentifier("trainingSelectExercise")
                }

                if run.undo != nil || run.queuedExercise != nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { secondaryControls }
                        VStack(spacing: 8) { secondaryControls }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(run.pausedAt != nil)
                }
            }
            .disabled(!controller.canControl)
            .opacity(controller.canControl ? 1 : 0.45)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Controls")
    }

    @ViewBuilder
    private func exerciseLinks(navigation: ExerciseNavigation) -> some View {
        let current = run.currentResult
        let active = catalogExercise(current?.isComplete == false ? current?.exercise : nil)
        let queued = catalogExercise(run.queuedExercise)

        if let active {
            exerciseLink("Show Active Exercise", exercise: active, navigation: navigation)
                .accessibilityIdentifier("trainingShowActiveExercise")
        } else if let last = catalogExercise(lastCompletedExercise), last.persistentModelID != queued?.persistentModelID {
            exerciseLink("Show Last Exercise", exercise: last, navigation: navigation)
                .accessibilityIdentifier("trainingShowLastExercise")
        }

        if let queued, queued.persistentModelID != active?.persistentModelID {
            exerciseLink("Show Queued Exercise", exercise: queued, navigation: navigation)
                .accessibilityIdentifier("trainingShowQueuedExercise")
        }
    }

    private var lastCompletedExercise: TrainingExercise? {
        run.progress.results
            .compactMap { result in result.completedAt.map { (date: $0, exercise: result.exercise) } }
            .max { $0.date < $1.date }?.exercise
    }

    private func catalogExercise(_ exercise: TrainingExercise?) -> WorkoutExercise? {
        guard let exercise else { return nil }
        return exercises.first { !$0.isDeleted && $0.stableID == exercise.id }
    }

    private func exerciseLink(_ title: LocalizedStringKey, exercise: WorkoutExercise,
                              navigation: ExerciseNavigation) -> some View {
        Button {
            navigation.reveal(exercise)
        } label: {
            Label(title, systemImage: "arrow.up.forward")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .controlSize(.regular)
        .accessibilityValue(Text(verbatim: exercise.title))
    }

    @ViewBuilder
    private var secondaryControls: some View {
        if run.undo != nil {
            Button("Undo Last Transition", systemImage: "arrow.uturn.backward", action: controller.undo)
                .accessibilityIdentifier("trainingUndo")
        }
        if run.queuedExercise != nil {
            Button("Remove Queued Exercise", systemImage: "xmark", action: controller.clearQueuedExercise)
                .accessibilityIdentifier("trainingClearQueued")
        }
    }

    private var roadmap: some View {
        let results = Dictionary(run.progress.results.map { ($0.blockID, $0) }, uniquingKeysWith: { first, _ in first })
        let queued = run.progress.queuedExercise
        return VStack(alignment: .leading, spacing: 8) {
            Text("Blocks")
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(run.plan.blocks.enumerated()), id: \.element.id) { index, block in
                    let result = results[block.id]
                    let scheduled = queued?.blockID == block.id ? queued?.exercise : nil
                    TrainingRoadmapRow(block: block, result: result, queued: scheduled, weightUnit: weightUnit,
                                       isCurrent: index == run.progress.blockIndex,
                                       isComplete: result?.isComplete == true || (block.kind == .rest && index < run.progress.blockIndex),
                                       isFirst: index == 0, isLast: index == run.plan.blocks.count - 1)
                        .accessibilityIdentifier("currentTrainingBlock.\(index)")
                }
            }
        }
    }
}

private struct TrainingRoadmapRow: View {
    let block: TrainingBlock
    let result: TrainingExerciseResult?
    let queued: TrainingExercise?
    let weightUnit: WeightUnit
    let isCurrent: Bool
    let isComplete: Bool
    let isFirst: Bool
    let isLast: Bool

    private var exercise: TrainingExercise? { result?.exercise ?? queued }
    private var title: Text {
        if let exercise { return Text(verbatim: exercise.name) }
        return block.kind == .rest ? Text("Rest") : Text("Exercise Block")
    }
    private var status: Text {
        if isCurrent { return Text("Active") }
        if isComplete { return Text("Completed") }
        if queued != nil { return Text("Queued") }
        return Text("Up Next")
    }
    private var markerSymbol: String {
        if isCurrent { return "play.fill" }
        if isComplete { return "checkmark" }
        return block.kind == .rest ? "timer" : "dumbbell"
    }

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: markerSymbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 32, height: 32)
                .background(.background, in: .circle)
                .overlay {
                    if isCurrent { Circle().fill(.tint.opacity(0.15)) }
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                title.font(.subheadline.weight(isCurrent ? .semibold : .medium))
                if let exercise {
                    let weight = weightUnit.label(for: exercise.weightKilograms)
                    Text("\(weight) · \(exercise.repetitions) reps · \(result?.sets.count ?? 0)/\(exercise.sets) series")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if block.kind == .rest {
                    Text(verbatim: TrainingClock.label(TimeInterval(block.seconds)))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 12)

            if isCurrent || queued != nil {
                status
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .padding(.leading, 8)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(alignment: .leading) {
            VStack(spacing: 0) {
                Rectangle().opacity(isFirst ? 0 : 1)
                Rectangle().opacity(isLast ? 0 : 1)
            }
            .foregroundStyle(.secondary.opacity(0.23))
            .frame(width: 1)
            .padding(.leading, 25.5)
        }
        .background {
            if isCurrent { RoundedRectangle(cornerRadius: 14).fill(.tint.opacity(0.09)) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(status)
    }
}

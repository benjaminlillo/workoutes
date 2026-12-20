import SwiftUI

struct TrainingMiniBarInset: ViewModifier {
    fileprivate static let minimumContentHeight: CGFloat = 54
    fileprivate static let verticalPadding: CGFloat = 2
    private static let topSpacing: CGFloat = 6
    private static let bottomSpacing: CGFloat = 8
    static var minimumHeight: CGFloat {
        minimumContentHeight + 2 * verticalPadding + topSpacing + bottomSpacing
    }

    var reportHeight: ((CGFloat) -> Void)? = nil
    @Environment(\.trainingController) private var training
    @Environment(ExerciseNavigation.self) private var navigation: ExerciseNavigation?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            Group {
                if let training, let run = training.run, run.isActive, let navigation {
                    TrainingMiniBar(controller: training, run: run, navigation: navigation)
                        .padding(.horizontal, 20)
                        .padding(.top, Self.topSpacing)
                        .padding(.bottom, Self.bottomSpacing)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { reportHeight?($0) }
                        .allowsHitTesting(!navigation.isGroupFilterExpanded)
                        .accessibilityHidden(navigation.isGroupFilterExpanded)
                        .transition(reduceMotion ? .identity : .offset(y: 8).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: training?.hasActiveSession)
        }
    }
}

private struct TrainingMiniBar: View {
    let controller: PhoneTrainingController
    let run: TrainingRun
    let navigation: ExerciseNavigation

    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .metric
    @AppStorage("appAccentColor") private var accentColorRawValue = ThemeColor.indigo.rawValue

    private var isChoosing: Bool { run.progress.stage == .choosingExercise }
    private var isPaused: Bool { run.pausedAt != nil }

    var body: some View {
        let theme = ThemeColor.resolve(accentColorRawValue)
        let state = TrainingActivityState(run: run, weightUnit: weightUnit, accentColorHex: theme.hex(for: .dark))

        HStack(spacing: 0) {
            Button {
                navigation.showsTraining = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: isPaused ? "pause.fill" : state.phase.symbol)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.tint)
                        .frame(width: 34, height: 34)
                        .background(.tint.opacity(0.12), in: .rect(cornerRadius: 9))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        title.font(.subheadline.weight(.semibold))

                        HStack(spacing: 4) {
                            detail
                            if state.restDeadline != nil || state.clockStart != nil {
                                Text(verbatim: "·").accessibilityHidden(true)
                                TrainingSessionClock(state: state)
                                    .monospacedDigit()
                                    .layoutPriority(1)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: TrainingMiniBarInset.minimumContentHeight)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Review Training"))
            .accessibilityIdentifier("trainingMiniBarDetails")

            actionButton(isPaused ? "Resume" : "Pause", symbol: isPaused ? "play.fill" : "pause.fill",
                         action: controller.pause)
                .disabled(!controller.canControl)
                .accessibilityIdentifier("trainingMiniBarPause")

            actionButton(advanceLabel, symbol: isChoosing ? "plus" : "forward.end.fill") {
                if isChoosing { navigation.showExerciseCatalog() }
                else { controller.advance() }
            }
            .disabled(!controller.canControl || !(isChoosing ? run.canSelectExercise : run.canAdvance))
            .accessibilityIdentifier("trainingMiniBarAdvance")
        }
        .padding(.leading, 12)
        .padding(.trailing, 5)
        .padding(.vertical, TrainingMiniBarInset.verticalPadding)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trainingMiniBar")
    }

    private var title: Text {
        switch run.progress.stage {
        case .choosingExercise: Text("Choose an Exercise")
        case .series, .seriesRest: Text(verbatim: run.currentResult?.exercise.name ?? run.plan.localizedName)
        case .blockRest: Text("Rest")
        case .readyToFinish, .finished: Text("Blocks Complete")
        }
    }

    private var detail: Text {
        if isPaused { return Text("Paused") }
        switch run.progress.stage {
        case .choosingExercise: return Text("Exercise \(run.exerciseNumber) of \(run.plan.exerciseCount)")
        case .series: return Text(verbatim: run.phaseTitle)
        case .seriesRest: return Text("Rest Between Sets")
        case .blockRest:
            if let queued = run.queuedExercise { return Text("Queued · \(queued.name)") }
            return Text("Rest Between Exercises")
        case .readyToFinish, .finished: return Text(verbatim: run.plan.localizedName)
        }
    }

    private var advanceLabel: LocalizedStringKey {
        if isChoosing { return "Choose an Exercise" }
        return run.progress.stage == .series ? "Finish Series" : "Skip Rest"
    }

    private func actionButton(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .tint(.primary)
    }
}

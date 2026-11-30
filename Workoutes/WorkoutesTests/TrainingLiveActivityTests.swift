import ActivityKit
import SwiftData
import SwiftUI
import XCTest
@testable import Workoutes

@MainActor
final class TrainingLiveActivityTests: XCTestCase {
    @MainActor private struct Fixture {
        let container: ModelContainer
        let phone: PhoneTrainingController
        let activity: ExerciseActivityController
        let first: WorkoutExercise
        let second: WorkoutExercise
        var context: ModelContext { container.mainContext }
    }

    private func fixture(statePublisher: ((TrainingEnvelope) -> Void)? = nil) async throws -> Fixture {
        for activity in Activity<ExerciseActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        XCTAssertTrue(ActivityAuthorizationInfo().areActivitiesEnabled)
        let container = try ModelContainer(for: Workout.self, WorkoutExercise.self, Tag.self, ExerciseSession.self, ExerciseCompletion.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let first = WorkoutExercise(title: "Bench Press", subtitle: "", details: "", numberOfSets: 2,
                                    reps: 8, increaseLoadNextTime: false, weight: 40)
        let second = WorkoutExercise(title: "Squat", subtitle: "", details: "", numberOfSets: 3,
                                     reps: 10, increaseLoadNextTime: false, weight: 60)
        container.mainContext.insert(first); container.mainContext.insert(second)
        try container.mainContext.save()
        let store = TrainingStore(url: FileManager.default.temporaryDirectory.appending(path: "TrainingLiveActivityTests/\(UUID().uuidString).json"))
        // Not activating a connection doesn't disable WCSession.default, which
        // can remain reachable from another controller in the test host.
        let phone = PhoneTrainingController(store: store, activate: false, statePublisher: statePublisher, commandSender: { envelope in
            XCTAssertEqual(envelope.command?.action, .advance)
            throw TrainingFailure.notConnected
        })
        let activity = ExerciseActivityController(context: container.mainContext)
        phone.attach(context: container.mainContext, exerciseActivity: activity)
        await activity.waitForPendingUpdates()
        return Fixture(container: container, phone: phone, activity: activity, first: first, second: second)
    }

    private func selection(_ item: WorkoutExercise, sets: Int = 2) throws -> TrainingExercise {
        .init(id: try XCTUnwrap(item.stableID), name: item.title, weightKilograms: item.weight,
              repetitions: item.reps, sets: sets, usesPounds: false)
    }

    private func liveActivity() throws -> Activity<ExerciseActivityAttributes> {
        try XCTUnwrap(Activity<ExerciseActivityAttributes>.activities.first { $0.activityState == .active || $0.activityState == .stale })
    }

    private func trainingState(for run: TrainingRun) -> TrainingActivityState {
        let unit = WeightUnit(rawValue: UserDefaults.standard.string(forKey: "weightUnit") ?? "") ?? .metric
        let theme = ThemeColor.resolve(UserDefaults.standard.string(forKey: "appAccentColor"))
        return TrainingActivityState(run: run, weightUnit: unit, accentColorHex: theme.hex(for: .dark))
    }

    private func waitForContent(_ expected: ExerciseActivityAttributes.ContentState, in activity: Activity<ExerciseActivityAttributes>) async throws {
        for _ in 0..<100 {
            if activity.content.state == expected { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(activity.content.state, expected)
    }

    private func waitForEnd(_ activity: Activity<ExerciseActivityAttributes>) async throws {
        // ActivityKit can publish its final state after end() has returned.
        for _ in 0..<100 {
            if activity.activityState == .ended || activity.activityState == .dismissed { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("The Live Activity must end")
    }

    func testPhoneTrainingKeepsOneActivityFromSelectionThroughRestAndFinish() async throws {
        var watch = TrainingArchive()
        let f = try await fixture { _ = watch.receivePhoneState($0) }
        let tag = Tag(name: "Chest", colorHex: "FF8800", iconName: MuscleIcon.chest.rawValue)
        f.first.tags = [tag]
        f.first.subtitle = "Medium grip"
        f.second.tags = [Tag(name: "Back", colorHex: "B8A9FF", iconName: MuscleIcon.back.rawValue)]
        try f.context.save()
        let icon = TrainingActivityState.IconHighlight(iconName: MuscleIcon.chest.rawValue, colorHex: "FF8800")
        let queuedIcon = TrainingActivityState.IconHighlight(iconName: MuscleIcon.back.rawValue, colorHex: "B8A9FF")
        try f.phone.savePlan(.init(blocks: [.init(kind: .exercise, seconds: 120), .init(kind: .rest, seconds: 300),
                                            .init(kind: .exercise, seconds: 0)]))

        f.phone.start()
        await f.activity.waitForPendingUpdates()
        let live = try liveActivity()
        let initialState = try XCTUnwrap(live.content.state.training)
        XCTAssertEqual(initialState.phase, .choosingExercise)
        XCTAssertEqual(watch.mirroredPhoneRun?.id, initialState.sessionID)
        XCTAssertEqual(TrainingStagePill(state: initialState, accent: .purple).symbol, "plus")
        XCTAssertEqual(TrainingStagePill(state: nil, accent: .purple).symbol, "play.fill")

        func waitForPhase(_ phase: TrainingActivityState.Phase, nextPhase: TrainingActivityState.Phase,
                          activeExercise: String? = nil, queuedExercise: String? = nil,
                          exerciseIcon: [TrainingActivityState.IconHighlight]? = nil) async throws {
            await f.activity.waitForPendingUpdates()
            let run = try XCTUnwrap(f.phone.run)
            let state = trainingState(for: run)
            try await waitForContent(.init(trainingSession: state), in: live)
            XCTAssertEqual(live.content.state.training?.phase, phase)
            XCTAssertEqual(watch.mirroredPhoneRun?.id, state.sessionID)
            XCTAssertEqual(watch.mirroredPhoneRun?.revision, state.revision)
            XCTAssertEqual(watch.mirroredPhoneRun?.currentResult?.exercise.name, activeExercise)
            XCTAssertEqual(watch.mirroredPhoneRun?.restDeadline, state.restDeadline)
            XCTAssertEqual(live.content.state.training?.nextPhase, nextPhase)
            XCTAssertEqual(live.content.state.training?.exercise?.name, activeExercise)
            XCTAssertEqual(live.content.state.training?.queued?.name, queuedExercise)
            XCTAssertEqual(live.content.state.training?.exerciseIcon, exerciseIcon)
            XCTAssertEqual(TrainingStagePill(state: state, accent: .purple).symbol, "forward.end.fill")
            if phase == .blockRest {
                let expiredPill = TrainingStagePill(state: state, accent: .purple, restHasEnded: true)
                XCTAssertEqual(expiredPill.symbol, nextPhase == .choosingExercise ? "plus" : "forward.end.fill")
            }
            XCTAssertEqual(try liveActivity().id, live.id)
        }

        f.phone.select(f.first)
        try await waitForPhase(.series, nextPhase: .seriesRest, activeExercise: f.first.title, exerciseIcon: [icon])
        XCTAssertEqual(live.content.state.training?.exercise?.subtitle, f.first.subtitle)
        f.phone.advance()
        try await waitForPhase(.seriesRest, nextPhase: .series, activeExercise: f.first.title, exerciseIcon: [icon])
        f.phone.advance()
        try await waitForPhase(.series, nextPhase: .blockRest, activeExercise: f.first.title, exerciseIcon: [icon])
        f.phone.advance()
        try await waitForPhase(.blockRest, nextPhase: .choosingExercise)
        XCTAssertNotNil(live.content.state.training?.restDeadline)
        f.phone.select(f.second)
        try await waitForPhase(.blockRest, nextPhase: .series, queuedExercise: f.second.title)
        let queuedState = try XCTUnwrap(live.content.state.training)
        let queued = try XCTUnwrap(queuedState.queued)
        let unit = WeightUnit(rawValue: UserDefaults.standard.string(forKey: "weightUnit") ?? "") ?? .metric
        XCTAssertEqual(queued.weight, unit.label(for: f.second.weight))
        XCTAssertEqual(queued.sets, f.second.numberOfSets)
        XCTAssertEqual(queued.repetitions, f.second.reps)
        XCTAssertEqual(queuedState.queuedExerciseIcon, [queuedIcon])
        f.phone.advance()
        try await waitForPhase(.series, nextPhase: .series, activeExercise: f.second.title, exerciseIcon: [queuedIcon])
        XCTAssertNil(live.content.state.training?.queuedExerciseIcon)
        f.phone.finish(effort: nil)
        await f.activity.waitForPendingUpdates()
        try await waitForEnd(live)
        XCTAssertEqual(live.content.state.training?.phase, .finished)
        XCTAssertNil(watch.mirroredPhoneRun)
    }

    func testWatchStartAndControlsUseThePhoneRunAndItsLiveActivity() async throws {
        var watch = TrainingArchive()
        let f = try await fixture { _ = watch.receivePhoneState($0) }
        let start = TrainingCommand(action: .start)
        f.phone.receive(.init(kind: .command, command: start))
        await f.activity.waitForPendingUpdates()
        let run = try XCTUnwrap(f.phone.run)
        let live = try liveActivity()
        XCTAssertTrue(f.phone.ownsCurrentSession)
        XCTAssertEqual(run.startCommandID, start.id)
        XCTAssertEqual(watch.mirroredPhoneRun?.id, run.id)
        XCTAssertEqual(live.content.state.training?.sessionID, run.id)

        f.phone.start()
        let duplicateStart = TrainingCommand(action: .start)
        f.phone.receive(.init(kind: .command, command: duplicateStart))
        XCTAssertEqual(f.phone.run?.id, run.id)

        f.phone.select(f.first)
        let selected = try XCTUnwrap(watch.mirroredPhoneRun)
        let advance = TrainingCommand(action: .advance, runID: selected.id, revision: selected.revision)
        f.phone.receive(.init(kind: .command, command: advance))
        f.phone.receive(.init(kind: .command, command: advance))
        await f.activity.waitForPendingUpdates()
        let rest = try XCTUnwrap(watch.mirroredPhoneRun)
        XCTAssertEqual(rest.progress.stage, .seriesRest)
        XCTAssertEqual(rest.currentResult?.sets.count, 1)
        let expected = trainingState(for: try XCTUnwrap(f.phone.run))
        try await waitForContent(.init(trainingSession: expected), in: live)
        XCTAssertEqual(live.content.state.training?.phase, .seriesRest)
        XCTAssertEqual(live.content.state.training?.restDeadline, rest.restDeadline)
        XCTAssertEqual(try liveActivity().id, live.id)

        f.phone.receive(.init(kind: .command, command: .init(action: .finish, runID: rest.id, revision: rest.revision)))
        await f.activity.waitForPendingUpdates()
        try await waitForEnd(live)
        XCTAssertNil(watch.mirroredPhoneRun)
        f.phone.receive(.init(kind: .command, command: start))
        f.phone.receive(.init(kind: .command, command: duplicateStart))
        XCTAssertFalse(f.phone.hasActiveSession)
        XCTAssertEqual(f.phone.history.map(\.id), [run.id])
    }

    func testTrainingCardKeepsTheSameHeightAcrossPhases() throws {
        let exercise = TrainingActivityState.Exercise(name: "Press de banca inclinado con mancuernas",
                                                      weight: "42,5 kg", repetitions: 10, sets: 3,
                                                      subtitle: "Agarre medio")
        let queued = TrainingActivityState.Exercise(name: "Remo con mancuerna", weight: "24 kg", repetitions: 12, sets: 3)
        let phases: [TrainingActivityState.Phase] = [.choosingExercise, .series, .seriesRest, .blockRest, .readyToFinish, .finished]
        let sizes: [DynamicTypeSize] = [.large, .accessibility3]
        for size in sizes {
            let idle = TrainingSessionCard(planName: "Entrenamiento diario") { $0 }
                .frame(width: 320).dynamicTypeSize(size)
            let idleImage = try XCTUnwrap(ImageRenderer(content: idle).uiImage)
            if size == .large {
                let attachment = XCTAttachment(image: idleImage)
                attachment.name = "Training card · idle"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            let heights = try phases.map { phase in
                let active = phase == .series || phase == .seriesRest
                let rest = phase == .seriesRest || phase == .blockRest
                let state = TrainingActivityState(
                    sessionID: UUID(), revision: 0, phase: phase, exercise: active ? exercise : nil,
                    queued: active || rest ? queued : nil, exerciseNumber: 1, exerciseCount: 4, setNumber: 2,
                    clockStart: phase == .series ? .now : nil, restDeadline: rest ? .now.addingTimeInterval(120) : nil,
                    pausedAt: nil, elapsedAtFinish: phase == .finished ? 4_000 : nil, accentColorHex: "B8A9FF",
                    exerciseIcon: active ? [.init(iconName: MuscleIcon.chest.rawValue, colorHex: "FF8800")] : nil,
                    nextPhase: phase == .series ? .seriesRest : (rest ? .series : nil),
                    queuedExerciseIcon: phase == .blockRest ? [.init(iconName: MuscleIcon.back.rawValue, colorHex: "B8A9FF")] : nil
                )
                let card = TrainingSessionCard(state: state) { $0 }
                    .frame(width: 320).dynamicTypeSize(size)
                let image = try XCTUnwrap(ImageRenderer(content: card).uiImage)
                if size == .large, active || rest || phase == .choosingExercise {
                    let attachment = XCTAttachment(image: image)
                    attachment.name = "Training card · \(phase.rawValue)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
                return image.size.height
            }
            XCTAssertEqual(Set(heights + [idleImage.size.height]), [168], "\(size): \(heights)")
        }
    }

    func testLocalActivitySurvivesTrackerStartAndFinishWithoutAnExerciseSelection() async throws {
        let f = try await fixture()
        f.activity.toggle(f.first, context: f.context)
        await f.activity.waitForPendingUpdates()
        let live = try liveActivity()
        let identity = f.activity.activeSessionID
        var run = try TrainingRun(plan: .daily, at: .now)
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        XCTAssertTrue(f.activity.isActive(f.first))
        XCTAssertEqual(f.activity.activeSessionID, identity)
        XCTAssertEqual(try liveActivity().id, live.id)
        run.finish(effort: nil, at: .now)
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        XCTAssertTrue(f.activity.isActive(f.first))
        XCTAssertEqual(try liveActivity().id, live.id)
        f.activity.toggle(f.first, context: f.context)
        await f.activity.waitForPendingUpdates()
    }

    func testWatchExercisePublishesDuringSeriesRestPauseAndDisconnectionWithoutLocalSession() async throws {
        let f = try await fixture()
        let start = Date.now.addingTimeInterval(-40)
        var run = try TrainingRun(plan: .daily, at: start)
        try run.select(selection(f.first), at: start.addingTimeInterval(5))
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        let live = try liveActivity()
        XCTAssertFalse(f.phone.isConnected)
        XCTAssertEqual(f.activity.activeExerciseID, f.first.activityID)
        XCTAssertEqual(try f.context.fetchCount(FetchDescriptor<ExerciseSession>()), 0)
        let startedAt = f.activity.activeStartedAt
        let oldButton = f.activity.activeSessionID
        try run.advance(at: start.addingTimeInterval(30))
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        try await waitForContent(f.activity.content(for: f.first), in: live)
        XCTAssertEqual(try liveActivity().id, live.id)
        XCTAssertEqual(f.activity.activeStartedAt, startedAt)
        XCTAssertNotEqual(f.activity.activeSessionID, oldButton)
        run.togglePause(at: .now)
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        XCTAssertEqual(try liveActivity().id, live.id)
        f.activity.restore()
        await f.activity.waitForPendingUpdates()
        XCTAssertEqual(try liveActivity().id, live.id)
        run.finish(effort: nil, at: .now)
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        XCTAssertNil(f.activity.activeExerciseID)
        try await waitForEnd(live)
        XCTAssertEqual(try f.context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 0)
    }

    func testLocalExerciseCanStopWhileTrackerIsWaitingForASelection() async throws {
        let f = try await fixture()
        f.activity.toggle(f.first, context: f.context)
        await f.activity.waitForPendingUpdates()
        let live = try liveActivity()
        let run = try TrainingRun(plan: .daily, at: .now)
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        f.activity.toggle(f.first, context: f.context)
        await f.activity.waitForPendingUpdates()
        XCTAssertNil(f.activity.activeExerciseID)
        XCTAssertNil(f.phone.errorMessage)
        XCTAssertTrue(f.phone.hasActiveSession)
        XCTAssertEqual(f.phone.run?.progress.stage, .choosingExercise)
        try await waitForEnd(live)
    }

    func testWatchSelectionReusesLocalActivityAndCatalogEditsStillRefreshIt() async throws {
        let f = try await fixture()
        f.activity.toggle(f.first, context: f.context)
        await f.activity.waitForPendingUpdates()
        let live = try liveActivity()
        var run = try TrainingRun(plan: .daily, at: .now.addingTimeInterval(-20))
        try run.select(selection(f.second), at: .now.addingTimeInterval(-10))
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        try await waitForContent(f.activity.content(for: f.second), in: live)
        XCTAssertEqual(try liveActivity().id, live.id)
        XCTAssertTrue(f.activity.isActive(f.second))
        XCTAssertFalse(f.activity.isActive(f.first))
        XCTAssertEqual(try f.context.fetchCount(FetchDescriptor<ExerciseSession>()), 0)
        XCTAssertEqual(try f.context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 0)
        let tag = Tag(name: "Legs", colorHex: "FF8800", iconName: MuscleIcon.lowerBody.rawValue)
        f.context.insert(tag); f.second.tags = [tag]
        f.second.increaseLoadNextTime = true
        f.second.weight = 100 // The tracked exercise retains its selected training values.
        f.activity.synchronize(exercises: [f.first, f.second])
        await f.activity.waitForPendingUpdates()
        try await waitForContent(f.activity.content(for: f.second), in: live)
        XCTAssertEqual(live.content.state.weight, 60)
        XCTAssertEqual(live.content.state.tagIconNames, [MuscleIcon.lowerBody.rawValue])
        XCTAssertTrue(live.content.state.increaseLoadNextTime)
        run.finish(effort: nil, at: .now)
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        XCTAssertNil(f.activity.activeExerciseID, "A superseded local exercise must not reappear")
    }

    func testQueuedExerciseReusesActivityDuringBlockRestAndWhenItsBlockStarts() async throws {
        let f = try await fixture()
        let start = Date.now.addingTimeInterval(-40)
        var run = try TrainingRun(plan: .daily, at: start)
        try run.select(selection(f.first, sets: 1), at: start.addingTimeInterval(5))
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        let firstActivity = try liveActivity()
        try run.select(selection(f.second), at: start.addingTimeInterval(10))
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        XCTAssertEqual(try liveActivity().content.state.exerciseID, f.first.activityID)
        try run.advance(at: start.addingTimeInterval(30))
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        XCTAssertNil(f.activity.activeExerciseID)
        try await waitForContent(f.activity.content(for: f.second), in: firstActivity)
        XCTAssertEqual(try liveActivity().id, firstActivity.id)
        XCTAssertEqual(firstActivity.content.state.exerciseID, f.second.activityID)
        XCTAssertEqual(firstActivity.content.state.isQueued, true)
        XCTAssertEqual(firstActivity.content.state.queuedExerciseNumber, 2)
        XCTAssertEqual(firstActivity.content.state.status, .empty)
        XCTAssertNil(firstActivity.content.state.startedAt)
        XCTAssertNil(firstActivity.content.state.sessionID)
        XCTAssertTrue(run.tick(at: start.addingTimeInterval(330)))
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        try await waitForContent(f.activity.content(for: f.second), in: firstActivity)
        XCTAssertEqual(try liveActivity().id, firstActivity.id)
        XCTAssertEqual(firstActivity.content.state.exerciseID, f.second.activityID)
        XCTAssertNotEqual(firstActivity.content.state.isQueued, true)
        XCTAssertEqual(firstActivity.content.state.status, .playing)
        XCTAssertEqual(firstActivity.content.state.startedAt, start.addingTimeInterval(330))
        XCTAssertEqual(try f.context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 1)
        run.finish(effort: nil, at: .now)
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
    }

    func testQueueingDuringRestCreatesActivityWithoutStartingAnExerciseOrAcceptingStop() async throws {
        let f = try await fixture()
        let start = Date.now.addingTimeInterval(-40)
        var run = try TrainingRun(plan: .daily, at: start)
        try run.select(selection(f.first, sets: 1), at: start.addingTimeInterval(5))
        try run.advance(at: start.addingTimeInterval(20))
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        XCTAssertFalse(Activity<ExerciseActivityAttributes>.activities.contains { $0.activityState == .active })
        try run.select(selection(f.second), at: start.addingTimeInterval(30))
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        let live = try liveActivity()
        XCTAssertEqual(live.content.state.isQueued, true)
        XCTAssertEqual(live.content.state.exerciseID, f.second.activityID)
        XCTAssertFalse(f.activity.isActive(f.second))
        XCTAssertTrue(f.activity.isQueued(f.second))
        XCTAssertNil(f.activity.activeSessionID)
        XCTAssertEqual(try f.context.fetchCount(FetchDescriptor<ExerciseSession>()), 0)
        XCTAssertEqual(try f.context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 1)
        try await f.activity.performLiveActivityAction(exerciseID: f.second.activityID, sessionID: "old-button",
                                                     complete: true, context: f.context)
        XCTAssertNil(f.phone.errorMessage)
        XCTAssertFalse(f.second.isDone)
        XCTAssertEqual(f.phone.run?.progress.stage, .blockRest)
        run.finish(effort: nil, at: .now)
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        try await waitForEnd(live)
    }

    func testQueuedActivitySupportsReplacementRestoreAndRemovalIncludingCompletedCatalogExercise() async throws {
        let f = try await fixture()
        let start = Date.now.addingTimeInterval(-40)
        var run = try TrainingRun(plan: .daily, at: start)
        try run.select(selection(f.first, sets: 1), at: start.addingTimeInterval(5))
        try run.advance(at: start.addingTimeInterval(20))
        try run.select(selection(f.second), at: start.addingTimeInterval(30))
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        let live = try liveActivity()
        f.second.weight = 100
        f.activity.synchronize(exercises: [f.first, f.second])
        await f.activity.waitForPendingUpdates()
        try await waitForContent(f.activity.content(for: f.second), in: live)
        XCTAssertEqual(live.content.state.weight, 60, "Queue uses the selected exercise snapshot")
        XCTAssertTrue(f.first.isDone)
        try run.select(selection(f.first), at: start.addingTimeInterval(35))
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        try await waitForContent(f.activity.content(for: f.first), in: live)
        XCTAssertEqual(try liveActivity().id, live.id)
        XCTAssertEqual(live.content.state.isQueued, true)
        XCTAssertEqual(live.content.state.status, .empty)

        let restored = ExerciseActivityController(context: f.context)
        f.phone.attach(context: f.context, exerciseActivity: restored)
        restored.restore()
        await restored.waitForPendingUpdates()
        XCTAssertEqual(try liveActivity().id, live.id)
        XCTAssertNil(restored.activeExerciseID)
        XCTAssertEqual(restored.content(for: f.first).isQueued, true)
        run.togglePause(at: .now)
        f.phone.receive(.init(kind: .snapshot, run: run))
        await restored.waitForPendingUpdates()
        XCTAssertEqual(try liveActivity().id, live.id)
        run.togglePause(at: .now)
        try run.clearQueuedExercise(at: .now)
        f.phone.receive(.init(kind: .snapshot, run: run))
        await restored.waitForPendingUpdates()
        try await waitForEnd(live)
        XCTAssertEqual(try f.context.fetchCount(FetchDescriptor<ExerciseSession>()), 0)
        XCTAssertEqual(try f.context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 1)
    }

    func testQueuedActivitySummaryRendersForVisualInspection() throws {
        let state = ExerciseActivityAttributes.ContentState(
            exerciseID: "preview", title: "Press de banca con mancuernas", subtitle: "Pecho",
            numberOfSets: 3, reps: 10, weight: 24, increaseLoadNextTime: false,
            tagColors: ["FF8800", "5599FF"], tagIconNames: [MuscleIcon.chest.rawValue, MuscleIcon.triceps.rawValue],
            accentColorHex: "B784E8", status: .empty, isQueued: true, queuedExerciseNumber: 2)
        let renderer = ImageRenderer(content: ExerciseActivitySummary(state: state)
            .padding(.horizontal, 4).padding(.bottom, 6).frame(width: 360).background(.black))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.uiImage)
        try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: "/tmp/workoutes-queued-live-activity.png"))
    }

    func testTrackingActivityRestoresAndIgnoresButtonsFromPreviousSeries() async throws {
        let f = try await fixture()
        let start = Date.now.addingTimeInterval(-40)
        var run = try TrainingRun(plan: .daily, at: start)
        try run.select(selection(f.first), at: start.addingTimeInterval(5))
        f.phone.receive(.init(kind: .snapshot, run: run))
        await f.activity.waitForPendingUpdates()
        let live = try liveActivity()
        let oldButton = f.activity.activeSessionID
        let restored = ExerciseActivityController(context: f.context)
        f.phone.attach(context: f.context, exerciseActivity: restored)
        restored.restore()
        await restored.waitForPendingUpdates()
        XCTAssertEqual(restored.activeSessionID, oldButton)
        XCTAssertEqual(try liveActivity().id, live.id)
        try run.advance(at: start.addingTimeInterval(30))
        f.phone.receive(.init(kind: .snapshot, run: run))
        await restored.waitForPendingUpdates()
        try await restored.performLiveActivityAction(exerciseID: f.first.activityID, sessionID: oldButton,
                                                    complete: true, context: f.context)
        XCTAssertNil(f.phone.errorMessage)
        try await restored.performLiveActivityAction(exerciseID: f.first.activityID, sessionID: restored.activeSessionID,
                                                    complete: false, context: f.context)
        XCTAssertTrue(f.first.increaseLoadNextTime)
        XCTAssertNotNil(restored.activeSessionID)
        XCTAssertTrue(restored.isActive(f.first))
        XCTAssertFalse(f.first.isDone)
        XCTAssertEqual(f.phone.run?.canAdvance, true)
        try await restored.performLiveActivityAction(exerciseID: f.first.activityID, sessionID: restored.activeSessionID,
                                                    complete: true, context: f.context)
        XCTAssertNotNil(f.phone.errorMessage, "An offline watch action must use the workout command channel")
        XCTAssertEqual(try f.context.fetchCount(FetchDescriptor<ExerciseSession>()), 0)
        XCTAssertEqual(try f.context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 0)
        run.finish(effort: nil, at: .now)
        f.phone.receive(.init(kind: .snapshot, run: run))
        await restored.waitForPendingUpdates()
    }
}

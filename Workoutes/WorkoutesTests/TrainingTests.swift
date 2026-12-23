import SwiftData
import SwiftUI
import XCTest
import HealthKit
@testable import Workoutes

@MainActor
final class TrainingTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_790_000_000)
    private func date(_ seconds: Double) -> Date { origin.addingTimeInterval(seconds) }
    private func exercise(sets: Int = 3, id: String = "bench") -> TrainingExercise {
        .init(id: id, name: "Bench Press", weightKilograms: 40, repetitions: 8, sets: sets, usesPounds: false)
    }
    private func makeRun(rest: Int = 120, sets: Int = 3) throws -> TrainingRun {
        var run = try TrainingRun(plan: .init(blocks: [.init(kind: .exercise, seconds: rest), .init(kind: .rest, seconds: 300),
                                                      .init(kind: .exercise, seconds: 120)]), at: origin)
        try run.select(exercise(sets: sets), at: date(10))
        return run
    }
    private func store() -> TrainingStore {
        TrainingStore(url: FileManager.default.temporaryDirectory.appending(path: "TrainingTests/\(UUID().uuidString).json"))
    }
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Workout.self, WorkoutExercise.self, Tag.self, ExerciseSession.self, ExerciseCompletion.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    func testLiveActivityRestIntervalSurvivesQueueChangesAndPauses() throws {
        var run = try makeRun(rest: 120, sets: 2)
        func state() -> TrainingActivityState {
            TrainingActivityState(run: run, weightUnit: .metric, accentColorHex: "B8A9FF")
        }
        XCTAssertNil(state().restInterval)
        try run.advance(at: date(30))
        XCTAssertEqual(state().restInterval, date(30)...date(150))
        try run.select(exercise(id: "row"), at: date(45))
        XCTAssertEqual(state().restInterval, date(30)...date(150))

        run.togglePause(at: date(60))
        XCTAssertEqual(state().pausedAt, date(60))
        XCTAssertEqual(state().restInterval, date(30)...date(150))
        run.togglePause(at: date(100))
        XCTAssertEqual(state().restInterval, date(70)...date(190))
        XCTAssertTrue(run.tick(at: date(190)))
        XCTAssertNil(state().restInterval)

        try run.advance(at: date(220))
        XCTAssertEqual(state().restInterval, date(220)...date(520))
        try run.clearQueuedExercise(at: date(240))
        XCTAssertEqual(state().restInterval, date(220)...date(520))
        try run.advance(at: date(250))
        XCTAssertNil(state().restInterval)
    }

    func testHealthAuthorizationRequiresAnExplicitWorkoutWriteGrant() throws {
        XCTAssertNoThrow(try TrainingHealthAuthorization.check(.sharingAuthorized))
        XCTAssertThrowsError(try TrainingHealthAuthorization.check(.notDetermined)) { error in
            guard case .notDetermined? = error as? TrainingHealthAuthorization.Failure else {
                return XCTFail("Expected an undetermined authorization error, got \(error)")
            }
        }
        XCTAssertThrowsError(try TrainingHealthAuthorization.check(.sharingDenied)) { error in
            guard case .denied? = error as? TrainingHealthAuthorization.Failure else {
                return XCTFail("Expected a denied authorization error, got \(error)")
            }
        }
        XCTAssertTrue(TrainingHealthAuthorization.writeTypes.contains(HKObjectType.workoutType()))
        XCTAssertFalse(TrainingHealthAuthorization.writeTypes.contains(HKQuantityType(.heartRate)))
        XCTAssertTrue(TrainingHealthAuthorization.readTypes.contains(HKQuantityType(.heartRate)))
    }

    func testSimulatorPreviewRestoresProgressAndKeepsItsLocalOnlyIdentityInHistory() throws {
        var preview = try makeRun(rest: 15, sets: 2)
        preview.isSimulatorPreview = true
        preview.healthSaveSkipped = true
        try preview.advance(at: date(40))
        let disk = store()
        var archive = TrainingArchive(); archive.current = preview
        try disk.write(archive)
        var restored = try XCTUnwrap(disk.read().current)
        XCTAssertTrue(restored.tick(at: date(55)))
        XCTAssertEqual(restored.seriesNumber, 2)
        try restored.advance(at: date(70))
        restored.finish(effort: 5, at: date(80))
        let phone = PhoneTrainingController(store: store(), activate: false)
        phone.receive(.init(kind: .snapshot, run: restored))
        let saved = try XCTUnwrap(phone.history.first)
        XCTAssertEqual(saved.isSimulatorPreview, true)
        XCTAssertEqual(saved.healthSaveSkipped, true)
        XCTAssertEqual(saved.progress.results.first?.sets.count, 2)
        XCTAssertNil(saved.healthWorkoutID)
        XCTAssertNil(saved.metrics.heartRate)
        XCTAssertNil(saved.metrics.activeCalories)
        // Archives created before preview support remain readable.
        let original = try JSONEncoder().encode(try makeRun())
        XCTAssertNil(try JSONDecoder().decode(TrainingRun.self, from: original).isSimulatorPreview)
    }

    func testDefaultStructureHasFourGenericBlocksAndThreeFiveMinuteRests() throws {
        let plan = TrainingPlan.daily
        XCTAssertTrue(plan.isValid)
        XCTAssertEqual(plan.exerciseCount, 4)
        XCTAssertEqual(plan.blocks.map(\.kind), [.exercise, .rest, .exercise, .rest, .exercise, .rest, .exercise])
        XCTAssertEqual(plan.blocks.filter { $0.kind == .exercise }.map(\.seconds), [120, 120, 120, 120])
        XCTAssertEqual(plan.blocks.filter { $0.kind == .rest }.map(\.seconds), [300, 300, 300])
        let run = try TrainingRun(plan: plan, at: origin)
        XCTAssertEqual(run.progress.stage, .choosingExercise)
        XCTAssertTrue(run.progress.results.isEmpty)
        XCTAssertNil(run.currentResult)
    }

    func testInvalidStructuresAndExercisesAreRejected() throws {
        let duplicate = TrainingBlock(kind: .exercise, seconds: 120)
        for plan in [TrainingPlan(blocks: []), .init(blocks: [.init(kind: .rest, seconds: 10)]),
                     .init(blocks: [duplicate, duplicate]), .init(blocks: [.init(kind: .exercise, seconds: -1)]),
                     .init(blocks: [.init(kind: .exercise, seconds: 0), .init(kind: .rest, seconds: 0)])] {
            XCTAssertThrowsError(try TrainingRun(plan: plan, at: origin))
        }
        var run = try TrainingRun(plan: .daily, at: origin)
        XCTAssertThrowsError(try run.select(exercise(sets: 0), at: date(10)))
        var invalid = exercise(); invalid.weightKilograms = .infinity
        XCTAssertThrowsError(try run.select(invalid, at: date(10)))
        XCTAssertTrue(run.canSelectExercise)
    }

    func testLegacyArchiveKeepsEffortEnabledAndPreservesHistoricalRatings() throws {
        var finished = try makeRun()
        finished.finish(effort: 7, at: date(80))
        var archive = TrainingArchive()
        archive.current = try makeRun()
        archive.history = [finished]
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(archive)) as? [String: Any])
        func legacyPlan(_ value: Any?) throws -> [String: Any] {
            var plan = try XCTUnwrap(value as? [String: Any])
            plan.removeValue(forKey: "asksForEffortRating")
            return plan
        }
        json["plan"] = try legacyPlan(json["plan"])
        var current = try XCTUnwrap(json["current"] as? [String: Any])
        current["plan"] = try legacyPlan(current["plan"])
        json["current"] = current
        var history = try XCTUnwrap(json["history"] as? [[String: Any]])
        history[0]["plan"] = try legacyPlan(history[0]["plan"])
        json["history"] = history

        let restored = try JSONDecoder().decode(TrainingArchive.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(restored.plan.asksForEffortRating)
        XCTAssertEqual(restored.current, archive.current)
        XCTAssertEqual(restored.history, archive.history)
        XCTAssertEqual(restored.history.first?.effort, 7)
    }

    func testEffortPreferencePersistsAndTravelsWithTheWatchStartPlan() throws {
        let disk = store()
        let phone = PhoneTrainingController(store: disk, activate: false)
        var plan = phone.plan
        XCTAssertTrue(plan.asksForEffortRating)
        plan.asksForEffortRating = false
        try phone.savePlan(plan)
        let restored = PhoneTrainingController(store: disk, activate: false)
        XCTAssertEqual(restored.plan, plan)

        let message = TrainingEnvelope(kind: .command, command: .init(action: .start, plan: restored.plan))
        let decoded = try JSONDecoder().decode(TrainingEnvelope.self, from: JSONEncoder().encode(message))
        var run = try TrainingRun(plan: XCTUnwrap(decoded.command?.plan), at: origin)
        run.finish(effort: nil, at: date(80))
        restored.receive(.init(kind: .snapshot, run: run))
        let relaunched = PhoneTrainingController(store: disk, activate: false)
        XCTAssertEqual(relaunched.history.first?.plan.asksForEffortRating, false)
        XCTAssertNil(relaunched.history.first?.effort)
    }

    func testDisabledEffortDiscardsEvenASuppliedRatingAndKeepsOtherResults() throws {
        var plan = TrainingPlan.daily
        plan.asksForEffortRating = false
        var run = try TrainingRun(plan: plan, at: origin)
        try run.select(exercise(sets: 1), at: date(10))
        try run.advance(at: date(40))
        run.metrics.activeCalories = 20
        run.finish(effort: 8, at: date(80))
        XCTAssertFalse(run.isActive)
        XCTAssertNil(run.effort)
        XCTAssertFalse(run.effortSaved)
        XCTAssertEqual(run.elapsed(at: date(100)), 80)
        XCTAssertEqual(run.metrics.activeCalories, 20)
        XCTAssertEqual(run.progress.results.first?.sets.count, 1)
        XCTAssertEqual(run.progress.results.first?.isComplete, true)
    }

    func testChangingEffortTemplateOnlyAffectsNewSessions() throws {
        var plan = TrainingPlan.daily
        var existing = try TrainingRun(plan: plan, at: origin)
        plan.asksForEffortRating = false
        var next = try TrainingRun(plan: plan, at: date(100))
        existing.finish(effort: 6, at: date(80))
        next.finish(effort: 6, at: date(180))
        XCTAssertEqual(existing.effort, 6)
        XCTAssertNil(next.effort)
        plan.asksForEffortRating = true
        let data = try JSONEncoder().encode(plan)
        XCTAssertTrue(try JSONDecoder().decode(TrainingPlan.self, from: data).asksForEffortRating)
    }

    func testSelectionStartsFirstSeriesAndUsesExerciseSnapshot() throws {
        var run = try TrainingRun(plan: .daily, at: origin)
        var selected = exercise(sets: 4)
        try run.select(selected, at: date(40))
        selected.name = "Changed Later"; selected.sets = 2
        XCTAssertEqual(run.phaseElapsed(at: date(45)), 5)
        XCTAssertEqual(run.elapsed(at: date(45)), 45)
        XCTAssertEqual(run.currentResult?.exercise.sets, 4)
        XCTAssertEqual(run.currentResult?.exercise.name, "Bench Press")
        XCTAssertEqual(run.seriesNumber, 1)
        try run.select(selected, at: date(46))
        XCTAssertEqual(run.currentResult?.exercise.name, "Bench Press")
        XCTAssertEqual(run.currentResult?.exercise.sets, 4)
        XCTAssertEqual(run.queuedExercise?.name, "Changed Later")
        XCTAssertEqual(run.queuedExercise?.sets, 2)
        XCTAssertEqual(run.phaseElapsed(at: date(46)), 6)
    }

    func testActiveEditPreservesRecordedSetsAndTheRestClock() throws {
        var run = try makeRun()
        try run.advance(at: date(40))
        let recorded = try XCTUnwrap(run.currentResult?.sets)
        let deadline = run.restDeadline
        var edited = exercise(sets: 1)
        edited.repetitions = 12
        edited.weightKilograms = 45
        let blocks = run.editableExerciseBlocks(for: edited.id)
        XCTAssertTrue(try run.updateExercise(edited, blocks: blocks, editedAt: date(50)))
        XCTAssertEqual(run.currentResult?.sets, recorded)
        XCTAssertEqual(run.currentResult?.exercise.sets, 2)
        XCTAssertEqual(run.currentResult?.exercise.repetitions, 12)
        XCTAssertEqual(run.restDeadline, deadline)
        try run.undoTransition(at: date(60))
        XCTAssertEqual(run.currentResult?.exercise.weightKilograms, 45)
    }

    func testPhoneEditFollowsTheQueuedBlockWhenItStartsAndRejectsOlderEdits() throws {
        let container = try container()
        let item = WorkoutExercise(title: "Squat", subtitle: "", details: "", numberOfSets: 3,
                                   reps: 10, increaseLoadNextTime: false, weight: 60)
        container.mainContext.insert(item)
        let id = try XCTUnwrap(item.stableID)
        var watchRun = try makeRun(sets: 1)
        try watchRun.advance(at: date(40))
        try watchRun.select(exercise(id: id), at: date(100))
        var commands: [TrainingCommand] = []
        let phone = PhoneTrainingController(store: store(), activate: false, commandSender: {
            commands.append(try XCTUnwrap($0.command))
        })
        phone.receive(.init(kind: .snapshot, run: watchRun))
        item.title = "Front Squat"
        phone.synchronizeExerciseEdit(item)
        item.weight = 70
        phone.synchronizeExerciseEdit(item)
        XCTAssertEqual(commands.map(\.action), [.updateExercise, .updateExercise])

        let older = try XCTUnwrap(commands.first)
        let latest = try XCTUnwrap(commands.last)
        let blocks = try XCTUnwrap(latest.exerciseBlockIDs)
        let deadline = watchRun.restDeadline
        XCTAssertTrue(try watchRun.updateExercise(XCTUnwrap(older.exercise), blocks: blocks, editedAt: date(110)))
        XCTAssertEqual(watchRun.queuedExercise?.name, "Front Squat")
        XCTAssertEqual(watchRun.restDeadline, deadline)
        XCTAssertTrue(watchRun.tick(at: date(350)))
        let startedAt = watchRun.progress.phaseStartedAt
        XCTAssertTrue(try watchRun.updateExercise(XCTUnwrap(latest.exercise), blocks: blocks, editedAt: date(351)))
        XCTAssertFalse(try watchRun.updateExercise(XCTUnwrap(older.exercise), blocks: blocks, editedAt: date(110)))
        XCTAssertEqual(watchRun.currentResult?.exercise.name, "Front Squat")
        XCTAssertEqual(watchRun.currentResult?.exercise.historySnapshot?.weight, 70)
        XCTAssertEqual(watchRun.progress.phaseStartedAt, startedAt)
        XCTAssertEqual(watchRun.progress.results.first?.exercise.name, "Bench Press")
    }

    func testQueuedExerciseWaitsForRestDeadlineAndStartsAtTheCorrectTime() throws {
        var run = try makeRun(sets: 1)
        try run.advance(at: date(40))
        let next = exercise(sets: 4, id: "squat")
        try run.select(next, at: date(100))
        XCTAssertEqual(run.progress.stage, .blockRest)
        XCTAssertEqual(run.queuedExercise, next)
        XCTAssertEqual(run.queuedExerciseNumber, 2)
        XCTAssertEqual(run.progress.results.count, 1)
        XCTAssertNil(run.currentResult)
        XCTAssertEqual(run.remaining(at: date(100)), 240)
        XCTAssertFalse(run.tick(at: date(339)))
        XCTAssertTrue(run.tick(at: date(350)))
        XCTAssertEqual(run.progress.stage, .series)
        XCTAssertEqual(run.currentResult?.exercise, next)
        XCTAssertEqual(run.seriesNumber, 1)
        XCTAssertEqual(run.phaseElapsed(at: date(350)), 10)
        XCTAssertEqual(run.elapsed(at: date(350)), 350)
        XCTAssertNil(run.queuedExercise)
        XCTAssertEqual(run.progress.results.count, 2)
    }

    func testQueueDuringSeriesAndSeriesRestDoesNotReplaceTheCurrentExercise() throws {
        var run = try makeRun(sets: 2)
        try run.select(exercise(id: "squat"), at: date(20))
        XCTAssertEqual(run.currentResult?.exercise.id, "bench")
        XCTAssertEqual(run.phaseElapsed(at: date(20)), 10)
        try run.advance(at: date(40))
        try run.select(exercise(sets: 4, id: "press"), at: date(50))
        XCTAssertEqual(run.progress.stage, .seriesRest)
        XCTAssertEqual(run.currentResult?.sets.count, 1)
        XCTAssertEqual(run.queuedExercise?.id, "press")
        XCTAssertEqual(run.remaining(at: date(50)), 110)
        XCTAssertTrue(run.tick(at: date(160)))
        XCTAssertEqual(run.seriesNumber, 2)
        try run.advance(at: date(180))
        XCTAssertEqual(run.progress.stage, .blockRest)
        XCTAssertEqual(run.queuedExercise?.id, "press")
        try run.advance(at: date(200))
        XCTAssertEqual(run.currentResult?.exercise.id, "press")
        XCTAssertEqual(run.currentResult?.exercise.sets, 4)
        XCTAssertEqual(run.seriesNumber, 1)
        XCTAssertEqual(run.phaseElapsed(at: date(200)), 0)
        XCTAssertNil(run.queuedExercise)
    }

    func testRemovingAndUndoingQueueEditsPreservesRestClockIncludingPauses() throws {
        var run = try makeRun(sets: 1)
        try run.advance(at: date(40))
        try run.select(exercise(id: "squat"), at: date(100))
        try run.clearQueuedExercise(at: date(110))
        XCTAssertNil(run.queuedExercise)
        try run.undoTransition(at: date(120))
        XCTAssertEqual(run.queuedExercise?.id, "squat")
        XCTAssertEqual(run.remaining(at: date(120)), 220)
        try run.clearQueuedExercise(at: date(130))
        run.togglePause(at: date(140))
        run.togglePause(at: date(200))
        try run.undoTransition(at: date(210))
        XCTAssertEqual(run.queuedExercise?.id, "squat")
        XCTAssertEqual(run.remaining(at: date(210)), 190)
        XCTAssertEqual(run.elapsed(at: date(210)), 150)
    }

    func testUndoingQueuedSelectionAfterAutomaticStartRestoresUnassignedBlock() throws {
        var run = try makeRun(sets: 1)
        try run.advance(at: date(40))
        try run.select(exercise(id: "squat"), at: date(100))
        XCTAssertTrue(run.tick(at: date(350)))
        XCTAssertEqual(run.currentResult?.exercise.id, "squat")
        try run.undoTransition(at: date(360))
        XCTAssertEqual(run.remaining(at: date(360)), 0)
        XCTAssertTrue(run.tick(at: date(360)))
        XCTAssertEqual(run.progress.stage, .choosingExercise)
        XCTAssertNil(run.currentResult)
        XCTAssertNil(run.queuedExercise)
        XCTAssertEqual(run.progress.results.count, 1)
        XCTAssertEqual(run.phaseElapsed(at: date(360)), 20)
    }

    func testQueuedExerciseRestoresAndWaitsThroughConsecutiveRestBlocks() throws {
        var run = try TrainingRun(plan: .init(blocks: [.init(kind: .rest, seconds: 20), .init(kind: .rest, seconds: 30),
                                                      .init(kind: .exercise, seconds: 120)]), at: origin)
        try run.select(exercise(), at: date(5))
        let disk = store()
        var archive = TrainingArchive(); archive.current = run
        try disk.write(archive)
        var restored = try XCTUnwrap(disk.read().current)
        XCTAssertEqual(restored.queuedExercise?.id, "bench")
        XCTAssertEqual(restored.queuedExerciseNumber, 1)
        XCTAssertTrue(restored.tick(at: date(25)))
        XCTAssertEqual(restored.progress.stage, .blockRest)
        XCTAssertNotNil(restored.queuedExercise)
        XCTAssertTrue(restored.tick(at: date(60)))
        XCTAssertEqual(restored.progress.stage, .series)
        XCTAssertEqual(restored.currentResult?.exercise.id, "bench")
        XCTAssertEqual(restored.phaseElapsed(at: date(60)), 10)
        XCTAssertNil(restored.queuedExercise)
        // Old archives have neither of the optional queue/undo additions.
        let old = try JSONEncoder().encode(try makeRun())
        let legacy = try JSONDecoder().decode(TrainingRun.self, from: old)
        XCTAssertNil(legacy.progress.queuedExercise)
        XCTAssertNil(legacy.undo?.pausedSecondsAtCheckpoint)
    }

    func testQueueRemainsBoundToItsEmptyBlockWhenGoingBackToEarlierExercises() throws {
        var run = try TrainingRun(plan: .daily, at: origin)
        try run.select(exercise(sets: 1), at: date(10))
        try run.advance(at: date(30)); try run.advance(at: date(40))
        try run.select(exercise(sets: 1, id: "squat"), at: date(50))
        try run.select(exercise(id: "press"), at: date(60))
        try run.returnToPreviousBlock(at: date(70)); try run.returnToPreviousBlock(at: date(80))
        // An already assigned later block must not lose its exercise or sets.
        XCTAssertEqual(run.queuedExerciseNumber, 3)
        try run.select(exercise(id: "row"), at: date(85))
        XCTAssertEqual(run.queuedExerciseNumber, 3)
        XCTAssertEqual(run.progress.results[1].exercise.id, "squat")
        try run.advance(at: date(90)); try run.advance(at: date(100))
        XCTAssertEqual(run.currentResult?.exercise.id, "squat")
        XCTAssertEqual(run.queuedExercise?.id, "row")
        try run.advance(at: date(110)); try run.advance(at: date(120))
        XCTAssertEqual(run.currentResult?.exercise.id, "row")
        XCTAssertNil(run.queuedExercise)
        XCTAssertEqual(run.progress.results.count, 3)
    }

    func testQueueRejectsInvalidSelectionsAndFullOrFinishedPlans() throws {
        var run = try makeRun()
        let original = run
        XCTAssertThrowsError(try run.select(exercise(sets: 0), at: date(20)))
        XCTAssertEqual(run, original)
        run.togglePause(at: date(30))
        XCTAssertFalse(run.canSelectExercise)
        XCTAssertThrowsError(try run.select(exercise(id: "squat"), at: date(40)))
        run.togglePause(at: date(50))
        try run.select(exercise(id: "squat"), at: date(60))
        run.finish(effort: nil, at: date(70))
        XCTAssertNil(run.queuedExercise)
        XCTAssertNil(run.progress.queuedExercise)
        XCTAssertThrowsError(try run.select(exercise(), at: date(80)))
        var last = try TrainingRun(plan: .init(blocks: [.init(kind: .exercise, seconds: 120)]), at: origin)
        try last.select(exercise(), at: date(10))
        XCTAssertFalse(last.canSelectExercise)
        XCTAssertThrowsError(try last.select(exercise(id: "squat"), at: date(20))) { error in
            XCTAssertEqual(error.localizedDescription, TrainingFailure.noAvailableExerciseBlock.localizedDescription)
        }
    }

    func testFinalSeriesUsesInterExerciseRestAndCompletesVariableSetCounts() throws {
        for sets in [1, 3, 4] {
            var run = try makeRun(rest: 0, sets: sets)
            for index in 1...sets { try run.advance(at: date(10 + Double(index) * 30)) }
            XCTAssertEqual(run.progress.stage, .blockRest)
            XCTAssertTrue(try XCTUnwrap(run.progress.results.first).isComplete)
            XCTAssertEqual(run.progress.results.first?.sets.count, sets)
            XCTAssertEqual(run.remaining(at: date(10 + Double(sets) * 30)), 300)
            XCTAssertEqual(run.progress.blockIndex, 1)
            XCTAssertTrue(run.tick(at: date(310 + Double(sets) * 30)))
            XCTAssertEqual(run.progress.stage, .choosingExercise)
            XCTAssertNil(run.currentResult)
            XCTAssertEqual(run.exerciseNumber, 2)
        }
    }

    func testRestAutoAdvancesAtDeadlineWithoutCountingClockTicks() throws {
        var run = try makeRun()
        try run.advance(at: date(40))
        XCTAssertEqual(run.progress.stage, .seriesRest)
        XCTAssertEqual(run.remaining(at: date(100)), 60)
        XCTAssertFalse(run.tick(at: date(159)))
        XCTAssertTrue(run.tick(at: date(175)))
        XCTAssertEqual(run.progress.stage, .series)
        XCTAssertEqual(run.seriesNumber, 2)
        XCTAssertEqual(run.phaseElapsed(at: date(175)), 15)
        XCTAssertNil(run.remaining(at: date(175)))
        XCTAssertFalse(run.tick(at: date(10_000))) // Exercise duration is open ended.
    }

    func testPauseFreezesRestAndWorkoutDuration() throws {
        var run = try makeRun()
        try run.advance(at: date(40))
        run.togglePause(at: date(70))
        XCTAssertEqual(run.remaining(at: date(500)), 90)
        XCTAssertFalse(run.tick(at: date(500)))
        XCTAssertFalse(run.canAdvance)
        run.togglePause(at: date(170))
        XCTAssertEqual(run.remaining(at: date(200)), 60)
        XCTAssertEqual(run.elapsed(at: date(200)), 100)
        XCTAssertTrue(run.tick(at: date(260)))
        XCTAssertEqual(run.phaseElapsed(at: date(260)), 0)
    }

    func testPausedSeriesRetainsActualStartAndExcludesPauseFromDuration() throws {
        var run = try makeRun()
        run.togglePause(at: date(20)); run.togglePause(at: date(50))
        try run.advance(at: date(60))
        let result = try XCTUnwrap(run.currentResult?.sets.first)
        XCTAssertEqual(result.startedAt, date(10))
        XCTAssertEqual(result.endedAt, date(60))
        XCTAssertEqual(result.duration, 20)
        XCTAssertEqual(run.elapsed(at: date(60)), 30)
    }

    func testFinishDuringPauseKeepsIncompleteExerciseAndAccurateDuration() throws {
        var run = try makeRun()
        run.togglePause(at: date(25)); run.finish(effort: 7, at: date(100))
        XCTAssertFalse(run.isActive)
        XCTAssertEqual(run.elapsed(at: date(500)), 25)
        XCTAssertEqual(run.phaseElapsed(at: date(500)), 15)
        XCTAssertEqual(run.effort, 7)
        XCTAssertFalse(try XCTUnwrap(run.progress.results.first).isComplete)
        XCTAssertFalse(run.canAdvance)
        XCTAssertFalse(run.tick(at: date(10_000)))
    }

    func testUndoAfterRestExpirationRestoresSeriesWithoutDuplicatingResults() throws {
        var run = try makeRun()
        try run.advance(at: date(40)); run.tick(at: date(200))
        try run.undoTransition(at: date(210))
        XCTAssertEqual(run.progress.stage, .series)
        XCTAssertEqual(run.seriesNumber, 1)
        XCTAssertEqual(run.phaseElapsed(at: date(210)), 30)
        XCTAssertTrue(try XCTUnwrap(run.currentResult).sets.isEmpty)
        XCTAssertThrowsError(try run.undoTransition(at: date(220)))
    }

    func testUndoLastSeriesRestoresIncompleteExercise() throws {
        var run = try makeRun(sets: 1)
        try run.advance(at: date(40))
        XCTAssertTrue(run.progress.results[0].isComplete)
        try run.undoTransition(at: date(50))
        XCTAssertFalse(run.progress.results[0].isComplete)
        XCTAssertEqual(run.progress.blockIndex, 0)
        XCTAssertEqual(run.progress.stage, .series)
    }

    func testPreviousBlockReopensOnlyLastSeriesAndCanBeUndone() throws {
        var run = try makeRun(rest: 0, sets: 3)
        for seconds in [30.0, 50, 70] { try run.advance(at: date(seconds)) }
        let completed = run.progress.results[0]
        let revision = run.revision
        try run.returnToPreviousBlock(at: date(80))
        XCTAssertEqual(run.progress.blockIndex, 0)
        XCTAssertEqual(run.progress.stage, .series)
        XCTAssertEqual(run.seriesNumber, 3)
        XCTAssertEqual(run.currentResult?.sets, Array(completed.sets.prefix(2)))
        XCTAssertEqual(run.phaseElapsed(at: date(85)), 5)
        XCTAssertEqual(run.elapsed(at: date(85)), 85)
        XCTAssertEqual(run.revision, revision + 1)
        try run.undoTransition(at: date(90))
        XCTAssertEqual(run.progress.stage, .blockRest)
        XCTAssertEqual(run.progress.results[0], completed)
    }

    func testPreviousBlockPreservesLaterSetsAndAdvancesTheCorrectExercise() throws {
        var run = try makeRun(rest: 0, sets: 1)
        try run.advance(at: date(30))
        try run.advance(at: date(40))
        try run.select(exercise(sets: 3, id: "squat"), at: date(50))
        try run.advance(at: date(60))
        let laterSet = try XCTUnwrap(run.currentResult?.sets.first)
        try run.returnToPreviousBlock(at: date(70)) // Previous timed rest, restarted in full.
        XCTAssertEqual(run.progress.stage, .blockRest)
        XCTAssertEqual(run.remaining(at: date(70)), 300)
        try run.returnToPreviousBlock(at: date(80))
        XCTAssertEqual(run.currentResult?.exercise.id, "bench")
        XCTAssertEqual(run.currentResult?.sets.count, 0)
        try run.advance(at: date(90))
        XCTAssertEqual(run.progress.results[0].sets.count, 1)
        XCTAssertEqual(run.progress.results[1].sets, [laterSet])
        try run.advance(at: date(100))
        XCTAssertEqual(run.progress.stage, .series)
        XCTAssertEqual(run.currentResult?.exercise.id, "squat")
        XCTAssertEqual(run.seriesNumber, 2)
        try run.advance(at: date(110))
        XCTAssertEqual(run.progress.results[0].sets.count, 1)
        XCTAssertEqual(run.progress.results[1].sets.count, 2)
        XCTAssertEqual(run.currentResult?.sets.last?.duration, 10)
    }

    func testPreviousBlockWorksAfterAllBlocksAndSurvivesRestore() throws {
        var run = try TrainingRun(plan: .init(blocks: [.init(kind: .exercise, seconds: 120)]), at: origin)
        try run.select(exercise(sets: 1), at: date(10))
        try run.advance(at: date(30))
        XCTAssertTrue(run.canReturnToPreviousBlock)
        try run.returnToPreviousBlock(at: date(40))
        var restored = try JSONDecoder().decode(TrainingRun.self, from: JSONEncoder().encode(run))
        XCTAssertEqual(restored.progress.stage, .series)
        XCTAssertEqual(restored.currentResult?.exercise.id, "bench")
        XCTAssertEqual(restored.currentResult?.sets.count, 0)
        try restored.advance(at: date(55))
        XCTAssertEqual(restored.progress.stage, .readyToFinish)
        XCTAssertEqual(restored.progress.results[0].sets.last?.duration, 15)
    }

    func testPreviousBlockIsUnavailableAtStartWhilePausedAndAfterFinish() throws {
        var run = try makeRun(sets: 1)
        XCTAssertFalse(run.canReturnToPreviousBlock)
        XCTAssertThrowsError(try run.returnToPreviousBlock(at: date(20)))
        try run.advance(at: date(30))
        run.togglePause(at: date(40))
        XCTAssertFalse(run.canReturnToPreviousBlock)
        XCTAssertThrowsError(try run.returnToPreviousBlock(at: date(50)))
        run.finish(effort: nil, at: date(60))
        XCTAssertFalse(run.canReturnToPreviousBlock)
        XCTAssertThrowsError(try run.returnToPreviousBlock(at: date(70)))
    }

    func testConsecutiveTimedBlocksCatchUpThenWaitForSelection() throws {
        var run = try TrainingRun(plan: .init(blocks: [.init(kind: .rest, seconds: 20), .init(kind: .rest, seconds: 30),
                                                      .init(kind: .exercise, seconds: 120)]), at: origin)
        XCTAssertTrue(run.tick(at: date(70)))
        XCTAssertEqual(run.progress.blockIndex, 2)
        XCTAssertEqual(run.progress.stage, .choosingExercise)
        XCTAssertEqual(run.phaseElapsed(at: date(70)), 20)
        XCTAssertEqual(run.revision, 2)
    }

    func testFinishingLastBlockWaitsForExplicitWorkoutFinish() throws {
        var run = try TrainingRun(plan: .init(blocks: [.init(kind: .exercise, seconds: 120)]), at: origin)
        try run.select(exercise(sets: 1), at: date(10)); try run.advance(at: date(40))
        XCTAssertEqual(run.progress.stage, .readyToFinish)
        XCTAssertTrue(run.isActive)
        XCTAssertFalse(run.canAdvance)
        run.finish(effort: nil, at: date(50))
        XCTAssertEqual(run.elapsed(at: date(500)), 50)
    }

    func testArchiveRoundTripRestoresTimersUndoAndMissingMetrics() throws {
        var run = try makeRun(); try run.advance(at: date(40))
        var archive = TrainingArchive(); archive.current = run
        let store = store(); try store.write(archive)
        var restored = try XCTUnwrap(store.read().current)
        XCTAssertEqual(restored, run)
        XCTAssertNil(restored.metrics.heartRate)
        XCTAssertNil(restored.metrics.totalCalories)
        XCTAssertTrue(restored.tick(at: date(200)))
        try restored.undoTransition(at: date(210))
        XCTAssertEqual(restored.progress.stage, .series)
    }

    func testPhoneSnapshotsCompleteOnceUndoAndIgnoreStaleUpdates() throws {
        let container = try container(); let context = container.mainContext
        let item = WorkoutExercise(title: "Bench Press", subtitle: "", details: "", numberOfSets: 1,
                                   reps: 8, increaseLoadNextTime: false, weight: 40)
        context.insert(item); try context.save()
        let controller = PhoneTrainingController(store: store(), activate: false)
        let activity = ExerciseActivityController(context: context, liveActivitiesEnabled: false)
        controller.attach(context: context, exerciseActivity: activity)
        var run = try makeRun(rest: 0, sets: 1)
        run.progress.results[0] = .init(id: run.progress.results[0].id, blockID: run.progress.results[0].blockID,
                                       exercise: exercise(sets: 1, id: try XCTUnwrap(item.stableID)))
        let stale = run
        controller.receive(.init(kind: .snapshot, run: run))
        XCTAssertTrue(activity.isActive(item))
        try run.advance(at: date(40))
        controller.receive(.init(kind: .snapshot, run: run))
        controller.receive(.init(kind: .snapshot, run: run))
        XCTAssertTrue(item.isDone)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 1)
        controller.receive(.init(kind: .snapshot, run: stale))
        XCTAssertTrue(item.isDone)
        XCTAssertEqual(controller.run?.revision, run.revision)
        try run.undoTransition(at: date(50))
        controller.receive(.init(kind: .snapshot, run: run))
        XCTAssertFalse(item.isDone)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 0)
        try run.advance(at: date(60))
        controller.receive(.init(kind: .snapshot, run: run))
        XCTAssertTrue(item.isDone)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 1)
    }

    func testAdvanceAndBumpRequiresTheLastSetBeforeRestOrTheEndOfThePlan() throws {
        var run = try makeRun(rest: 20, sets: 2)
        XCTAssertFalse(run.canAdvanceAndBump)
        XCTAssertThrowsError(try run.advance(at: date(30), markForLoadIncrease: true))
        XCTAssertEqual(run.currentResult?.sets.count, 0)
        try run.advance(at: date(30))
        XCTAssertFalse(run.canAdvanceAndBump)
        try run.advance(at: date(40))
        XCTAssertTrue(run.canAdvanceAndBump)
        run.togglePause(at: date(45))
        XCTAssertFalse(run.canAdvanceAndBump)
        run.togglePause(at: date(50))
        try run.advance(at: date(60), markForLoadIncrease: true)
        XCTAssertEqual(run.progress.stage, .blockRest)
        XCTAssertFalse(run.canAdvanceAndBump)
        XCTAssertEqual(run.loadIncreaseExerciseIDs(since: -1), ["bench"])

        var adjacent = try TrainingRun(plan: .init(blocks: [.init(kind: .exercise, seconds: 0),
                                                           .init(kind: .exercise, seconds: 0)]), at: origin)
        try adjacent.select(exercise(sets: 1), at: date(10))
        XCTAssertFalse(adjacent.canAdvanceAndBump)
        XCTAssertThrowsError(try adjacent.advance(at: date(20), markForLoadIncrease: true))
        try adjacent.advance(at: date(20))
        try adjacent.select(exercise(sets: 1), at: date(30))
        XCTAssertTrue(adjacent.canAdvanceAndBump)
        try adjacent.advance(at: date(40), markForLoadIncrease: true)
        XCTAssertEqual(adjacent.progress.stage, .readyToFinish)
    }

    func testWatchCommandFinishesPhoneOwnedSeriesAndMarksOnlyTheCurrentExercise() throws {
        let container = try container()
        let context = container.mainContext
        let first = WorkoutExercise(title: "Bench Press", subtitle: "", details: "", numberOfSets: 1,
                                    reps: 8, increaseLoadNextTime: false, weight: 40)
        let next = WorkoutExercise(title: "Row", subtitle: "", details: "", numberOfSets: 1,
                                   reps: 8, increaseLoadNextTime: false, weight: 20)
        context.insert(first)
        context.insert(next)
        try context.save()
        let controller = PhoneTrainingController(store: store(), activate: false, now: { self.origin })
        let activity = ExerciseActivityController(context: context, liveActivitiesEnabled: false)
        controller.attach(context: context, exerciseActivity: activity)
        controller.start()
        controller.select(first)
        controller.select(next)
        let run = try XCTUnwrap(controller.run)
        let command = TrainingCommand(createdAt: origin, action: .advanceAndBump,
                                      runID: run.id, revision: run.revision)
        controller.receive(.init(kind: .command, command: command))
        controller.receive(.init(kind: .command, command: command))

        XCTAssertEqual(controller.run?.progress.stage, .blockRest)
        XCTAssertTrue(first.isDone)
        XCTAssertTrue(first.increaseLoadNextTime)
        XCTAssertEqual(first.weight, 40)
        XCTAssertFalse(next.increaseLoadNextTime)
        let completions = try context.fetch(FetchDescriptor<ExerciseCompletion>())
        XCTAssertEqual(completions.count, 1)
        XCTAssertEqual(completions.first?.snapshot?.increaseLoadNextTime, true)
    }

    func testDelayedWatchBumpSurvivesUndoAndIsAppliedOnlyOnce() throws {
        let container = try container()
        let context = container.mainContext
        let item = WorkoutExercise(title: "Bench Press", subtitle: "", details: "", numberOfSets: 1,
                                   reps: 8, increaseLoadNextTime: false, weight: 40)
        context.insert(item)
        try context.save()
        var watchRun = try TrainingRun(plan: .daily, at: origin)
        try watchRun.select(exercise(sets: 1, id: try XCTUnwrap(item.stableID)), at: date(10))
        try watchRun.advance(at: date(40), markForLoadIncrease: true)
        try watchRun.undoTransition(at: date(50))
        let controller = PhoneTrainingController(store: store(), activate: false)
        controller.receive(.init(kind: .snapshot, run: watchRun))
        let activity = ExerciseActivityController(context: context, liveActivitiesEnabled: false)
        controller.attach(context: context, exerciseActivity: activity)

        XCTAssertTrue(item.increaseLoadNextTime)
        XCTAssertFalse(item.isDone)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 0)
        item.increaseLoadNextTime = false
        try context.save()
        try watchRun.advance(at: date(55))
        controller.receive(.init(kind: .snapshot, run: watchRun))
        XCTAssertFalse(item.increaseLoadNextTime)
        XCTAssertTrue(item.isDone)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 1)
    }

    func testPhoneOwnedTrainingPersistsAndCatchesUpWithoutSendingWatchCommands() throws {
        let container = try container()
        let context = container.mainContext
        let first = WorkoutExercise(title: "Bench Press", subtitle: "", details: "", numberOfSets: 1,
                                    reps: 8, increaseLoadNextTime: false, weight: 40)
        let second = WorkoutExercise(title: "Row", subtitle: "", details: "", numberOfSets: 1,
                                     reps: 10, increaseLoadNextTime: false, weight: 30)
        context.insert(first)
        context.insert(second)
        try context.save()
        let disk = store()
        var clock = origin
        let controller = PhoneTrainingController(store: disk, activate: false, now: { clock }, commandSender: { _ in
            XCTFail("Phone-owned actions must never require the watch")
        })
        let activity = ExerciseActivityController(context: context, liveActivitiesEnabled: false)
        controller.attach(context: context, exerciseActivity: activity)
        try controller.savePlan(.init(blocks: [.init(kind: .exercise, seconds: 0), .init(kind: .rest, seconds: 30),
                                               .init(kind: .exercise, seconds: 0)]))
        controller.start()
        XCTAssertTrue(controller.canControl)
        XCTAssertEqual(controller.run?.progress.stage, .choosingExercise)

        clock = date(5)
        controller.select(first)
        controller.select(second)
        clock = date(15)
        controller.advance()
        let rest = try XCTUnwrap(controller.run)
        XCTAssertEqual(rest.progress.stage, .blockRest)
        XCTAssertEqual(rest.queuedExercise?.id, second.stableID)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 1)

        clock = date(20)
        controller.pause()
        clock = date(65)
        let reopened = PhoneTrainingController(store: disk, activate: false, now: { clock })
        reopened.attach(context: context, exerciseActivity: activity)
        XCTAssertEqual(reopened.run?.remaining(at: clock), 25)
        reopened.pause()
        let resumed = try XCTUnwrap(reopened.run)
        clock = date(100)
        reopened.performCardAction(.skipRest, sessionID: resumed.id, revision: resumed.revision)
        XCTAssertEqual(reopened.run?.currentResult?.exercise.id, second.stableID)
        XCTAssertEqual(reopened.run?.progress.stage, .series)
        XCTAssertEqual(reopened.run?.currentResult?.sets.count, 0)
        XCTAssertEqual(reopened.run?.progress.phaseStartedAt, date(90))

        reopened.advance()
        XCTAssertEqual(reopened.run?.progress.stage, .readyToFinish)
        reopened.undo()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 1)
        reopened.advance()
        reopened.finish(effort: 6)
        XCTAssertEqual(try disk.read().history.first?.effort, 6)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 2)
    }

    func testWatchRestoresPhoneMirrorAndRejectsAnOlderSessionAfterFinish() throws {
        var watch = TrainingArchive()
        let legacy = try TrainingRun(plan: .daily, at: origin)
        watch.current = legacy
        var run = try TrainingRun(plan: .daily, at: date(5))
        run.isPhoneOwned = true
        let start = TrainingEnvelope(kind: .phoneState, sentAt: date(5), run: run, plan: .daily)
        XCTAssertTrue(watch.receivePhoneState(start))
        XCTAssertEqual(watch.current, legacy)
        let data = try JSONEncoder().encode(watch)
        watch = try JSONDecoder().decode(TrainingArchive.self, from: data)
        XCTAssertEqual(watch.mirroredPhoneRun?.id, run.id)
        XCTAssertTrue(watch.receivePhoneState(.init(kind: .phoneState, sentAt: date(10), plan: .daily)))
        XCTAssertFalse(watch.receivePhoneState(start))
        XCTAssertNil(watch.mirroredPhoneRun)
        XCTAssertEqual(watch.current, legacy)
    }

    func testPhoneSendsTheExactWorkoutEndEvenAfterAnotherSessionStarts() throws {
        var clock = origin
        var watch = TrainingArchive()
        let controller = PhoneTrainingController(store: store(), activate: false, now: { clock }, statePublisher: {
            _ = watch.receivePhoneState($0)
        })
        controller.start()
        let first = try XCTUnwrap(watch.mirroredPhoneRun)
        clock = date(20)
        controller.finish(effort: 6)
        XCTAssertNil(watch.mirroredPhoneRun)
        XCTAssertEqual(watch.phoneWorkoutEnd?.runID, first.id)
        XCTAssertEqual(watch.phoneWorkoutEnd?.date, date(20))
        XCTAssertEqual(watch.phoneWorkoutEnd?.effort, controller.run?.effort)

        clock = date(30)
        controller.start()
        XCTAssertNotEqual(watch.mirroredPhoneRun?.id, first.id)
        let restored = try JSONDecoder().decode(TrainingArchive.self, from: JSONEncoder().encode(watch))
        XCTAssertEqual(restored.phoneWorkoutEnd?.runID, first.id)
        XCTAssertEqual(restored.phoneWorkoutEnd?.date, date(20))
    }

    func testWatchHealthResultUpdatesOnlyTheMatchingPhoneWorkoutAndSurvivesRelaunch() throws {
        let disk = store()
        var clock = origin
        let controller = PhoneTrainingController(store: disk, activate: false, now: { clock })
        controller.start()
        clock = date(20)
        controller.finish(effort: 6)
        let finished = try XCTUnwrap(controller.run)
        clock = date(30)
        controller.start()
        let active = try XCTUnwrap(controller.run)

        let workoutID = UUID()
        let metrics = TrainingMetrics(averageHeartRate: 128, maximumHeartRate: 153, activeCalories: 63, basalCalories: 21)
        controller.receive(.init(kind: .watchHealth, watchHealthResult: .init(runID: UUID(), workoutID: workoutID,
                                                                              metrics: metrics, effortSaved: true)))
        XCTAssertEqual(controller.history.count, 1)
        XCTAssertNil(controller.history.first?.healthWorkoutID)
        let result = WatchHealthResult(runID: finished.id, workoutID: workoutID, metrics: metrics, effortSaved: true)
        controller.receive(.init(kind: .watchHealth, watchHealthResult: result))
        controller.receive(.init(kind: .watchHealth, watchHealthResult: result))
        XCTAssertEqual(controller.run, active)

        let stored = try XCTUnwrap(disk.read().history.first)
        XCTAssertEqual(stored.healthWorkoutID, workoutID)
        XCTAssertEqual(stored.healthSaveSkipped, false)
        XCTAssertTrue(stored.effortSaved)
        XCTAssertEqual(stored.metrics, metrics)
        XCTAssertEqual(stored.progress, finished.progress)
        XCTAssertEqual(stored.revision, finished.revision)
    }

    func testWatchAlertsAtSeriesDeadlineBeforePhoneConfirmation() throws {
        var phone = try makeRun()
        phone.isPhoneOwned = true
        try phone.advance(at: date(40))
        let rest = phone.watchSnapshot(usesPounds: false)
        var mirror = WatchTrainingMirror()
        XCTAssertNil(mirror.update(from: rest, at: date(159)))
        XCTAssertEqual(mirror.deadline, date(160))
        XCTAssertEqual(mirror.update(from: rest, at: date(160)), .restEnded)
        XCTAssertEqual(mirror.run?.progress.stage, .series)
        XCTAssertEqual(mirror.run?.seriesNumber, 2)
        XCTAssertNil(mirror.deadline)
        XCTAssertEqual(rest.progress.stage, .seriesRest)
        XCTAssertNil(mirror.update(from: rest, at: date(165)))
        XCTAssertEqual(mirror.run?.phaseElapsed(at: date(165)), 5)
        XCTAssertTrue(phone.tick(at: date(180)))
        XCTAssertNil(mirror.update(from: phone.watchSnapshot(usesPounds: false), at: date(180)))
        XCTAssertEqual(mirror.run?.revision, phone.revision)
    }

    func testWatchAlertsOnceWhenPhoneConfirmsBlockBeforeLocalTimerFires() throws {
        var phone = try makeRun(sets: 1)
        try phone.advance(at: date(40))
        var mirror = WatchTrainingMirror()
        mirror.update(from: phone.watchSnapshot(usesPounds: false), at: date(40))
        try phone.select(exercise(id: "squat"), at: date(100))
        XCTAssertNil(mirror.update(from: phone.watchSnapshot(usesPounds: false), at: date(100)))
        XCTAssertEqual(mirror.deadline, date(340))
        XCTAssertTrue(phone.tick(at: date(340)))
        let next = phone.watchSnapshot(usesPounds: false)
        XCTAssertEqual(mirror.update(from: next, at: date(340)), .restEnded)
        XCTAssertNil(mirror.update(from: next, at: date(341)))
        XCTAssertEqual(mirror.run?.currentResult?.exercise.id, "squat")
    }

    func testWatchProjectsQueuedAndPreviouslyAssignedExercisesAfterBlockRest() throws {
        var phone = try makeRun(sets: 1)
        try phone.advance(at: date(40))
        try phone.select(exercise(id: "squat"), at: date(70))
        var mirror = WatchTrainingMirror()
        let rest = phone.watchSnapshot(usesPounds: true)
        mirror.update(from: rest, at: date(100))
        XCTAssertEqual(mirror.update(from: rest, at: date(345)), .restEnded)
        XCTAssertEqual(mirror.run?.currentResult?.exercise.id, "squat")
        XCTAssertEqual(mirror.run?.phaseElapsed(at: date(345)), 5)
        XCTAssertTrue(phone.tick(at: date(350)))
        try phone.advance(at: date(370))
        try phone.returnToPreviousBlock(at: date(400))
        let reopened = phone.watchSnapshot(usesPounds: true)
        mirror.update(from: reopened, at: date(400))
        XCTAssertEqual(mirror.update(from: reopened, at: date(700)), .restEnded)
        XCTAssertEqual(mirror.run?.currentResult?.exercise.id, "squat")
        XCTAssertEqual(mirror.run?.seriesNumber, 2)
        XCTAssertEqual(mirror.run?.currentResult?.exercise.usesPounds, true)
    }

    func testWatchReschedulesPausedRestAndCancelsSkippedOrFinishedRest() throws {
        var phone = try makeRun()
        try phone.advance(at: date(40))
        var mirror = WatchTrainingMirror()
        mirror.update(from: phone, at: date(40))
        phone.togglePause(at: date(50))
        XCTAssertNil(mirror.update(from: phone, at: date(160)))
        XCTAssertNil(mirror.deadline)
        phone.togglePause(at: date(200))
        XCTAssertNil(mirror.update(from: phone, at: date(200)))
        XCTAssertEqual(mirror.deadline, date(310))
        try phone.advance(at: date(210))
        XCTAssertEqual(mirror.update(from: phone, at: date(210)), .stageChanged)
        XCTAssertNil(mirror.deadline)
        try phone.advance(at: date(250))
        mirror.update(from: phone, at: date(250))
        XCTAssertEqual(mirror.deadline, date(370))
        XCTAssertNil(mirror.update(from: nil, at: date(260)))
        XCTAssertNil(mirror.deadline)
        XCTAssertNil(mirror.run)
    }

    func testWatchDetectsManualAndAutomaticStageChanges() throws {
        var run = try makeRun()
        let firstSeries = run.watchSnapshot(usesPounds: false)
        try run.advance(at: date(40))
        let rest = run.watchSnapshot(usesPounds: false)
        XCTAssertTrue(rest.enteredNewStage(since: firstSeries))
        XCTAssertFalse(rest.enteredNewStage(since: rest))
        XCTAssertFalse(firstSeries.enteredNewStage(since: rest))

        XCTAssertTrue(run.tick(at: date(160)))
        let secondSeries = run.watchSnapshot(usesPounds: false)
        XCTAssertTrue(secondSeries.enteredNewStage(since: rest))
        let anotherRun = try makeRun().watchSnapshot(usesPounds: false)
        XCTAssertFalse(secondSeries.enteredNewStage(since: anotherRun))

        var noRest = try makeRun(rest: 0)
        let previousSeries = noRest.watchSnapshot(usesPounds: false)
        try noRest.advance(at: date(40))
        XCTAssertEqual(noRest.progress.stage, previousSeries.progress.stage)
        XCTAssertTrue(noRest.watchSnapshot(usesPounds: false).enteredNewStage(since: previousSeries))
    }

    func testWatchIgnoresQueueEditsAndPauseWhenDetectingStageChanges() throws {
        var run = try makeRun()
        let initial = run.watchSnapshot(usesPounds: false)
        try run.select(exercise(id: "squat"), at: date(20))
        XCTAssertFalse(run.watchSnapshot(usesPounds: false).enteredNewStage(since: initial))
        try run.undoTransition(at: date(30))
        run.togglePause(at: date(40))
        run.togglePause(at: date(50))
        XCTAssertNotEqual(run.progress.phaseStartedAt, initial.progress.phaseStartedAt)
        XCTAssertFalse(run.watchSnapshot(usesPounds: true).enteredNewStage(since: initial))
    }

    func testWatchSnapshotDoesNotReplacePhoneOwnedTraining() throws {
        let start = origin
        let controller = PhoneTrainingController(store: store(), activate: false, now: { start })
        controller.start()
        let phoneID = controller.run?.id
        var watchRun = try TrainingRun(plan: .daily, at: date(1))
        controller.receive(.init(kind: .snapshot, run: watchRun))
        XCTAssertEqual(controller.run?.id, phoneID)
        watchRun.finish(effort: nil, at: date(2))
        controller.receive(.init(kind: .snapshot, run: watchRun))
        XCTAssertEqual(controller.run?.id, phoneID)
        XCTAssertEqual(controller.history.map(\.id), [watchRun.id])
    }

    func testPreviousBlockReconcilesReopenedCompletionWithoutDuplicatingHistory() throws {
        let container = try container()
        let context = container.mainContext
        let item = WorkoutExercise(title: "Bench Press", subtitle: "", details: "", numberOfSets: 1,
                                   reps: 8, increaseLoadNextTime: false, weight: 40)
        context.insert(item); try context.save()
        let controller = PhoneTrainingController(store: store(), activate: false)
        controller.attach(context: context, exerciseActivity: ExerciseActivityController(context: context, liveActivitiesEnabled: false))
        var run = try TrainingRun(plan: .daily, at: origin)
        try run.select(exercise(sets: 1, id: try XCTUnwrap(item.stableID)), at: date(10))
        try run.advance(at: date(30))
        controller.receive(.init(kind: .snapshot, run: run))
        XCTAssertTrue(item.isDone)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 1)
        try run.returnToPreviousBlock(at: date(40))
        controller.receive(.init(kind: .snapshot, run: run))
        XCTAssertFalse(item.isDone)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 0)
        try run.advance(at: date(50))
        controller.receive(.init(kind: .snapshot, run: run))
        controller.receive(.init(kind: .snapshot, run: run))
        XCTAssertTrue(item.isDone)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 1)
    }

    func testPhoneShowsQueuedExerciseWithoutStartingOrCompletingItEarly() throws {
        let container = try container()
        let context = container.mainContext
        let item = WorkoutExercise(title: "Squat", subtitle: "", details: "", numberOfSets: 1,
                                   reps: 8, increaseLoadNextTime: false, weight: 40)
        context.insert(item)
        item.isDone = true
        try context.save()
        let controller = PhoneTrainingController(store: store(), activate: false)
        let activity = ExerciseActivityController(context: context, liveActivitiesEnabled: false)
        controller.attach(context: context, exerciseActivity: activity)
        var run = try makeRun(sets: 1)
        try run.advance(at: date(40))
        try run.select(exercise(sets: 1, id: try XCTUnwrap(item.stableID)), at: date(100))
        controller.receive(.init(kind: .snapshot, run: run))
        XCTAssertTrue(activity.isQueued(item))
        XCTAssertFalse(activity.isActive(item))
        XCTAssertTrue(item.isDone, "Queuing doesn't change a previous completion before the block starts")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 0)
        XCTAssertTrue(run.tick(at: date(350)))
        controller.receive(.init(kind: .snapshot, run: run))
        XCTAssertFalse(activity.isQueued(item))
        XCTAssertTrue(activity.isActive(item))
        XCTAssertFalse(item.isDone)
        try run.advance(at: date(360))
        controller.receive(.init(kind: .snapshot, run: run))
        controller.receive(.init(kind: .snapshot, run: run))
        XCTAssertTrue(item.isDone)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 1)
    }

    func testDeletedHistoryIsNotRecreatedByMetricsOrRelaunch() throws {
        let container = try container(); let context = container.mainContext
        let item = WorkoutExercise(title: "Bench Press", subtitle: "", details: "", numberOfSets: 1,
                                   reps: 8, increaseLoadNextTime: false, weight: 40)
        context.insert(item); try context.save()
        let store = store(); let controller = PhoneTrainingController(store: store, activate: false)
        let activity = ExerciseActivityController(context: context, liveActivitiesEnabled: false)
        controller.attach(context: context, exerciseActivity: activity)
        var run = try TrainingRun(plan: .daily, at: origin)
        try run.select(exercise(sets: 1, id: try XCTUnwrap(item.stableID)), at: date(10))
        try run.advance(at: date(40)); run.finish(effort: nil, at: date(50))
        controller.receive(.init(kind: .snapshot, run: run))
        try ExerciseHistory.delete(context.fetch(FetchDescriptor<ExerciseCompletion>()), in: context)
        run.metrics.averageHeartRate = 120; run.revision += 1
        controller.receive(.init(kind: .snapshot, run: run))
        let restored = PhoneTrainingController(store: store, activate: false)
        restored.attach(context: context, exerciseActivity: activity)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 0)
        XCTAssertEqual(restored.history.count, 1)
    }

    func testHistoryDeliveredBeforeAttachmentIsReconciledOnce() throws {
        let container = try container(); let context = container.mainContext
        let item = WorkoutExercise(title: "Bench Press", subtitle: "", details: "", numberOfSets: 1,
                                   reps: 8, increaseLoadNextTime: false, weight: 40)
        context.insert(item); try context.save()
        let controller = PhoneTrainingController(store: store(), activate: false)
        var run = try TrainingRun(plan: .daily, at: origin)
        try run.select(exercise(sets: 1, id: try XCTUnwrap(item.stableID)), at: date(10))
        try run.advance(at: date(40)); run.finish(effort: nil, at: date(50))
        controller.receive(.init(kind: .snapshot, run: run))
        controller.attach(context: context, exerciseActivity: .init(context: context, liveActivitiesEnabled: false))
        controller.attach(context: context, exerciseActivity: .init(context: context, liveActivitiesEnabled: false))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 1)
    }

    func testOldWorkoutRecoveryUpdateDoesNotReplaceNewSession() throws {
        let controller = PhoneTrainingController(store: store(), activate: false)
        var old = try TrainingRun(plan: .daily, at: origin)
        old.finish(effort: nil, at: date(50))
        controller.receive(.init(kind: .snapshot, run: old))
        let new = try TrainingRun(plan: .daily, at: date(100))
        controller.receive(.init(kind: .snapshot, run: new))
        old.metrics.recoveryOneMinute = 20; old.revision += 1
        controller.receive(.init(kind: .snapshot, run: old))
        XCTAssertEqual(controller.run?.id, new.id)
        XCTAssertEqual(controller.history.first?.metrics.recoveryOneMinute, 20)
    }

    func testRelaunchDoesNotAcceptOlderMetricsFromSameRevision() throws {
        let store = store()
        let controller = PhoneTrainingController(store: store, activate: false)
        var run = try makeRun()
        run.metrics.averageHeartRate = 125
        controller.receive(.init(kind: .snapshot, sentAt: date(100), run: run))
        let restored = PhoneTrainingController(store: store, activate: false)
        run.metrics.averageHeartRate = 100
        restored.receive(.init(kind: .snapshot, sentAt: date(90), run: run))
        XCTAssertEqual(restored.run?.metrics.averageHeartRate, 125)
        run.metrics.averageHeartRate = 130
        restored.receive(.init(kind: .snapshot, sentAt: date(110), run: run))
        XCTAssertEqual(restored.run?.metrics.averageHeartRate, 130)
    }

    func testDelayedWatchCompletionPreservesStandaloneActiveExercise() async throws {
        let container = try container()
        let context = container.mainContext
        let item = WorkoutExercise(title: "Bench Press", subtitle: "", details: "", numberOfSets: 1,
                                   reps: 8, increaseLoadNextTime: false, weight: 40)
        context.insert(item)
        try context.save()
        let phone = PhoneTrainingController(store: store(), activate: false)
        let activity = ExerciseActivityController(context: context, liveActivitiesEnabled: false)
        phone.attach(context: context, exerciseActivity: activity)
        await activity.waitForPendingUpdates()
        activity.toggle(item, context: context)
        await activity.waitForPendingUpdates()
        let sessionID = activity.activeSessionID

        var old = try TrainingRun(plan: .daily, at: origin)
        try old.select(exercise(sets: 1, id: try XCTUnwrap(item.stableID)), at: date(10))
        try old.advance(at: date(40))
        old.finish(effort: nil, at: date(50))
        phone.receive(.init(kind: .snapshot, sentAt: date(51), run: old))
        await activity.waitForPendingUpdates()

        XCTAssertFalse(item.isDone)
        XCTAssertTrue(activity.isActive(item))
        XCTAssertEqual(activity.activeSessionID, sessionID)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExerciseCompletion>()), 1)
        XCTAssertEqual(phone.lastSyncedAt, date(51))
        XCTAssertFalse(phone.isConnected, "A background snapshot is not proof of a live command channel")
    }

    func testPlanSynchronizationIgnoresOlderContextAndDuplicatesAfterRelaunch() throws {
        var archive = TrainingArchive()
        var latest = TrainingPlan.daily
        latest.name = "Latest Plan"
        let message = TrainingEnvelope(kind: .plan, sentAt: date(100), plan: latest)
        XCTAssertTrue(archive.receivePlan(message))
        let data = try JSONEncoder().encode(archive)
        var restored = try JSONDecoder().decode(TrainingArchive.self, from: data)
        XCTAssertFalse(restored.receivePlan(.init(kind: .plan, sentAt: date(90), plan: .daily)))
        XCTAssertFalse(restored.receivePlan(message))
        XCTAssertEqual(restored.plan.name, "Latest Plan")
        XCTAssertTrue(restored.receivePlan(.init(kind: .plan, sentAt: date(110), plan: .daily)))
        XCTAssertEqual(restored.plan.name, TrainingPlan.daily.name)
    }

    func testTrainingScreensRenderForVisualInspection() async throws {
        let controller = PhoneTrainingController(store: store(), activate: false)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        defer { window.isHidden = true }
        func snapshot<V: View>(_ view: V, name: String) async throws {
            window.rootViewController = UIHostingController(rootView: view)
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(400))
            window.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: "/tmp/workoutes-training-\(name).png"))
        }
        try await snapshot(NavigationStack { TrainingView(controller: controller) }, name: "idle")
        try await snapshot(TrainingPlanEditor(plan: .daily, save: { _ in }), name: "structure")
        let now = Date.now
        var run = try TrainingRun(plan: .daily, at: now.addingTimeInterval(-90))
        try run.select(exercise(), at: now.addingTimeInterval(-80))
        try run.advance(at: now.addingTimeInterval(-40))
        run.metrics.heartRate = 122; run.metrics.activeCalories = 34
        controller.receive(.init(kind: .snapshot, run: run))
        try await snapshot(NavigationStack { TrainingView(controller: controller) }, name: "active")
    }
}

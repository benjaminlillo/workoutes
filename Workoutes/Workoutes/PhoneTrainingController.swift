import Foundation
import HealthKit
import Observation
import SwiftData

@MainActor
@Observable
final class PhoneTrainingController {
    private(set) var archive: TrainingArchive
    private(set) var isConnected = false
    var errorMessage: String?
    @ObservationIgnored private let store: TrainingStore
    @ObservationIgnored private let commandSender: ((TrainingEnvelope) throws -> Void)?
    @ObservationIgnored private let connection = TrainingConnection()
    @ObservationIgnored private let healthStore = HKHealthStore()
    @ObservationIgnored private var context: ModelContext?
    @ObservationIgnored private weak var exerciseActivity: ExerciseActivityController?
    @ObservationIgnored private var restTimer: Task<Void, Never>?
    @ObservationIgnored private let now: () -> Date

    var run: TrainingRun? { archive.current }
    var hasActiveSession: Bool { run?.isActive == true }
    var ownsCurrentSession: Bool { run?.isPhoneOwned == true }
    var canControl: Bool { ownsCurrentSession || isConnected }
    var lastSyncedAt: Date? {
        guard let run else { return nil }
        return archive.receivedSnapshotDates?[run.id.uuidString]
    }
    var plan: TrainingPlan { archive.plan }
    var history: [TrainingRun] { archive.history.sorted { $0.startedAt > $1.startedAt } }

    init(store: TrainingStore? = nil, activate: Bool = true,
         now: @escaping () -> Date = { .now }, commandSender: ((TrainingEnvelope) throws -> Void)? = nil) {
        self.store = store ?? TrainingStore()
        self.now = now
        self.commandSender = commandSender
        do { archive = try self.store.read() }
        catch { archive = TrainingArchive(); errorMessage = String(localized: "Couldn't restore training: \(error.localizedDescription)") }
        connection.onReceive = { [weak self] in self?.receive($0) }
        connection.onReachability = { [weak self] reachable in
            self?.isConnected = reachable
            if reachable { self?.requestSnapshot() }
        }
        connection.onError = { [weak self] in self?.reportWatchError($0) }
        connection.onActivation = { [weak self] in self?.publishPlan() }
        if activate {
            connection.workoutChannel.listen(using: healthStore)
            connection.activate()
        }
    }

    func attach(context: ModelContext, exerciseActivity: ExerciseActivityController) {
        self.context = context; self.exerciseActivity = exerciseActivity
        exerciseActivity.training = self
        // A completion snapshot may have arrived while the phone app was not yet attached.
        do {
            try reconcilePhoneProgress()
            var next = archive
            for run in archive.history + (run.map { $0.isActive ? [$0] : [] } ?? [])
                where (archive.reconciledRevisions?[run.id.uuidString] ?? -1) < run.revision {
                try reconcile(run, previous: nil)
                if next.reconciledRevisions == nil { next.reconciledRevisions = [:] }
                next.reconciledRevisions?[run.id.uuidString] = run.revision
            }
            try store.write(next); archive = next
        } catch { errorMessage = error.localizedDescription }
        refreshPhoneProgress()
        synchronizeActiveExercise()
    }

    func savePlan(_ plan: TrainingPlan) throws {
        guard plan.isValid else { throw TrainingFailure.invalidPlan }
        var next = archive; next.plan = plan
        try store.write(next); archive = next
        // The phone owns the template; the active watch run keeps its original snapshot.
        publishPlan()
    }

    func start() {
        guard !hasActiveSession else { return }
        do {
            try reconcilePhoneProgress()
            var run = try TrainingRun(plan: plan, at: now())
            run.isPhoneOwned = true
            run.healthSaveSkipped = true
            try commitPhoneRun(run, previous: nil)
            exerciseActivity?.startTrainingActivity()
        } catch { errorMessage = error.localizedDescription }
    }

    func select(_ exercise: WorkoutExercise) {
        let unit = WeightUnit(rawValue: UserDefaults.standard.string(forKey: "weightUnit") ?? "") ?? .metric
        do {
            if let context { try CatalogIdentity.backfill(in: context) }
            let payload = try trainingExercise(exercise, usesPounds: unit == .imperial)
            try send(.selectExercise, exercise: payload)
        } catch { errorMessage = error.localizedDescription }
    }

    func synchronizeExerciseEdit(_ exercise: WorkoutExercise) {
        guard let run, let id = exercise.stableID, !exercise.isDeleted else { return }
        let blocks = run.editableExerciseBlocks(for: id)
        guard !blocks.isEmpty else { return }
        let usesPounds = run.currentResult?.exercise.id == id && run.currentResult?.isComplete == false
            ? run.currentResult?.exercise.usesPounds : run.queuedExercise?.usesPounds
        do {
            let payload = try trainingExercise(exercise, usesPounds: usesPounds ?? false)
            let command = TrainingCommand(action: .updateExercise, runID: run.id, exercise: payload,
                                          exerciseBlockIDs: blocks)
            if ownsCurrentSession {
                try applyPhoneCommand(command)
                return
            }
            let envelope = TrainingEnvelope(kind: .command, command: command)
            if let commandSender { try commandSender(envelope) }
            else {
                // Deliver immediately when possible and retain it across temporary disconnections.
                try connection.publish(envelope, durable: true, replacesContext: false)
            }
        } catch { errorMessage = error.localizedDescription }
    }

    private func trainingExercise(_ exercise: WorkoutExercise, usesPounds: Bool) throws -> TrainingExercise {
        guard let id = exercise.stableID, !exercise.isDeleted else { throw TrainingFailure.invalidExercise }
        let payload = TrainingExercise(id: id, name: String(exercise.title.prefix(160)),
                                       weightKilograms: exercise.weight, repetitions: exercise.reps,
                                       sets: exercise.numberOfSets, usesPounds: usesPounds,
                                       historySnapshot: ExerciseCompletionSnapshot(exercise: exercise))
        guard payload.isValid else { throw TrainingFailure.invalidExercise }
        return payload
    }

    func advance() { perform(.advance) }
    func clearQueuedExercise() { perform(.clearQueuedExercise) }
    func pause() { perform(.pause) }
    func previousBlock() { perform(.previousBlock) }
    func undo() { perform(.undo) }
    func finish(effort: Int?) { perform(.finish, effort: effort) }
    func retrySave() { perform(.retrySave) }
    func keepLocalRecord() { perform(.keepLocalRecord) }
    func refresh() {
        refreshPhoneProgress()
        connection.refresh()
        requestSnapshot()
    }
    private func publishPlan() {
        // Keep the persisted phone template available after activation/relaunch,
        // including while the watch UI is asleep.
        guard connection.isWatchInstalled else { return }
        do { try connection.publish(.init(kind: .plan, plan: plan)) }
        catch { reportWatchError(error.localizedDescription) }
    }
    private func requestSnapshot() {
        guard isConnected else { return }
        do {
            try connection.send(.init(kind: .requestSnapshot))
        } catch { reportWatchError(error.localizedDescription) }
    }

    private func reportWatchError(_ message: String?) {
        if !ownsCurrentSession { errorMessage = message }
    }

    private func perform(_ action: TrainingCommand.Action, effort: Int? = nil) {
        do { try send(action, effort: effort) } catch { errorMessage = error.localizedDescription }
    }
    private func send(_ action: TrainingCommand.Action, exercise: TrainingExercise? = nil, effort: Int? = nil) throws {
        guard let run else { throw TrainingFailure.noSession }
        let command = TrainingCommand(action: action, runID: run.id, revision: run.revision,
                                      exercise: exercise, effort: effort)
        if ownsCurrentSession {
            try applyPhoneCommand(command)
            return
        }
        let envelope = TrainingEnvelope(kind: .command, command: command)
        if let commandSender { try commandSender(envelope) }
        else { try connection.send(envelope) }
    }

    func performCardAction(_ action: TrainingActivityState.Action, sessionID: UUID, revision: Int) {
        guard let run, ownsCurrentSession, run.isActive, run.id == sessionID, run.revision == revision else { return }
        do {
            try catchUpPhoneProgress(at: now())
            guard let current = self.run, current.revision == revision else { return }
            switch action {
            case .finishSeries where current.progress.stage == .series: try send(.advance)
            case .skipRest where current.restDeadline != nil: try send(.advance)
            case .resume where current.pausedAt != nil: try send(.pause)
            default: return
            }
        } catch { errorMessage = error.localizedDescription }
    }

    private func applyPhoneCommand(_ command: TrainingCommand) throws {
        let date = now()
        try catchUpPhoneProgress(at: date)
        guard let previous = run, previous.isActive, previous.id == command.runID else { throw TrainingFailure.noSession }
        if [.advance, .previousBlock, .undo, .clearQueuedExercise].contains(command.action), command.revision != previous.revision {
            throw TrainingFailure.staleCommand
        }
        var updated = previous
        switch command.action {
        case .selectExercise:
            guard let exercise = command.exercise else { throw TrainingFailure.invalidExercise }
            try updated.select(exercise, at: date)
        case .updateExercise:
            guard let exercise = command.exercise, let blocks = command.exerciseBlockIDs else { throw TrainingFailure.invalidExercise }
            guard try updated.updateExercise(exercise, blocks: blocks, editedAt: date) else { return }
        case .clearQueuedExercise: try updated.clearQueuedExercise(at: date)
        case .advance: try updated.advance(at: date)
        case .previousBlock: try updated.returnToPreviousBlock(at: date)
        case .pause: updated.togglePause(at: date)
        case .undo: try updated.undoTransition(at: date)
        case .finish: updated.finish(effort: command.effort, at: date)
        case .start, .retrySave, .keepLocalRecord: throw TrainingFailure.wrongPhase
        }
        try commitPhoneRun(updated, previous: previous)
    }

    private func catchUpPhoneProgress(at date: Date) throws {
        try reconcilePhoneProgress()
        guard let previous = run, previous.isPhoneOwned == true else { return }
        var updated = previous
        if updated.tick(at: date) { try commitPhoneRun(updated, previous: previous) }
    }

    private func refreshPhoneProgress() {
        do { try catchUpPhoneProgress(at: now()) }
        catch { errorMessage = error.localizedDescription }
        scheduleRestTransition()
    }

    private func scheduleRestTransition() {
        restTimer?.cancel()
        restTimer = nil
        guard let run, ownsCurrentSession, run.isActive, run.pausedAt == nil,
              let remaining = run.remaining(at: now()), remaining > 0 else { return }
        restTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.refreshPhoneProgress()
        }
    }

    private func commitPhoneRun(_ run: TrainingRun, previous: TrainingRun?) throws {
        var next = archive
        next.current = run
        if !run.isActive {
            next.history.removeAll { $0.id == run.id }
            next.history.append(run)
        }
        // Keep the prior revision on disk until SwiftData has applied completions and undo.
        next.previousPhoneProgressToReconcile = previous
        try store.write(next)
        archive = next
        defer {
            scheduleRestTransition()
            synchronizeActiveExercise()
        }
        try reconcilePhoneProgress()
    }

    private func reconcilePhoneProgress() throws {
        guard context != nil, let previous = archive.previousPhoneProgressToReconcile else { return }
        let updated = run?.id == previous.id ? run : archive.history.first { $0.id == previous.id }
        guard let updated else { return }
        try reconcile(updated, previous: previous, affectsCurrent: run?.id == updated.id)
        var next = archive
        next.previousPhoneProgressToReconcile = nil
        if next.reconciledRevisions == nil { next.reconciledRevisions = [:] }
        next.reconciledRevisions?[updated.id.uuidString] = updated.revision
        try store.write(next)
        archive = next
    }

    // Also used by tests to deliver out-of-order, duplicate and restored snapshots.
    func receive(_ envelope: TrainingEnvelope) {
        if envelope.kind == .failure {
            reportWatchError(envelope.error)
            return
        }
        guard envelope.kind == .snapshot, let incoming = envelope.run,
              incoming.plan.isValid, incoming.isPhoneOwned != true else { return }
        let previous = archive.current?.id == incoming.id ? archive.current : archive.history.first { $0.id == incoming.id }
        guard previous?.isPhoneOwned != true else { return }
        let phoneSessionTakesPriority = run.map { $0.isPhoneOwned == true && incoming.startedAt <= ($0.endedAt ?? .distantFuture) } ?? false
        let overlapsPhoneSession = phoneSessionTakesPriority || archive.history.contains { local in
            local.isPhoneOwned == true && incoming.startedAt >= local.startedAt && incoming.startedAt <= (local.endedAt ?? .distantFuture)
        }
        if overlapsPhoneSession, incoming.isActive { return }
        if let previous, incoming.revision < previous.revision { return }
        if let lastSeen = archive.receivedSnapshotDates?[incoming.id.uuidString],
           incoming.revision == previous?.revision, envelope.sentAt <= lastSeen { return }
        var next = archive
        if next.receivedSnapshotDates == nil { next.receivedSnapshotDates = [:] }
        next.receivedSnapshotDates?[incoming.id.uuidString] = envelope.sentAt
        if incoming.endedAt != nil {
            next.history.removeAll { $0.id == incoming.id }; next.history.append(incoming)
        }
        if !overlapsPhoneSession, next.current == nil || incoming.startedAt >= next.current!.startedAt {
            next.current = incoming
        }
        do {
            if previous?.revision != incoming.revision {
                try reconcile(incoming, previous: previous, affectsCurrent: !overlapsPhoneSession && next.current?.id == incoming.id)
                if context != nil {
                    if next.reconciledRevisions == nil { next.reconciledRevisions = [:] }
                    next.reconciledRevisions?[incoming.id.uuidString] = incoming.revision
                }
            }
            try store.write(next)
            archive = next
            if archive.current?.id == incoming.id { synchronizeActiveExercise() }
        } catch { errorMessage = String(localized: "Couldn't save training: \(error.localizedDescription)") }
    }

    private func reconcile(_ incoming: TrainingRun, previous: TrainingRun?, affectsCurrent: Bool? = nil) throws {
        guard let context else { return }
        let affectsCurrent = affectsCurrent ?? (archive.current == nil || incoming.startedAt >= archive.current!.startedAt)
        try context.save()
        let exercises = try context.fetch(FetchDescriptor<WorkoutExercise>())
        let localExerciseIDs = Set(try context.fetch(FetchDescriptor<ExerciseSession>()).compactMap { $0.exercise?.stableID })
        let completed = incoming.progress.results.filter(\.isComplete)
        for result in completed where previous?.progress.results.contains(where: { $0.id == result.id && $0.isComplete }) != true {
            let id = result.id
            if try context.fetchCount(FetchDescriptor<ExerciseCompletion>(predicate: #Predicate { $0.id == id })) == 0,
               let exercise = exercises.first(where: { $0.stableID == result.exercise.id }),
               let completedAt = result.completedAt {
                context.insert(ExerciseCompletion(id: id, completedAt: completedAt, exercise: exercise,
                                                  snapshot: result.exercise.historySnapshot))
                // A delayed watch completion must not stop a newer standalone
                // exercise on the phone. Its history can still be reconciled.
                if affectsCurrent, !localExerciseIDs.contains(result.exercise.id) { exercise.isDone = true }
            }
        }
        // Undo removes only the completion created by this block, never older exercise history.
        for result in previous?.progress.results.filter(\.isComplete) ?? [] where !completed.contains(where: { $0.id == result.id }) {
            let id = result.id
            for entry in try context.fetch(FetchDescriptor<ExerciseCompletion>(predicate: #Predicate { $0.id == id })) {
                context.delete(entry)
            }
            if affectsCurrent { exercises.first { $0.stableID == result.exercise.id }?.isDone = false }
        }
        if incoming.isActive, affectsCurrent, let result = incoming.currentResult, !result.isComplete {
            exercises.first { $0.stableID == result.exercise.id }?.isDone = false
        }
        do { try context.save() } catch { context.rollback(); throw error }
    }

    private func synchronizeActiveExercise() {
        guard let context, let exerciseActivity else { return }
        do { exerciseActivity.synchronize(exercises: try context.fetch(FetchDescriptor<WorkoutExercise>())) }
        catch { errorMessage = error.localizedDescription }
    }
}

import ActivityKit
import Foundation
import Observation
import OSLog
import SwiftData
import SwiftUI
import UIKit

extension WorkoutExercise {
    var activityID: String {
        stableID ?? ""
    }

    var activityContent: ExerciseActivityAttributes.ContentState {
        let unit = WeightUnit(rawValue: UserDefaults.standard.string(forKey: "weightUnit") ?? "") ?? .metric
        let accent = ThemeColor.resolve(UserDefaults.standard.string(forKey: "appAccentColor"))
        let safeWeight = weight.isFinite ? weight : 0
        return .init(
            exerciseID: activityID,
            title: String(title.prefix(160)),
            subtitle: String(subtitle.prefix(160)),
            numberOfSets: numberOfSets,
            reps: reps,
            weight: safeWeight,
            increaseLoadNextTime: increaseLoadNextTime,
            details: String(details.prefix(200)),
            tagColors: tags.prefix(12).map { String($0.colorHex.prefix(8)) },
            tagIconNames: tags.prefix(12).map { $0.muscleIcon?.rawValue },
            // Live Activities and the Dynamic Island use a fixed dark surface.
            accentColorHex: accent.hex(for: .dark),
            displayedWeight: unit.displayedWeight(from: safeWeight),
            weightUnitSymbol: unit.symbol,
            status: isDone ? .done : .playing
        )
    }
}

@MainActor
@Observable
final class ExerciseActivityController {
    enum LiveActivityStatus {
        case unavailable, active, disabled
    }

    var training: PhoneTrainingController?
    private var localExerciseID: String?
    private var localStartedAt: Date?
    private var localSessionID: String?
    var activeExerciseID: String? { currentTrainingResult?.exercise.id ?? localExerciseID }
    var hasLiveActivityContent: Bool {
        (training?.ownsCurrentSession == true && training?.hasActiveSession == true) || liveActivityExerciseID != nil
    }
    var activeStartedAt: Date? {
        guard let result = currentTrainingResult, let run = training?.run else { return localStartedAt }
        return result.sets.first?.startedAt ?? run.progress.phaseActualStartedAt ?? run.progress.phaseStartedAt
    }
    var activeSessionID: String? {
        guard let result = currentTrainingResult, let run = training?.run else { return localSessionID }
        // A button rendered for an earlier series must not advance a later one.
        let phaseStart = run.progress.phaseActualStartedAt ?? run.progress.phaseStartedAt
        return "\(result.id):\(run.progress.stage.rawValue):\(result.sets.count):\(phaseStart.timeIntervalSinceReferenceDate)"
    }
    private(set) var isUpdating = false
    private(set) var liveActivityStatus: LiveActivityStatus = .unavailable
    var showingLiveActivityPermissionAlert = false
    var errorMessage: String?

    private static let cancellationDuration: TimeInterval = 10
    private static let logger = Logger(subsystem: "benjaminlillo.Workoutes", category: "LiveActivity")
    @ObservationIgnored private var activity: Activity<ExerciseActivityAttributes>?
    @ObservationIgnored private var pendingOperation: Task<Void, Never>?
    @ObservationIgnored private var stateObservation: Task<Void, Never>?
    @ObservationIgnored private var activityRecovery: Task<Void, Never>?
    @ObservationIgnored private var queuedOperationCount = 0
    @ObservationIgnored private var context: ModelContext?
    // ModelContext doesn't keep its container alive. Queued work may outlive
    // the view/test that supplied it, so retain both for the controller lifetime.
    @ObservationIgnored private var modelContainer: ModelContainer?
    @ObservationIgnored private var session: ExerciseSession?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let liveActivitiesEnabled: Bool
    @ObservationIgnored private let areActivitiesAuthorized: () -> Bool

    init(context: ModelContext? = nil, now: @escaping () -> Date = { .now }, liveActivitiesEnabled: Bool = true,
         areActivitiesAuthorized: @escaping () -> Bool = { ActivityAuthorizationInfo().areActivitiesEnabled }) {
        self.context = context
        self.modelContainer = context?.container
        self.now = now
        self.liveActivitiesEnabled = liveActivitiesEnabled
        self.areActivitiesAuthorized = areActivitiesAuthorized
        restoreSession()
        restoreCurrentActivity()
    }

    private var currentTrainingResult: TrainingExerciseResult? {
        guard let run = training?.run, run.isActive, let result = run.currentResult, !result.isComplete else { return nil }
        return result
    }

    private var queuedActivityExercise: TrainingExercise? {
        guard activeExerciseID == nil, let run = training?.run, run.isActive else { return nil }
        return run.queuedExercise
    }

    private var liveActivityExerciseID: String? { activeExerciseID ?? queuedActivityExercise?.id }

    func isActive(_ exercise: WorkoutExercise) -> Bool {
        return activeExerciseID != nil && activeExerciseID == exercise.activityID
    }

    func isQueued(_ exercise: WorkoutExercise) -> Bool {
        training?.run?.queuedExercise?.id == exercise.activityID
    }

    func cancellationWindow(for exercise: WorkoutExercise) -> DateInterval? {
        guard let localExerciseID, localExerciseID == exercise.activityID,
              currentTrainingResult == nil, let localStartedAt else { return nil }
        return DateInterval(start: localStartedAt, duration: Self.cancellationDuration)
    }

    func content(for exercise: WorkoutExercise) -> ExerciseActivityAttributes.ContentState {
        var state = exercise.activityContent
        if let selected = currentTrainingResult?.exercise ?? queuedActivityExercise, selected.id == exercise.activityID {
            state.title = selected.name
            state.numberOfSets = selected.sets
            state.reps = selected.repetitions
            state.weight = selected.weightKilograms
            let unit = WeightUnit(rawValue: UserDefaults.standard.string(forKey: "weightUnit") ?? "") ?? .metric
            state.displayedWeight = unit.displayedWeight(from: selected.weightKilograms)
            state.weightUnitSymbol = unit.symbol
        }
        if isActive(exercise) {
            state.status = .playing
            state.startedAt = activeStartedAt
            state.sessionID = activeSessionID
        } else if queuedActivityExercise?.id == exercise.activityID {
            state.status = .empty
            state.isQueued = true
            state.queuedExerciseNumber = training?.run?.queuedExerciseNumber
        }
        return state
    }

    /// Cycles the card control through empty, active, completed, and empty.
    func advanceState(_ exercise: WorkoutExercise, context: ModelContext) {
        guard !isUpdating, !exercise.isDeleted else { return }
        if let training, training.hasActiveSession, currentTrainingResult != nil || localExerciseID != exercise.activityID {
            if isActive(exercise) { training.advance() }
            else if isQueued(exercise) { training.clearQueuedExercise() }
            else { training.select(exercise) }
            return
        }
        if isActive(exercise) {
            toggle(exercise, context: context)
        } else if exercise.isDone {
            exercise.isDone = false
            do { try context.save() }
            catch { exercise.isDone = true; errorMessage = error.localizedDescription }
        } else {
            toggle(exercise, context: context)
        }
    }

    func toggle(_ exercise: WorkoutExercise, context: ModelContext) {
        guard !isUpdating, !exercise.isDeleted else { return }
        if let training, training.hasActiveSession, currentTrainingResult != nil || localExerciseID != exercise.activityID {
            if isActive(exercise) { training.advance() }
            else if isQueued(exercise) { training.clearQueuedExercise() }
            else { training.select(exercise) }
            return
        }
        self.context = context
        self.modelContainer = context.container
        do {
            try context.save()
            try CatalogIdentity.backfill(in: context)
            if isActive(exercise) {
                let finalState = try finalize(exercise, context: context)
                enqueue { await self.finishExerciseActivity(finalState: finalState) }
                return
            }
            // Switching cancels the old attempt regardless of its duration.
            if let session { context.delete(session) }
            let next = ExerciseSession(exercise: exercise, startedAt: now())
            context.insert(next)
            exercise.isDone = false
            try context.save()
            session = next
            updateActiveSession()
        } catch {
            context.rollback()
            restoreSession()
            errorMessage = String(localized: "Couldn't save the exercise session: \(error.localizedDescription)")
            return
        }
        // Activity.request is synchronous and must happen before the user can
        // background the app. Only updates/end operations need the async queue.
        requestActivityIfNeeded(for: exercise, userInitiated: true)
        enqueue { await self.publish(exercise) }
    }

    func synchronize(exercises: [WorkoutExercise]) {
        enqueue {
            do {
                // A SwiftUI query captured before an insert can be out of date
                // by the time this operation runs. It must not cancel a session.
                let current = try self.context?.fetch(FetchDescriptor<WorkoutExercise>()) ?? exercises
                await self.synchronizeCurrentExercise(exercises: current)
            } catch { self.errorMessage = error.localizedDescription }
        }
    }

    private func synchronizeCurrentExercise(exercises: [WorkoutExercise]) async {
        // Starting a tracker alone doesn't replace an active exercise. Only an
        // actual exercise selection takes over the single active-exercise slot.
        if currentTrainingResult != nil, session != nil {
            do { try cancelSession() }
            catch { errorMessage = error.localizedDescription; return }
        }
        if let run = training?.run, run.isPhoneOwned == true, run.isActive {
            await publish(trainingContent(for: run))
            return
        }
        if let tracked = activity?.content.state.training {
            let ended = training?.history.first { $0.id == tracked.sessionID && $0.endedAt != nil }
            await finish(finalState: ended.map { trainingContent(for: $0) }, showSummary: liveActivityExerciseID == nil)
        }
        guard let id = liveActivityExerciseID else {
            if activity != nil { await finish() }
            return
        }
        guard let exercise = exercises.first(where: { !$0.isDeleted && $0.activityID == id }),
              !exercise.isDone || queuedActivityExercise?.id == id else {
            do { try cancelSession() }
            catch { errorMessage = error.localizedDescription; return }
            await finish()
            return
        }
        await publish(exercise)
    }

    func restore() {
        enqueue {
            self.restoreSession()
            self.restoreCurrentActivity()
            guard let context = self.context else { return }
            do {
                await self.synchronizeCurrentExercise(exercises: try context.fetch(FetchDescriptor<WorkoutExercise>()))
            } catch { self.errorMessage = error.localizedDescription }
        }
    }

    func observeLiveActivityAuthorization() async {
        guard liveActivitiesEnabled else { return }
        for await enabled in ActivityAuthorizationInfo().activityEnablementUpdates {
            if enabled, liveActivityStatus == .disabled {
                showingLiveActivityPermissionAlert = false
                restore()
            } else if !enabled {
                liveActivityStatus = .disabled
            }
        }
    }

    func waitForPendingUpdates() async {
        await pendingOperation?.value
    }

    func startTrainingActivity() {
        guard let run = training?.run, run.isActive, run.isPhoneOwned == true else { return }
        requestActivityIfNeeded(for: trainingContent(for: run), userInitiated: true)
    }

    func performLiveActivityAction(exerciseID: String, sessionID: String? = nil, complete: Bool, context: ModelContext) async throws {
        await waitForPendingUpdates()
        guard let sessionID, sessionID == activeSessionID,
              let exercise = try context.fetch(FetchDescriptor<WorkoutExercise>()).first(where: { $0.activityID == exerciseID }),
              !exercise.isDeleted, !exercise.isDone, isActive(exercise) else { return }
        if complete {
            if currentTrainingResult != nil {
                guard training?.run?.canAdvance == true else { return }
                training?.advance()
                return
            }
            try context.save()
            do {
                let finalState = try finalize(exercise, context: context)
                enqueue { await self.finishExerciseActivity(finalState: finalState) }
            } catch { context.rollback(); restoreSession(); throw error }
        } else {
            exercise.increaseLoadNextTime.toggle()
            do { try context.save() }
            catch { exercise.increaseLoadNextTime.toggle(); throw error }
            synchronize(exercises: [exercise])
        }
        await waitForPendingUpdates()
    }

    private func restoreCurrentActivity() {
        guard liveActivitiesEnabled else { return }
        let activities = Activity<ExerciseActivityAttributes>.activities.filter(isRunning)
        let restored = activities.first { $0.content.state.training?.sessionID == training?.run?.id && $0.content.state.training != nil }
            ?? activities.first { $0.content.state.exerciseID == liveActivityExerciseID }
            ?? activities.first { $0.id == activity?.id } ?? activities.first
        if activity?.id != restored?.id {
            activity = restored
            observeActivity()
        }
        // Recover a single activity even if an earlier process left duplicates behind.
        for extra in activities where extra.id != restored?.id {
            enqueue {
                if self.activity?.id != extra.id { await extra.end(nil, dismissalPolicy: .immediate) }
            }
        }
    }

    private func isRunning(_ activity: Activity<ExerciseActivityAttributes>) -> Bool {
        activity.activityState == .active || activity.activityState == .stale
    }

    private func observeActivity() {
        stateObservation?.cancel()
        guard let observed = activity else { return }
        stateObservation = Task { [weak self] in
            for await state in observed.activityStateUpdates {
                guard !Task.isCancelled, let self, self.activity?.id == observed.id else { return }
                guard state == .ended || state == .dismissed else { continue }
                Self.logger.notice("Activity became \(String(describing: state), privacy: .public)")
                self.activity = nil
                self.liveActivityStatus = .unavailable
                if state == .ended { self.retryActivityInForeground() }
                return
            }
        }
    }

    private func finishExerciseActivity(finalState: ExerciseActivityAttributes.ContentState?) async {
        guard training?.ownsCurrentSession != true || training?.hasActiveSession != true else { return }
        await finish(finalState: finalState)
    }

    private func finish(finalState: ExerciseActivityAttributes.ContentState? = nil, showSummary: Bool = true) async {
        let previous = activity
        activity = nil
        if liveActivityStatus != .disabled { liveActivityStatus = .unavailable }
        stateObservation?.cancel()
        let finalContent = finalState.map { ActivityContent(state: $0, staleDate: nil) }
        let dismissal: ActivityUIDismissalPolicy
        if showSummary, finalState?.training?.phase == .finished { dismissal = .after(now().addingTimeInterval(8)) }
        else if finalState?.status == .done { dismissal = .after(now().addingTimeInterval(2)) }
        else { dismissal = .immediate }
        await previous?.end(finalContent, dismissalPolicy: dismissal)
    }

    private func updateActiveSession() {
        localExerciseID = session?.exercise?.stableID
        localSessionID = session?.id
        localStartedAt = session?.startedAt
    }

    private func restoreSession() {
        guard let context else { return }
        do {
            let sessions = try context.fetch(FetchDescriptor<ExerciseSession>(sortBy: [SortDescriptor(\.startedAt, order: .reverse)]))
            session = sessions.first { $0.exercise != nil && $0.exercise?.isDone == false }
            for extra in sessions where extra.id != session?.id { context.delete(extra) }
            if context.hasChanges { try context.save() }
            updateActiveSession()
        } catch { errorMessage = String(localized: "Couldn't restore the exercise session: \(error.localizedDescription)") }
    }

    private func cancelSession() throws {
        if let session, let context {
            try context.save()
            context.delete(session)
            do { try context.save() }
            catch { context.rollback(); restoreSession(); throw error }
        }
        session = nil
        updateActiveSession()
    }

    private func finalize(_ exercise: WorkoutExercise, context: ModelContext) throws -> ExerciseActivityAttributes.ContentState? {
        guard let session else { return nil }
        let finishedAt = now()
        let duration = finishedAt.timeIntervalSince(session.startedAt)
        let completed = duration > Self.cancellationDuration
        if completed {
            let id = session.id
            let existing = try context.fetch(FetchDescriptor<ExerciseCompletion>(predicate: #Predicate { $0.id == id }))
            if existing.isEmpty {
                context.insert(ExerciseCompletion(id: id, completedAt: finishedAt, exercise: exercise,
                                                  snapshot: ExerciseCompletionSnapshot(exercise: exercise)))
            }
        }
        var state = content(for: exercise)
        state.status = completed ? .done : .empty
        state.startedAt = nil
        state.elapsedSeconds = max(0, duration)
        exercise.isDone = completed
        context.delete(session)
        // The done flag, record and removal of the attempt commit together.
        try context.save()
        self.session = nil
        updateActiveSession()
        return completed ? state : nil
    }

    private func publish(_ exercise: WorkoutExercise) async {
        guard liveActivityExerciseID == exercise.activityID, !exercise.isDeleted else { return }
        await publish(content(for: exercise))
    }

    private func trainingContent(for run: TrainingRun) -> ExerciseActivityAttributes.ContentState {
        let unit = WeightUnit(rawValue: UserDefaults.standard.string(forKey: "weightUnit") ?? "") ?? .metric
        let accent = ThemeColor.resolve(UserDefaults.standard.string(forKey: "appAccentColor"))
        return .init(trainingSession: .init(run: run, weightUnit: unit, accentColorHex: accent.hex(for: .dark)))
    }

    private func activityContent(for state: ExerciseActivityAttributes.ContentState) -> ActivityContent<ExerciseActivityAttributes.ContentState> {
        let deadline = state.training.flatMap { $0.pausedAt == nil ? $0.restDeadline : nil }
        return ActivityContent(state: state, staleDate: deadline)
    }

    private func publish(_ state: ExerciseActivityAttributes.ContentState) async {
        requestActivityIfNeeded(for: state)
        if liveActivityStatus == .active, let activity, isRunning(activity), state != activity.content.state {
            await activity.update(activityContent(for: state))
        }
    }

    private func requestActivityIfNeeded(for exercise: WorkoutExercise, userInitiated: Bool = false) {
        guard liveActivityExerciseID == exercise.activityID, !exercise.isDeleted else { return }
        requestActivityIfNeeded(for: content(for: exercise), userInitiated: userInitiated)
    }

    private func requestActivityIfNeeded(for state: ExerciseActivityAttributes.ContentState, userInitiated: Bool = false) {
        guard liveActivitiesEnabled else { return }
        guard areActivitiesAuthorized() else {
            if liveActivityStatus != .disabled { Self.logger.notice("Live Activities are disabled by iOS") }
            liveActivityStatus = .disabled
            if userInitiated { showingLiveActivityPermissionAlert = true }
            return
        }
        if activity.map(isRunning) != true { restoreCurrentActivity() }
        if let activity, isRunning(activity) {
            liveActivityStatus = .active
            showingLiveActivityPermissionAlert = false
            return
        }
        liveActivityStatus = .unavailable
        guard UIApplication.shared.applicationState != .background else { return }
        do {
            activity = try Activity.request(attributes: ExerciseActivityAttributes(),
                                            content: activityContent(for: state), pushType: nil)
            liveActivityStatus = .active
            showingLiveActivityPermissionAlert = false
            Self.logger.notice("iOS accepted the Live Activity request")
            observeActivity()
        } catch {
            let failure = error as NSError
            Self.logger.error("Live Activity request failed: \(failure.domain, privacy: .public) \(failure.code)")
            switch error as? ActivityAuthorizationError {
            case .denied:
                liveActivityStatus = .disabled
                if userInitiated { showingLiveActivityPermissionAlert = true }
            case .visibility, .persistenceFailure, .targetMaximumExceeded, .globalMaximumExceeded:
                retryActivityInForeground()
            default:
                if userInitiated {
                    errorMessage = state.training == nil
                        ? String(localized: "Exercise is running, but the Live Activity couldn't start: \(error.localizedDescription)")
                        : String(localized: "Training is running, but the Live Activity couldn't start: \(error.localizedDescription)")
                }
            }
        }
    }

    private func retryActivityInForeground() {
        guard activityRecovery == nil, UIApplication.shared.applicationState == .active else { return }
        activityRecovery = Task { [weak self] in
            defer { self?.activityRecovery = nil }
            for delay: Duration in [.milliseconds(250), .seconds(1), .seconds(2)] {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, self.liveActivityStatus == .unavailable,
                      self.hasLiveActivityContent, self.context != nil,
                      UIApplication.shared.applicationState == .active else { return }
                // Read the current exercise again. It may have changed during the delay.
                self.synchronize(exercises: [])
                await self.waitForPendingUpdates()
            }
        }
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        queuedOperationCount += 1
        isUpdating = true
        let previous = pendingOperation
        pendingOperation = Task {
            await previous?.value
            await operation()
            queuedOperationCount -= 1
            isUpdating = queuedOperationCount > 0
        }
    }
}

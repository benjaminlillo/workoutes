import Foundation
import HealthKit
import Observation
import OSLog
import WatchKit

@MainActor
@Observable
final class WatchTrainingController: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    static let shared = WatchTrainingController()
    private let workoutLog = Logger(subsystem: "benjaminlillo.Workoutes.watchkitapp", category: "Training")
    private(set) var archive: TrainingArchive
    private(set) var isBusy = false
    private(set) var isConnected = false
    private(set) var isStartingOnPhone = false
    private var mirroredMetrics = TrainingMetrics()
    var errorMessage: String?
    @ObservationIgnored private let store = TrainingStore()
    @ObservationIgnored private let healthStore = HKHealthStore()
    @ObservationIgnored private let connection = TrainingConnection()
    @ObservationIgnored private var session: HKWorkoutSession?
    @ObservationIgnored private var builder: HKLiveWorkoutBuilder?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var hapticRepeat: Task<Void, Never>?
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    @ObservationIgnored private var lastMetricsPublish = Date.distantPast
    @ObservationIgnored private var collectionEnded = false
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var restorationTask: Task<Void, Never>?
    @ObservationIgnored private var isSavingHealth = false
    @ObservationIgnored private var finishedWorkout: HKWorkout?
    @ObservationIgnored private var phoneStartTimeout: Task<Void, Never>?
    private var phoneMirror = WatchTrainingMirror()
    @ObservationIgnored private var restTimer: Task<Void, Never>?
    @ObservationIgnored private let restAlert = WatchRestAlert()
    @ObservationIgnored private var mirroredWorkout: HKWorkoutSession?
    @ObservationIgnored private var mirroredBuilder: HKLiveWorkoutBuilder?
    @ObservationIgnored private var mirroredCollection: Task<Void, Error>?
    @ObservationIgnored private var isSavingMirroredWorkout = false
    @ObservationIgnored private var isStoppingMirroredWorkout = false
    @ObservationIgnored private var attemptedWorkoutRunID: UUID?
    @ObservationIgnored private var requestedWorkoutAuthorization = false
    @ObservationIgnored private var workoutAuthorization: Task<Void, Never>?
    @ObservationIgnored private var receivedHealthKitLaunch = false

    var run: TrainingRun? { archive.current }
    var displayedRun: TrainingRun? {
        guard run?.isActive != true, var mirrored = phoneMirror.run ?? archive.mirroredPhoneRun else { return run }
        if archive.watchWorkoutRunID == mirrored.id { mirrored.metrics = mirroredMetrics }
        return mirrored
    }

    override init() {
        do { archive = try store.read() }
        catch { archive = TrainingArchive(); errorMessage = String(localized: "Couldn't restore training: \(error.localizedDescription)") }
        super.init()
        connection.onReceive = { [weak self] envelope in
            Task { @MainActor in await self?.receive(envelope) }
        }
        connection.onReachability = { [weak self] reachable in
            self?.isConnected = reachable
            if reachable {
                self?.requestPhoneState()
                self?.publishRestoredState()
            }
        }
        connection.onActivation = { [weak self] in self?.publishRestoredState() }
        connection.onError = { [weak self] message in
            guard let self, self.isStartingOnPhone else { return }
            self.resolvePhoneStart()
            self.errorMessage = message
        }
        connection.activate()
    }

    func restore() async {
        if let restorationTask { await restorationTask.value; return }
        let task = Task { await restoreSession() }
        restorationTask = task
        await task.value
    }

    private func restoreSession() async {
        isBusy = true
        defer {
            isBusy = false
            restored = true
            syncMirroredWorkout()
            refreshPhoneMirror()
        }
        #if targetEnvironment(simulator)
        if archive.current == nil || archive.current?.isSimulatorPreview == true {
            if run?.isActive == true {
                _ = archive.current?.tick(at: .now)
                do { try persist(); startTimer() } catch { errorMessage = error.localizedDescription }
            }
            publish()
            return
        }
        #endif
        do {
            let recovered = try await healthStore.recoverActiveWorkoutSession()
            if let runID = archive.watchWorkoutRunID {
                // This session must never enter the legacy HealthKit saving flow.
                if let recovered, recovered.state != .ended {
                    attemptedWorkoutRunID = runID
                    attachMirroredWorkout(recovered)
                    if recovered.state == .stopped {
                        await saveMirroredWorkout(recovered, runID: runID)
                    } else if mirroredBuilder?.startDate == nil, archive.mirroredPhoneRun?.id == runID {
                        beginMirroredCollection(for: runID)
                    }
                } else {
                    if let workout = try? await savedWorkout(for: runID) {
                        storeWatchHealthResult(workout, runID: runID, effortSaved: false)
                    }
                    clearMirroredWorkout()
                }
                return
            }
            if let recovered, archive.current != nil {
                attach(recovered)
                if run?.isActive == true {
                    if recovered.state == .paused, archive.current?.pausedAt == nil { archive.current?.togglePause(at: .now) }
                    if recovered.state == .running, archive.current?.pausedAt != nil { archive.current?.togglePause(at: .now) }
                    _ = archive.current?.tick(at: .now)
                    try persist()
                    startTimer()
                }
                if recovered.state == .stopped {
                    if archive.current?.isActive == true { archive.current?.finish(effort: nil, at: recovered.endDate ?? .now) }
                    try persist()
                    await saveHealthWorkout()
                } else if archive.current?.isActive == false {
                    recovered.stopActivity(with: archive.current?.endedAt)
                }
                publish()
            } else if let recovered {
                // Don't leave an orphan sensor session running without a local progression.
                recovered.end()
            } else if let run, run.isActive {
                // Never show a restored timer as if the sensors were still recording.
                if let workout = try await savedWorkout(for: run) {
                    archive.current?.finish(effort: nil, at: workout.endDate)
                    record(workout)
                } else {
                    archive.current?.finish(effort: nil, at: .now)
                    archive.current?.healthSaveError = String(localized: "The workout was interrupted and its HealthKit session could not be recovered. Your exercise records are preserved.")
                }
                try persist(); publish(durable: true)
            } else if let run, run.healthWorkoutID == nil {
                await saveHealthWorkout()
            }
            if let run = archive.current, !run.isActive {
                await refreshRecovery(for: run.id)
            }
        } catch {
            if archive.watchWorkoutRunID != nil {
                workoutLog.error("Couldn't recover the mirrored workout: \(error.localizedDescription, privacy: .public)")
                clearMirroredWorkout()
                return
            }
            guard archive.current != nil else { return }
            if archive.current?.isActive == true {
                archive.current?.finish(effort: nil, at: .now)
                archive.current?.healthSaveError = error.localizedDescription
                try? persist(); publish(durable: true)
            }
            errorMessage = String(localized: "Couldn't recover the workout: \(error.localizedDescription)")
        }
    }

    func handleLaunch() {
        receivedHealthKitLaunch = true
        Task {
            await restore()
            if let context = connection.receivedContext() { await receive(context) }
            requestPhoneState()
            syncMirroredWorkout()
        }
    }

    func startFromWatch() {
        guard !isBusy, !isStartingOnPhone, displayedRun?.isActive != true else { return }
        do {
            try connection.send(.init(kind: .command, command: .init(action: .start)), allowsWorkoutChannel: false)
            isStartingOnPhone = true
            phoneStartTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(TrainingCommand.phoneStartTimeout)) } catch { return }
                guard let self else { return }
                self.resolvePhoneStart()
                self.errorMessage = String(localized: "Couldn't reach the iPhone.")
            }
        } catch {
            errorMessage = String(localized: "Couldn't reach the iPhone.")
        }
    }

    private func resolvePhoneStart() {
        phoneStartTimeout?.cancel()
        phoneStartTimeout = nil
        isStartingOnPhone = false
    }

    private func attach(_ session: HKWorkoutSession) {
        self.session = session; session.delegate = self
        connection.workoutChannel.attach(session)
        let builder = session.associatedWorkoutBuilder()
        self.builder = builder; builder.delegate = self
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: session.workoutConfiguration)
    }

    func local(_ action: TrainingCommand.Action, effort: Int? = nil) {
        guard let run = displayedRun else { return }
        let envelope = TrainingEnvelope(kind: .command, command: .init(action: action, runID: run.id,
                                                                       revision: run.revision, effort: effort))
        if run.isPhoneOwned == true {
            do { try connection.send(envelope, allowsWorkoutChannel: false) }
            catch { errorMessage = String(localized: "Couldn't reach the iPhone.") }
        } else {
            Task { await receive(envelope) }
        }
    }

    func refreshConnection() {
        connection.refresh()
        requestPhoneState()
        Task {
            await restore()
            syncMirroredWorkout()
            refreshPhoneMirror()
            await connection.workoutChannel.reconnect()
            publish()
        }
    }

    private func publishRestoredState() {
        Task {
            // Activation can finish before HealthKit recovery. Don't advertise
            // an archived workout as running before recovery has confirmed it.
            await restore()
            publish()
            publishWatchHealthResult()
        }
    }

    private func requestPhoneState() {
        try? connection.send(.init(kind: .requestSnapshot), allowsWorkoutChannel: false)
    }

    private func receivePhoneState(_ envelope: TrainingEnvelope) {
        var next = archive
        guard next.receivePhoneState(envelope) else { return }
        do {
            try store.write(next)
            archive = next
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        if next.mirroredPhoneRun != nil { resolvePhoneStart() }
        syncMirroredWorkout()
        refreshPhoneMirror()
    }

    private func refreshPhoneMirror() {
        let confirmed = run?.isActive == true ? nil : archive.mirroredPhoneRun
        let previousDeadline = phoneMirror.deadline
        let previousID = phoneMirror.run?.id
        let feedback = phoneMirror.update(from: confirmed, at: .now)
        let useBackup = feedback == .restEnded && restAlert.needsBackup(workoutRunning: mirroredWorkout?.state == .running)
        if feedback == .restEnded && !useBackup {
            playFeedback(.notification)
        } else if feedback == .stageChanged {
            playFeedback(.click)
        }

        if confirmed != nil, workoutAuthorization == nil { restAlert.requestPermissionIfActive() }
        let deadline = phoneMirror.deadline
        guard previousID != confirmed?.id || previousDeadline != deadline else { return }
        restTimer?.cancel()
        restTimer = nil
        restAlert.schedule(deadline, keepDueAlert: useBackup)
        guard let deadline else { return }
        restTimer = Task { [weak self] in
            while deadline > .now {
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)), tolerance: .zero) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.checkRestDeadline()
        }
    }

    private func checkRestDeadline() {
        guard let deadline = phoneMirror.deadline, deadline <= .now else { return }
        // An active workout can receive sensor updates with the wrist down even
        // if the timer is delayed. Always alert before contacting the phone.
        refreshPhoneMirror()
        requestPhoneState()
    }

    private func syncMirroredWorkout() {
        #if !targetEnvironment(simulator)
        // HealthKit records on the Watch. Only the phone can change the training stages.
        let mirroredRun = run?.isActive == true ? nil : archive.mirroredPhoneRun
        if let mirroredWorkout {
            guard !isStoppingMirroredWorkout else { return }
            if let mirroredRun, archive.watchWorkoutRunID == mirroredRun.id {
                if mirroredRun.pausedAt != nil, mirroredWorkout.state == .running { mirroredWorkout.pause() }
                if mirroredRun.pausedAt == nil, mirroredWorkout.state == .paused { mirroredWorkout.resume() }
            } else if [.running, .paused].contains(mirroredWorkout.state) {
                let end = archive.phoneWorkoutEnd.flatMap { $0.runID == archive.watchWorkoutRunID ? $0.date : nil }
                let lastKnownDate = mirroredRun?.startedAt ?? archive.receivedPhoneStateDate ?? .now
                let start = mirroredWorkout.startDate ?? .distantPast
                isStoppingMirroredWorkout = true
                mirroredWorkout.stopActivity(with: max(start, min(end ?? lastKnownDate, .now)))
            }
            return
        }
        guard let mirroredRun, attemptedWorkoutRunID != mirroredRun.id,
              archive.watchHealthResult?.runID != mirroredRun.id,
              HKHealthStore.isHealthDataAvailable(), workoutAuthorization == nil else { return }
        if !requestedWorkoutAuthorization,
           receivedHealthKitLaunch || WKApplication.shared().applicationState == .active {
            requestedWorkoutAuthorization = true
            workoutAuthorization = Task {
                defer {
                    workoutAuthorization = nil
                    syncMirroredWorkout()
                    refreshPhoneMirror()
                }
                do { try await TrainingHealthAuthorization.request(using: healthStore) }
                catch { workoutLog.error("Couldn't request workout authorization: \(error.localizedDescription, privacy: .public)") }
            }
            return
        }
        guard healthStore.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized else { return }

        attemptedWorkoutRunID = mirroredRun.id
        do {
            let configuration = HKWorkoutConfiguration()
            configuration.activityType = .traditionalStrengthTraining
            configuration.locationType = .indoor
            let workout = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
            var next = archive
            next.watchWorkoutRunID = mirroredRun.id
            try store.write(next)
            archive = next
            attachMirroredWorkout(workout)
            beginMirroredCollection(for: mirroredRun.id)
        } catch {
            workoutLog.error("Couldn't start the mirrored workout: \(error.localizedDescription, privacy: .public)")
        }
        #endif
    }

    private func attachMirroredWorkout(_ workout: HKWorkoutSession) {
        mirroredWorkout = workout
        workout.delegate = self
        let builder = workout.associatedWorkoutBuilder()
        mirroredBuilder = builder
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: workout.workoutConfiguration)
        builder.delegate = self
        mirroredMetrics = metrics(from: builder.statistics(for:))
    }

    private func beginMirroredCollection(for runID: UUID) {
        guard let workout = mirroredWorkout, let builder = mirroredBuilder else { return }
        let start = Date.now
        if [.notStarted, .prepared].contains(workout.state) { workout.startActivity(with: start) }
        let collection = Task {
            try await builder.addMetadata([HKMetadataKeySyncIdentifier: runID.uuidString, HKMetadataKeySyncVersion: 1,
                                           HKMetadataKeyWorkoutBrandName: "Workoutes"])
            try await builder.beginCollection(at: start)
        }
        mirroredCollection = collection
        Task {
            do { try await collection.value }
            catch {
                workoutLog.error("Couldn't collect Watch workout data: \(error.localizedDescription, privacy: .public)")
                if mirroredWorkout === workout, !isStoppingMirroredWorkout { workout.end() }
            }
        }
    }

    private func saveMirroredWorkout(_ session: HKWorkoutSession, runID: UUID) async {
        guard !isSavingMirroredWorkout, let builder = mirroredBuilder else { return }
        isSavingMirroredWorkout = true
        defer { isSavingMirroredWorkout = false; session.end() }
        do {
            let workout: HKWorkout
            if let saved = try? await savedWorkout(for: runID) {
                workout = saved
            } else {
                try await mirroredCollection?.value
                guard let startedAt = builder.startDate, let end = session.endDate, end > startedAt else { return }
                if builder.endDate == nil { try await builder.endCollection(at: end) }
                guard let saved = try await builder.finishWorkout() else { return }
                workout = saved
            }
            var effortSaved = false
            if let end = archive.phoneWorkoutEnd, end.runID == runID, let effort = end.effort {
                do { try await saveEffort(effort, for: runID, workout: workout); effortSaved = true }
                catch { workoutLog.error("Couldn't save Watch workout effort: \(error.localizedDescription, privacy: .public)") }
            }
            storeWatchHealthResult(workout, runID: runID, effortSaved: effortSaved)
        } catch {
            workoutLog.error("Couldn't save the Watch workout: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func storeWatchHealthResult(_ workout: HKWorkout, runID: UUID, effortSaved: Bool) {
        guard archive.watchHealthResult?.runID != runID else { return }
        var recorded = metrics(from: workout.statistics(for:))
        recorded.zones = workout.zoneGroup(for: HKQuantityType(.heartRate))?.zoneDurations.map {
            .init(id: $0.zone.index, seconds: $0.duration)
        } ?? []
        archive.watchHealthResult = .init(runID: runID, workoutID: workout.uuid, metrics: recorded, effortSaved: effortSaved)
        do { try store.write(archive) }
        catch { workoutLog.error("Couldn't store the Watch workout result: \(error.localizedDescription, privacy: .public)") }
        publishWatchHealthResult()
    }

    private func publishWatchHealthResult() {
        guard let result = archive.watchHealthResult else { return }
        try? connection.publish(.init(kind: .watchHealth, watchHealthResult: result), durable: true, replacesContext: false)
    }

    private func clearMirroredWorkout() {
        mirroredWorkout = nil
        mirroredBuilder = nil
        mirroredCollection = nil
        mirroredMetrics = TrainingMetrics()
        isStoppingMirroredWorkout = false
        archive.watchWorkoutRunID = nil
        do { try store.write(archive) }
        catch { workoutLog.error("Couldn't clear the mirrored workout: \(error.localizedDescription, privacy: .public)") }
    }

    private func receive(_ envelope: TrainingEnvelope) async {
        guard restored else { await restore(); await receive(envelope); return }
        if envelope.kind == .phoneState {
            receivePhoneState(envelope)
            return
        }
        if envelope.kind == .failure {
            resolvePhoneStart()
            errorMessage = envelope.error
            return
        }
        if envelope.kind == .requestSnapshot {
            publish()
            for historical in archive.history {
                // Keep bulk history off HealthKit's live-workout channel (100 KB / 10 seconds).
                try? connection.send(.init(kind: .snapshot, run: historical), allowsWorkoutChannel: false)
            }
            return
        }
        if envelope.kind == .plan {
            let previous = archive
            guard archive.receivePlan(envelope) else { return }
            do { try persist() } catch { archive = previous; fail(error.localizedDescription) }
            return
        }
        guard envelope.kind == .command, let command = envelope.command else { return }
        if archive.handledCommands.contains(command.id) { publish(); return }
        if command.action == .start { return }
        if command.action == .updateExercise {
            applyExerciseEdit(command)
            return
        }
        guard !isBusy else { fail(String(localized: "Please wait while the workout is being saved.")); return }
        guard var run = archive.current, command.runID == run.id,
              command.revision == run.revision, abs(command.createdAt.timeIntervalSinceNow) < 30 else {
            fail(TrainingFailure.staleCommand.localizedDescription); publish(); return
        }
        let previous = archive
        var committedAutomaticTransition = false
        do {
            let date = Date.now
            // First bring an expired timer up to date so an old button cannot finish the next series.
            if run.tick(at: date) {
                archive.current = run; try persist(); publish(durable: true)
                committedAutomaticTransition = true
                playFeedback(.notification)
                throw TrainingFailure.staleCommand
            }
            switch command.action {
            case .selectExercise:
                guard let exercise = command.exercise else { throw TrainingFailure.invalidExercise }
                try run.select(exercise, at: date)
            case .clearQueuedExercise: try run.clearQueuedExercise(at: date)
            case .advance: try run.advance(at: date)
            case .advanceAndBump: try run.advance(at: date, markForLoadIncrease: true)
            case .previousBlock: try run.returnToPreviousBlock(at: date)
            case .pause: run.togglePause(at: date)
            case .undo: try run.undoTransition(at: date)
            case .finish: run.finish(effort: command.effort, at: date)
            case .retrySave:
                await saveHealthWorkout(); return
            case .keepLocalRecord:
                guard !run.isActive, run.healthSaveError != nil else { throw TrainingFailure.wrongPhase }
                run.healthSaveSkipped = true; run.revision += 1
            case .start, .updateExercise: return
            }
            archive.current = run
            archive.handledCommands.append(command.id)
            try persist()
            if command.action == .keepLocalRecord {
                if run.healthWorkoutID == nil { builder?.discardWorkout() }
                session?.end(); session = nil; builder = nil
            }
            // Commit the progression before changing HealthKit or notifying the phone.
            if command.action == .pause { run.pausedAt == nil ? session?.resume() : session?.pause() }
            if command.action == .finish {
                timer?.cancel()
                if let session {
                    isBusy = true
                    session.stopActivity(with: date)
                } else { await saveHealthWorkout() }
            }
            playFeedback(.click)
            publish(durable: true)
        } catch {
            // Preserve automatic timer transitions even when rejecting an outdated command.
            if !committedAutomaticTransition { archive = previous }
            fail(error.localizedDescription)
        }
    }

    private func applyExerciseEdit(_ command: TrainingCommand) {
        guard !isBusy, var run = archive.current, command.runID == run.id,
              let exercise = command.exercise, let blocks = command.exerciseBlockIDs else { return }
        let previous = archive
        do {
            // A queued block may have started since the edit was sent. The block ID
            // still identifies it even when the workout revision has moved on.
            let advanced = run.tick(at: .now)
            let edited = try run.updateExercise(exercise, blocks: blocks, editedAt: command.createdAt)
            guard advanced || edited else { return }
            archive.current = run
            archive.handledCommands.append(command.id)
            try persist()
            if advanced { playFeedback(.notification) }
            publish(durable: true)
        } catch {
            archive = previous
            fail(error.localizedDescription)
        }
    }

    private func startTimer() {
        timer?.cancel()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, var run = self.archive.current, run.isActive else { return }
                // A phone relaunch or radio interruption can invalidate the mirrored session.
                // Retry in the background without pausing HealthKit or depending on an open Watch UI.
                if !self.connection.workoutChannel.isReachable {
                    Task { await self.connection.workoutChannel.reconnect() }
                }
                if run.tick(at: .now) {
                    let previous = self.archive
                    self.archive.current = run
                    do {
                        try self.persist()
                        self.playFeedback(.notification)
                        self.publish(durable: true)
                    } catch { self.archive = previous; self.fail(error.localizedDescription) }
                }
            }
        }
    }

    private func playFeedback(_ type: WKHapticType) {
        hapticRepeat?.cancel()
        WKInterfaceDevice.current().play(type)
        // WatchKit exposes fixed patterns, not intensity. Repeat the same kind of
        // feedback after it finishes; playing it immediately would interrupt it.
        hapticRepeat = Task {
            do {
                try await Task.sleep(for: type == .click ? .milliseconds(450) : .milliseconds(1600))
            } catch { return }
            guard !Task.isCancelled else { return }
            WKInterfaceDevice.current().play(type)
        }
    }

    private func persist() throws {
        archive.handledCommands = Array(archive.handledCommands.suffix(200))
        if let run = archive.current, !run.isActive {
            archive.history.removeAll { $0.id == run.id }; archive.history.append(run)
        }
        try store.write(archive)
    }

    private func publish(durable: Bool = false) {
        try? connection.publish(.init(kind: .snapshot, run: archive.current), durable: durable)
    }
    private func fail(_ message: String) {
        errorMessage = message
        try? connection.send(.init(kind: .failure, error: message))
    }

    private func saveHealthWorkout() async {
        guard !isSavingHealth else { return }
        guard let run = archive.current, !run.isActive else { isBusy = false; return }
        if run.isSimulatorPreview == true { isBusy = false; publish(durable: true); return }
        isSavingHealth = true
        isBusy = true
        defer { isBusy = false; isSavingHealth = false; publish(durable: true) }
        do {
            var workout = finishedWorkout
            if workout == nil { workout = try await savedWorkout(for: run) }
            if workout == nil, run.healthWorkoutID == nil, let builder {
                if !collectionEnded {
                    try await builder.endCollection(at: run.endedAt ?? .now)
                    collectionEnded = true
                }
                workout = try await builder.finishWorkout()
                finishedWorkout = workout
            }
            guard let workout else {
                throw NSError(domain: "Training", code: 2, userInfo: [NSLocalizedDescriptionKey: String(localized: "No saved Health workout or recoverable builder was found. Exercise records are preserved.")])
            }
            record(workout)
            archive.current?.healthSaveError = nil
            archive.current?.revision += 1
            try persist() // Store the workout identity before attempting effort; retries cannot duplicate it.
            session?.end(); session = nil; builder = nil
            if let effort = run.effort, archive.current?.effortSaved != true {
                try await saveEffort(effort, for: run.id, workout: workout)
                archive.current?.effortSaved = true
            }
            archive.current?.healthSaveError = nil; archive.current?.revision += 1
            archive.current?.healthSaveSkipped = false
            try persist()
            recoveryTask?.cancel()
            let runID = run.id
            recoveryTask = Task { [weak self] in
                for _ in 0..<8 {
                    try? await Task.sleep(for: .seconds(30))
                    guard !Task.isCancelled else { return }
                    await self?.refreshRecovery(for: runID)
                }
            }
        } catch {
            archive.current?.healthSaveError = error.localizedDescription
            archive.current?.revision += 1
            try? persist()
            errorMessage = String(localized: "Health save needs attention: \(error.localizedDescription)")
        }
    }

    private func savedWorkout(for run: TrainingRun) async throws -> HKWorkout? {
        try await savedWorkout(for: run.id)
    }
    private func savedWorkout(for runID: UUID) async throws -> HKWorkout? {
        let predicate = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: [runID.uuidString])
        return try await samples(type: HKObjectType.workoutType(), predicate: predicate).first as? HKWorkout
    }

    private func saveEffort(_ effort: Int, for runID: UUID, workout: HKWorkout) async throws {
        let type = HKQuantityType(.workoutEffortScore)
        guard healthStore.authorizationStatus(for: type) == .sharingAuthorized else {
            throw NSError(domain: "Training", code: 3, userInfo: [NSLocalizedDescriptionKey: String(localized: "Workout saved. Allow effort ratings in Health to save your training effort.")])
        }
        let identifier = "\(runID.uuidString):effort"
        let predicate = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: [identifier])
        let existing = try await samples(type: type, predicate: predicate)
        let sample = existing.first ?? HKQuantitySample(type: type, quantity: HKQuantity(unit: .appleEffortScore(), doubleValue: Double(effort)),
                                                       start: workout.startDate, end: workout.endDate,
                                                       metadata: [HKMetadataKeySyncIdentifier: identifier, HKMetadataKeySyncVersion: 1])
        if existing.isEmpty { try await healthStore.save(sample) }
        try await healthStore.relateWorkoutEffortSample(sample, with: workout, activity: nil)
    }

    private func samples(type: HKSampleType, predicate: NSPredicate) async throws -> [HKSample] {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit,
                                      sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]) { _, results, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: results ?? []) }
            }
            healthStore.execute(query)
        }
    }
    private func record(_ workout: HKWorkout) {
        archive.current?.healthWorkoutID = workout.uuid
        let unit = HKUnit.count().unitDivided(by: .minute())
        let statistics = workout.statistics(for: HKQuantityType(.heartRate))
        archive.current?.metrics.averageHeartRate = statistics?.averageQuantity()?.doubleValue(for: unit)
        archive.current?.metrics.maximumHeartRate = statistics?.maximumQuantity()?.doubleValue(for: unit)
        archive.current?.metrics.activeCalories = workout.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
        archive.current?.metrics.basalCalories = workout.statistics(for: HKQuantityType(.basalEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
        updateZones(workout.zoneGroup(for: HKQuantityType(.heartRate)))
    }
    private func refreshRecovery(for id: UUID) async {
        guard let run = archive.current?.id == id ? archive.current : archive.history.first(where: { $0.id == id }),
              run.isSimulatorPreview != true,
              let endedAt = run.endedAt else { return }
        do {
            let predicate = HKQuery.predicateForSamples(withStart: run.startedAt, end: endedAt.addingTimeInterval(300), options: [])
            let found = try await samples(type: HKQuantityType(.heartRateRecoveryOneMinute), predicate: predicate)
                .compactMap { $0 as? HKQuantitySample }.first { sample in
                    guard sample.endDate >= endedAt, sample.endDate <= endedAt.addingTimeInterval(300),
                          let activity = sample.metadata?[HKMetadataKeyHeartRateRecoveryActivityType] as? NSNumber,
                          activity.uintValue == HKWorkoutActivityType.traditionalStrengthTraining.rawValue,
                          let duration = sample.metadata?[HKMetadataKeyHeartRateRecoveryActivityDuration] as? HKQuantity else { return false }
                    return abs(duration.doubleValue(for: .second()) - run.elapsed(at: endedAt)) < 5
                }
            guard let found else { return }
            let recovery = found.quantity.doubleValue(for: .count())
            guard recovery != run.metrics.recoveryOneMinute else { return }
            if archive.current?.id == id {
                archive.current?.metrics.recoveryOneMinute = recovery; archive.current?.revision += 1
            } else if let index = archive.history.firstIndex(where: { $0.id == id }) {
                archive.history[index].metrics.recoveryOneMinute = recovery; archive.history[index].revision += 1
            }
            try persist()
            if let updated = archive.current?.id == id ? archive.current : archive.history.first(where: { $0.id == id }) {
                try? connection.publish(.init(kind: .snapshot, run: updated), durable: true, replacesContext: archive.current?.id == id)
            }
        } catch { /* Data may be unavailable while the device is locked; retry on the next foreground launch. */ }
    }

    private func updateMetrics() {
        guard let builder, archive.current != nil else { return }
        let sampled = metrics(from: builder.statistics(for:))
        archive.current?.metrics.heartRate = sampled.heartRate
        archive.current?.metrics.averageHeartRate = sampled.averageHeartRate
        archive.current?.metrics.maximumHeartRate = sampled.maximumHeartRate
        archive.current?.metrics.activeCalories = sampled.activeCalories
        archive.current?.metrics.basalCalories = sampled.basalCalories
        updateZones(builder.zoneGroup(for: HKQuantityType(.heartRate)))
        if Date.now.timeIntervalSince(lastMetricsPublish) >= 5 {
            lastMetricsPublish = .now
            do { try persist(); publish() } catch { errorMessage = error.localizedDescription }
        }
    }
    private func metrics(from statistics: (HKQuantityType) -> HKStatistics?) -> TrainingMetrics {
        let unit = HKUnit.count().unitDivided(by: .minute())
        let heartRate = statistics(HKQuantityType(.heartRate))
        return TrainingMetrics(
            heartRate: heartRate?.mostRecentQuantity()?.doubleValue(for: unit),
            averageHeartRate: heartRate?.averageQuantity()?.doubleValue(for: unit),
            maximumHeartRate: heartRate?.maximumQuantity()?.doubleValue(for: unit),
            activeCalories: statistics(HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie()),
            basalCalories: statistics(HKQuantityType(.basalEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
        )
    }
    private func updateZones(_ group: HKWorkoutZoneGroup?) {
        guard let group else { return }
        archive.current?.metrics.zones = group.zoneDurations.map { .init(id: $0.zone.index, seconds: $0.duration) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                   from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.mirroredWorkout === workoutSession {
                switch toState {
                case .ended:
                    self.clearMirroredWorkout()
                    self.syncMirroredWorkout()
                case .stopped:
                    if let runID = self.archive.watchWorkoutRunID { await self.saveMirroredWorkout(workoutSession, runID: runID) }
                    else { workoutSession.end() }
                case .running, .paused: self.syncMirroredWorkout()
                default: break
                }
                return
            }
            if toState == .ended { self.connection.workoutChannel.disconnected(workoutSession) }
            guard self.session === workoutSession else { return }
            if toState == .stopped { await self.saveHealthWorkout() }
            if toState == .paused, self.archive.current?.isActive == true, self.archive.current?.pausedAt == nil {
                self.archive.current?.togglePause(at: date); try? self.persist(); self.publish(durable: true)
            }
            if toState == .running, self.archive.current?.pausedAt != nil {
                self.archive.current?.togglePause(at: date); try? self.persist(); self.publish(durable: true)
            }
        }
    }
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            if let self, self.mirroredWorkout === workoutSession {
                self.workoutLog.error("Mirrored workout ended with an error: \(error.localizedDescription, privacy: .public)")
                workoutSession.end()
                return
            }
            self?.connection.workoutChannel.disconnected(workoutSession)
            guard let self, self.session === workoutSession else { return }
            self.timer?.cancel()
            self.archive.current?.finish(effort: nil, at: .now)
            self.archive.current?.healthSaveError = error.localizedDescription
            try? self.persist(); self.publish(durable: true)
            self.isBusy = false; self.fail(error.localizedDescription)
        }
    }
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        Task { @MainActor [weak self] in self?.connection.workoutChannel.receive(data, from: workoutSession) }
    }
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: Error?) {
        Task { @MainActor [weak self] in self?.connection.workoutChannel.disconnected(workoutSession) }
    }
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.mirroredBuilder === workoutBuilder {
                self.checkRestDeadline()
                var sampled = self.metrics(from: workoutBuilder.statistics(for:))
                sampled.currentZone = self.mirroredMetrics.currentZone
                sampled.zones = self.mirroredMetrics.zones
                self.mirroredMetrics = sampled
            } else if self.builder === workoutBuilder {
                self.updateMetrics()
            }
        }
    }
    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didUpdateWorkoutZone zoneUpdate: HKLiveWorkoutZoneUpdate) {
        Task { @MainActor [weak self] in
            guard let self, let group = zoneUpdate.zoneGroup, group.configuration.quantityType == HKQuantityType(.heartRate) else { return }
            if self.mirroredBuilder === workoutBuilder {
                self.mirroredMetrics.currentZone = zoneUpdate.currentZoneDuration?.zone.index
                self.mirroredMetrics.zones = group.zoneDurations.map { .init(id: $0.zone.index, seconds: $0.duration) }
            } else if self.builder === workoutBuilder {
                self.archive.current?.metrics.currentZone = zoneUpdate.currentZoneDuration?.zone.index
                self.updateZones(group)
            }
        }
    }
}

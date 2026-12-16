import Foundation

/// Only the presentation advances locally. The archive keeps the last confirmed
/// phone revision so that a delayed pause or a queue edit can still be accepted.
struct WatchTrainingMirror {
    enum Feedback: Equatable { case stageChanged, restEnded }

    private(set) var run: TrainingRun?

    var deadline: Date? {
        guard let run, run.isActive, run.pausedAt == nil else { return nil }
        return run.restDeadline
    }

    @discardableResult
    mutating func update(from confirmed: TrainingRun?, at date: Date) -> Feedback? {
        let previous = run
        let previousDeadline = deadline
        run = confirmed
        run?.tick(at: date)

        // Compare with what the wearer already saw, including local transitions.
        // The phone confirming the same transition must not vibrate a second time.
        guard let previous, let run, run.enteredNewStage(since: previous) else { return nil }
        if let previousDeadline, let start = run.progress.phaseActualStartedAt, start >= previousDeadline {
            return .restEnded
        }
        return .stageChanged
    }
}

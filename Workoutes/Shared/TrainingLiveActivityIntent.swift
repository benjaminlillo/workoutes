import AppIntents
import Foundation

struct TrainingLiveActivityIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Control Training"
    static var isDiscoverable: Bool = false

    @Parameter(title: "Session ID") var sessionID: String
    @Parameter(title: "Revision") var revision: Int
    @Parameter(title: "Action") var action: String

    init() {}

    init(state: TrainingActivityState, action: TrainingActivityState.Action) {
        sessionID = state.sessionID.uuidString
        revision = state.revision
        self.action = action.rawValue
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        if let id = UUID(uuidString: sessionID), let action = TrainingActivityState.Action(rawValue: action) {
            let runtime = ExerciseActivityRuntime.shared
            runtime.training.performCardAction(action, sessionID: id, revision: revision)
            await runtime.controller.waitForPendingUpdates()
        }
        #endif
        return .result()
    }
}

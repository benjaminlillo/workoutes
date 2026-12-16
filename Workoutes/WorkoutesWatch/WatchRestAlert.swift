import Foundation
import OSLog
import UserNotifications
import WatchKit

/// The workout normally plays its own haptic at the deadline. Leave watchOS
/// a short grace period to deliver a backup if the process is suspended.
@MainActor
final class WatchRestAlert: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private let logger = Logger(subsystem: "benjaminlillo.Workoutes.watchkitapp", category: "RestAlert")
    private nonisolated static let identifier = "workoutes.rest-ended"
    private var requestedPermission = false
    private var deadline: Date?
    private var backupDate: Date?

    override init() {
        super.init()
        center.delegate = self
    }

    // If the main actor stalls even in the foreground, watchOS would otherwise
    // silence the backup notification when it comes due.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.identifier == Self.identifier ? [.sound] : []
    }

    func requestPermissionIfActive() {
        guard !requestedPermission, WKApplication.shared().applicationState == .active else { return }
        requestedPermission = true
        Task {
            do {
                let settings = await center.notificationSettings()
                guard settings.authorizationStatus == .notDetermined else { return }
                if try await center.requestAuthorization(options: [.alert, .sound]), let deadline {
                    schedule(deadline)
                }
            } catch {
                logger.error("Couldn't request rest alerts: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func schedule(_ date: Date?, keepDueAlert: Bool = false) {
        deadline = date
        backupDate = nil
        // A background app without a running workout cannot play a WatchKit
        // haptic. Let the already scheduled system alert finish in that case.
        if keepDueAlert && date == nil { return }
        center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
        guard let date else { return }
        Task {
            let settings = await center.notificationSettings()
            guard deadline == date, date > .now, settings.authorizationStatus == .authorized,
                  settings.soundSetting == .enabled else { return }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Rest Complete")
            content.sound = .default
            let delivery = date.addingTimeInterval(2)
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delivery.timeIntervalSinceNow, repeats: false)
            let request = UNNotificationRequest(identifier: Self.identifier, content: content, trigger: trigger)
            backupDate = delivery
            center.add(request) { [weak self] error in
                guard let error else { return }
                Task { @MainActor in
                    guard let self, self.backupDate == delivery else { return }
                    self.backupDate = nil
                    self.logger.error("Couldn't schedule rest alert: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    func needsBackup(workoutRunning: Bool) -> Bool {
        guard let backupDate else { return false }
        return Date.now >= backupDate || (!workoutRunning && WKApplication.shared().applicationState != .active)
    }
}

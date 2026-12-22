import UserNotifications

// Only explicit test notifications use this adapter; calendar alarms stay in AlarmKit.
final class DeviceTestNotification: NSObject, UNUserNotificationCenterDelegate {
    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    static func request() -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "Calendar Alarm test"
        content.body = "Silent test notification. Alarm sound requires iOS 26 or later."
        content.sound = nil
        return UNNotificationRequest(identifier: "calendar-alarm-silent-test", content: content,
                                     trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false))
    }

    @MainActor
    func access() async -> NotificationAccess {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: return .notRequested
        case .authorized, .provisional, .ephemeral:
            return settings.alertSetting == .enabled ? .allowed : .denied
        case .denied: return .denied
        @unknown default: return .unavailable
        }
    }

    @MainActor
    func requestAccess() async throws -> NotificationAccess {
        _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
        return await access()
    }

    @MainActor
    func cancel() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.request().identifier])
    }

    @MainActor
    func schedule() async throws {
        let center = UNUserNotificationCenter.current()
        guard try await requestAccess() == .allowed else {
            throw AppIssue.notificationPermissionDenied
        }
        center.delegate = self
        try await center.add(Self.request())
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}

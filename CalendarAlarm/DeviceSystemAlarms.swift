import AlarmKit
import AppIntents
import SwiftUI

@available(iOS 26.0, *)
private struct CalendarAlarmMetadata: AlarmMetadata { }

@available(iOS 26.0, *)
@MainActor
final class DeviceSystemAlarms: SystemAlarmScheduling {
    var access: SystemAlarmAccess {
        switch AlarmManager.shared.authorizationState {
        case .authorized: return .allowed
        case .notDetermined: return .notRequested
        case .denied: return .denied
        @unknown default: return .unavailable
        }
    }

    func requestAccess() async throws -> SystemAlarmAccess {
        _ = try await AlarmManager.shared.requestAuthorization()
        return access
    }

    func snapshots() throws -> [SystemAlarmSnapshot] {
        try AlarmManager.shared.alarms.map { SystemAlarmSnapshot(id: $0.id, alerting: $0.state == .alerting) }
    }

    func schedule(id: UUID, atMillis: Int64, title: String) async throws {
        let snooze = AlarmButton(text: "Snooze 1 min", textColor: .white, systemImageName: "zzz")
        let alert: AlarmPresentation.Alert
        if #available(iOS 26.1, *) {
            alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: title), secondaryButton: snooze, secondaryButtonBehavior: .custom)
        } else {
            let stop = AlarmButton(text: "Dismiss", textColor: .white, systemImageName: "stop.circle")
            alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: title), stopButton: stop,
                                            secondaryButton: snooze, secondaryButtonBehavior: .custom)
        }
        let attributes = AlarmAttributes(presentation: AlarmPresentation(alert: alert),
                                         metadata: CalendarAlarmMetadata(), tintColor: Color(red: 0.35, green: 0.39, blue: 0.21))
        // Fixed-date alarms avoid countdown Live Activities and their widget requirement.
        let configuration = AlarmManager.AlarmConfiguration.alarm(
            schedule: .fixed(dateFromMillis(atMillis)), attributes: attributes,
            stopIntent: DismissCalendarAlarmIntent(id: id), secondaryIntent: SnoozeCalendarAlarmIntent(id: id),
            sound: .default
        )
        _ = try await AlarmManager.shared.schedule(id: id, configuration: configuration)
    }

    func observe(_ update: @escaping @MainActor @Sendable () async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in AlarmManager.shared.alarmUpdates {
                    guard !Task.isCancelled else { return }
                    await update()
                }
            }
            group.addTask {
                for await _ in AlarmManager.shared.authorizationUpdates {
                    guard !Task.isCancelled else { return }
                    await update()
                }
            }
        }
    }

    func cancel(id: UUID) throws { try AlarmManager.shared.cancel(id: id) }
    func stop(id: UUID) throws { try AlarmManager.shared.stop(id: id) }
}

@available(iOS 26.0, *)
struct DismissCalendarAlarmIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Dismiss calendar alarm"
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    static var isDiscoverable: Bool { false }
    @Parameter(title: "Alarm identifier") var alarmID: String
    @Dependency private var model: AlarmAppModel

    init() { }
    init(id: UUID) { alarmID = id.uuidString }

    func perform() async throws -> some IntentResult {
        guard let id = UUID(uuidString: alarmID) else { throw AppIssue.systemAlarmUnavailable }
        try await model.systemAlarmAction(id: id, snooze: false)
        return .result()
    }
}

@available(iOS 26.0, *)
struct SnoozeCalendarAlarmIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Snooze calendar alarm"
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    static var isDiscoverable: Bool { false }
    @Parameter(title: "Alarm identifier") var alarmID: String
    @Dependency private var model: AlarmAppModel

    init() { }
    init(id: UUID) { alarmID = id.uuidString }

    func perform() async throws -> some IntentResult {
        guard let id = UUID(uuidString: alarmID) else { throw AppIssue.systemAlarmUnavailable }
        try await model.systemAlarmAction(id: id, snooze: true)
        return .result()
    }
}

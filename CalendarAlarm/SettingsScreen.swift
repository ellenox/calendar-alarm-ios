import SwiftUI

@MainActor
struct SettingsScreen: View {
    @ObservedObject var model: AlarmAppModel
    let times: () -> Void
    let appearance: () -> Void
    let privacy: () -> Void
    let capability: () -> Void
    let calendarAccess: () -> Void
    let notifications: () -> Void

    var body: some View {
        PageTitle(title: "Settings")
        SettingsGroup(title: "Alarms") {
            SettingsOptionRow(title: "Alarm times", symbol: "alarm", action: times)
            Divider().overlay(AppTheme.line)
            SettingsOptionRow(title: "Snooze", value: "1 minute")
            Divider().overlay(AppTheme.line)
            SettingsOptionRow(title: "Sound", value: model.systemAlarmAccess == .allowed ? "System alarm sound" : "Off · alarm permission required")
            Divider().overlay(AppTheme.line)
            SettingsOptionRow(
                title: "Test alarm",
                symbol: "play", showChevron: false
            ) { model.testAlarm() }
                .disabled(model.testPending || (model.systemAlarmAccess != .allowed && model.systemAlarmAccess != .unsupported))
        }
        SettingsGroup(title: "Display") {
            SettingsOptionRow(title: "Appearance", value: model.settings.appearance.label, symbol: "circle.lefthalf.filled", action: appearance)
        }
        SettingsGroup(title: "Device access") {
            SettingsOptionRow(title: "Calendar access", value: model.access == .allowed ? "Allowed" : "Needed", symbol: "calendar") {
                if model.access == .allowed { calendarAccess() }
                else { DeviceSystemSettings.open() }
            }
            Divider().overlay(AppTheme.line)
            SettingsOptionRow(title: "Alarm availability", value: model.systemAlarmAccess == .allowed ? "Allowed" : "Needed", symbol: "alarm") {
                if model.systemAlarmAccess == .allowed { capability() }
                else { DeviceSystemSettings.open() }
            }
            if model.notificationPermissionSupported {
                Divider().overlay(AppTheme.line)
                SettingsOptionRow(title: "Notifications", value: model.notificationAccess == .allowed ? "Allowed" : "Needed", symbol: "bell") {
                    if model.notificationAccess == .allowed { notifications() }
                    else { DeviceSystemSettings.open() }
                }
            }
        }
        SettingsGroup(title: "About") {
            SettingsOptionRow(title: "Privacy", symbol: "checkmark.shield", action: privacy)
            if model.issue == .storageUnavailable {
                Divider().overlay(AppTheme.line)
                SettingsOptionRow(title: "Retry loading settings") { model.reloadSettings() }
            }
        }
        Text("Calendar Alarm")
            .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
            .frame(maxWidth: .infinity).multilineTextAlignment(.center)
    }
}

@MainActor
struct AppearanceSheet: View {
    @ObservedObject var model: AlarmAppModel
    var body: some View {
        AppSheet(title: "Appearance") {
            RaisedPanel {
                ForEach(AppAppearance.allCases, id: \.self) { option in
                    ChoiceRow(title: option == .system ? "Use device setting" : option.label, selected: model.settings.appearance == option) {
                        model.change { $0.appearance = option }
                    }
                }
            }
        }
    }
}

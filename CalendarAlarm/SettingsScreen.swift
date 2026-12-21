import SwiftUI

@MainActor
struct SettingsScreen: View {
    @ObservedObject var model: AlarmAppModel
    let times: () -> Void
    let sound: () -> Void
    let appearance: () -> Void
    let privacy: () -> Void
    let capability: () -> Void
    let calendarAccess: () -> Void
    let notifications: () -> Void

    private var alarmAccessLabel: String {
        switch model.systemAlarmAccess {
        case .allowed: "Allowed"
        case .unsupported: "Requires iOS 26"
        case .unavailable: "Unavailable"
        case .notRequested, .denied: "Needed"
        }
    }

    var body: some View {
        PageTitle(title: "Settings")
        SettingsGroup(title: "Alarms") {
            SettingsOptionRow(title: "Alarm times", symbol: "alarm", action: times)
            Divider().overlay(AppTheme.line)
            SettingsOptionRow(title: "Snooze", value: "1 minute")
            Divider().overlay(AppTheme.line)
            SettingsOptionRow(title: "Sound", value: model.settings.sound.label, action: sound)
            Divider().overlay(AppTheme.line)
            SettingsOptionRow(
                title: "Test alarm",
                symbol: "play", showChevron: false
            ) { model.testAlarm() }
                .disabled(model.settings.masterPaused || model.testPending || (model.systemAlarmAccess != .allowed && model.systemAlarmAccess != .unsupported))
        }
        SettingsGroup(title: "Display") {
            SettingsOptionRow(title: "Appearance", value: model.settings.appearance.label, symbol: "circle.lefthalf.filled", action: appearance)
        }
        SettingsGroup(title: "Device access") {
            SettingsOptionRow(title: "Calendar access", value: model.access == .allowed ? "Allowed" : "Needed", symbol: "calendar", action: calendarAccess)
            Divider().overlay(AppTheme.line)
            SettingsOptionRow(title: "Alarm availability", value: alarmAccessLabel, symbol: "alarm", action: capability)
            if model.notificationPermissionSupported {
                Divider().overlay(AppTheme.line)
                SettingsOptionRow(title: "Notifications", value: model.notificationAccess == .allowed ? "Allowed" : "Needed", symbol: "bell", action: notifications)
            }
        }
        SettingsGroup(title: "About") {
            SettingsOptionRow(title: "Privacy", symbol: "checkmark.shield", action: privacy)
            if model.issue == .storageUnavailable {
                Divider().overlay(AppTheme.line)
                SettingsOptionRow(title: "Retry loading settings") { model.reloadSettings() }
            }
        }
    }
}

@MainActor
struct AlarmSoundSheet: View {
    @ObservedObject var model: AlarmAppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AppSheet(title: "Alarm sound") {
            FlatPanel {
                ForEach(AlarmSound.allCases, id: \.self) { option in
                    ChoiceRow(title: option.label, selected: model.settings.sound == option) {
                        if model.change({ $0.sound = option }) { dismiss() }
                    }
                }
            }
        }
    }
}

@MainActor
struct AppearanceSheet: View {
    @ObservedObject var model: AlarmAppModel
    var body: some View {
        AppSheet(title: "Appearance") {
            FlatPanel {
                ForEach(AppAppearance.allCases, id: \.self) { option in
                    ChoiceRow(title: option == .system ? "Use device setting" : option.label, selected: model.settings.appearance == option) {
                        model.change { $0.appearance = option }
                    }
                }
            }
        }
    }
}

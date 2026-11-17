import SwiftUI

@MainActor
struct OnboardingScreen: View {
    @ObservedObject var model: AlarmAppModel

    var body: some View {
        AppPage {
            BrandHeader()
            if model.settings.setupStage != .welcome {
                HStack {
                    Button { model.backSetup() } label: {
                        Image(systemName: "arrow.left").frame(width: 44, height: 44)
                    }.accessibilityLabel("Back")
                    Text("Step \(step) of 3").foregroundStyle(AppTheme.muted)
                    Spacer()
                    HStack(spacing: 5) {
                        ForEach(1...3, id: \.self) { index in
                            Capsule().fill(index <= step ? AppTheme.ink : AppTheme.line)
                                .frame(width: 20, height: 4)
                        }
                    }.accessibilityHidden(true)
                }
            }
            switch model.settings.setupStage {
            case .welcome:
                RaisedPanel {
                    SignalDial().frame(width: 150, height: 150)
                        .frame(maxWidth: .infinity).padding(.vertical, 24)
                }
                PageTitle(title: "Meeting alarms", subtitle: "Choose your calendars and when alarms should ring.")
                Label("Works with calendars on your phone", systemImage: "calendar")
                Label("Your events stay on your device", systemImage: "checkmark.shield")
                Label("No account needed", systemImage: "checkmark.circle")
            case .calendars:
                PageTitle(title: "Choose calendars", subtitle: "Turn on the calendars you want alarms for.")
                CalendarsScreen(model: model, compact: true)
            case .timing:
                PageTitle(title: "Choose alarm times", subtitle: "Set how long before a meeting each alarm rings.")
                RaisedPanel {
                    Label(timingSummary(model.settings.leadMinutes), systemImage: "alarm")
                }
                LeadTimePicker(selected: model.settings.leadMinutes) { times in
                    model.change { $0.leadMinutes = times }
                }
                Text("You can choose more than one time.").foregroundStyle(AppTheme.muted)
            case .capability:
                PageTitle(title: "Alarms on iPhone", subtitle: "Choose how alarms reach you.")
                CapabilityCard(model: model)
                if model.notificationPermissionSupported {
                    NotificationPermissionCard(model: model)
                }

            default: EmptyView()
            }
            if model.issue == .storageUnavailable {
                Button("Retry loading settings") { model.reloadSettings() }
            }
        }
        .id(model.settings.setupStage)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                AppButton(
                    title: model.settings.setupStage == .welcome ? "Get started" : model.settings.setupStage == .capability ? "Finish setup" : "Continue",
                    enabled: model.canContinueSetup
                ) { model.advanceSetup() }
                Button("Set up later") { model.change { $0.setupStage = .deferred } }
                    .padding(8)
            }
            .frame(maxWidth: 600).padding(.horizontal, 24).padding(.vertical, 12)
            .frame(maxWidth: .infinity).background(AppTheme.paper)
        }
    }

    private var step: Int {
        switch model.settings.setupStage {
        case .calendars: return 1
        case .timing: return 2
        default: return 3
        }
    }
}

@MainActor
struct NotificationPermissionCard: View {
    @ObservedObject var model: AlarmAppModel
    @State private var requestingAccess = false

    var body: some View {
        RaisedPanel {
            Text(model.notificationAccess == .allowed ? "Notifications are allowed" : "Allow notifications")
                .font(AppTheme.font(20, weight: .semibold))
            Text("On iOS 17–25, notifications show a silent test alert five seconds after you tap Test alarm. Calendar alarms remain silent; sound requires iOS 26 or later.")
                .foregroundStyle(AppTheme.muted)
            if model.notificationAccess == .notRequested {
                AppButton(title: requestingAccess ? "Requesting permission…" : "Allow notifications", enabled: !requestingAccess) {
                    requestingAccess = true
                    Task {
                        defer { requestingAccess = false }
                        await model.requestNotificationAccess()
                    }
                }
            } else if model.notificationAccess != .allowed {
                AppButton(title: "Open iPhone Settings") { DeviceSystemSettings.open() }
            }
        }
    }
}

@MainActor
struct CapabilityCard: View {
    @ObservedObject var model: AlarmAppModel
    var showsCardBackground = true
    @State private var requestingAccess = false

    var body: some View {
        Group {
            if showsCardBackground {
                RaisedPanel { permissionContent }
            } else {
                VStack(alignment: .leading, spacing: 14) { permissionContent }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var permissionContent: some View {
        Image(systemName: "alarm").font(.system(size: 32)).accessibilityHidden(true)
        Text(title)
            .font(AppTheme.font(20, weight: .semibold))
        if model.systemAlarmAccess == .allowed {
            Text("Alarms can ring when your phone is locked or you’re using another app.")
                .foregroundStyle(AppTheme.muted)
            refreshNotice
        } else {
            if model.systemAlarmAccess == .notRequested {
                Text("Allow alarms to ring, including while this app is open.")
                    .foregroundStyle(AppTheme.muted)
                AppButton(title: requestingAccess ? "Requesting permission…" : "Enable alarms", enabled: !requestingAccess) {
                    requestingAccess = true
                    Task {
                        defer { requestingAccess = false }
                        await model.requestSystemAlarmAccess()
                    }
                }
                Text("Without alarm permission, no alarms will sound.")
                    .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                refreshNotice
            } else if model.systemAlarmAccess == .denied || model.systemAlarmAccess == .unavailable {
                Text("To hear alarms, allow alarms in iPhone Settings.")
                    .foregroundStyle(AppTheme.muted)
                AppButton(title: "Open iPhone Settings") { DeviceSystemSettings.open() }
                Text("Until permission is allowed, no alarms will sound.")
                    .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                refreshNotice
            } else {
                Text("Sound requires iOS 26 or later and alarm permission. This device can show upcoming calendar alerts, but cannot ring alarms.")
                    .foregroundStyle(AppTheme.muted)
            }
        }
    }

    private var title: String {
        switch model.systemAlarmAccess {
        case .allowed: return "Background alarms are on"
        case .notRequested: return "Enable alarms"
        default: return model.alarmAvailability
        }
    }

    private var refreshNotice: some View {
        Text("Changed or removed meetings may still ring until refresh. iOS controls background refresh; open the app regularly to update the next seven days of alarms.")
            .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
    }
}

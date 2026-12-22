import SwiftUI

@MainActor
struct OnboardingScreen: View {
    @ObservedObject var model: AlarmAppModel

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { viewport in
                ScrollView {
                    setupContent
                        .frame(maxWidth: 600, alignment: .leading)
                        .padding(24)
                        .frame(minHeight: model.settings.setupStage == .welcome ? viewport.size.height : 0)
                        .frame(maxWidth: .infinity)
                }
                .id(model.settings.setupStage)
            }
            Divider().overlay(AppTheme.line)
                .accessibilityHidden(true)
            setupActions
        }
        .background(AppTheme.paper)
    }

    private var setupActions: some View {
        VStack(spacing: 0) {
            AppButton(
                title: model.settings.setupStage == .welcome ? "Get started" : model.settings.setupStage == .capability ? "Finish setup" : "Continue",
                enabled: model.canContinueSetup
            ) { model.advanceSetup() }
            Button { model.deferSetup() } label: {
                Text("Set up later")
                    .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                    .padding(.horizontal, 8).frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: 600).padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 12)
        .frame(maxWidth: .infinity)
    }

    private var setupContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if model.settings.setupStage != .welcome {
                HStack(spacing: 8) {
                    Button { model.backSetup() } label: {
                        Image("SetupBack").resizable().frame(width: 20, height: 20)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back")
                    Text("Step \(step) of 3")
                        .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                }
            }
            switch model.settings.setupStage {
            case .welcome:
                VStack(alignment: .leading, spacing: 16) {
                    Image("SetupClock").resizable().frame(width: 48, height: 48)
                        .foregroundStyle(AppTheme.accent)
                        .accessibilityHidden(true)
                    PageTitle(title: "Meeting alarms", subtitle: "Choose your calendars and when alarms should ring.")
                }
            case .calendars:
                PageTitle(title: "Choose calendars", subtitle: "Turn on the calendars you want alarms for.")
                CalendarsScreen(model: model, compact: true)
            case .timing:
                PageTitle(title: "Choose alarm times", subtitle: "Choose one or more times to ring before a meeting.")
                LeadTimePicker(selected: model.settings.leadMinutes) { times in
                    model.change { $0.leadMinutes = times }
                }
            case .capability:
                PageTitle(title: "Allow alarms")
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

    var body: some View {
        FlatPanel {
            Text(model.notificationAccess == .allowed ? "Notifications are allowed" : "Allow notifications")
                .font(AppTheme.font(20, weight: .semibold))
            Text("On iOS 17–25, notifications show a silent test alert five seconds after you tap Test alarm. Calendar alarms remain silent; sound requires iOS 26 or later.")
                .foregroundStyle(AppTheme.muted)
            if model.notificationAccess == .notRequested {
                AppButton(title: "Allow notifications") {
                    Task { await model.requestNotificationAccess() }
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

    var body: some View {
        Group {
            if showsCardBackground {
                FlatPanel { permissionContent }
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
                AppButton(title: "Enable alarms") {
                    Task { await model.requestSystemAlarmAccess() }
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
        case .allowed: return "Background and lock screen"
        case .notRequested: return "Enable alarms"
        default: return model.alarmAvailability
        }
    }

    private var refreshNotice: some View {
        Text("Changed or removed meetings may still ring until refresh. iOS controls background refresh; open the app regularly to update the next seven days of alarms.")
            .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
    }
}

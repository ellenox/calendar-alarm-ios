import Accessibility
import SwiftUI

private enum AppTab: Hashable { case alarms, calendars, settings }

private enum SheetSelection: Identifiable {
    case times, sound, appearance, capability, access, notifications, calendar(DeviceCalendar), alert(UpcomingAlert), quick(QuickAlarm?)

    var id: String {
        switch self {
        case .times: return "times"
        case .sound: return "sound"
        case .appearance: return "appearance"
        case .capability: return "capability"
        case .access: return "access"
        case .notifications: return "notifications"
        case .calendar(let calendar): return "calendar:\(calendar.id)"
        case .quick(let alarm): return alarm?.id ?? "add-quick"
        case .alert(let alert): return "alert:\(alert.id)"
        }
    }
}

@MainActor
struct ContentView: View {
    @ObservedObject var model: AlarmAppModel
    @State private var tab = AppTab.alarms
    @State private var sheet: SheetSelection?
    @State private var pendingMuteAlert: UpcomingAlert?
    @State private var muteDialogAlert: UpcomingAlert?
    @State private var toast: AppToastMessage?
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    var body: some View {
        ZStack {
            Group {
                if model.settings.setupStage.isActive {
                    OnboardingScreen(model: model)
                } else {
                    tabs
                }
            }
            .accessibilityHidden(!model.ringing.isEmpty)
            if !model.ringing.isEmpty {
                RingingScreen(model: model, openCalendar: openCalendar).zIndex(1)
            }
        }
        .font(AppTheme.font())
        .foregroundStyle(AppTheme.ink)
        .tint(AppTheme.accent)
        .preferredColorScheme(colorScheme)
        .background(AppTheme.paper.ignoresSafeArea())
        .overlay(alignment: .top) { toastOverlay }
        .overlay {
            if let alert = muteDialogAlert {
                RepeatingAlarmOffDialog(
                    onClose: { muteDialogAlert = nil },
                    onConfirm: { scope in
                        switch scope {
                        case .occurrence: model.setOccurrenceMuted(alert, muted: true)
                        case .series: model.setSeriesMuted(alert, muted: true)
                        case .checkpoint: break
                        }
                        muteDialogAlert = nil
                    }
                )
                .zIndex(2)
            }
        }
        .sheet(item: $sheet, onDismiss: presentPendingMuteDialog) { selection in
            Group {
                switch selection {
                case .times:
                    AppSheet(title: "Alarm times") {
                        Text("Choose when alarms ring before a meeting.").foregroundStyle(AppTheme.muted)
                        LeadTimePicker(selected: model.settings.leadMinutes) { times in
                            model.change { $0.leadMinutes = times }
                        }
                        Text("Calendars use these times unless you set their own.").foregroundStyle(AppTheme.muted)
                    }
                case .sound: AlarmSoundSheet(model: model)
                case .appearance: AppearanceSheet(model: model)
                case .notifications:
                    AppSheet(title: "Notifications") { NotificationPermissionCard(model: model) }
                case .capability: AppSheet(title: "Alarm availability") { CapabilityCard(model: model, showsCardBackground: false) }
                case .access:
                    AppSheet(title: "Calendar access") {
                        if model.access == .allowed {
                            Text("Calendar access is allowed.").font(AppTheme.font(20, weight: .semibold))
                            Text("Calendar Alarm reads events from your selected calendars to find meetings. It never changes your events.")
                            Text("iOS calls this permission ‘Full Access’. Calendar Alarm uses it only to read calendars.")
                                .foregroundStyle(AppTheme.muted)
                        } else {
                            CalendarAccessCard(model: model)
                        }
                    }
                case .calendar(let calendar): CalendarSettingsSheet(model: model, calendar: calendar)
                case .quick(let alarm): QuickAlarmSheet(model: model, alarm: alarm)
                case .alert(let alert):
                    AlertDetailsSheet(model: model, alert: alert) {
                        await openCalendar(alert.event.beginMillis)
                    } requestMuteScope: {
                        pendingMuteAlert = alert
                        sheet = nil
                    }
                }
            }
            .overlay(alignment: .top) { toastOverlay }
        }
        .onChange(of: model.ringing.count) { _, count in if count > 0 { sheet = nil } }
        .onChange(of: model.issue, initial: true) { _, issue in
            if let issue {
                toast = AppToastMessage(text: issue.message, isIssue: true)
            } else if toast?.isIssue == true {
                toast = nil
            }
        }
        .onReceive(model.$notice) { notice in
            if let notice {
                toast = AppToastMessage(text: notice, isIssue: false, undo: model.undo)
            } else if toast?.isIssue == false {
                toast = nil
            }
        }
        .task(id: toast?.id) {
            guard let current = toast else { return }
            AccessibilityNotification.Announcement(current.text).post()
            let duration = voiceOverEnabled ? 20 : (current.undo == nil ? 8 : 12)
            do {
                try await Task.sleep(for: .seconds(duration))
            } catch is CancellationError {
                return
            } catch {
                return
            }
            guard toast?.id == current.id else { return }
            dismissToast()
        }
    }

    private func openCalendar(_ beginMillis: Int64) async {
        if !(await DeviceCalendarOpening.open(beginMillis: beginMillis)) {
            toast = AppToastMessage(text: "Calendar could not open. Make sure Apple Calendar is installed, then try again.", isIssue: true)
        }
    }

    private var tabs: some View {
        VStack(spacing: 0) {
            tabPages
                .clipped()
            tabBar
        }
        .clipped()
    }

    private var tabPages: some View {
        TabView(selection: $tab) {
            AppPage {
                HomeScreen(model: model, details: { sheet = .alert($0) }, quick: { sheet = .quick($0) },
                           calendars: { tab = .calendars }, permission: { sheet = $0 == .calendar ? .access : .capability })
            }
            .toolbar(.hidden, for: .tabBar)
            .tabItem { Label("Alarms", systemImage: "alarm") }.tag(AppTab.alarms)
            AppPage {
                PageTitle(title: "Calendars", subtitle: "Manage alarms for each calendar.")
                CalendarsScreen(model: model) { sheet = .calendar($0) }
            }
            .toolbar(.hidden, for: .tabBar)
            .tabItem { Label("Calendars", systemImage: "calendar") }.tag(AppTab.calendars)
            AppPage {
                SettingsScreen(
                    model: model, times: { sheet = .times }, sound: { sheet = .sound },
                    appearance: { sheet = .appearance },
                    privacy: {
                        if let url = URL(string: "https://cal-alarm.ellenox.com/privacy/") {
                            openURL(url)
                        }
                    }, capability: { sheet = .capability },
                    calendarAccess: { sheet = .access }, notifications: { sheet = .notifications }
                )
            }
            .toolbar(.hidden, for: .tabBar)
            .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }.tag(AppTab.settings)
        }
    }

    private var tabBar: some View {
        VStack(spacing: 0) {
            Divider().overlay(AppTheme.line)
            HStack(alignment: .top, spacing: 0) {
                tabButton(.alarms, "Alarms", "alarm")
                tabButton(.calendars, "Calendars", "calendar")
                tabButton(.settings, "Settings", "slider.horizontal.3")
            }
            .padding(.horizontal, 12)
        }
        .background(AppTheme.paper)
    }

    private func tabButton(_ destination: AppTab, _ title: String, _ symbol: String) -> some View {
        let selected = tab == destination
        return Button { tab = destination } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 22)).accessibilityHidden(true)
                Text(title).font(AppTheme.font(14, weight: selected ? .semibold : .regular))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(selected ? AppTheme.accent : AppTheme.muted)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 64)
            .contentShape(Rectangle())
            .overlay(alignment: .top) {
                if selected { Rectangle().fill(AppTheme.accent).frame(height: 3) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var toastOverlay: some View {
        VStack {
            if let toast {
                AppToast(message: toast, dismiss: dismissToast) {
                    guard toast.undo == model.undo else { return }
                    model.undoSkip()
                }
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 16).padding(.top, 8)
        .frame(maxWidth: 600)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: toast?.id)
    }

    private func dismissToast() {
        let wasNotice = toast?.isIssue == false
        toast = nil
        if wasNotice { model.clearNotice() }
    }

    private func presentPendingMuteDialog() {
        guard let alert = pendingMuteAlert else { return }
        pendingMuteAlert = nil
        muteDialogAlert = alert
    }

    private var colorScheme: ColorScheme? {
        switch model.settings.appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

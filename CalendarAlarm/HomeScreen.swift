import SwiftUI

@MainActor
struct HomeScreen: View {
    @ObservedObject var model: AlarmAppModel
    let details: (UpcomingAlert) -> Void
    let calendars: () -> Void
    let settings: () -> Void
    @State private var showSkipped = false

    private var enabledAlerts: [UpcomingAlert] { model.alerts.filter { model.settings.skipped[$0.id] == nil } }
    private var skippedAlerts: [UpcomingAlert] { model.alerts.filter { model.settings.skipped[$0.id] != nil } }
    private var permissionsGranted: Bool { model.access == .allowed && model.systemAlarmAccess == .allowed }

    var body: some View {
        PageTitle(title: "Alarms", subtitle: Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
        if model.access == .allowed && model.systemAlarmAccess != .unsupported {
            Button(action: settings) {
                HStack(spacing: 10) {
                    Image(systemName: permissionsGranted ? "checkmark" : "bell")
                        .foregroundStyle(permissionsGranted ? AppTheme.accent : AppTheme.ink)
                        .frame(width: 18).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(permissionsGranted ? "Alarms are on" : "Permission needed")
                            .font(AppTheme.font(14, weight: permissionsGranted ? .medium : .semibold))
                        if !permissionsGranted {
                            Text("Allow alarms to enable sound.")
                                .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.system(size: 16))
                        .foregroundStyle(AppTheme.muted).accessibilityHidden(true)
                }
                .foregroundStyle(AppTheme.ink)
                .padding(.horizontal, permissionsGranted ? 2 : 14)
                .padding(.vertical, permissionsGranted ? 0 : 14)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(permissionsGranted ? Color.clear : AppTheme.attentionSurface, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        }
        if model.systemAlarmAccess == .unsupported {
            Text("Sound requires iOS 26 or later. Calendar alerts on this device are silent.")
                .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
        }
        if model.access != .allowed {
            CalendarAccessCard(model: model)
        } else if let next = enabledAlerts.first {
            NextAlarmCard(alert: next, calendar: calendarName(next), ready: permissionsGranted) { details(next) }
        } else {
            RaisedPanel {
                Image(systemName: "calendar").font(.system(size: 36))
                    .frame(maxWidth: .infinity).accessibilityHidden(true)
                Text(model.selectedCount > 0 ? "No upcoming alarms" : "Choose your calendars")
                    .font(AppTheme.font(18, weight: .semibold))
                    .frame(maxWidth: .infinity).multilineTextAlignment(.center)
                Text(model.selectedCount > 0 ? "Meetings from your selected calendars will appear here." : "Turn on a calendar to get alarms for its meetings.")
                    .foregroundStyle(AppTheme.muted)
                    .frame(maxWidth: .infinity).multilineTextAlignment(.center)
                AppButton(title: model.selectedCount > 0 ? "View calendars" : "Choose calendars", action: calendars)
            }
        }
        let later = Array(enabledAlerts.dropFirst())
        ForEach(grouped(later), id: \.date) { group in
            Text(Calendar.current.isDateInToday(group.date) ? "Later today" : group.date.formatted(date: .abbreviated, time: .omitted))
                .font(AppTheme.font(17, weight: .semibold)).accessibilityAddTraits(.isHeader)
            RaisedPanel(cornerRadius: 16, padding: 0, spacing: 0) {
                ForEach(group.alerts) { alert in
                    AgendaRow(alert: alert, calendar: calendarName(alert)) { details(alert) }
                    if alert.id != group.alerts.last?.id { Divider().overlay(AppTheme.line) }
                }
            }
        }
        if !skippedAlerts.isEmpty {
            DisclosureGroup("Turned off (\(skippedAlerts.count))", isExpanded: $showSkipped) {
                VStack(spacing: 16) {
                    ForEach(skippedAlerts) { alert in
                        AgendaRow(alert: alert, calendar: calendarName(alert), off: true) { details(alert) }
                    }
                }.padding(.top, 14)
            }
        }
        if model.loading {
            ProgressView().accessibilityLabel("Reading calendars")
        }
    }

    private func calendarName(_ alert: UpcomingAlert) -> String {
        model.calendars.first { $0.id == alert.checkpoint.calendarId }?.name ?? "Calendar"
    }

    private func grouped(_ alerts: [UpcomingAlert]) -> [(date: Date, alerts: [UpcomingAlert])] {
        Dictionary(grouping: alerts) { Calendar.current.startOfDay(for: dateFromMillis($0.atMillis)) }
            .map { (date: $0.key, alerts: $0.value) }.sorted { $0.date < $1.date }
    }
}

struct NextAlarmCard: View {
    let alert: UpcomingAlert
    let calendar: String
    let ready: Bool
    let details: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: details) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Next alarm")
                        .font(AppTheme.font(13, weight: .semibold)).tracking(0.78)
                        .foregroundStyle(AppTheme.alarmAccent)
                    Spacer()
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).accessibilityHidden(true)
                }
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(dateFromMillis(alert.atMillis).formatted(date: .omitted, time: .shortened))
                            .font(AppTheme.font(56)).tracking(-1.96).monospacedDigit()
                            .minimumScaleFactor(0.6).lineLimit(1)
                        Text(alert.isSnooze ? "Snoozed alert" : alarmTimeLabel(alert.checkpoint.leadMinutes))
                            .font(AppTheme.font(14)).foregroundStyle(AppTheme.alarmMuted)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if !dynamicTypeSize.isAccessibilitySize {
                        SignalDial(color: AppTheme.alarmAccent).frame(width: 80, height: 80)
                    }
                }
                Divider().overlay(AppTheme.alarmLine)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        meetingDetails
                        if ready { countdown }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        meetingDetails
                        if ready { countdown }
                    }
                }.padding(.top, 4)
            }
            .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(AppTheme.alarmInk)
            .background(
                LinearGradient(colors: [AppTheme.alarmTop, AppTheme.alarmBottom], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 22)
            )
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(AppTheme.alarmLine))
            .shadow(color: .black.opacity(0.055), radius: 8, x: 3, y: 5)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens alarm details and turn-off control")
    }

    private var meetingDetails: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(alert.event.title.isEmpty ? "Calendar meeting" : alert.event.title)
                .font(AppTheme.font(18, weight: .semibold))
            Text("\(dateFromMillis(alert.event.beginMillis).formatted(date: .abbreviated, time: .omitted)) · \(dateFromMillis(alert.event.beginMillis).formatted(date: .omitted, time: .shortened))–\(dateFromMillis(alert.event.endMillis).formatted(date: .omitted, time: .shortened)) · \(calendar)")
                .font(AppTheme.font(14)).foregroundStyle(AppTheme.alarmMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var countdown: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(alarmCountdownLabel(atMillis: alert.atMillis, now: context.date))
                .font(AppTheme.font(13, weight: .medium))
                .foregroundStyle(AppTheme.ink)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(AppTheme.surface, in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.top, 3)
    }
}

func alarmCountdownLabel(atMillis: Int64, now: Date) -> String {
    let minutes = max(0, dateFromMillis(atMillis).timeIntervalSince(now) / 60)
    return "In \(Int(minutes.rounded())) min"
}

struct AgendaRow: View {
    let alert: UpcomingAlert
    let calendar: String
    var off = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(dateFromMillis(alert.atMillis).formatted(date: .omitted, time: .shortened))
                        .font(AppTheme.font(17, weight: .semibold)).monospacedDigit()
                    Text(off ? "Off" : "Alarm").font(AppTheme.font(13)).foregroundStyle(AppTheme.muted)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(alert.event.title.isEmpty ? "Calendar meeting" : alert.event.title)
                        .font(AppTheme.font(15, weight: .semibold))
                        .foregroundStyle(off ? AppTheme.muted : AppTheme.ink)
                    Text("\(calendar) · \(alert.isSnooze ? "Snoozed alert" : alarmTimeLabel(alert.checkpoint.leadMinutes))")
                        .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(AppTheme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(18).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

@MainActor
struct AlertDetailsSheet: View {
    @ObservedObject var model: AlarmAppModel
    let alert: UpcomingAlert
    let openCalendar: () async -> Void
    @Environment(\.dismiss) private var dismiss

    private var off: Bool { model.settings.skipped[alert.id] != nil }

    var body: some View {
        AppSheet(title: off ? "Alarm off" : "Alarm details") {
            Text(alert.event.title.isEmpty ? "Calendar meeting" : alert.event.title)
                .font(AppTheme.font(28, weight: .semibold))
            VStack(spacing: 16) {
                AlarmDetailRow(title: "Alarm", value: dateFromMillis(alert.atMillis).formatted(date: .abbreviated, time: .shortened))
                AlarmDetailRow(title: "Meeting", value: dateFromMillis(alert.event.beginMillis).formatted(date: .abbreviated, time: .shortened))
                AlarmDetailRow(title: "Calendar", value: model.calendars.first { $0.id == alert.checkpoint.calendarId }?.name ?? "Calendar")
                AlarmDetailRow(title: "Timing", value: alarmTimeLabel(alert.checkpoint.leadMinutes))
            }
            AppButton(title: "Open in Calendar", secondary: true) {
                Task { await openCalendar() }
            }
            if off {
                AppButton(title: "Turn on this alarm") {
                    model.setSkipped(alert, skipped: false)
                    dismiss()
                }
            } else {
                Button("Turn off this alarm") {
                    model.setSkipped(alert, skipped: true)
                    dismiss()
                }
                .font(AppTheme.font(14, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
    }
}

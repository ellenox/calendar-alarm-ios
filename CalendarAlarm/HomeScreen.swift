import SwiftUI

enum AlarmWarning {
    case calendar, alarms

    init?(calendar: CalendarAccess, alarms: SystemAlarmAccess) {
        if calendar != .allowed {
            self = .calendar
        } else if alarms != .allowed {
            self = .alarms
        } else {
            return nil
        }
    }
}

extension SystemAlarmAccess {
    var nextAlarmTitle: String { self == .allowed ? "Next alarm" : "Planned alarm" }
}

@MainActor
struct HomeScreen: View {
    @ObservedObject var model: AlarmAppModel
    let details: (UpcomingAlert) -> Void
    let quick: (QuickAlarm?) -> Void
    let calendars: () -> Void
    let permission: (AlarmWarning) -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var showSkipped = false
    @State private var switchToFocus: String?

    var body: some View {
        let header = textSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading))
                                           : AnyLayout(HStackLayout(alignment: .top))
        header {
            PageTitle(title: "Alarms", subtitle: Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
            AppButton(title: "Add alarm", outlined: true) { quick(nil) }
                .fixedSize()
        }
        VStack(spacing: 4) {
            Divider().overlay(AppTheme.line)
            Toggle("Pause all alarms", isOn: Binding(
                get: { model.settings.masterPaused },
                set: { paused in Task { await model.setMasterPaused(paused) } }
            ))
            .tint(AppTheme.accent)
            .frame(minHeight: 44)
            .accessibilityHint("Keeps individual switches unchanged.")
        }
        if let warning = AlarmWarning(calendar: model.access, alarms: model.systemAlarmAccess) {
            Button(action: { permission(warning) }) {
                HStack(spacing: 10) {
                    Image(systemName: warning == .calendar ? "calendar" : "bell")
                        .font(.system(size: 18)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(warning == .calendar ? "Calendar access needed" : "Alarm availability").font(AppTheme.font(14, weight: .semibold))
                        Text(warning == .calendar ? "Allow Full Access to read meetings." : model.alarmAvailability)
                            .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.system(size: 16))
                        .foregroundStyle(AppTheme.muted).accessibilityHidden(true)
                }
                .foregroundStyle(AppTheme.ink)
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(AppTheme.attentionSurface, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        }
        agenda
        if model.loading {
            ProgressView().accessibilityLabel("Reading calendars")
        }
    }

    @ViewBuilder
    private var agenda: some View {
        let items = model.agenda
        let enabledAlerts = items.filter { model.offScope(for: $0) == nil }
        let skippedAlerts = items.filter { model.offScope(for: $0) != nil }
        if let next = enabledAlerts.first {
            NextAlarmCard(title: model.settings.masterPaused ? "Planned alarm" : model.systemAlarmAccess.nextAlarmTitle, alert: next, calendar: calendarName(next), enabled: enabled(next),
                          switchToFocus: $switchToFocus) {
                open(next)
            }
        } else if skippedAlerts.isEmpty && model.access == .allowed {
            FlatPanel {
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
        if let last = later.last {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeading(title: Calendar.current.isDateInToday(dateFromMillis(last.atMillis)) ? "Later today" : "Later")
                rows(later)
            }
        }
        if !skippedAlerts.isEmpty {
            DisclosureGroup("Turned off (\(skippedAlerts.count))", isExpanded: $showSkipped) {
                rows(skippedAlerts).padding(.top, 8)
            }
        }
    }

    private func rows(_ alerts: [AgendaItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(alerts) { alert in
                Divider().overlay(AppTheme.line)
                AgendaRow(alert: alert, calendar: calendarName(alert), enabled: enabled(alert),
                          switchToFocus: $switchToFocus) {
                    open(alert)
                }
            }
        }
    }

    private func enabled(_ alert: AgendaItem) -> Binding<Bool> {
        Binding(get: { model.offScope(for: alert) == nil },
                set: { isOn in
                    if isOn { model.restoreOff(alert) }
                    else { model.setSkipped(alert, skipped: true) }
                    guard (model.offScope(for: alert) == nil) == isOn else { return }
                    if !isOn { showSkipped = true }
                    switchToFocus = alert.id
                })
    }

    private func open(_ item: AgendaItem) {
        switch item {
        case .calendar(let alert): details(alert)
        case .quick(let alarm): quick(alarm)
        }
    }

    private func calendarName(_ item: AgendaItem) -> String {
        guard case .calendar(let alert) = item else { return "Quick alarm" }
        return model.calendars.first { $0.id == alert.checkpoint.calendarId }?.name ?? "Calendar"
    }
}

private extension AgendaItem {
    var title: String {
        switch self {
        case .calendar(let alert): alert.event.title.isEmpty ? "Calendar meeting" : alert.event.title
        case .quick(let alarm): alarm.title
        }
    }
    var time: String {
        // The bundled font renders the narrow day-period separator without visible space.
        dateFromMillis(atMillis).formatted(date: .omitted, time: .shortened)
            .replacingOccurrences(of: "\u{202F}", with: "\u{00A0}")
    }
    var timing: String {
        switch self {
        case .calendar(let alert): alert.isSnooze ? "Snoozed alert" : alarmTimeLabel(alert.checkpoint.leadMinutes)
        case .quick(let alarm): alarm.isSnooze ? "Snoozed alert" : "Quick alarm"
        }
    }

    func caption(_ description: String) -> String {
        let date = dateFromMillis(atMillis)
        guard !Calendar.current.isDateInToday(date) else { return description }
        return "\(date.formatted(date: .abbreviated, time: .omitted)) · \(description)"
    }
}

private struct AlarmSwitch: View {
    let alert: AgendaItem
    @Binding var enabled: Bool
    @Binding var switchToFocus: String?
    @FocusState private var focused: Bool
    @AccessibilityFocusState private var accessibilityFocused: Bool

    var body: some View {
        Toggle("Alarm for \(alert.title), \(alert.caption(alert.time))", isOn: $enabled)
            .focused($focused)
            .accessibilityFocused($accessibilityFocused)
            .onAppear {
                guard switchToFocus == alert.id else { return }
                switchToFocus = nil
                focused = true
                accessibilityFocused = true
            }
            .labelsHidden().tint(AppTheme.accent).frame(minHeight: 44)
    }
}

struct NextAlarmCard: View {
    let title: String
    let alert: AgendaItem
    let calendar: String
    @Binding var enabled: Bool
    @Binding var switchToFocus: String?
    let details: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading))
                                                 : AnyLayout(HStackLayout(spacing: 12))
            layout {
                SectionHeading(title: title).frame(maxWidth: .infinity, alignment: .leading)
                Button(action: details) {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Alarm options for \(alert.title)")
            }
            Button(action: details) {
                Text(alert.time)
                    .font(AppTheme.font(64, weight: .semibold)).tracking(-2.2).monospacedDigit()
                    .minimumScaleFactor(0.4).lineLimit(size.isAccessibilitySize ? 2 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .accessibilityHint("Opens alarm details")
            HStack(spacing: 12) {
                Text(alert.caption(alert.timing))
                    .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                AlarmSwitch(alert: alert, enabled: $enabled, switchToFocus: $switchToFocus).id(alert.id)
            }
            Divider().overlay(AppTheme.line).padding(.top, 4).padding(.bottom, 12)
            Button(action: details) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(alert.title).font(AppTheme.font(18, weight: .semibold))
                    if case .calendar(let meeting) = alert {
                        Text(meetingTime(meeting) + " · " + calendar).font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .accessibilityHint("Opens alarm details")
        }
        .buttonStyle(.plain)
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 20)
        .background(AppTheme.ringingSurface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func meetingTime(_ alert: UpcomingAlert) -> String {
        let start = dateFromMillis(alert.event.beginMillis)
        let sameDay = Calendar.current.isDate(start, inSameDayAs: dateFromMillis(alert.atMillis))
        return start.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened)
            + "–" + dateFromMillis(alert.event.endMillis).formatted(date: .omitted, time: .shortened)
    }
}

struct AgendaRow: View {
    let alert: AgendaItem
    let calendar: String
    @Binding var enabled: Bool
    @Binding var switchToFocus: String?
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var size

    private var rowTiming: String {
        if case .quick = alert { return alert.timing }
        return calendar + " · " + alert.timing
    }

    var body: some View {
        let layout = size >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                      : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        Button(action: action) {
            layout {
                time.layoutPriority(1)
                meeting
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.vertical, 12).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, enabled ? 68 : 12)
        .overlay(alignment: .topTrailing) {
            if enabled {
                AlarmSwitch(alert: alert, enabled: $enabled, switchToFocus: $switchToFocus)
                    .fixedSize()
                    .padding(.top, 6)
                    .id(alert.id)
            }
        }
        .padding(.trailing, 12)
    }

    private var time: some View {
        Text(alert.time).font(AppTheme.font(20, weight: .semibold)).monospacedDigit()
    }

    private var meeting: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(alert.title).font(AppTheme.font(15, weight: .semibold))
                .foregroundStyle(enabled ? AppTheme.ink : AppTheme.muted)
            Text(alert.caption(rowTiming)).font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
struct AlertDetailsSheet: View {
    @ObservedObject var model: AlarmAppModel
    let alert: UpcomingAlert
    let openCalendar: () async -> Void
    let requestMuteScope: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var offScope: AlarmOffScope? { model.offScope(for: .calendar(alert)) }
    private var isRepeating: Bool { alert.event.isRepeating }

    private var restoreTitle: String {
        switch offScope {
        case .occurrence: "Turn on this occurrence"
        case .series: "Turn on the series"
        case .checkpoint, nil: "Turn on this alarm"
        }
    }

    var body: some View {
        AppSheet(title: offScope == nil ? "Alarm details" : "Alarm off") {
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
            if offScope != nil {
                AppButton(title: restoreTitle) {
                    model.restoreOff(.calendar(alert))
                    dismiss()
                }
                if offScope == .checkpoint && isRepeating {
                    Button("Turn off occurrence or series", action: requestMuteScope)
                        .font(AppTheme.font(14, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            } else {
                Button("Turn off this alarm") {
                    if isRepeating { requestMuteScope() }
                    else { model.setSkipped(alert, skipped: true) }
                    dismiss()
                }
                .font(AppTheme.font(14, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
    }
}

struct RepeatingAlarmOffDialog: View {
    let onClose: () -> Void
    let onConfirm: (AlarmOffScope) -> Void
    @State private var selectedScope = AlarmOffScope.occurrence

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(0.38).ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 0) {
                        dialogCard
                    }
                    .frame(maxWidth: .infinity, minHeight: max(0, geometry.size.height - 32))
                }
                .frame(maxWidth: .infinity, maxHeight: max(0, geometry.size.height - 32))
                .padding(.horizontal, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .accessibilityAddTraits(.isModal)
        .transition(.opacity)
    }

    private var dialogCard: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Turn off repeating alarm")
                .font(AppTheme.font(26, weight: .semibold))
                .tracking(-0.5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.trailing, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .overlay(alignment: .topTrailing) {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 18, weight: .regular))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                    .padding(.top, -18)
                    .padding(.trailing, -10)
                }

            VStack(spacing: 0) {
                scopeOption(
                    .occurrence,
                    title: "This occurrence",
                    detail: "Turn off all alarm times for this event only."
                )
                scopeOption(
                    .series,
                    title: "Entire series",
                    detail: "Turn off alarms for every occurrence of this event."
                )
            }

            AppButton(title: "Turn off") { onConfirm(selectedScope) }

            Button("Cancel", action: onClose)
                .font(AppTheme.font(16, weight: .medium))
                .foregroundStyle(AppTheme.ink)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 20)
        .frame(maxWidth: 440, alignment: .leading)
        .background(AppTheme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(AppTheme.line))
        .shadow(color: .black.opacity(0.15), radius: 24, x: 0, y: 8)
        .frame(maxWidth: .infinity)
    }

    private func scopeOption(_ scope: AlarmOffScope, title: String, detail: String) -> some View {
        let isSelected = selectedScope == scope
        return Button { selectedScope = scope } label: {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle()
                        .strokeBorder(isSelected ? AppTheme.accent : AppTheme.controlOutline, lineWidth: 1.5)
                        .frame(width: 20, height: 20)
                    if isSelected {
                        Circle().fill(AppTheme.accent).frame(width: 12, height: 12)
                    }
                }
                .padding(.top, 3)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(AppTheme.font(16, weight: .semibold)).foregroundStyle(AppTheme.ink)
                    Text(detail).font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

@MainActor
struct QuickAlarmSheet: View {
    @ObservedObject var model: AlarmAppModel
    let alarm: QuickAlarm?
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var date: Date
    @State private var label: String
    @State private var error: String?

    init(model: AlarmAppModel, alarm: QuickAlarm?) {
        self.model = model
        self.alarm = alarm
        let initial = alarm.map { dateFromMillis($0.atMillis) } ?? Date.now.addingTimeInterval(300)
        _date = State(initialValue: Calendar.current.dateInterval(of: .minute, for: initial)?.start ?? initial)
        _label = State(initialValue: alarm?.label ?? "")
    }

    var body: some View {
        if let alarm, !editing {
            let off = model.settings.skipped[alarm.id] != nil
            AppSheet(title: off ? "Alarm off" : "Alarm details") {
                Text(alarm.title).font(AppTheme.font(28, weight: .semibold))
                AlarmDetailRow(title: "Alarm", value: date.formatted(date: .abbreviated, time: .shortened))
                Text(model.alarmAvailability).foregroundStyle(AppTheme.muted)
                AppButton(title: off ? "Turn on this alarm" : "Turn off this alarm") {
                    model.setSkipped(.quick(alarm), skipped: !off)
                    if (model.settings.skipped[alarm.id] == nil) == off { dismiss() }
                    else { error = "Could not update this alarm." }
                }
                AppButton(title: "Edit alarm", outlined: true) { error = nil; editing = true }
                Button("Delete alarm", role: .destructive) { confirmingDelete = true }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .confirmationDialog("Delete quick alarm?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                        Button("Delete alarm", role: .destructive) {
                            if model.deleteQuickAlarm(alarm.id) { dismiss() }
                            else { error = "Could not delete this alarm." }
                        }
                    }
                if let error { Text(error) }
            }
        } else {
            AppSheet(title: alarm == nil ? "Quick alarm" : "Edit quick alarm") {
                DatePicker("Alarm date and time", selection: $date)
                TextField("Label (optional)", text: $label).textFieldStyle(.roundedBorder)
                Text(model.alarmAvailability).foregroundStyle(AppTheme.muted)
                if let error { Text(error) }
                AppButton(title: "Save alarm") {
                    error = model.saveQuickAlarm(alarm?.id, date: date, label: label)
                    if error == nil { dismiss() }
                }
            }
        }
    }
}

import SwiftUI

@MainActor
struct CalendarsScreen: View {
    @ObservedObject var model: AlarmAppModel
    var compact = false
    var edit: ((DeviceCalendar) -> Void)?

    var body: some View {
        if model.access == .allowed {
            if !compact { Eyebrow(title: "\(model.selectedCount) \(model.selectedCount == 1 ? "calendar" : "calendars") on") }
            ForEach(model.calendars) { calendar in
                RaisedPanel(cornerRadius: 16, padding: 18) {
                    HStack(spacing: 14) {
                        Image(systemName: "calendar")
                            .font(.system(size: 22, weight: .regular))
                            .frame(width: 42, height: 44)
                            .background(AppTheme.calendarBadge, in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(calendar.name).font(AppTheme.font(17, weight: .semibold))
                            Text(calendar.source).font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                        }
                        Spacer(minLength: 8)
                        Toggle("Alarms for \(calendar.name)", isOn: enabled(calendar.id))
                            .labelsHidden().tint(AppTheme.accent)
                    }
                    if let edit, !compact {
                        Divider().overlay(AppTheme.line)
                        SettingRow(title: "Alarm settings", detail: timingSummary(model.settings.times(for: calendar.id)), symbol: "slider.horizontal.3") { edit(calendar) }
                    }
                }
            }
            if model.calendars.isEmpty {
                RaisedPanel {
                    Text(model.loading ? "Reading calendars…" : "No device calendars found")
                        .font(AppTheme.font(18, weight: .semibold))
                    Text("Add or sync a calendar in your calendar app, then refresh.").foregroundStyle(AppTheme.muted)
                }
            }
            Text(compact ? "All timed events are included by default. You can choose meetings only in calendar settings." : "Missing a calendar? Check that it’s synced in your calendar app.")
                .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
        } else {
            CalendarAccessCard(model: model)
        }
    }

    private func enabled(_ id: String) -> Binding<Bool> {
        Binding(get: { model.settings.preference(for: id).enabled }, set: { value in
            model.changeCalendar(id) { $0.enabled = value }
        })
    }
}

@MainActor
struct CalendarAccessCard: View {
    @ObservedObject var model: AlarmAppModel

    var body: some View {
        RaisedPanel {
            Image(systemName: "calendar").font(.system(size: 32)).accessibilityHidden(true)
            Text("Read your calendars").font(AppTheme.font(20, weight: .semibold))
            Text("Find meetings already on this phone. Calendar Alarm reads your events and never changes them.")
                .foregroundStyle(AppTheme.muted)
            if model.access == .notRequested {
                Text("iOS calls permission to read events ‘Full Access’. Calendar Alarm uses it only to read calendars.")
                    .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                AppButton(title: "Allow calendar access", enabled: !model.loading) { Task { await model.requestCalendarAccess() } }
            } else {
                Text(model.access == .writeOnly ? "Write-only access cannot read meetings. Allow Full Access in Settings." : "Calendar access is off. You can change it in iPhone Settings.")
                    .foregroundStyle(AppTheme.attention)
                AppButton(title: "Open iPhone Settings") { DeviceSystemSettings.open() }
                Button("Check access again") { Task { await model.refresh() } }
            }
        }
    }
}

@MainActor
struct CalendarSettingsSheet: View {
    @ObservedObject var model: AlarmAppModel
    let calendar: DeviceCalendar

    private var preference: CalendarPreference { model.settings.preference(for: calendar.id) }

    var body: some View {
        AppSheet(title: calendar.name) {
            Eyebrow(title: "Alarm settings")
            RaisedPanel {
                Toggle("Alarms", isOn: Binding(
                    get: { preference.enabled },
                    set: { value in model.changeCalendar(calendar.id) { $0.enabled = value } }
                ))
                Toggle("Use default times", isOn: Binding(
                    get: { preference.customLeadMinutes == nil },
                    set: { value in model.changeCalendar(calendar.id) { $0.customLeadMinutes = value ? nil : model.settings.leadMinutes } }
                ))
                Text(timingSummary(model.settings.leadMinutes)).font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
            }
            LeadTimePicker(selected: model.settings.times(for: calendar.id)) { times in
                model.changeCalendar(calendar.id) { $0.customLeadMinutes = times }
            }
            Eyebrow(title: "Events to include")
            RaisedPanel {
                ChoiceRow(title: "Meetings only", detail: "Meetings with attendees.", selected: !preference.allTimedEvents) {
                    model.changeCalendar(calendar.id) { $0.allTimedEvents = false }
                }
                Divider().overlay(AppTheme.line)
                ChoiceRow(title: "All timed events", detail: "Meetings and appointments.", selected: preference.allTimedEvents) {
                    model.changeCalendar(calendar.id) { $0.allTimedEvents = true }
                }
            }
            Text("All-day events and declined or cancelled meetings won’t ring. Changing a rule or time keeps this calendar’s on/off setting.")
                .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
        }
    }
}

struct LeadTimePicker: View {
    let selected: [Int]
    let change: ([Int]) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), alignment: .leading)], alignment: .leading, spacing: 8) {
            ForEach(alarmTimeOptions, id: \.self) { time in
                let isSelected = selected.contains(time)
                Button { change(togglingTime(time, in: selected)) } label: {
                    Text(time == 0 ? "At start" : time == 60 ? "1 hour" : time == 1440 ? "1 day" : time == 2880 ? "2 days" : "\(time) min")
                        .font(AppTheme.font(14, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(isSelected ? AppTheme.low : AppTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isSelected ? AppTheme.accent : AppTheme.line))
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(alarmTimeLabel(time))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

struct ChoiceRow: View {
    let title: String
    var detail: String?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? AppTheme.ink : AppTheme.muted)
                    .padding(.top, 3).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(AppTheme.font(17, weight: .semibold))
                    if let detail { Text(detail).font(AppTheme.font(14)).foregroundStyle(AppTheme.muted) }
                }
                Spacer()
            }
            .padding(.vertical, 14).frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

import SwiftUI

@MainActor
struct CalendarsScreen: View {
    @ObservedObject var model: AlarmAppModel
    var compact = false
    var edit: ((DeviceCalendar) -> Void)?

    var body: some View {
        if model.access == .allowed {
            if !compact { SectionHeading(title: "\(model.selectedCount) \(model.selectedCount == 1 ? "calendar" : "calendars") on") }
            VStack(spacing: 0) {
                ForEach(model.calendars) { calendar in
                    if calendar.id != model.calendars.first?.id {
                        Divider().overlay(AppTheme.line)
                    }
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(calendar.name).font(AppTheme.font(17, weight: .semibold))
                            Text(calendar.source).font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                        }
                        Spacer(minLength: 8)
                        Toggle("Alarms for \(calendar.name)", isOn: enabled(calendar.id))
                            .labelsHidden().tint(AppTheme.accent)
                    }
                    .padding(.vertical, 12)
                    if let edit, !compact {
                        SettingRow(title: "Alarm settings", detail: timingSummary(model.settings.times(for: calendar.id))) { edit(calendar) }
                    }
                }
            }
            if model.calendars.isEmpty {
                FlatPanel {
                    Text(model.loading ? "Reading calendars…" : "No device calendars found")
                        .font(AppTheme.font(18, weight: .semibold))
                    Text("Add or sync a calendar in your calendar app, then refresh.").foregroundStyle(AppTheme.muted)
                }
            }
            if compact {
                Text("All timed events are included by default. You can choose meetings only in calendar settings.")
                    .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
            }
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
        FlatPanel {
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
    @State private var showingEventFilters = false
    @Environment(\.dismiss) private var dismiss

    private var preference: CalendarPreference { model.settings.preference(for: calendar.id) }

    var body: some View {
        AppSheet(title: calendar.name, closeWithIcon: true) {
            SectionHeading(title: "Alarm settings")
            FlatPanel {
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
            SectionHeading(title: "Events to include")
            FlatPanel {
                ChoiceRow(title: "Meetings only", detail: "Meetings with attendees.", selected: !preference.allTimedEvents) {
                    model.changeCalendar(calendar.id) { $0.allTimedEvents = false }
                }
                Divider().overlay(AppTheme.line)
                ChoiceRow(title: "All timed events", detail: "Meetings and appointments.", selected: preference.allTimedEvents) {
                    model.changeCalendar(calendar.id) { $0.allTimedEvents = true }
                }
            }
            Text("All-day and cancelled events won’t ring. RSVP and repeating-event choices are in Event filters. Changing a rule or time keeps this calendar’s on/off setting.")
                .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
            SettingRow(title: "Event filters", detail: "Title, RSVP, repeats") {
                showingEventFilters = true
            }
            .navigationDestination(isPresented: $showingEventFilters) {
                EventFiltersScreen(model: model, calendar: calendar)
            }
            AppButton(title: "Done") { dismiss() }
        }
    }
}

private enum FilterResponse: String, CaseIterable, Identifiable {
    case accepted = "Accepted", tentative = "Tentative", noReply = "No reply", declined = "Declined"
    var id: Self { self }
    var value: EventResponse {
        switch self {
        case .accepted: .accepted
        case .tentative: .tentative
        case .noReply: .noReply
        case .declined: .declined
        }
    }
}

private enum FilterRepeat: String, CaseIterable, Identifiable {
    case any = "Any event", repeating = "Repeating events only", oneTime = "One-time events only"
    var id: Self { self }
    var value: EventRepeatChoice {
        switch self {
        case .any: .any
        case .repeating: .repeating
        case .oneTime: .oneTime
        }
    }
}

private enum TitleMatch: String, CaseIterable, Identifiable {
    case contains = "Contains text", exact = "Exact title", regex = "Regular expression"
    var id: Self { self }
    var value: EventTitleMatch {
        switch self {
        case .contains: .contains
        case .exact: .exact
        case .regex: .regex
        }
    }
}

private enum TitleCombine: String, CaseIterable, Identifiable {
    case any = "Match any", all = "Match all"
    var id: Self { self }
    var value: EventTitleMode { self == .any ? .any : .all }
}

private struct TitleRuleDraft: Identifiable, Equatable {
    let id = UUID()
    var match = TitleMatch.contains
    var text = ""

    init() {}
    init(_ rule: EventTitleRule) {
        match = TitleMatch.allCases.first { $0.value == rule.match } ?? .contains
        text = rule.pattern
    }
}

@MainActor
private struct EventFiltersScreen: View {
    @ObservedObject var model: AlarmAppModel
    let calendar: DeviceCalendar
    @Environment(\.dismiss) private var dismiss
    @State private var responses: Set<FilterResponse> = [.accepted, .tentative, .noReply]
    @State private var repeatChoice = FilterRepeat.any
    @State private var combine = TitleCombine.any
    @State private var included = [TitleRuleDraft()]
    @State private var excluded: [TitleRuleDraft] = []
    @State private var openMenu: FilterMenu?
    @State private var preview: EventFilterPreview?
    @State private var feedback: String?
    @State private var isWorking = false
    @State private var work: Task<Void, Never>?
    @State private var workGeneration = 0
    @ScaledMetric(relativeTo: .body) private var optionHeight = 26.0

    init(model: AlarmAppModel, calendar: DeviceCalendar) {
        self.model = model
        self.calendar = calendar
        let filters = model.settings.preference(for: calendar.id).eventFilters ?? EventFilters()
        _responses = State(initialValue: Set(FilterResponse.allCases.filter { filters.responses.contains($0.value) }))
        _repeatChoice = State(initialValue: FilterRepeat.allCases.first { $0.value == filters.repeatChoice } ?? .any)
        _combine = State(initialValue: filters.titleMode == .all ? .all : .any)
        let includes = filters.titleRules.filter { $0.effect == .include }.map(TitleRuleDraft.init)
        _included = State(initialValue: includes.isEmpty ? [TitleRuleDraft()] : includes)
        _excluded = State(initialValue: filters.titleRules.filter { $0.effect == .exclude }.map(TitleRuleDraft.init))
    }

    private var draft: EventFilters {
        var filters = EventFilters()
        filters.responses = Set(responses.map(\.value))
        filters.repeatChoice = repeatChoice.value
        filters.titleMode = combine.value
        let rules = included.map { EventTitleRule(effect: .include, match: $0.match.value, pattern: $0.text) }
            + excluded.map { EventTitleRule(effect: .exclude, match: $0.match.value, pattern: $0.text) }
        filters.titleRules = rules.filter { rule in
            rule.match == .regex
                ? !rule.pattern.isEmpty
                : !rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return filters
    }

    var body: some View {
        AppPage {
            Text("Event filters")
                .font(AppTheme.font(26, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 8) {
                SectionHeading(title: "Your RSVP")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading, spacing: 0) {
                    ForEach(FilterResponse.allCases) { response in
                        Toggle(response.rawValue, isOn: responseBinding(response))
                            .toggleStyle(FilterCheckboxStyle())
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Repeating events").font(AppTheme.font(15))
                filterMenu("Repeating events", id: "repeat", selection: $repeatChoice)
            }
            titleRules(title: "Include titles", rules: $included, include: true)
            titleRules(title: "Exclude titles", rules: $excluded, include: false)
            Text("Title rules you enter are saved on this device.")
                .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
            if let feedback {
                Text(feedback).font(AppTheme.font(14)).foregroundStyle(AppTheme.attention)
                    .accessibilityIdentifier("event-filter-error")
            }
            if let preview {
                VStack(alignment: .leading, spacing: 8) {
                    SectionHeading(title: "\(preview.count) matching \(preview.count == 1 ? "event" : "events")")
                    if preview.count == 0 {
                        Text("No matching events in the next 7 days.")
                            .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                    }
                    ForEach(Array(preview.upcoming.enumerated()), id: \.offset) { _, event in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.title.isEmpty ? "Calendar meeting" : event.title)
                                .font(AppTheme.font(16, weight: .semibold))
                            Text(dateFromMillis(event.beginMillis).formatted(date: .abbreviated, time: .shortened))
                                .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                        }
                    }
                    if preview.count > 3 {
                        Text("Showing the next 3 events.").font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                    }
                }
                .accessibilityIdentifier("event-filter-preview")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { filterActions }
                VStack(spacing: 8) { filterActions }
            }
        }
        .disabled(isWorking)
        .overlayPreferenceValue(FilterMenuAnchors.self) { anchors in
            GeometryReader { geometry in
                if let menu = openMenu, let anchor = anchors[menu.id] {
                    let field = geometry[anchor]
                    let width = min(field.width, max(0, geometry.size.width - 16))
                    let height = min(CGFloat(menu.options.count) * optionHeight + 8, max(0, geometry.size.height - 16))
                    let selectedIndex = CGFloat(menu.options.firstIndex(of: menu.selected) ?? 0)
                    let top = field.midY - (selectedIndex + 0.5) * optionHeight - 4
                    let x = min(max(field.midX - 12, width / 2 + 8), geometry.size.width - width / 2 - 8)
                    let y = min(max(top, 8), geometry.size.height - height - 8)
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { openMenu = nil }
                        .accessibilityHidden(true)
                    FilterMenuOptions(menu: menu, optionHeight: optionHeight) {
                        openMenu = nil
                    }
                    .frame(width: width, height: height)
                    .position(x: x, y: y + height / 2)
                }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: draft) { _, _ in invalidatePreview() }
        .onChange(of: included) { _, _ in invalidatePreview() }
        .onChange(of: excluded) { _, _ in invalidatePreview() }
        .onDisappear { work?.cancel() }
    }

    private var filterActions: some View {
        Group {
            AppButton(title: "Save filters", enabled: !isWorking) { runFilterAction(save: true) }
                .frame(minWidth: 128)
            AppButton(title: "Preview matches", enabled: !isWorking, outlined: true) { runFilterAction(save: false) }
                .frame(minWidth: 128)
        }
    }

    private func invalidatePreview() {
        workGeneration += 1
        work?.cancel()
        isWorking = false
        preview = nil
        feedback = nil
    }

    private func runFilterAction(save: Bool) {
        let filters = draft
        workGeneration += 1
        let generation = workGeneration
        isWorking = true
        feedback = nil
        preview = nil
        work?.cancel()
        work = Task {
            defer { if generation == workGeneration { isWorking = false } }
            do {
                if save {
                    try await model.saveEventFilters(calendarId: calendar.id, filters: filters)
                    guard !Task.isCancelled, generation == workGeneration else { return }
                    dismiss()
                } else {
                    let result = try await model.previewEventFilters(calendarId: calendar.id, filters: filters)
                    guard !Task.isCancelled, generation == workGeneration else { return }
                    preview = result
                }
            } catch is CancellationError {
                return
            } catch let error as EventFilterError {
                if !Task.isCancelled, generation == workGeneration { feedback = error.message }
            } catch let issue as AppIssue {
                if !Task.isCancelled, generation == workGeneration { feedback = issue.message }
            } catch {
                if !Task.isCancelled, generation == workGeneration {
                    feedback = "The filters could not be checked. Try again."
                }
            }
        }
    }

    private func responseBinding(_ response: FilterResponse) -> Binding<Bool> {
        Binding(get: { responses.contains(response) }, set: { selected in
            if selected { responses.insert(response) } else { responses.remove(response) }
        })
    }

    private func titleRules(title: String, rules: Binding<[TitleRuleDraft]>, include: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: title)
            if include && rules.wrappedValue.count > 1 {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Combine terms").font(AppTheme.font(15))
                    filterMenu("Combine terms", id: "combine", selection: $combine)
                }
            }
            if !include {
                Text("Any matching exclusion blocks the alarm.")
                    .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
            }
            ForEach(rules) { $rule in
                VStack(alignment: .leading, spacing: 8) {
                    filterMenu("Match type", id: rule.id.uuidString, selection: $rule.match)
                    HStack {
                        TextField("Text or pattern", text: $rule.text)
                            .font(AppTheme.font(15))
                            .padding(.horizontal, 8)
                            .frame(minHeight: 44)
                            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AppTheme.controlOutline))
                            .accessibilityLabel(include ? "Text or pattern for term" : "Text or pattern for exclusion")
                        Button {
                            rules.wrappedValue.removeAll { $0.id == rule.id }
                        } label: {
                            Image(systemName: "xmark").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(include ? "Remove term" : "Remove exclusion")
                    }
                }
            }
            Button(include ? "Add term" : "Add exclusion") {
                rules.wrappedValue.append(TitleRuleDraft())
            }
            .font(AppTheme.font(16, weight: .semibold))
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AppTheme.controlOutline))
            .buttonStyle(.plain)
        }
    }

    private func filterMenu<Choice: RawRepresentable & CaseIterable & Identifiable & Hashable>(
        _ label: String, id: String, selection: Binding<Choice>
    ) -> some View where Choice.RawValue == String {
        FilterDropdown(label: label, id: id, selection: selection, openMenu: $openMenu)
    }
}

private struct FilterMenu {
    let id: String
    let options: [String]
    let selected: String
    let select: (String) -> Void
}

private struct FilterMenuAnchors: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct FilterDropdown<Choice: RawRepresentable & CaseIterable & Identifiable & Hashable>: View
where Choice.RawValue == String {
    let label: String
    let id: String
    @Binding var selection: Choice
    @Binding var openMenu: FilterMenu?

    var body: some View {
        Button {
            openMenu = FilterMenu(id: id, options: Array(Choice.allCases).map(\.rawValue), selected: selection.rawValue) { value in
                if let choice = Choice(rawValue: value) { selection = choice }
            }
        } label: {
            HStack {
                Text(selection.rawValue)
                Spacer(minLength: 8)
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold)).accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AppTheme.controlOutline))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityValue("\(selection.rawValue), \(openMenu?.id == id ? "expanded" : "collapsed")")
        .anchorPreference(key: FilterMenuAnchors.self, value: .bounds) { [id: $0] }
        .font(AppTheme.font(15))
        .foregroundStyle(AppTheme.ink)
        .buttonStyle(.plain)
    }
}

private struct FilterMenuOptions: View {
    let menu: FilterMenu
    let optionHeight: CGFloat
    let dismiss: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(menu.options, id: \.self) { option in
                    Button {
                        menu.select(option)
                        dismiss()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .semibold))
                                .opacity(option == menu.selected ? 1 : 0)
                                .frame(width: 16)
                                .accessibilityHidden(true)
                            Text(option)
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: optionHeight, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(option == menu.selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
        }
        .font(.system(size: 15))
        .foregroundStyle(AppTheme.ink)
        .buttonStyle(.plain)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(AppTheme.controlOutline.opacity(0.7)))
        .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
    }
}

private struct FilterCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 12) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 20))
                    .foregroundStyle(configuration.isOn ? AppTheme.accent : AppTheme.controlOutline)
                    .accessibilityHidden(true)
                configuration.label.font(AppTheme.font(16))
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

struct LeadTimePicker: View {
    @ScaledMetric private var minimumWidth = 100.0
    let selected: [Int]
    let change: ([Int]) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: min(minimumWidth, 240)), alignment: .leading)], alignment: .leading, spacing: 8) {
            ForEach(alarmTimeOptions, id: \.self) { time in
                let isSelected = selected.contains(time)
                Button { change(togglingTime(time, in: selected)) } label: {
                    Text(time == 0 ? "At start" : time == 60 ? "1 hour" : time == 1440 ? "1 day" : time == 2880 ? "2 days" : "\(time) min")
                        .font(AppTheme.font(14, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(isSelected ? AppTheme.onAccent : AppTheme.ink)
                        .background(isSelected ? AppTheme.accent : AppTheme.paper, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isSelected ? AppTheme.accent : AppTheme.controlOutline))
                        .contentShape(RoundedRectangle(cornerRadius: 8))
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
                    .foregroundStyle(selected ? AppTheme.accent : AppTheme.muted)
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

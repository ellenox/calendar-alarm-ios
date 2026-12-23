import Combine
import Foundation

private enum UndoMutation {
    case checkpoint(String)
    case occurrence(String, snoozes: [String: SnoozedCheckpoint])
    case series(String, snoozes: [String: SnoozedCheckpoint])
}

@MainActor
final class AlarmAppModel: ObservableObject {
    @Published private(set) var settings = AppSettings()
    @Published private(set) var access = CalendarAccess.notRequested
    @Published private(set) var calendars: [DeviceCalendar] = []
    @Published private(set) var alerts: [UpcomingAlert] = []
    @Published private(set) var ringing: [RingingDelivery] = []
    @Published private(set) var loading = false
    @Published private(set) var issue: AppIssue?
    @Published private(set) var notice: String?
    @Published private(set) var undo: String?
    private var undoMutation: UndoMutation?
    @Published private(set) var lastScan: Date?
    @Published private(set) var testPending = false
    @Published private(set) var notificationAccess = NotificationAccess.notRequested
    let notificationPermissionSupported: Bool
    private let readNotificationAccess: () async -> NotificationAccess
    private let requestNotificationPermission: () async throws -> NotificationAccess

    @Published private(set) var backgroundRefreshUnavailable = false
    @Published private(set) var systemAlarmAccess = SystemAlarmAccess.unsupported
    @Published private(set) var scheduledSystemAlarmCount = 0
    private let systemAlarms: (any SystemAlarmScheduling)?
    // Presentation content stays in memory; settings retain only operational records.
    private var systemPresentations: [UUID: (title: String, sound: AlarmSound)] = [:]
    private var systemRevision = 0
    private var systemTask: Task<Void, Never>?

    private let reader: any CalendarReading
    private let settingsStore: any SettingsPersisting
    private let scheduleTestNotification: () async throws -> Void
    private let cancelTestNotification: () -> Void
    private var testGeneration = 0
    private var resumedAtMillis: Int64?
    private let now: () -> Date
    private let scheduleBackgroundRefresh: (Bool) throws -> Void
    private var events: [CalendarEvent] = []
    private var storageHealthy = false
    private var foreground = false
    private var finishSetupOnAlarmPromptReturn = false
    private var readGeneration = 0
    private var refreshTask: Task<Void, Never>?

    convenience init() {
        let system: (any SystemAlarmScheduling)?
        if #available(iOS 26.0, *) { system = DeviceSystemAlarms() } else { system = nil }
        let testNotification = DeviceTestNotification()
        self.init(reader: EventKitCalendarReader(), settingsStore: DeviceSettings(), systemAlarms: system, scheduleTestNotification: { try await testNotification.schedule() },
                  cancelTestNotification: testNotification.cancel,
                  scheduleBackgroundRefresh: DeviceCalendarRefresh.schedule,
                  readNotificationAccess: { await testNotification.access() },
                  requestNotificationAccess: { try await testNotification.requestAccess() })
    }

    init(
        reader: any CalendarReading,
        settingsStore: any SettingsPersisting,
        now: @escaping () -> Date = Date.init,
        systemAlarms: (any SystemAlarmScheduling)? = nil,
        scheduleTestNotification: @escaping () async throws -> Void = { throw AppIssue.notificationUnavailable },
        cancelTestNotification: @escaping () -> Void = {},
        scheduleBackgroundRefresh: @escaping (Bool) throws -> Void = { _ in },
        notificationPermissionSupported: Bool = { if #available(iOS 26.0, *) { return false }; return true }(),
        readNotificationAccess: @escaping () async -> NotificationAccess = { .notRequested },
        requestNotificationAccess: @escaping () async throws -> NotificationAccess = { throw AppIssue.notificationUnavailable }
    ) {
        self.systemAlarms = systemAlarms
        self.systemAlarmAccess = systemAlarms?.access ?? .unsupported
        self.scheduleTestNotification = scheduleTestNotification
        self.cancelTestNotification = cancelTestNotification
        self.notificationPermissionSupported = notificationPermissionSupported
        self.readNotificationAccess = readNotificationAccess
        self.requestNotificationPermission = requestNotificationAccess
        self.reader = reader
        self.settingsStore = settingsStore
        self.now = now
        self.scheduleBackgroundRefresh = scheduleBackgroundRefresh
        reloadSettings()
    }

    var selectedCount: Int { settings.calendars.values.filter(\.enabled).count }

    var canContinueSetup: Bool {
        guard storageHealthy else { return false }
        switch settings.setupStage {
        case .calendars: return !loading && access == .allowed && selectedCount > 0
        default: return true
        }
    }

    func reloadSettings() {
        do {
            settings = try settingsStore.load()
            storageHealthy = true
            issue = nil
        } catch {
            storageHealthy = false
            issue = .storageUnavailable
        }
    }

    @discardableResult
    func change(reschedule: Bool = true, _ transform: (inout AppSettings) -> Void) -> Bool {
        guard storageHealthy else { issue = .storageUnavailable; return false }
        var updated = settings
        transform(&updated)
        if updated == settings {
            if reschedule { rebuildAlerts() }
            return true
        }
        let previousCalendars = settings.calendars
        let calendarIds = Set(previousCalendars.keys).union(updated.calendars.keys)
        let changedFilters = Set(calendarIds.filter {
            previousCalendars[$0]?.eventFilters != updated.calendars[$0]?.eventFilters
        })
        do {
            try settingsStore.save(updated)
            if updated.setupStage != .capability { finishSetupOnAlarmPromptReturn = false }
            settings = updated
            if !changedFilters.isEmpty {
                readGeneration += 1
                events.removeAll { changedFilters.contains($0.calendarId) }
                alerts.removeAll { changedFilters.contains($0.event.calendarId) }
            }
            if updated.calendars != previousCalendars { scheduleCalendarRefresh() }
            if issue == .storageUnavailable { issue = nil }
            if reschedule { rebuildAlerts() }
            return true
        } catch {
            issue = .storageUnavailable
            return false
        }
    }

    func changeCalendar(_ id: String, _ transform: (inout CalendarPreference) -> Void) {
        change {
            var preference = $0.preference(for: id)
            transform(&preference)
            $0.calendars[id] = preference
        }
        refreshTask?.cancel()
        refreshTask = Task { await refresh() }
    }

    func previewEventFilters(calendarId: String, filters: EventFilters) async throws -> EventFilterPreview {
        guard storageHealthy else { throw AppIssue.storageUnavailable }
        if let error = validateEventFilters(filters) { throw error }
        let generation = readGeneration
        let baseline = settings.preference(for: calendarId)
        let defaultTimes = settings.leadMinutes
        let start = now()
        let horizon = Double(schedulingHorizonMillis) / 1_000
        let snapshot = try await reader.read(calendarIds: [calendarId], from: start,
                                             until: start.addingTimeInterval(horizon))
        try Task.checkCancellation()
        guard generation == readGeneration,
              baseline == settings.preference(for: calendarId),
              defaultTimes == settings.leadMinutes else { throw CancellationError() }
        guard snapshot.access == .allowed else { throw AppIssue.calendarAccess }
        guard snapshot.calendars.contains(where: { $0.id == calendarId }) else { throw AppIssue.calendarUnavailable }
        let events = snapshot.events
        let timestamp = epochMillis(start)
        let work = Task.detached(priority: .userInitiated) {
            try eventFilterPreview(events: events, calendarId: calendarId, preference: baseline,
                                   defaultTimes: defaultTimes, filters: filters, nowMillis: timestamp)
        }
        let result = try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
        try Task.checkCancellation()
        guard generation == readGeneration,
              baseline == settings.preference(for: calendarId),
              defaultTimes == settings.leadMinutes else { throw CancellationError() }
        return result
    }

    func saveEventFilters(calendarId: String, filters: EventFilters) async throws {
        let baseline = settings.preference(for: calendarId)
        _ = try await previewEventFilters(calendarId: calendarId, filters: filters)
        try Task.checkCancellation()
        guard baseline == settings.preference(for: calendarId) else { throw CancellationError() }
        let saved = change { settings in
            var preference = settings.preference(for: calendarId)
            preference.eventFilters = filters == EventFilters() ? nil : filters
            settings.calendars[calendarId] = preference
        }
        guard saved else { throw AppIssue.storageUnavailable }
        refreshTask?.cancel()
        let task = Task { await refresh() }
        refreshTask = task
        await task.value
    }

    func advanceSetup() {
        guard canContinueSetup else { return }
        change(reschedule: false) {
            switch $0.setupStage {
            case .welcome: $0.setupStage = .calendars
            case .calendars: $0.setupStage = .timing
            case .timing: $0.setupStage = .capability
            case .capability: $0.setupStage = .complete
            default: break
            }
        }
    }

    func deferSetup() {
        change(reschedule: false) { $0.setupStage = .deferred }
    }

    func backSetup() {
        change {
            switch $0.setupStage {
            case .capability: $0.setupStage = .timing
            case .timing: $0.setupStage = .calendars
            default: $0.setupStage = .welcome
            }
        }
    }

    func requestCalendarAccess() async {
        loading = true
        defer { loading = false }
        do {
            access = try await reader.requestAccess()
            await refresh()
        } catch {
            await refresh()
            issue = .calendarAccess
        }
    }

    func scheduleCalendarRefresh() {
        do {
            try scheduleBackgroundRefresh(storageHealthy && selectedCount > 0 && (access == .allowed || access == .notRequested))
            backgroundRefreshUnavailable = false
        } catch {
            backgroundRefreshUnavailable = true
        }
    }

    func refreshInBackground() async {
        // Queue the next opportunity before reading, so expiration does not end refreshes.
        scheduleCalendarRefresh()
        guard !foreground, storageHealthy, selectedCount > 0, !Task.isCancelled else { return }
        await refresh()
    }

    func refresh() async {
        readGeneration += 1
        let generation = readGeneration
        loading = true
        defer {
            if generation == readGeneration {
                loading = false
                scheduleCalendarRefresh()
            }
        }
        guard !Task.isCancelled else { return }
        readSystemAlarmAccess()
        if notificationPermissionSupported {
            let permission = await readNotificationAccess()
            guard generation == readGeneration, !Task.isCancelled else { return }
            notificationAccess = permission
        }
        pruneExpiredQuickAlarms()
        let preferences = settings.calendars
        let start = now()
        let horizon = Double(schedulingHorizonMillis) / 1_000
        let selected = Set(settings.calendars.filter { $0.value.enabled }.keys)
        do {
            let snapshot = try await reader.read(calendarIds: selected, from: start, until: start.addingTimeInterval(horizon))
            guard generation == readGeneration, preferences == settings.calendars, !Task.isCancelled else { return }
            let rawEvents = snapshot.events
            let work = Task.detached(priority: .userInitiated) {
                prepareEventFilters(events: rawEvents, preferences: preferences)
            }
            let preparedEvents = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard generation == readGeneration, preferences == settings.calendars, !Task.isCancelled else { return }
            access = snapshot.access
            calendars = snapshot.calendars
            events = preparedEvents
            if access != .allowed {
                events = []
                ringing.removeAll { $0.alert != nil }
            }
            lastScan = start
            if issue == .calendarAccess || issue == .calendarUnavailable { issue = nil }
            let timestamp = epochMillis(start)
            change(reschedule: false) {
                $0.skipped = $0.skipped.filter { $0.value > timestamp }
                $0.consumed = $0.consumed.filter { $0.value > timestamp }
                $0.snoozes = $0.snoozes.filter { $0.value.dueMillis > timestamp - 259_200_000 }
            }
            rebuildAlerts()
            await waitForSystemAlarms()
        } catch is CancellationError {
            return
        } catch {
            guard generation == readGeneration, preferences == settings.calendars, !Task.isCancelled else { return }
            events = []
            alerts = []
            ringing.removeAll { $0.alert != nil }
            issue = (error as? AppIssue) ?? .calendarUnavailable
            queueSystemAlarms()
            await waitForSystemAlarms()
        }
    }

    func setForeground(_ active: Bool) {
        readGeneration += 1
        loading = false
        let becameActive = active && !foreground
        foreground = active
        refreshTask?.cancel()
        if active {
            if becameActive && finishSetupOnAlarmPromptReturn {
                finishSetupOnAlarmPromptReturn = false
                if settings.setupStage == .capability { advanceSetup() }
            }
            refreshTask = Task { await refresh() }
        } else {
            testPending = false
            stopAll()
            scheduleCalendarRefresh()
        }
    }

    func clearNotice() { notice = nil; undo = nil; undoMutation = nil }

    func setMasterPaused(_ paused: Bool) async {
        guard settings.masterPaused != paused else { return }
        let timestamp = epochMillis(now())
        guard change(reschedule: false, { settings in
            settings.masterPaused = paused
            // Retire delivery UUIDs without consuming their checkpoints.
            settings.systemAlarms = nil
            if !paused {
                settings.snoozes = settings.snoozes.filter { $0.value.dueMillis > timestamp }
            }
        }) else { return }
        systemRevision += 1
        if paused {
            stopAll()
            testGeneration += 1
            if systemAlarms == nil { cancelTestNotification() }
            else { testPending = false }
            do { try cancelPausedAlarms() }
            catch { issue = .systemAlarmUnavailable }
        } else {
            resumedAtMillis = timestamp
            // Discard the pre-resume plan before awaiting EventKit.
            events = []
            alerts = []
            if !quickAlarms.isEmpty { queueSystemAlarms() }
            await refresh()
        }
    }

    private func cancelPausedAlarms() throws {
        guard let systemAlarms else { return }
        systemPresentations.removeAll()
        let snapshots = try systemAlarms.snapshots()
        // A failure for one alarm must not leave the remaining alarms untouched.
        for snapshot in snapshots {
            do {
                if snapshot.alerting { try systemAlarms.stop(id: snapshot.id) }
                else { try systemAlarms.cancel(id: snapshot.id) }
            } catch {
                // A stop may race a system dismissal. Verify all remaining IDs below.
                if snapshot.alerting {
                    do { try systemAlarms.cancelIfPresent(id: snapshot.id) }
                    catch { issue = .systemAlarmUnavailable }
                }
            }
        }
        scheduledSystemAlarmCount = try systemAlarms.snapshots().count
        guard scheduledSystemAlarmCount == 0 else { throw AppIssue.systemAlarmUnavailable }
        if issue == .systemAlarmUnavailable { issue = nil }
    }

    var quickAlarms: [QuickAlarm] { settings.quickAlarms ?? [] }

    private func pruneExpiredQuickAlarms() {
        let timestamp = epochMillis(now())
        guard quickAlarms.contains(where: { $0.atMillis <= timestamp }) else { return }
        // A due AlarmKit delivery may still be ringing or awaiting a snooze action.
        let pending = Set((settings.systemAlarms ?? [:]).values.compactMap(\.quickID))
        change(reschedule: false) { settings in
            settings.quickAlarms?.removeAll { $0.atMillis <= timestamp && !pending.contains($0.id) }
        }
    }

    var agenda: [AgendaItem] {
        let timestamp = epochMillis(now())
        let quick = quickAlarms.filter { $0.atMillis > timestamp }.map(AgendaItem.quick)
        return (alerts.map(AgendaItem.calendar) + quick).sorted { $0.atMillis < $1.atMillis }
    }

    func saveQuickAlarm(_ id: String?, date: Date, label: String) -> String? {
        let time = epochMillis(date)
        guard time > epochMillis(now()) else { return "Choose a future date and time." }
        guard label.count <= 100 else { return "Use 100 characters or fewer." }
        if let id, !quickAlarms.contains(where: { $0.id == id }) { return "This alarm is no longer available." }
        let alarm = QuickAlarm(id: id ?? "quick-" + UUID().uuidString, atMillis: time,
                               label: label.trimmingCharacters(in: .whitespacesAndNewlines))
        guard change({ settings in
            settings.quickAlarms = quickAlarms.filter { $0.id != alarm.id } + [alarm]
            if settings.skipped[alarm.id] != nil { settings.skipped[alarm.id] = time }
            settings.systemAlarms = settings.systemAlarms?.filter { $0.value.quickID != alarm.id }
        }) else { return "Could not save this alarm. Try again." }
        undo = nil
        undoMutation = nil
        notice = id == nil ? "Quick alarm added." : "Quick alarm updated."
        return nil
    }

    func deleteQuickAlarm(_ id: String) -> Bool {
        guard change({ settings in
            settings.quickAlarms?.removeAll { $0.id == id }
            settings.skipped.removeValue(forKey: id)
            settings.systemAlarms = settings.systemAlarms?.filter { $0.value.quickID != id }
        }) else { return false }
        ringing.removeAll { $0.quick?.id == id }
        undo = nil
        undoMutation = nil
        notice = "Quick alarm deleted."
        return true
    }

    func setSkipped(_ alert: UpcomingAlert, skipped: Bool) {
        setSkipped(.calendar(alert), skipped: skipped)
    }

    func setSkipped(_ item: AgendaItem, skipped: Bool) {
        let key = item.id
        let expiry: Int64
        switch item {
        case .calendar(let alert): expiry = alert.checkpoint.beginMillis + 259_200_000
        case .quick(let alarm):
            guard quickAlarms.contains(alarm) else { return }
            expiry = alarm.atMillis
        }
        let saved = change {
            if skipped {
                $0.skipped[key] = expiry
                if case .quick = item {
                    $0.systemAlarms = $0.systemAlarms?.filter { $0.value.quickID != key }
                }
            } else { $0.skipped.removeValue(forKey: key) }
        }
        guard saved else { return }
        if skipped { removeRinging(checkpoint: key) }
        undo = skipped ? key : nil
        undoMutation = skipped ? .checkpoint(key) : nil
        notice = skipped ? "Alert turned off. Other alerts are unchanged." : "Alert restored if its time is still ahead."
    }

    func undoSkip() {
        guard undo != nil, let undoMutation else { return }
        let saved = change { settings in
            switch undoMutation {
            case .checkpoint(let checkpoint):
                settings.skipped.removeValue(forKey: checkpoint)
            case .occurrence(let identity, let snoozes):
                settings.occurrenceMutes?.removeValue(forKey: identity)
                settings.snoozes.merge(snoozes) { _, restored in restored }
            case .series(let identity, let snoozes):
                settings.seriesMutes?.remove(identity)
                settings.snoozes.merge(snoozes) { _, restored in restored }
            }
        }
        guard saved else { return }
        undo = nil
        self.undoMutation = nil
        notice = "Alert restored if its time is still ahead."
    }

    func offScope(for item: AgendaItem) -> AlarmOffScope? {
        switch item {
        case .quick(let alarm):
            return settings.skipped[alarm.id] == nil ? nil : .checkpoint
        case .calendar(let alert):
            if settings.skipped[alert.id] != nil { return .checkpoint }
            if isOccurrenceMuted(alert.event) { return .occurrence }
            if isSeriesMuted(alert.event) { return .series }
            return nil
        }
    }

    func isOccurrenceMuted(_ event: CalendarEvent) -> Bool {
        guard let expiry = settings.occurrenceMutes?[occurrenceMuteIdentity(event)] else { return false }
        return expiry > epochMillis(now())
    }

    func isSeriesMuted(_ event: CalendarEvent) -> Bool {
        guard let identity = seriesMuteIdentity(event) else { return false }
        return settings.seriesMutes?.contains(identity) == true
    }

    func setOccurrenceMuted(_ alert: UpcomingAlert, muted: Bool) {
        let event = alert.event
        let identity = occurrenceMuteIdentity(event)
        guard isOccurrenceMuted(event) != muted else { return }
        let (expiry, overflow) = event.endMillis.addingReportingOverflow(259_200_000)
        guard !overflow else { return }
        let removedSnoozes = settings.snoozes.filter { _, snooze in
            let checkpoint = snooze.checkpoint
            return occurrenceMuteIdentity(eventId: checkpoint.eventId, calendarId: checkpoint.calendarId,
                                          beginMillis: checkpoint.beginMillis) == identity
        }
        let saved = change { settings in
            if muted {
                var mutes = settings.occurrenceMutes ?? [:]
                mutes[identity] = expiry
                settings.occurrenceMutes = mutes
            } else {
                settings.occurrenceMutes?.removeValue(forKey: identity)
            }
            for (snoozeId, snooze) in removedSnoozes {
                if muted {
                    var cancelled = snooze
                    cancelled.cancelledByMute = true
                    settings.snoozes[snoozeId] = cancelled
                } else {
                    settings.snoozes.removeValue(forKey: snoozeId)
                }
            }
        }
        guard saved else { return }
        if muted { ringing.removeAll { $0.alert.map { occurrenceMuteIdentity($0.event) == identity } ?? false } }
        undo = muted ? "occurrence:\(identity)" : nil
        undoMutation = muted ? .occurrence(identity, snoozes: removedSnoozes) : nil
        notice = muted ? "Occurrence muted. Its pending snooze was cancelled." : "Occurrence unmuted."
    }

    func setSeriesMuted(_ alert: UpcomingAlert, muted: Bool) {
        let event = alert.event
        guard let identity = seriesMuteIdentity(event) else { return }
        let isCurrentlyMuted = settings.seriesMutes?.contains(identity) == true
        guard isCurrentlyMuted != muted else { return }
        let removedSnoozes = settings.snoozes.filter { _, snooze in
            snoozeMatchesSeries(snooze, identity: identity)
        }
        let saved = change { settings in
            var mutes = settings.seriesMutes ?? []
            if muted { mutes.insert(identity) } else { mutes.remove(identity) }
            settings.seriesMutes = mutes.isEmpty ? nil : mutes
            for (snoozeId, snooze) in removedSnoozes {
                if muted {
                    var cancelled = snooze
                    cancelled.cancelledByMute = true
                    settings.snoozes[snoozeId] = cancelled
                } else {
                    settings.snoozes.removeValue(forKey: snoozeId)
                }
            }
        }
        guard saved else { return }
        if muted { ringing.removeAll { $0.alert.map { seriesMuteIdentity($0.event) == identity } ?? false } }
        undo = muted ? "series:\(identity)" : nil
        undoMutation = muted ? .series(identity, snoozes: removedSnoozes) : nil
        notice = muted ? "This series is muted. Its pending snoozes were cancelled." : "Series unmuted."
    }

    func restoreOff(_ item: AgendaItem) {
        let saved = change { settings in
            settings.skipped.removeValue(forKey: item.id)
            if case .calendar(let alert) = item {
                settings.occurrenceMutes?.removeValue(forKey: occurrenceMuteIdentity(alert.event))
                let occurrence = occurrenceMuteIdentity(alert.event)
                let series = seriesMuteIdentity(alert.event)
                if let series { settings.seriesMutes?.remove(series) }
                if settings.seriesMutes?.isEmpty == true { settings.seriesMutes = nil }
                settings.snoozes = settings.snoozes.filter { _, snooze in
                    guard snooze.cancelledByMute == true else { return true }
                    let checkpoint = snooze.checkpoint
                    let matchesOccurrence = occurrenceMuteIdentity(eventId: checkpoint.eventId,
                        calendarId: checkpoint.calendarId, beginMillis: checkpoint.beginMillis) == occurrence
                    return !matchesOccurrence && !(series.map { snoozeMatchesSeries(snooze, identity: $0) } ?? false)
                }
            }
        }
        guard saved else { return }
        undo = nil
        undoMutation = nil
        notice = "Alert restored if its time is still ahead."
    }

    private func snoozeMatchesSeries(_ snooze: SnoozedCheckpoint, identity: String) -> Bool {
        if let storedIdentity = seriesMuteIdentity(calendarId: snooze.checkpoint.calendarId,
                                                   seriesId: snooze.seriesId) {
            return storedIdentity == identity
        }
        guard let current = events.first(where: {
            $0.eventId == snooze.checkpoint.eventId && $0.calendarId == snooze.checkpoint.calendarId
                && $0.beginMillis == snooze.checkpoint.beginMillis
        }) else { return false }
        return seriesMuteIdentity(current) == identity
    }

    func testAlarm() {
        guard !settings.masterPaused else { return }
        if systemAlarmAccess == .unsupported {
            guard !testPending else { return }
            testPending = true
            let generation = testGeneration
            Task {
                defer { testPending = false }
                do {
                    guard generation == testGeneration else { return }
                    try await scheduleTestNotification()
                    guard generation == testGeneration else { cancelTestNotification(); return }
                    if notificationPermissionSupported { notificationAccess = await readNotificationAccess() }
                    guard generation == testGeneration else { return }
                    if issue == .notificationPermissionDenied || issue == .notificationUnavailable { issue = nil }
                    notice = "Silent test notification scheduled for 5 seconds."
                } catch {
                    issue = (error as? AppIssue) ?? .notificationUnavailable
                }
            }
            return
        }
        guard systemAlarms?.access == .allowed else { return }
        if usesSystemAlarms {
            guard !testPending, !(settings.systemAlarms ?? [:]).contains(where: { $0.value.isTest }) else { return }
            let timestamp = epochMillis(now())
            let record = SystemAlarmRecord(checkpoint: nil, atMillis: timestamp + 5_000,
                                           expiresMillis: timestamp + 3_600_000, isSnooze: false)
            if change(reschedule: false, { $0.systemAlarms = ($0.systemAlarms ?? [:]).merging([UUID().uuidString: record]) { _, new in new } }) {
                testPending = true
                queueSystemAlarms()
            }
            return
        }
    }

    func requestNotificationAccess() async {
        guard notificationPermissionSupported else { return }
        do {
            notificationAccess = try await requestNotificationPermission()
            if notificationAccess == .allowed {
                if issue == .notificationPermissionDenied || issue == .notificationUnavailable { issue = nil }
            } else {
                issue = notificationAccess == .denied ? .notificationPermissionDenied : .notificationUnavailable
            }
        } catch is CancellationError {
            return
        } catch {
            notificationAccess = .unavailable
            issue = .notificationUnavailable
        }
    }

    func finish(_ deliveryId: UUID, snooze: Bool) {
        if settings.systemAlarms?[deliveryId.uuidString] != nil {
            Task {
                do { try await systemAlarmAction(id: deliveryId, snooze: snooze) }
                catch { issue = (error as? AppIssue) ?? .systemAlarmUnavailable }
            }
            return
        }
    }

    private func rebuildAlerts(reconcileSystem: Bool = true) {
        let timestamp = epochMillis(now())
        let expiredMuteIds = Set((settings.occurrenceMutes ?? [:]).compactMap { $0.value <= timestamp ? $0.key : nil })
        if !expiredMuteIds.isEmpty {
            guard change(reschedule: false, { settings in
                settings.occurrenceMutes = settings.occurrenceMutes?.filter { !expiredMuteIds.contains($0.key) }
                if settings.occurrenceMutes?.isEmpty == true { settings.occurrenceMutes = nil }
            }) else { return }
        }
        var filterFailed = false
        let planned: [AlertCheckpoint]
        do {
            let result = try checkedAlarmPlan(events: events, settings: settings, nowMillis: timestamp)
            planned = result.checkpoints
            filterFailed = result.filterError != nil
        } catch is CancellationError {
            return
        } catch {
            filterFailed = true
            planned = []
        }
        let meetings = planned.compactMap { alert -> UpcomingAlert? in
            guard settings.consumed[alert.identity] == nil,
                  let event = events.first(where: { $0.eventId == alert.eventId && $0.calendarId == alert.calendarId && $0.beginMillis == alert.beginMillis }) else { return nil }
            return UpcomingAlert(checkpoint: alert, event: event, atMillis: alert.originalAtMillis)
        }
        // Keep skipped snoozes visible for Undo. System reconciliation filters skipped IDs.
        var snoozes: [UpcomingAlert] = []
        var invalidSnoozeIds = Set<String>()
        for snooze in settings.snoozes.values where snooze.dueMillis >= timestamp {
            guard let event = events.first(where: {
                $0.eventId == snooze.checkpoint.eventId && $0.calendarId == snooze.checkpoint.calendarId
                    && $0.beginMillis == snooze.checkpoint.beginMillis
            }) else {
                invalidSnoozeIds.insert(snooze.checkpoint.identity)
                continue
            }
            if snooze.cancelledByMute == true {
                snoozes.append(UpcomingAlert(checkpoint: snooze.checkpoint, event: event,
                                             atMillis: snooze.dueMillis, isSnooze: true))
                continue
            }
            do {
                if try checkedValidateAlarm(snooze.checkpoint, current: event, settings: settings,
                                            nowMillis: timestamp) {
                    snoozes.append(UpcomingAlert(checkpoint: snooze.checkpoint, event: event,
                                                 atMillis: snooze.dueMillis, isSnooze: true))
                } else {
                    invalidSnoozeIds.insert(snooze.checkpoint.identity)
                }
            } catch is CancellationError {
                return
            } catch {
                filterFailed = true
                invalidSnoozeIds.insert(snooze.checkpoint.identity)
            }
        }
        if !invalidSnoozeIds.isEmpty {
            guard change(reschedule: false, { settings in
                settings.snoozes = settings.snoozes.filter { !invalidSnoozeIds.contains($0.key) }
            }) else { issue = .storageUnavailable; return }
        }
        alerts = (meetings + snoozes).sorted { $0.atMillis < $1.atMillis }
        if filterFailed, issue == nil || issue == .filterUnavailable { issue = .filterUnavailable }
        else if issue == .filterUnavailable { issue = nil }
        if reconcileSystem { queueSystemAlarms() }
    }

    private func removeRinging(checkpoint: String) {
        ringing.removeAll { $0.alert?.id == checkpoint || $0.quick?.id == checkpoint }
    }

    private func stopAll() {
        ringing = []
    }

}

extension AlarmAppModel {
    var usesSystemAlarms: Bool {
        systemAlarms != nil && (systemAlarmAccess == .allowed || !(settings.systemAlarms ?? [:]).isEmpty)
    }

    var alarmAvailability: String {
        switch systemAlarmAccess {
        case .allowed: return "Background and lock screen"
        case .notRequested: return "Allow alarms to enable sound"
        case .denied: return (settings.systemAlarms ?? [:]).isEmpty
            ? "Alarm permission denied · no sound" : "System alarm cleanup needed"
        case .unavailable: return "System alarms unavailable"
        case .unsupported: return "Sound requires iOS 26 or later"
        }
    }

    private func readSystemAlarmAccess() {
        let current = systemAlarms?.access ?? .unsupported
        if current != systemAlarmAccess { systemAlarmAccess = current }
    }

    func requestSystemAlarmAccess() async {
        guard let systemAlarms else { return }
        finishSetupOnAlarmPromptReturn = settings.setupStage == .capability && systemAlarmAccess == .notRequested
        do {
            systemAlarmAccess = try await systemAlarms.requestAccess()
            await refresh()
        } catch is CancellationError {
            return
        } catch {
            if foreground { finishSetupOnAlarmPromptReturn = false }
            issue = .systemAlarmUnavailable
        }
    }

    func observeSystemAlarms() async {
        guard let systemAlarms else { return }
        await systemAlarms.observe { [weak self] in await self?.refresh() }
    }

    private func queueSystemAlarms() {
        guard systemAlarms != nil else { return }
        systemRevision += 1
        guard systemTask == nil else { return }
        systemTask = Task { [weak self] in
            guard let self else { return }
            defer { systemTask = nil }
            var handled = -1
            while handled != systemRevision, !Task.isCancelled {
                handled = systemRevision
                do { try await reconcileSystemAlarms(revision: handled) }
                catch is CancellationError { return }
                catch { issue = (error as? AppIssue) ?? .systemAlarmUnavailable }
            }
        }
    }

    func waitForSystemAlarms() async {
        guard let task = systemTask else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func saveSystemRecords(_ records: [String: SystemAlarmRecord]) throws {
        guard change(reschedule: false, { $0.systemAlarms = records }) else { throw AppIssue.storageUnavailable }
    }

    private func reconcileSystemAlarms(revision: Int) async throws {
        guard let systemAlarms else { return }
        readSystemAlarmAccess()
        if settings.masterPaused { try cancelPausedAlarms(); return }
        let snapshots = try systemAlarms.snapshots()
        scheduledSystemAlarmCount = snapshots.count
        guard storageHealthy, systemAlarmAccess == .allowed else {
            testPending = false
            for snapshot in snapshots { try systemAlarms.cancelIfPresent(id: snapshot.id) }
            scheduledSystemAlarmCount = 0
            if storageHealthy { try saveSystemRecords([:]) }
            else { throw AppIssue.storageUnavailable }
            ringing.removeAll { delivery in snapshots.contains { $0.id == delivery.id } }
            rebuildAlerts(reconcileSystem: false)
            if issue == .systemAlarmUnavailable { issue = nil }
            return
        }
        let timestamp = epochMillis(now())
        var records = settings.systemAlarms ?? [:]
        // A missing confirmed alarm was stopped by the system/user. Never recreate it.
        for (key, record) in records {
            guard let id = UUID(uuidString: key) else { throw AppIssue.storageUnavailable }
            let current = snapshots.first { $0.id == id }
            if current?.alerting == true || (current == nil && (record.confirmed || record.atMillis <= timestamp)) {
                guard change(reschedule: false, { settings in
                    if current == nil, let id = record.quickID {
                        settings.systemAlarms?.removeValue(forKey: key)
                        settings.quickAlarms?.removeAll { $0.id == id && $0.atMillis == record.atMillis }
                    }
                    if let checkpoint = record.checkpoint {
                        settings.consumed[checkpoint.identity] = record.expiresMillis
                        if settings.snoozes[checkpoint.identity]?.dueMillis == record.atMillis {
                            settings.snoozes.removeValue(forKey: checkpoint.identity)
                        }
                    }
                }) else { throw AppIssue.storageUnavailable }
                if current == nil { records.removeValue(forKey: key) }
            }
        }
        try saveSystemRecords(records)
        rebuildAlerts(reconcileSystem: false)
        let enabled = storageHealthy && access == .allowed && systemAlarmAccess == .allowed
        let wanted = enabled ? alerts.filter {
            settings.skipped[$0.id] == nil && $0.atMillis < $0.event.endMillis
                && !isMuted($0.event, settings: settings, nowMillis: timestamp)
                && !($0.isSnooze && settings.snoozes[$0.id]?.cancelledByMute == true)
                && $0.atMillis > (resumedAtMillis ?? .min)
        } : []
        var desired: [String: SystemAlarmRecord] = [:]
        for alert in wanted {
            let existing = records.first { $0.value.checkpoint == alert.checkpoint && $0.value.atMillis == alert.atMillis }
            let key = existing?.key ?? UUID().uuidString
            desired[key] = existing?.value ?? SystemAlarmRecord(checkpoint: alert.checkpoint, atMillis: alert.atMillis,
                                                               expiresMillis: alert.event.endMillis + 259_200_000,
                                                               isSnooze: alert.isSnooze)
        }
        for alarm in quickAlarms where settings.skipped[alarm.id] == nil {
            let existing = records.first { $0.value.quickID == alarm.id && $0.value.atMillis == alarm.atMillis }
            if let existing, alarm.atMillis > timestamp || snapshots.contains(where: { $0.id.uuidString == existing.key }) {
                desired[existing.key] = existing.value
            } else if alarm.atMillis > timestamp {
                desired[UUID().uuidString] = SystemAlarmRecord(checkpoint: nil, atMillis: alarm.atMillis,
                    expiresMillis: alarm.atMillis + 3_600_000, isSnooze: alarm.isSnooze, quickID: alarm.id)
            }
        }
        // A quick action can launch the app before the first calendar read completes.
        let awaitingCalendar = lastScan == nil && access == .notRequested
            && issue != .calendarUnavailable && issue != .calendarAccess
        for (key, record) in records where record.expiresMillis > timestamp {
            if awaitingCalendar, record.checkpoint != nil {
                desired[key] = record
                continue
            }
            if record.isTest {
                if record.atMillis > timestamp || snapshots.contains(where: { $0.id.uuidString == key }) { desired[key] = record }
            } else if enabled, record.atMillis <= timestamp, let checkpoint = record.checkpoint,
                      snapshots.contains(where: { $0.id.uuidString == key }),
                      settings.skipped[checkpoint.identity] == nil {
                let current = events.first {
                    $0.eventId == checkpoint.eventId && $0.calendarId == checkpoint.calendarId
                        && $0.beginMillis == checkpoint.beginMillis
                }
                do {
                    if try checkedValidateAlarm(checkpoint, current: current, settings: settings,
                                                nowMillis: timestamp) {
                        desired[key] = record
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if issue == nil || issue == .filterUnavailable { issue = .filterUnavailable }
                }
            }
        }
        // Cancel obsolete and orphaned system alarms before publishing their removal.
        for snapshot in snapshots where desired[snapshot.id.uuidString] == nil {
            try systemAlarms.cancelIfPresent(id: snapshot.id)
        }
        scheduledSystemAlarmCount = try systemAlarms.snapshots().count
        try saveSystemRecords(desired)
        systemPresentations = systemPresentations.filter { desired[$0.key.uuidString] != nil }
        for (key, record) in desired.sorted(by: { $0.value.atMillis < $1.value.atMillis }) {
            try Task.checkCancellation()
            guard revision == systemRevision else { return }
            if awaitingCalendar, record.checkpoint != nil { continue }
            guard let id = UUID(uuidString: key) else { throw AppIssue.storageUnavailable }
            let event = record.checkpoint.flatMap { checkpoint in
                events.first { $0.eventId == checkpoint.eventId && $0.calendarId == checkpoint.calendarId && $0.beginMillis == checkpoint.beginMillis }
            }
            let quick = quickAlarms.first { $0.id == record.quickID }
            let title = quick?.title ?? event.map { $0.title.isEmpty ? "Calendar meeting" : $0.title } ?? "Calendar Alarm test"
            let snapshot = snapshots.first { $0.id == id }
            let sound = settings.sound
            let previous = systemPresentations[id]
            let changed = previous?.title != title || previous?.sound != sound
            // Only replace future alarms, never interrupt a ringing alarm.
            if snapshot == nil || (record.atMillis > timestamp && snapshot?.alerting == false && changed) {
                if snapshot != nil {
                    // AlarmKit rejects scheduling an already registered ID. Persist the retryable
                    // state before cancellation so an interrupted replacement is not consumed.
                    var pending = settings.systemAlarms ?? [:]
                    pending[key]?.confirmed = false
                    try saveSystemRecords(pending)
                    try systemAlarms.cancelIfPresent(id: id)
                }
                // The identifier is persisted before I/O, allowing crash recovery and cleanup.
                try await systemAlarms.schedule(id: id, atMillis: record.atMillis, title: title, sound: sound)
                // Pause may have retired this UUID while AlarmKit was scheduling it.
                guard !settings.masterPaused, settings.systemAlarms?[key] != nil else {
                    try systemAlarms.cancelIfPresent(id: id)
                    return
                }
                systemPresentations[id] = (title, sound)
                scheduledSystemAlarmCount = try systemAlarms.snapshots().count
                if Task.isCancelled {
                    try systemAlarms.cancelIfPresent(id: id)
                    try Task.checkCancellation()
                }
            }
            var confirmed = settings.systemAlarms ?? [:]
            confirmed[key]?.confirmed = true
            try saveSystemRecords(confirmed)
        }
        let active = try systemAlarms.snapshots()
        scheduledSystemAlarmCount = active.count
        testPending = (settings.systemAlarms ?? [:]).contains { $0.value.isTest && $0.value.atMillis > timestamp }
        if foreground {
            ringing = active.filter(\.alerting).compactMap { snapshot in
                guard let record = settings.systemAlarms?[snapshot.id.uuidString] else { return nil }
                let alert = record.checkpoint.flatMap { checkpoint in
                    events.first { $0.eventId == checkpoint.eventId && $0.calendarId == checkpoint.calendarId && $0.beginMillis == checkpoint.beginMillis }
                        .map { UpcomingAlert(checkpoint: checkpoint, event: $0, atMillis: record.atMillis, isSnooze: record.isSnooze) }
                }
                return RingingDelivery(id: snapshot.id, alert: alert, isTest: record.isTest,
                                       quick: quickAlarms.first { $0.id == record.quickID })
            }
        }
        if issue == .systemAlarmUnavailable { issue = nil }
    }

    func systemAlarmAction(id: UUID, snooze: Bool) async throws {
        do { try await performSystemAlarmAction(id: id, snooze: snooze) }
        catch {
            let failure = (error as? AppIssue) ?? .systemAlarmUnavailable
            issue = failure
            throw failure
        }
    }

    private func performSystemAlarmAction(id: UUID, snooze: Bool) async throws {
        guard let systemAlarms else { return }
        guard !settings.masterPaused, let record = settings.systemAlarms?[id.uuidString], record.atMillis <= epochMillis(now()) else { return }
        // Silence before storage or calendar work; the system may already have stopped it.
        do { try systemAlarms.stop(id: id) }
        catch {
            // A stop intent can run after AlarmKit already removed the alarm.
            if try systemAlarms.snapshots().contains(where: { $0.id == id }) { throw error }
        }
        ringing.removeAll { $0.id == id }
        let timestamp = epochMillis(now())
        let checkpointEvent = record.checkpoint.flatMap { checkpoint in
            events.first {
                $0.eventId == checkpoint.eventId && $0.calendarId == checkpoint.calendarId
                    && $0.beginMillis == checkpoint.beginMillis
            }
        }
        let canSnoozeCheckpoint: Bool
        if let checkpoint = record.checkpoint {
            canSnoozeCheckpoint = settings.skipped[checkpoint.identity] == nil
                && checkpointEvent.map { !isMuted($0, settings: settings, nowMillis: timestamp) } ?? true
        } else {
            canSnoozeCheckpoint = false
        }
        guard change(reschedule: false, { settings in
            settings.systemAlarms?.removeValue(forKey: id.uuidString)
            if let quickID = record.quickID {
                if let alarm = quickAlarms.first(where: { $0.id == quickID && $0.atMillis == record.atMillis }) {
                    settings.quickAlarms?.removeAll { $0.id == quickID }
                    if snooze, settings.skipped[quickID] == nil {
                        settings.quickAlarms?.append(QuickAlarm(id: quickID, atMillis: timestamp + 60_000,
                                                               label: alarm.label, isSnooze: true))
                    }
                }
            } else if let checkpoint = record.checkpoint {
                settings.consumed[checkpoint.identity] = record.expiresMillis
                settings.snoozes.removeValue(forKey: checkpoint.identity)
                if snooze, canSnoozeCheckpoint, settings.skipped[checkpoint.identity] == nil {
                    settings.snoozes[checkpoint.identity] = SnoozedCheckpoint(
                        checkpoint: checkpoint, dueMillis: timestamp + 60_000,
                        seriesId: checkpointEvent?.seriesId
                    )
                }
            } else if snooze {
                settings.systemAlarms?[UUID().uuidString] = SystemAlarmRecord(checkpoint: nil, atMillis: timestamp + 60_000,
                                                                            expiresMillis: timestamp + 3_600_000, isSnooze: true)
            }
        }) else { throw AppIssue.storageUnavailable }
        if record.quickID != nil {
            rebuildAlerts()
            await waitForSystemAlarms()
            if let issue, issue == .systemAlarmUnavailable || issue == .storageUnavailable { throw issue }
            return
        }
        systemRevision += 1
        await refresh()
        if let issue { throw issue }
    }
}

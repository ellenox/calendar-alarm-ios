import Combine
import Foundation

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
    private var systemTitles: [UUID: String] = [:]
    private var systemRevision = 0
    private var systemTask: Task<Void, Never>?

    private let reader: any CalendarReading
    private let settingsStore: any SettingsPersisting
    private let scheduleTestNotification: () async throws -> Void
    private let now: () -> Date
    private let scheduleBackgroundRefresh: (Bool) throws -> Void
    private var events: [CalendarEvent] = []
    private var storageHealthy = false
    private var foreground = false
    private var readGeneration = 0
    private var refreshTask: Task<Void, Never>?

    convenience init() {
        let system: (any SystemAlarmScheduling)?
        if #available(iOS 26.0, *) { system = DeviceSystemAlarms() } else { system = nil }
        let testNotification = DeviceTestNotification()
        self.init(reader: EventKitCalendarReader(), settingsStore: DeviceSettings(), systemAlarms: system, scheduleTestNotification: { try await testNotification.schedule() },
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
        scheduleBackgroundRefresh: @escaping (Bool) throws -> Void = { _ in },
        notificationPermissionSupported: Bool = { if #available(iOS 26.0, *) { return false }; return true }(),
        readNotificationAccess: @escaping () async -> NotificationAccess = { .notRequested },
        requestNotificationAccess: @escaping () async throws -> NotificationAccess = { throw AppIssue.notificationUnavailable }
    ) {
        self.systemAlarms = systemAlarms
        self.systemAlarmAccess = systemAlarms?.access ?? .unsupported
        self.scheduleTestNotification = scheduleTestNotification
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
        do {
            try settingsStore.save(updated)
            settings = updated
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

    func advanceSetup() {
        guard canContinueSetup else { return }
        change {
            switch $0.setupStage {
            case .welcome: $0.setupStage = .calendars
            case .calendars: $0.setupStage = .timing
            case .timing: $0.setupStage = .capability
            case .capability: $0.setupStage = .complete
            default: break
            }
        }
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
        if notificationPermissionSupported {
            let permission = await readNotificationAccess()
            guard generation == readGeneration, !Task.isCancelled else { return }
            notificationAccess = permission
        }
        let preferences = settings.calendars
        let start = now()
        let horizon = Double(schedulingHorizonMillis) / 1_000
        let selected = Set(settings.calendars.filter { $0.value.enabled }.keys)
        do {
            let snapshot = try await reader.read(calendarIds: selected, from: start, until: start.addingTimeInterval(horizon))
            guard generation == readGeneration, preferences == settings.calendars, !Task.isCancelled else { return }
            access = snapshot.access
            calendars = snapshot.calendars
            events = snapshot.events
            if access != .allowed {
                events = []
                stopAll()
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
            stopAll()
            issue = (error as? AppIssue) ?? .calendarUnavailable
            queueSystemAlarms()
            await waitForSystemAlarms()
        }
    }

    func setForeground(_ active: Bool) {
        readGeneration += 1
        loading = false
        foreground = active
        refreshTask?.cancel()
        if active {
            refreshTask = Task { await refresh() }
        } else {
            testPending = false
            stopAll()
            scheduleCalendarRefresh()
        }
    }

    func clearNotice() { notice = nil; undo = nil }

    func setSkipped(_ alert: UpcomingAlert, skipped: Bool) {
        let key = alert.id
        let saved = change {
            if skipped { $0.skipped[key] = alert.checkpoint.beginMillis + 259_200_000 }
            else { $0.skipped.removeValue(forKey: key) }
            $0.snoozes.removeValue(forKey: key)
        }
        guard saved else { return }
        if skipped { removeRinging(checkpoint: key) }
        undo = skipped && !alert.isSnooze ? key : nil
        notice = skipped ? "Alert turned off. Other alerts are unchanged." : "Alert restored if its time is still ahead."
    }

    func undoSkip() {
        guard let key = undo else { return }
        change { $0.skipped.removeValue(forKey: key) }
        undo = nil
        notice = "Alert restored if its time is still ahead."
    }

    func testAlarm() {
        if systemAlarmAccess == .unsupported {
            guard !testPending else { return }
            testPending = true
            Task {
                defer { testPending = false }
                do {
                    try await scheduleTestNotification()
                    if notificationPermissionSupported { notificationAccess = await readNotificationAccess() }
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
            guard !testPending, !(settings.systemAlarms ?? [:]).contains(where: { $0.value.checkpoint == nil }) else { return }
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
        let planned = alarmPlan(events: events, settings: settings, nowMillis: timestamp)
        let meetings = planned.compactMap { alert -> UpcomingAlert? in
            guard settings.consumed[alert.identity] == nil,
                  let event = events.first(where: { $0.eventId == alert.eventId && $0.calendarId == alert.calendarId && $0.beginMillis == alert.beginMillis }) else { return nil }
            return UpcomingAlert(checkpoint: alert, event: event, atMillis: alert.originalAtMillis)
        }
        let snoozes = settings.snoozes.values.compactMap { snooze -> UpcomingAlert? in
            guard snooze.dueMillis >= timestamp,
                  let event = events.first(where: { $0.eventId == snooze.checkpoint.eventId && $0.calendarId == snooze.checkpoint.calendarId && $0.beginMillis == snooze.checkpoint.beginMillis }),
                  validateAlarm(snooze.checkpoint, current: event, settings: settings, nowMillis: timestamp) else { return nil }
            return UpcomingAlert(checkpoint: snooze.checkpoint, event: event, atMillis: snooze.dueMillis, isSnooze: true)
        }
        alerts = (meetings + snoozes).sorted { $0.atMillis < $1.atMillis }
        if reconcileSystem { queueSystemAlarms() }
    }

    private func removeRinging(checkpoint: String) {
        ringing.removeAll { $0.alert?.id == checkpoint }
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

    func requestSystemAlarmAccess() async {
        guard let systemAlarms else { return }
        do {
            systemAlarmAccess = try await systemAlarms.requestAccess()
            await refresh()
        } catch {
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
        systemAlarmAccess = systemAlarms.access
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
        let wanted = enabled ? alerts.filter { settings.skipped[$0.id] == nil && $0.atMillis < $0.event.endMillis } : []
        var desired: [String: SystemAlarmRecord] = [:]
        for alert in wanted {
            let existing = records.first { $0.value.checkpoint == alert.checkpoint && $0.value.atMillis == alert.atMillis }
            let key = existing?.key ?? UUID().uuidString
            desired[key] = existing?.value ?? SystemAlarmRecord(checkpoint: alert.checkpoint, atMillis: alert.atMillis,
                                                               expiresMillis: alert.event.endMillis + 259_200_000,
                                                               isSnooze: alert.isSnooze)
        }
        for (key, record) in records where record.expiresMillis > timestamp {
            if record.checkpoint == nil {
                if record.atMillis > timestamp || snapshots.contains(where: { $0.id.uuidString == key }) { desired[key] = record }
            } else if enabled, record.atMillis <= timestamp, let checkpoint = record.checkpoint,
                      snapshots.contains(where: { $0.id.uuidString == key }),
                      settings.skipped[checkpoint.identity] == nil,
                      validateAlarm(checkpoint, current: events.first { $0.eventId == checkpoint.eventId && $0.calendarId == checkpoint.calendarId && $0.beginMillis == checkpoint.beginMillis },
                                    settings: settings, nowMillis: timestamp) {
                desired[key] = record
            }
        }
        // Cancel obsolete and orphaned system alarms before publishing their removal.
        for snapshot in snapshots where desired[snapshot.id.uuidString] == nil {
            try systemAlarms.cancelIfPresent(id: snapshot.id)
        }
        scheduledSystemAlarmCount = try systemAlarms.snapshots().count
        try saveSystemRecords(desired)
        systemTitles = systemTitles.filter { desired[$0.key.uuidString] != nil }
        for (key, record) in desired.sorted(by: { $0.value.atMillis < $1.value.atMillis }) {
            try Task.checkCancellation()
            guard revision == systemRevision else { return }
            guard let id = UUID(uuidString: key) else { throw AppIssue.storageUnavailable }
            let event = record.checkpoint.flatMap { checkpoint in
                events.first { $0.eventId == checkpoint.eventId && $0.calendarId == checkpoint.calendarId && $0.beginMillis == checkpoint.beginMillis }
            }
            let title = event.map { $0.title.isEmpty ? "Calendar meeting" : $0.title } ?? "Calendar Alarm test"
            let snapshot = snapshots.first { $0.id == id }
            // Update future presentation after renames/relaunch, without replacing a ringing alarm.
            if snapshot == nil || (record.atMillis > timestamp && snapshot?.alerting == false && systemTitles[id] != title) {
                if snapshot != nil {
                    // AlarmKit rejects scheduling an already registered ID. Persist the retryable
                    // state before cancellation so an interrupted replacement is not consumed.
                    var pending = settings.systemAlarms ?? [:]
                    pending[key]?.confirmed = false
                    try saveSystemRecords(pending)
                    try systemAlarms.cancelIfPresent(id: id)
                }
                // The identifier is persisted before I/O, allowing crash recovery and cleanup.
                try await systemAlarms.schedule(id: id, atMillis: record.atMillis, title: title)
                systemTitles[id] = title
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
        testPending = (settings.systemAlarms ?? [:]).contains { $0.value.checkpoint == nil && $0.value.atMillis > timestamp }
        if foreground {
            ringing = active.filter(\.alerting).compactMap { snapshot in
                guard let record = settings.systemAlarms?[snapshot.id.uuidString] else { return nil }
                let alert = record.checkpoint.flatMap { checkpoint in
                    events.first { $0.eventId == checkpoint.eventId && $0.calendarId == checkpoint.calendarId && $0.beginMillis == checkpoint.beginMillis }
                        .map { UpcomingAlert(checkpoint: checkpoint, event: $0, atMillis: record.atMillis, isSnooze: record.isSnooze) }
                }
                return RingingDelivery(id: snapshot.id, alert: alert)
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
        guard let record = settings.systemAlarms?[id.uuidString], record.atMillis <= epochMillis(now()) else { return }
        // Silence before storage or calendar work; the system may already have stopped it.
        do { try systemAlarms.stop(id: id) }
        catch {
            // A stop intent can run after AlarmKit already removed the alarm.
            if try systemAlarms.snapshots().contains(where: { $0.id == id }) { throw error }
        }
        ringing.removeAll { $0.id == id }
        let timestamp = epochMillis(now())
        guard change(reschedule: false, { settings in
            settings.systemAlarms?.removeValue(forKey: id.uuidString)
            if let checkpoint = record.checkpoint {
                settings.consumed[checkpoint.identity] = record.expiresMillis
                settings.snoozes.removeValue(forKey: checkpoint.identity)
                if snooze {
                    settings.snoozes[checkpoint.identity] = SnoozedCheckpoint(checkpoint: checkpoint, dueMillis: timestamp + 60_000)
                }
            } else if snooze {
                settings.systemAlarms?[UUID().uuidString] = SystemAlarmRecord(checkpoint: nil, atMillis: timestamp + 60_000,
                                                                            expiresMillis: timestamp + 3_600_000, isSnooze: true)
            }
        }) else { throw AppIssue.storageUnavailable }
        systemRevision += 1
        await refresh()
        if let issue { throw issue }
    }
}

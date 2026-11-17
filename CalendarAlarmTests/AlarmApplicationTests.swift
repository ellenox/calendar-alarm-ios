import XCTest
import UserNotifications
@testable import CalendarAlarm

actor TestCalendarReader: CalendarReading {
    var snapshot: CalendarRead

    init(_ snapshot: CalendarRead) { self.snapshot = snapshot }
    func set(_ snapshot: CalendarRead) { self.snapshot = snapshot }
    func requestAccess() async throws -> CalendarAccess { snapshot.access }
    func read(calendarIds: Set<String>, from: Date, until: Date) async throws -> CalendarRead { snapshot }
}

final class AlarmApplicationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @MainActor
    func testFinishSetupAfterAlarmAuthorizationDoesNotWaitForCalendarRefresh() async {
        let (template, _, alert, _) = makeDelivery()
        var settings = template.settings
        settings.setupStage = .capability
        let store = TestSettings(settings)
        let reader = PausedRefreshReader(event: alert.event)
        let model = AlarmAppModel(reader: reader, settingsStore: store,
                                  now: { [now] in now }, systemAlarms: RecordingSystemAlarms())
        let authorization = Task { await model.requestSystemAlarmAccess() }
        await reader.waitForQuery()
        XCTAssertEqual(model.systemAlarmAccess, .allowed)
        XCTAssertTrue(model.loading)
        XCTAssertTrue(model.canContinueSetup)
        model.advanceSetup()
        XCTAssertEqual(model.settings.setupStage, .complete)
        XCTAssertEqual(store.value.setupStage, .complete)
        await reader.releaseQuery()
        await authorization.value
    }

    @MainActor
    func testCalendarsAreNotSelectedAutomatically() async {
        let reader = TestCalendarReader(CalendarRead(access: .allowed, calendars: [sampleCalendar]))
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(AppSettings()))
        await model.refresh()
        XCTAssertEqual(model.calendars.count, 1)
        XCTAssertEqual(model.selectedCount, 0)
        XCTAssertTrue(model.alerts.isEmpty)
    }

    @MainActor
    func testBackgroundRefreshUpdatesChangedEventsWithoutAudio() async {
        let (model, reader, alert, _) = makeDelivery()
        await model.refreshInBackground()
        XCTAssertEqual(model.alerts.count, 1)
        let moved = CalendarEvent(eventId: alert.event.eventId, calendarId: alert.event.calendarId,
                                  beginMillis: alert.event.beginMillis + 600_000,
                                  endMillis: alert.event.endMillis + 600_000, title: "Invented moved review")
        await reader.set(CalendarRead(access: .allowed, events: [moved]))
        await model.refreshInBackground()
        XCTAssertEqual(model.alerts.first?.event.beginMillis, moved.beginMillis)
        await reader.set(CalendarRead(access: .allowed))
        await model.refreshInBackground()
        XCTAssertTrue(model.alerts.isEmpty)

        XCTAssertTrue(model.ringing.isEmpty)
        XCTAssertTrue(model.settings.consumed.isEmpty)
    }

    @MainActor
    func testCancelledBackgroundRefreshDiscardsSnapshot() async {
        let (template, _, alert, _) = makeDelivery()
        let reader = PausedRefreshReader(event: alert.event)
        var requests: [Bool] = []
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now },
                                  scheduleBackgroundRefresh: { requests.append($0) })
        let task = Task { await model.refreshInBackground() }
        await reader.waitForQuery()
        XCTAssertEqual(requests, [true])
        task.cancel()
        await reader.releaseQuery()
        await task.value
        XCTAssertNil(model.lastScan)
        XCTAssertTrue(model.alerts.isEmpty)
        XCTAssertNil(model.issue)
        XCTAssertFalse(model.loading)

        XCTAssertTrue(model.ringing.isEmpty)
    }

    @MainActor
    func testInactivityTransitionDiscardsBackgroundSnapshot() async {
        let (template, _, alert, _) = makeDelivery()
        let reader = PausedRefreshReader(event: alert.event)
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now })
        let task = Task { await model.refreshInBackground() }
        await reader.waitForQuery()
        model.setForeground(false)
        await reader.releaseQuery()
        await task.value
        XCTAssertNil(model.lastScan)

        XCTAssertTrue(model.ringing.isEmpty)
    }

    @MainActor
    func testRefreshSchedulesRetryAndRevocationCancelsIt() async {
        let (template, reader, _, _) = makeDelivery()
        var requests: [Bool] = []
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now }, scheduleBackgroundRefresh: { requests.append($0) })
        await model.refreshInBackground()
        XCTAssertEqual(requests, [true, true])
        await reader.set(CalendarRead(access: .denied))
        await model.refreshInBackground()
        XCTAssertEqual(requests.last, false)
        XCTAssertEqual(model.access, .denied)
        XCTAssertTrue(model.alerts.isEmpty)

        XCTAssertTrue(model.ringing.isEmpty)
    }

    @MainActor
    func testSchedulingFailureIsVisibleAndCanRecover() {
        let (template, reader, _, _) = makeDelivery()
        var fail = true
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  scheduleBackgroundRefresh: { _ in
            if fail { throw AppIssue.calendarUnavailable }
        })
        model.scheduleCalendarRefresh()
        XCTAssertTrue(model.backgroundRefreshUnavailable)
        fail = false
        model.scheduleCalendarRefresh()
        XCTAssertFalse(model.backgroundRefreshUnavailable)
        model.change { $0.calendars = [:] }
        XCTAssertEqual(model.selectedCount, 0)
    }

    @MainActor
    func testBackgroundResultWithChangedSelectionIsDiscarded() async {
        let (template, _, alert, _) = makeDelivery()
        let reader = PausedRefreshReader(event: alert.event)
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings))
        let task = Task { await model.refreshInBackground() }
        await reader.waitForQuery()
        model.change { $0.calendars = [:] }
        await reader.releaseQuery()
        await task.value
        XCTAssertNil(model.lastScan)
        XCTAssertTrue(model.alerts.isEmpty)
    }

    @MainActor
    func testBackgroundRefreshSkipsUnselectedCalendars() async {
        // A reader that never completes would hang if the selection guard allowed a query.
        let reader = PausedRefreshReader(event: CalendarEvent(eventId: "invented", calendarId: "work",
                                                              beginMillis: 0, endMillis: 1, title: "Invented"))
        let unselected = AlarmAppModel(reader: reader, settingsStore: TestSettings(AppSettings()))
        await unselected.refreshInBackground()
        XCTAssertNil(unselected.lastScan)

        XCTAssertTrue(unselected.ringing.isEmpty)
    }

    @MainActor
    func testSystemPresentationUsesEventNameAndRefreshesRenames() async throws {
        let (template, reader, alert, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        system.rejectExistingID = true
        var instant = now.addingTimeInterval(-1)
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { instant }, systemAlarms: system)
        await model.refresh()
        let first = try XCTUnwrap(system.scheduled.first)
        XCTAssertEqual(first.title, alert.event.title)
        let renamed = CalendarEvent(eventId: alert.event.eventId, calendarId: alert.event.calendarId,
                                    beginMillis: alert.event.beginMillis, endMillis: alert.event.endMillis,
                                    title: "Invented renamed planning")
        model.setForeground(true)
        await reader.set(CalendarRead(access: .allowed, events: [renamed]))
        await model.refresh()
        XCTAssertEqual(system.scheduled.last?.id, first.id)
        XCTAssertEqual(system.scheduled.last?.title, renamed.title)
        instant = now
        system.active = [SystemAlarmSnapshot(id: first.id, alerting: true)]
        await model.refresh()
        XCTAssertEqual(model.ringing.first?.alert?.event.title, renamed.title)
    }

    @MainActor
    func testSystemPresentationFallsBackForUntitledEvent() async {
        let (template, reader, alert, _) = makeDelivery()
        let untitled = CalendarEvent(eventId: alert.event.eventId, calendarId: alert.event.calendarId,
                                     beginMillis: alert.event.beginMillis, endMillis: alert.event.endMillis, title: "")
        await reader.set(CalendarRead(access: .allowed, events: [untitled]))
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await model.refresh()
        XCTAssertEqual(system.scheduled.first?.title, "Calendar meeting")
    }

    @MainActor
    func testSystemDeliveryReconcilesChangesAndOwnsForegroundSound() async {
        let (template, reader, alert, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await model.refresh()
        XCTAssertEqual(system.scheduled.count, 1)
        let first = system.scheduled[0]
        await model.refresh()
        XCTAssertEqual(system.scheduled.count, 1)
        model.setForeground(true)


        XCTAssertTrue(model.ringing.isEmpty)
        model.setForeground(false)
        XCTAssertTrue(system.active.contains(where: { $0.id == first.id }))
        var cancelled = alert.event
        cancelled.cancelled = true
        await reader.set(CalendarRead(access: .allowed, events: [cancelled]))
        await model.refreshInBackground()
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertTrue(model.settings.systemAlarms?.isEmpty ?? true)
    }

    @MainActor
    func testSystemDeclinedAndDeletedOccurrencesAreCancelled() async {
        let (template, reader, alert, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await model.refresh()
        var declined = alert.event
        declined.declined = true
        await reader.set(CalendarRead(access: .allowed, events: [declined]))
        await model.refreshInBackground()
        XCTAssertTrue(system.active.isEmpty)
        await reader.set(CalendarRead(access: .allowed, events: [alert.event]))
        await model.refreshInBackground()
        XCTAssertEqual(system.active.count, 1)
        await reader.set(CalendarRead(access: .allowed))
        await model.refreshInBackground()
        XCTAssertTrue(system.active.isEmpty)
    }

    @MainActor
    func testSystemSkipCancelsOnlyChosenCheckpointAndUndoRestoresIt() async throws {
        let (template, reader, _, _) = makeDelivery()
        var settings = template.settings
        settings.leadMinutes = [1, 10]
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(settings),
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await model.refresh()
        XCTAssertEqual(system.active.count, 2)
        let alert = try XCTUnwrap(model.alerts.first)
        model.setSkipped(alert, skipped: true)
        await model.waitForSystemAlarms()
        XCTAssertEqual(system.active.count, 1)
        model.undoSkip()
        await model.waitForSystemAlarms()
        XCTAssertEqual(system.active.count, 2)
    }

    @MainActor
    func testTurningOffAlarmAcceptsCancellationErrorOnlyWhenAlarmIsGone() async throws {
        let (template, reader, _, _) = makeDelivery()
        var settings = template.settings
        settings.leadMinutes = [1, 10]
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(settings),
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await model.refresh()
        let alert = try XCTUnwrap(model.alerts.first)
        system.failCancelAfterRemoval = true
        model.setSkipped(alert, skipped: true)
        await model.waitForSystemAlarms()
        XCTAssertNil(model.issue)
        XCTAssertEqual(system.active.count, 1)
        XCTAssertEqual(model.settings.systemAlarms?.count, 1)
        XCTAssertNotNil(model.settings.skipped[alert.id])
        XCTAssertNil(model.settings.consumed[alert.id])
        model.undoSkip()
        await model.waitForSystemAlarms()
        XCTAssertEqual(system.active.count, 2)
        XCTAssertNil(model.issue)
    }

    @MainActor
    func testTurningOffAlarmKeepsCancellationFailureVisibleUntilRetrySucceeds() async throws {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await model.refresh()
        let alert = try XCTUnwrap(model.alerts.first)
        system.failCancel = true
        model.setSkipped(alert, skipped: true)
        await model.waitForSystemAlarms()
        XCTAssertEqual(model.issue, .systemAlarmUnavailable)
        XCTAssertEqual(system.active.count, 1)
        XCTAssertEqual(model.settings.systemAlarms?.count, 1)
        system.failCancel = false
        await model.refresh()
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertTrue(model.settings.systemAlarms?.isEmpty ?? false)
        XCTAssertNil(model.issue)
    }

    @MainActor
    func testRelaunchReplacesExistingSystemPresentationWithoutSchedulingDuplicateID() async {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        let store = TestSettings(template.settings)
        let first = AlarmAppModel(reader: reader, settingsStore: store,
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await first.refresh()
        let ids = system.active.map(\.id)
        system.rejectExistingID = true
        let relaunched = AlarmAppModel(reader: reader, settingsStore: store,
                                       now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await relaunched.refresh()
        XCTAssertNil(relaunched.issue)
        XCTAssertEqual(system.active.map(\.id), ids)
        XCTAssertEqual(system.scheduled.count, 2)
        XCTAssertTrue(relaunched.settings.systemAlarms?.values.allSatisfy(\.confirmed) ?? false)
        await relaunched.refresh()
        XCTAssertEqual(system.scheduled.count, 2)
    }

    @MainActor
    func testFailedSystemPresentationReplacementRemainsRetryableAfterRelaunch() async {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        system.rejectExistingID = true
        let store = TestSettings(template.settings)
        let first = AlarmAppModel(reader: reader, settingsStore: store,
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await first.refresh()
        let ids = system.active.map(\.id)
        system.failSchedule = true
        let replacing = AlarmAppModel(reader: reader, settingsStore: store,
                                      now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await replacing.refresh()
        XCTAssertEqual(replacing.issue, .systemAlarmUnavailable)
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertEqual(replacing.settings.systemAlarms?.count, 1)
        XCTAssertTrue(replacing.settings.systemAlarms?.values.allSatisfy { !$0.confirmed } ?? false)
        XCTAssertTrue(replacing.settings.consumed.isEmpty)
        system.failSchedule = false
        let retry = AlarmAppModel(reader: reader, settingsStore: store,
                                   now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await retry.refresh()
        XCTAssertNil(retry.issue)
        XCTAssertEqual(system.active.map(\.id), ids)
        XCTAssertTrue(retry.settings.consumed.isEmpty)
        XCTAssertTrue(retry.settings.systemAlarms?.values.allSatisfy(\.confirmed) ?? false)
    }

    @MainActor
    func testSystemSchedulingFailureNeverFallsBackToDuplicateAudio() async {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        system.failSchedule = true
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await model.refresh()
        XCTAssertEqual(model.issue, .systemAlarmUnavailable)

        XCTAssertTrue(model.ringing.isEmpty)
        XCTAssertEqual(model.settings.systemAlarms?.count, 1)
        system.failSchedule = false
        await model.refresh()
        XCTAssertEqual(system.active.count, 1)
        XCTAssertNil(model.issue)


        XCTAssertTrue(model.ringing.isEmpty)
    }

    @MainActor
    func testSystemSnoozeSilencesAndStaleActionsCannotCancelReplacement() async throws {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        var instant = now.addingTimeInterval(-1)
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { instant }, systemAlarms: system)
        await model.refresh()
        let original = try XCTUnwrap(system.active.first)
        system.active = [SystemAlarmSnapshot(id: original.id, alerting: true)]
        instant = now
        await model.refresh()
        XCTAssertTrue(model.ringing.isEmpty)
        try await model.systemAlarmAction(id: original.id, snooze: true)
        XCTAssertFalse(system.active.contains(where: { $0.id == original.id }))
        let replacement = try XCTUnwrap(system.active.first)
        XCTAssertNotEqual(replacement.id, original.id)
        XCTAssertEqual(system.scheduled.last?.atMillis, epochMillis(now) + 60_000)
        try await model.systemAlarmAction(id: original.id, snooze: false)
        XCTAssertEqual(system.active.first?.id, replacement.id)

        XCTAssertTrue(model.ringing.isEmpty)
    }

    @MainActor
    func testRelaunchRecognizesCompletedSystemAlarmWithoutReplayingIt() async throws {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        let store = TestSettings(template.settings)
        let first = AlarmAppModel(reader: reader, settingsStore: store,
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await first.refresh()
        XCTAssertEqual(system.active.count, 1)
        system.active = []
        let relaunched = AlarmAppModel(reader: reader, settingsStore: store,
                                       now: { [now] in now }, systemAlarms: system)
        await relaunched.refresh()
        XCTAssertEqual(system.scheduled.count, 1)
        XCTAssertEqual(relaunched.settings.consumed.count, 1)
        XCTAssertTrue(relaunched.alerts.isEmpty)
    }

    @MainActor
    func testRevokedCalendarAccessCancelsSystemAlarms() async {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await model.refresh()
        await reader.set(CalendarRead(access: .denied))
        await model.refreshInBackground()
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertEqual(model.access, .denied)
    }

    @MainActor
    func testSystemCancellationFailurePreservesRecordsForRetry() async {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await model.refresh()
        system.failCancel = true
        await reader.set(CalendarRead(access: .allowed))
        await model.refresh()
        XCTAssertEqual(model.issue, .systemAlarmUnavailable)
        XCTAssertEqual(model.settings.systemAlarms?.count, 1)
        XCTAssertEqual(system.active.count, 1)
        system.failCancel = false
        await model.refresh()
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertTrue(model.settings.systemAlarms?.isEmpty ?? false)
        XCTAssertNil(model.issue)
    }

    @MainActor
    func testSystemStorageFailurePreventsSchedulingAndSnoozeStopsSound() async throws {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        let store = TestSettings(template.settings)
        var instant = now.addingTimeInterval(-1)
        let model = AlarmAppModel(reader: reader, settingsStore: store,
                                  now: { instant }, systemAlarms: system)
        store.failSaves = true
        await model.refresh()
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertEqual(model.issue, .storageUnavailable)
        store.failSaves = false
        await model.refresh()
        let original = try XCTUnwrap(system.active.first)
        instant = now
        store.failSaves = true
        do {
            try await model.systemAlarmAction(id: original.id, snooze: true)
            XCTFail("Expected a persistence failure")
        } catch {
            XCTAssertEqual(error as? AppIssue, .storageUnavailable)
        }
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertTrue(model.settings.snoozes.isEmpty)
    }

    @MainActor
    func testSystemSnoozeRechecksCalendarBeforeReplacement() async throws {
        let (template, reader, alert, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        var instant = now.addingTimeInterval(-1)
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { instant }, systemAlarms: system)
        await model.refresh()
        let original = try XCTUnwrap(system.active.first)
        instant = now
        var cancelled = alert.event
        cancelled.cancelled = true
        await reader.set(CalendarRead(access: .allowed, events: [cancelled]))
        try await model.systemAlarmAction(id: original.id, snooze: true)
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertEqual(system.scheduled.count, 1)
    }

    @MainActor
    func testDeniedAlarmAuthorizationDoesNotScheduleSystemAlarms() async {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        system.access = .denied
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  systemAlarms: system)
        await model.refresh()
        XCTAssertFalse(model.usesSystemAlarms)
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertEqual(model.systemAlarmAccess, .denied)
    }

    @MainActor
    func testUnauthorizedSystemAlarmsNeverFallBackToForegroundSound() async {
        for authorization in [SystemAlarmAccess.denied, .notRequested, .unavailable] {
            let (template, reader, _, _) = makeDelivery()
            let system = RecordingSystemAlarms()
            system.access = authorization
            let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                      now: { [now] in now }, systemAlarms: system)
            model.setForeground(true)
            await model.refresh()

            model.testAlarm()
            for _ in 0..<10 { await Task.yield() }

            XCTAssertTrue(model.ringing.isEmpty)
            XCTAssertFalse(model.testPending)
            XCTAssertTrue(system.active.isEmpty)
        }
    }

    @MainActor
    func testNotificationPermissionRequestDoesNotScheduleTestAndRefreshesRevocation() async {
        var permission = NotificationAccess.notRequested
        var requests = 0
        var schedules = 0
        let model = AlarmAppModel(
            reader: TestCalendarReader(CalendarRead(access: .allowed)), settingsStore: TestSettings(AppSettings()),
            scheduleTestNotification: { schedules += 1 }, notificationPermissionSupported: true,
            readNotificationAccess: { permission }, requestNotificationAccess: {
                requests += 1
                permission = .allowed
                return permission
            }
        )
        await model.refresh()
        XCTAssertEqual(model.notificationAccess, .notRequested)
        XCTAssertEqual(requests, 0)
        await model.requestNotificationAccess()
        XCTAssertEqual(model.notificationAccess, .allowed)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(schedules, 0)
        permission = .denied
        await model.refresh()
        XCTAssertEqual(model.notificationAccess, .denied)
    }

    @MainActor
    func testNotificationPermissionDenialAndFailureAreVisibleAndCanRecover() async {
        var fail = false
        var permission = NotificationAccess.denied
        let model = AlarmAppModel(
            reader: TestCalendarReader(CalendarRead(access: .allowed)), settingsStore: TestSettings(AppSettings()),
            notificationPermissionSupported: true, requestNotificationAccess: {
                if fail { throw AppIssue.notificationUnavailable }
                return permission
            }
        )
        await model.requestNotificationAccess()
        XCTAssertEqual(model.notificationAccess, .denied)
        XCTAssertEqual(model.issue, .notificationPermissionDenied)
        fail = true
        await model.requestNotificationAccess()
        XCTAssertEqual(model.notificationAccess, .unavailable)
        XCTAssertEqual(model.issue, .notificationUnavailable)
        fail = false
        permission = .allowed
        await model.requestNotificationAccess()
        XCTAssertEqual(model.notificationAccess, .allowed)
        XCTAssertNil(model.issue)
    }

    @MainActor
    func testNotificationPermissionIsIgnoredOnNewerIOS() async {
        var calls = 0
        let model = AlarmAppModel(
            reader: TestCalendarReader(CalendarRead(access: .allowed)), settingsStore: TestSettings(AppSettings()),
            notificationPermissionSupported: false,
            readNotificationAccess: { calls += 1; return .allowed },
            requestNotificationAccess: { calls += 1; return .allowed }
        )
        await model.refresh()
        await model.requestNotificationAccess()
        XCTAssertEqual(calls, 0)
    }

    @MainActor
    func testOlderIOSCanScheduleSilentTestWithoutCalendarAccess() async {
        var requests = 0
        let model = AlarmAppModel(reader: TestCalendarReader(CalendarRead(access: .denied)),
                                  settingsStore: TestSettings(AppSettings()),
                                  scheduleTestNotification: { requests += 1 })
        model.testAlarm()
        model.testAlarm()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(requests, 1)
        XCTAssertFalse(model.testPending)
        XCTAssertTrue(model.ringing.isEmpty)
        XCTAssertNotNil(model.notice)
    }

    @MainActor
    func testSilentTestNotificationFailureIsVisibleAndCanRetry() async {
        var denied = true
        let model = AlarmAppModel(reader: TestCalendarReader(CalendarRead(access: .denied)),
                                  settingsStore: TestSettings(AppSettings()),
                                  scheduleTestNotification: {
            if denied { throw AppIssue.notificationPermissionDenied }
        })
        model.testAlarm()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(model.issue, .notificationPermissionDenied)
        XCTAssertFalse(model.testPending)
        denied = false
        model.testAlarm()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertNotNil(model.notice)
    }

    func testNotificationIsSilentGenericAndScheduledOnceAfterFiveSeconds() throws {
        let request = DeviceTestNotification.request()
        XCTAssertNil(request.content.sound)
        XCTAssertNil(request.content.badge)
        XCTAssertTrue(request.content.userInfo.isEmpty)
        XCTAssertEqual(request.content.title, "Calendar Alarm test")
        let trigger = try XCTUnwrap(request.trigger as? UNTimeIntervalNotificationTrigger)
        XCTAssertEqual(trigger.timeInterval, 5)
        XCTAssertFalse(trigger.repeats)
        XCTAssertEqual(request.identifier, DeviceTestNotification.request().identifier)
    }

    @MainActor
    func testRevokedAlarmPermissionCancelsTestAndRemainsSilent() async {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now }, systemAlarms: system)
        model.setForeground(true)
        await model.refresh()
        model.testAlarm()
        XCTAssertTrue(model.testPending)
        system.access = .denied
        await model.refresh()

        model.testAlarm()

        XCTAssertTrue(model.ringing.isEmpty)
        XCTAssertFalse(model.testPending)
        XCTAssertTrue(system.active.isEmpty)
    }

    @MainActor
    func testColdLaunchSystemSnoozePreservesOtherScheduledCheckpoints() async throws {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        var settings = template.settings
        settings.leadMinutes = [1, 10]
        let store = TestSettings(settings)
        let initial = AlarmAppModel(reader: reader, settingsStore: store,
                                    now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await initial.refresh()
        let original = try XCTUnwrap(system.scheduled.first)
        let other = try XCTUnwrap(system.scheduled.last)
        XCTAssertNotEqual(original.id, other.id)
        let relaunched = AlarmAppModel(reader: reader, settingsStore: store,
                                       now: { [now] in now }, systemAlarms: system)
        try await relaunched.systemAlarmAction(id: original.id, snooze: true)
        XCTAssertTrue(system.active.contains { $0.id == other.id })
        XCTAssertFalse(system.active.contains { $0.id == original.id })
        XCTAssertEqual(system.active.count, 2)
        XCTAssertEqual(relaunched.settings.snoozes.count, 1)
    }

    @MainActor
    func testEarlySystemActionDoesNotConsumeOrSnoozeCheckpoint() async throws {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await model.refresh()
        let original = try XCTUnwrap(system.active.first)
        try await model.systemAlarmAction(id: original.id, snooze: true)
        XCTAssertEqual(system.active.first?.id, original.id)
        XCTAssertTrue(model.settings.consumed.isEmpty)
        XCTAssertTrue(model.settings.snoozes.isEmpty)
    }

    @MainActor
    func testSelectionChangeDuringSystemSchedulingCancelsStaleRegistration() async {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        system.pauseSchedule = true
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        let refresh = Task { await model.refresh() }
        await system.waitForSchedule()
        model.change { $0.calendars = [:] }
        system.releaseSchedule()
        await refresh.value
        await model.waitForSystemAlarms()
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertTrue(model.settings.systemAlarms?.isEmpty ?? false)
    }

    @MainActor
    func testExpiredRefreshCleansUpSystemRegistrationAndCanRetry() async {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        system.pauseSchedule = true
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        let refresh = Task { await model.refreshInBackground() }
        await system.waitForSchedule()
        refresh.cancel()
        system.releaseSchedule()
        await refresh.value
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertNil(model.issue)
        system.pauseSchedule = false
        await model.refresh()
        XCTAssertEqual(system.active.count, 1)
    }

    @MainActor
    func testSystemSnoozeDoesNotScheduleAfterKnownMeetingEnd() async throws {
        let (template, reader, alert, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        var instant = now.addingTimeInterval(-1)
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { instant }, systemAlarms: system)
        await model.refresh()
        let original = try XCTUnwrap(system.active.first)
        instant = dateFromMillis(alert.event.endMillis - 30_000)
        try await model.systemAlarmAction(id: original.id, snooze: true)
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertEqual(system.scheduled.count, 1)
    }

    @MainActor
    func testSystemTestAlarmNeedsNoCalendarAccessAndRemainsUniqueAcrossBackground() async {
        let system = RecordingSystemAlarms()
        let reader = TestCalendarReader(CalendarRead(access: .denied))
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(AppSettings()),
                                  now: { [now] in now }, systemAlarms: system)
        model.testAlarm()
        await model.waitForSystemAlarms()
        XCTAssertEqual(system.active.count, 1)
        model.setForeground(false)
        model.testAlarm()
        await model.waitForSystemAlarms()
        XCTAssertEqual(system.active.count, 1)

        XCTAssertTrue(model.ringing.isEmpty)
    }

    private var sampleCalendar: DeviceCalendar { DeviceCalendar(id: "work:α", name: "Invented work", source: "Fixture") }

    @MainActor
    private func makeDelivery() -> (AlarmAppModel, TestCalendarReader, UpcomingAlert, TestSettings) {
        let start = epochMillis(now) + 600_000
        let event = CalendarEvent(eventId: "recurring:event/α", calendarId: sampleCalendar.id, beginMillis: start, endMillis: start + 3_600_000, title: "Invented review")
        let checkpoint = AlertCheckpoint(eventId: event.eventId, calendarId: event.calendarId, beginMillis: start, originalAtMillis: epochMillis(now), leadMinutes: 10)
        let alert = UpcomingAlert(checkpoint: checkpoint, event: event, atMillis: epochMillis(now))
        var settings = AppSettings()
        settings.calendars[sampleCalendar.id] = CalendarPreference(enabled: true)
        settings.leadMinutes = [10]
        let reader = TestCalendarReader(CalendarRead(access: .allowed, calendars: [sampleCalendar], events: [event]))
        let store = TestSettings(settings)
        let model = AlarmAppModel(
            reader: reader, settingsStore: store,
            now: { [now] in now }
        )
        return (model, reader, alert, store)
    }
}

final class TestSettings: SettingsPersisting {
    var value: AppSettings
    var failSaves = false
    init(_ value: AppSettings) { self.value = value }
    func load() throws -> AppSettings { value }
    func save(_ settings: AppSettings) throws {
        if failSaves { throw AppIssue.storageUnavailable }
        value = settings
    }
}

actor PausedRefreshReader: CalendarReading {
    let event: CalendarEvent
    private var query: CheckedContinuation<CalendarRead, Never>?
    private var waiter: CheckedContinuation<Void, Never>?

    init(event: CalendarEvent) { self.event = event }
    func requestAccess() async throws -> CalendarAccess { .allowed }
    func read(calendarIds: Set<String>, from: Date, until: Date) async throws -> CalendarRead {
        await withCheckedContinuation { continuation in
            query = continuation
            waiter?.resume()
            waiter = nil
        }
    }
    func waitForQuery() async {
        if query != nil { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func releaseQuery() {
        query?.resume(returning: CalendarRead(access: .allowed, events: [event]))
        query = nil
    }
}

@MainActor
final class RecordingSystemAlarms: SystemAlarmScheduling {
    var access = SystemAlarmAccess.allowed
    var active: [SystemAlarmSnapshot] = []
    var scheduled: [(id: UUID, atMillis: Int64, title: String)] = []
    var failSchedule = false
    var rejectExistingID = false
    var failCancel = false
    var failCancelAfterRemoval = false
    var pauseSchedule = false
    private var scheduling: CheckedContinuation<Void, Never>?
    private var schedulingWaiter: CheckedContinuation<Void, Never>?
    func waitForSchedule() async {
        if scheduling != nil { return }
        await withCheckedContinuation { schedulingWaiter = $0 }
    }
    func releaseSchedule() {
        scheduling?.resume()
        scheduling = nil
    }
    func requestAccess() async throws -> SystemAlarmAccess { access }
    func snapshots() throws -> [SystemAlarmSnapshot] { active }
    func schedule(id: UUID, atMillis: Int64, title: String) async throws {
        if failSchedule { throw AppIssue.systemAlarmUnavailable }
        if rejectExistingID, active.contains(where: { $0.id == id }) { throw AppIssue.systemAlarmUnavailable }
        if pauseSchedule {
            await withCheckedContinuation { continuation in
                scheduling = continuation
                schedulingWaiter?.resume()
                schedulingWaiter = nil
            }
        }
        scheduled.append((id, atMillis, title))
        active.removeAll { $0.id == id }
        active.append(SystemAlarmSnapshot(id: id, alerting: false))
    }
    func cancel(id: UUID) throws {
        if failCancel { throw AppIssue.systemAlarmUnavailable }
        active.removeAll { $0.id == id }
        if failCancelAfterRemoval { throw AppIssue.systemAlarmUnavailable }
    }
    func stop(id: UUID) throws { try cancel(id: id) }
}

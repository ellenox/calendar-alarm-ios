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
    @MainActor
    func testDisabledCalendarFilterPreviewAndSaveKeepCalendarOff() async throws {
        let event = CalendarEvent(eventId: "preview", calendarId: sampleCalendar.id,
                                  beginMillis: epochMillis(now) + 600_000,
                                  endMillis: epochMillis(now) + 3_600_000, title: "Invented preview")
        let reader = TestCalendarReader(CalendarRead(access: .allowed, calendars: [sampleCalendar], events: [event]))
        var settings = AppSettings()
        settings.calendars[sampleCalendar.id] = CalendarPreference(enabled: false)
        let store = TestSettings(settings)
        let model = AlarmAppModel(reader: reader, settingsStore: store, now: { [now] in now })
        var filters = EventFilters()
        filters.repeatChoice = .repeating
        let preview = try await model.previewEventFilters(calendarId: sampleCalendar.id, filters: filters)
        XCTAssertEqual(preview.count, 0)
        try await model.saveEventFilters(calendarId: sampleCalendar.id, filters: filters)
        XCTAssertFalse(model.settings.preference(for: sampleCalendar.id).enabled)
        XCTAssertEqual(model.settings.preference(for: sampleCalendar.id).eventFilters, filters)
    }

    @MainActor
    func testInvalidFilterSavePreservesPersistedSettings() async {
        let reader = TestCalendarReader(CalendarRead(access: .allowed, calendars: [sampleCalendar]))
        let store = TestSettings(AppSettings())
        let model = AlarmAppModel(reader: reader, settingsStore: store, now: { [now] in now })
        var filters = EventFilters()
        filters.titleRules = [EventTitleRule(effect: .include, match: .regex, pattern: "[")]
        do {
            try await model.saveEventFilters(calendarId: sampleCalendar.id, filters: filters)
            XCTFail("Expected invalid filters to be rejected")
        } catch is EventFilterError {
            XCTAssertNil(store.value.preference(for: sampleCalendar.id).eventFilters)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    func testStaleFilterPreviewIsDiscardedAfterInactivity() async throws {
        let event = CalendarEvent(eventId: "preview", calendarId: sampleCalendar.id,
                                  beginMillis: epochMillis(now) + 600_000,
                                  endMillis: epochMillis(now) + 3_600_000, title: "Invented preview")
        let reader = PausedFilterReader(calendar: sampleCalendar, event: event)
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(AppSettings()), now: { [now] in now })
        let preview = Task { try await model.previewEventFilters(calendarId: sampleCalendar.id, filters: EventFilters()) }
        await reader.waitForQuery()
        model.setForeground(false)
        await reader.releaseQuery()
        do {
            _ = try await preview.value
            XCTFail("Expected stale preview to be rejected")
        } catch is CancellationError {
            // Inactivity invalidates provider results that were still in flight.
        }
    }

    @MainActor
    func testChangingRSVPFilterCancelsAnExistingSnooze() async throws {
        let (_, reader, _, store) = makeDelivery()
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: store, now: { [now] in now }, systemAlarms: system)
        await model.refresh()
        let scheduled = try XCTUnwrap(system.active.first)
        try await model.systemAlarmAction(id: scheduled.id, snooze: true)
        XCTAssertEqual(store.value.snoozes.count, 1)
        var filters = EventFilters()
        filters.responses = [.accepted]
        try await model.saveEventFilters(calendarId: sampleCalendar.id, filters: filters)
        XCTAssertTrue(store.value.snoozes.isEmpty)
        XCTAssertFalse(model.alerts.contains(where: \.isSnooze))
        XCTAssertTrue(system.active.isEmpty)
    }

    @MainActor
    func testQuickAlarmWithoutCalendarPreservesSwitchAndRetiresOldDelivery() async throws {
        let system = RecordingSystemAlarms()
        let reader = TestCalendarReader(CalendarRead(access: .denied))
        let store = TestSettings(AppSettings())
        var clock = now
        let model = AlarmAppModel(reader: reader, settingsStore: store, now: { clock }, systemAlarms: system)
        XCTAssertNotNil(model.saveQuickAlarm(nil, date: now, label: ""))
        XCTAssertNil(model.saveQuickAlarm(nil, date: now.addingTimeInterval(60), label: "  "))
        await model.refresh()
        let alarm = try XCTUnwrap(model.quickAlarms.first)
        let original = try XCTUnwrap(system.scheduled.first)
        XCTAssertEqual(original.title, "Quick alarm")
        XCTAssertFalse(model.testPending)
        model.setSkipped(.quick(alarm), skipped: true)
        XCTAssertNil(model.saveQuickAlarm(alarm.id, date: now.addingTimeInterval(120), label: " Break "))
        await model.waitForSystemAlarms()
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertNotNil(store.value.skipped[alarm.id])
        let edited = try XCTUnwrap(model.quickAlarms.first)
        XCTAssertEqual(edited.id, alarm.id)
        model.setSkipped(.quick(edited), skipped: false)
        await model.waitForSystemAlarms()
        XCTAssertEqual(system.scheduled.last?.title, "Break")
        clock = now.addingTimeInterval(61)
        try await model.systemAlarmAction(id: original.id, snooze: true)
        XCTAssertEqual(model.quickAlarms.first?.atMillis, epochMillis(now) + 120_000)
        model.setSkipped(.quick(edited), skipped: true)
        XCTAssertTrue(model.deleteQuickAlarm(edited.id))
        await model.waitForSystemAlarms()
        XCTAssertNil(store.value.skipped[alarm.id])
        XCTAssertNil(model.undo)
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertTrue(model.quickAlarms.isEmpty)
    }

    @MainActor
    func testQuickEditPauseSnoozeAndDismissWithoutEventKit() async throws {
        let system = RecordingSystemAlarms()
        let store = TestSettings(AppSettings())
        let reader = TestCalendarReader(CalendarRead(access: .denied))
        var clock = now
        let model = AlarmAppModel(reader: reader, settingsStore: store, now: { clock }, systemAlarms: system)
        XCTAssertNil(model.saveQuickAlarm(nil, date: now.addingTimeInterval(60), label: "Walk"))
        await model.waitForSystemAlarms()
        let alarm = try XCTUnwrap(model.quickAlarms.first)
        let first = try XCTUnwrap(system.active.first)
        XCTAssertNil(model.saveQuickAlarm(alarm.id, date: now.addingTimeInterval(120), label: "Stretch"))
        await model.waitForSystemAlarms()
        XCTAssertEqual(system.active.count, 1)
        XCTAssertNotEqual(system.active.first?.id, first.id)
        await model.setMasterPaused(true)
        XCTAssertTrue(system.active.isEmpty)
        await model.setMasterPaused(false)
        let next = try XCTUnwrap(system.active.first)
        clock = now.addingTimeInterval(120)
        try await model.systemAlarmAction(id: next.id, snooze: true)
        let snooze = try XCTUnwrap(system.active.first)
        XCTAssertEqual(system.scheduled.last?.atMillis, epochMillis(clock) + 60_000)
        XCTAssertEqual(model.agenda.first?.id, alarm.id)
        XCTAssertFalse(model.testPending)
        clock = clock.addingTimeInterval(60)
        try await model.systemAlarmAction(id: snooze.id, snooze: false)
        XCTAssertTrue(model.quickAlarms.isEmpty)
        XCTAssertTrue(system.active.isEmpty)
    }

    @MainActor
    func testQuickAlarmMixedAgendaUndoAndColdSnoozeKeepCalendarSchedule() async throws {
        let (_, reader, meeting, store) = makeDelivery()
        store.value.leadMinutes = [1]
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: store, now: { [now] in now }, systemAlarms: system)
        await model.refresh()
        let calendarID = try XCTUnwrap(system.active.first?.id)
        XCTAssertNil(model.saveQuickAlarm(nil, date: now.addingTimeInterval(60), label: "Break"))
        await model.waitForSystemAlarms()
        let quick = try XCTUnwrap(model.quickAlarms.first)
        XCTAssertEqual(model.agenda.map(\.atMillis), [quick.atMillis, meeting.event.beginMillis - 60_000])
        model.setSkipped(.quick(quick), skipped: true)
        await model.waitForSystemAlarms()
        XCTAssertEqual(system.active.map(\.id), [calendarID])
        model.undoSkip()
        await model.waitForSystemAlarms()
        let id = try XCTUnwrap(system.active.first { $0.id != calendarID }?.id)
        let relaunched = AlarmAppModel(reader: reader, settingsStore: store,
                                       now: { [now] in now.addingTimeInterval(60) }, systemAlarms: system)
        try await relaunched.systemAlarmAction(id: id, snooze: true)
        XCTAssertTrue(system.active.contains { $0.id == calendarID })
        XCTAssertEqual(system.active.count, 2)
    }

    @MainActor
    func testQuickDeleteDuringScheduleAndFailedEdits() async throws {
        let system = RecordingSystemAlarms()
        system.pauseSchedule = true
        let store = TestSettings(AppSettings())
        let model = AlarmAppModel(reader: TestCalendarReader(CalendarRead(access: .denied)),
                                  settingsStore: store, now: { [now] in now }, systemAlarms: system)
        XCTAssertNil(model.saveQuickAlarm(nil, date: now.addingTimeInterval(60), label: "Break"))
        await system.waitForSchedule()
        let alarm = try XCTUnwrap(model.quickAlarms.first)
        store.failSaves = true
        XCTAssertNotNil(model.saveQuickAlarm(alarm.id, date: now.addingTimeInterval(120), label: "Walk"))
        XCTAssertFalse(model.deleteQuickAlarm(alarm.id))
        XCTAssertEqual(model.quickAlarms, [alarm])
        store.failSaves = false
        XCTAssertTrue(model.deleteQuickAlarm(alarm.id))
        system.releaseSchedule()
        await model.waitForSystemAlarms()
        XCTAssertTrue(system.active.isEmpty)
    }

    func testAlarmWarningTargetsMissingAccessAndLabelsBlockedDelivery() {
        for access in [CalendarAccess.notRequested, .denied, .restricted, .writeOnly, .unavailable] {
            XCTAssertEqual(AlarmWarning(calendar: access, alarms: .denied), .calendar)
        }
        for access in [SystemAlarmAccess.notRequested, .denied, .unavailable, .unsupported] {
            XCTAssertEqual(AlarmWarning(calendar: .allowed, alarms: access), .alarms)
            XCTAssertEqual(access.nextAlarmTitle, "Planned alarm")
        }
        XCTAssertNil(AlarmWarning(calendar: .allowed, alarms: .allowed))
        XCTAssertEqual(SystemAlarmAccess.allowed.nextAlarmTitle, "Next alarm")
    }

    func testLatestAuthorizationResultWinsOverStaleNotRequestedStatus() {
        XCTAssertEqual(
            resolvedSystemAlarmAccess(current: .notRequested, lastAuthorization: .allowed),
            .allowed
        )
        XCTAssertEqual(
            resolvedSystemAlarmAccess(current: .notRequested, lastAuthorization: .denied),
            .denied
        )
        XCTAssertEqual(
            resolvedSystemAlarmAccess(current: .denied, lastAuthorization: .allowed),
            .denied
        )
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @MainActor
    func testOnboardingCanFinishOrDeferWhileAuthorizationAndCalendarReadArePending() async {
        for expectedStage in [OnboardingStage.complete, .deferred] {
            let (template, _, alert, _) = makeDelivery()
            var settings = template.settings
            settings.setupStage = .capability
            let store = TestSettings(settings)
            let reader = PausedRefreshReader(event: alert.event)
            let system = RecordingSystemAlarms()
            system.access = .notRequested
            let (promptStarted, signal) = AsyncStream<Void>.makeStream()
            var pendingRequest: CheckedContinuation<SystemAlarmAccess, Never>?
            system.authorizationRequest = {
                await withCheckedContinuation { continuation in
                    pendingRequest = continuation
                    signal.yield(())
                    signal.finish()
                }
            }
            let model = AlarmAppModel(reader: reader, settingsStore: store,
                                      now: { [now] in now }, systemAlarms: system)
            let authorization = Task { await model.requestSystemAlarmAccess() }
            for await _ in promptStarted { break }

            system.access = .allowed
            let refresh = Task { await model.refresh() }
            await reader.waitForQuery()
            XCTAssertEqual(model.systemAlarmAccess, .allowed)
            XCTAssertTrue(model.loading)
            XCTAssertTrue(model.canContinueSetup)

            if expectedStage == .complete { model.advanceSetup() }
            else { model.deferSetup() }
            XCTAssertEqual(store.value.setupStage, expectedStage)
            XCTAssertFalse(model.settings.setupStage.isActive)

            await reader.releaseQuery()
            await refresh.value
            pendingRequest?.resume(returning: .allowed)
            await reader.waitForQuery()
            await reader.releaseQuery()
            await authorization.value
        }
    }

    @MainActor
    func testFinishSetupPersistsCompletionWhenAlarmPermissionIsDenied() {
        var settings = AppSettings()
        settings.setupStage = .capability
        let store = TestSettings(settings)
        let reader = TestCalendarReader(CalendarRead(access: .allowed))
        let system = RecordingSystemAlarms()
        system.access = .denied
        let model = AlarmAppModel(reader: reader, settingsStore: store, systemAlarms: system)

        XCTAssertTrue(model.canContinueSetup)
        model.advanceSetup()

        XCTAssertEqual(model.settings.setupStage, .complete)
        XCTAssertEqual(store.value.setupStage, .complete)
        XCTAssertFalse(model.settings.setupStage.isActive)
        XCTAssertTrue(system.scheduled.isEmpty)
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
    func testSoundChangeUpdatesFutureAlarmsOnce() async {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        system.rejectExistingID = true
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { [now] in now.addingTimeInterval(-1) }, systemAlarms: system)
        await model.refresh()
        model.change { $0.sound = .bell }
        await model.waitForSystemAlarms()
        await model.refresh()
        XCTAssertEqual(system.scheduled.map(\.sound), [.deviceDefault, .bell])
        XCTAssertEqual(system.active.count, 1)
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
        XCTAssertEqual(model.ringing.first?.title, renamed.title)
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
    func testOccurrenceMuteMovesSnoozeToTurnedOffCancelsItAndUndoRestoresIt() async throws {
        let (_, reader, _, store) = makeDelivery()
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: store,
                                  now: { [now] in now }, systemAlarms: system)
        await model.refresh()
        let original = try XCTUnwrap(system.active.first)
        try await model.systemAlarmAction(id: original.id, snooze: true)
        let snooze = try XCTUnwrap(model.alerts.first(where: \.isSnooze))

        model.setOccurrenceMuted(snooze, muted: true)
        await model.waitForSystemAlarms()
        XCTAssertEqual(model.offScope(for: .calendar(snooze)), .occurrence)
        XCTAssertTrue(store.value.snoozes[snooze.id]?.cancelledByMute == true)
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertEqual(model.agenda.first?.id, snooze.id)

        model.undoSkip()
        await model.waitForSystemAlarms()
        XCTAssertNil(store.value.occurrenceMutes?[occurrenceMuteIdentity(snooze.event)])
        XCTAssertNil(store.value.snoozes[snooze.id]?.cancelledByMute)
        XCTAssertTrue(model.alerts.contains { $0.id == snooze.id && $0.isSnooze })
        XCTAssertEqual(system.active.count, 1)
    }

    @MainActor
    func testSeriesMuteTurnsOffAllOccurrencesAndRestoreRearmsThem() async throws {
        let start = epochMillis(now) + 600_000
        let first = CalendarEvent(eventId: "series-occurrence-one", calendarId: sampleCalendar.id,
                                  beginMillis: start, endMillis: start + 3_600_000,
                                  title: "Invented recurring event", seriesId: "series-master",
                                  isRepeating: true)
        let second = CalendarEvent(eventId: "series-occurrence-two", calendarId: sampleCalendar.id,
                                   beginMillis: start + 86_400_000, endMillis: start + 89_400_000,
                                   title: "Invented recurring event", seriesId: "series-master",
                                   isRepeating: true)
        let reader = TestCalendarReader(CalendarRead(access: .allowed, calendars: [sampleCalendar],
                                                     events: [first, second]))
        var settings = AppSettings()
        settings.calendars[sampleCalendar.id] = CalendarPreference(enabled: true)
        settings.leadMinutes = [1]
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(settings),
                                  now: { [now] in now }, systemAlarms: system)
        await model.refresh()
        XCTAssertEqual(system.active.count, 2)
        let alert = try XCTUnwrap(model.alerts.first)

        model.setSeriesMuted(alert, muted: true)
        await model.waitForSystemAlarms()
        XCTAssertEqual(model.alerts.count, 2)
        XCTAssertTrue(model.alerts.allSatisfy { model.offScope(for: .calendar($0)) == .series })
        XCTAssertTrue(system.active.isEmpty)

        model.restoreOff(.calendar(alert))
        await model.waitForSystemAlarms()
        XCTAssertTrue(model.alerts.allSatisfy { model.offScope(for: .calendar($0)) == nil })
        XCTAssertEqual(system.active.count, 2)
    }

    @MainActor
    func testSeriesMuteCancelsMatchingSnoozeAndKeepsOtherSeriesScheduled() async throws {
        let start = epochMillis(now) + 60_000
        let first = CalendarEvent(eventId: "series-a-one", calendarId: sampleCalendar.id,
                                  beginMillis: start, endMillis: start + 3_600_000,
                                  title: "Invented series A", seriesId: "series-A", isRepeating: true)
        let later = CalendarEvent(eventId: "series-a-later", calendarId: sampleCalendar.id,
                                  beginMillis: start + 86_400_000, endMillis: start + 89_400_000,
                                  title: "Invented series A", seriesId: "series-A", isRepeating: true)
        let other = CalendarEvent(eventId: "series-b-one", calendarId: sampleCalendar.id,
                                  beginMillis: start + 172_800_000, endMillis: start + 176_400_000,
                                  title: "Invented series B", seriesId: "series-B", isRepeating: true)
        let reader = TestCalendarReader(CalendarRead(access: .allowed, calendars: [sampleCalendar],
                                                     events: [first, later, other]))
        var settings = AppSettings()
        settings.calendars[sampleCalendar.id] = CalendarPreference(enabled: true)
        settings.leadMinutes = [1]
        let store = TestSettings(settings)
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: store,
                                  now: { [now] in now }, systemAlarms: system)
        await model.refresh()
        let firstAlert = try XCTUnwrap(model.alerts.first)
        let firstRecord = try XCTUnwrap(store.value.systemAlarms?.first { $0.value.checkpoint == firstAlert.checkpoint })
        try await model.systemAlarmAction(id: try XCTUnwrap(UUID(uuidString: firstRecord.key)), snooze: true)
        let snooze = try XCTUnwrap(model.alerts.first(where: \.isSnooze))

        model.setSeriesMuted(snooze, muted: true)
        await model.waitForSystemAlarms()
        XCTAssertTrue(store.value.snoozes[snooze.id]?.cancelledByMute == true)
        XCTAssertEqual(system.active.count, 1)
        let remaining = try XCTUnwrap(store.value.systemAlarms?.values.compactMap(\.checkpoint).first)
        XCTAssertEqual(remaining.eventId, other.eventId)

        model.undoSkip()
        await model.waitForSystemAlarms()
        XCTAssertNil(store.value.snoozes[snooze.id]?.cancelledByMute)
        XCTAssertEqual(system.active.count, 3)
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
    func testSkippedSnoozeRemainsRestorableOnlyUntilItsOriginalDeadline() async throws {
        let (template, reader, _, _) = makeDelivery()
        let system = RecordingSystemAlarms()
        var instant = now.addingTimeInterval(-1)
        let model = AlarmAppModel(reader: reader, settingsStore: TestSettings(template.settings),
                                  now: { instant }, systemAlarms: system)
        await model.refresh()
        let original = try XCTUnwrap(system.active.first)
        instant = now
        try await model.systemAlarmAction(id: original.id, snooze: true)
        let snooze = try XCTUnwrap(model.alerts.first)
        XCTAssertTrue(snooze.isSnooze)

        model.setSkipped(snooze, skipped: true)
        await model.waitForSystemAlarms()
        await model.refresh()
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertEqual(model.alerts.first?.id, snooze.id)
        XCTAssertEqual(model.undo, snooze.id)

        instant = now.addingTimeInterval(20)
        model.undoSkip()
        await model.waitForSystemAlarms()
        XCTAssertEqual(system.active.count, 1)
        XCTAssertEqual(system.scheduled.last?.atMillis, snooze.atMillis)

        model.setSkipped(snooze, skipped: true)
        await model.waitForSystemAlarms()
        instant = now.addingTimeInterval(61)
        model.undoSkip()
        await model.waitForSystemAlarms()
        XCTAssertTrue(model.alerts.isEmpty)
        XCTAssertTrue(system.active.isEmpty)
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
        model.change { $0.sound = .chime }
        model.testAlarm()
        await model.waitForSystemAlarms()
        XCTAssertEqual(system.scheduled.last?.sound, .chime)
        XCTAssertEqual(system.active.count, 1)
        model.setForeground(false)
        model.testAlarm()
        await model.waitForSystemAlarms()
        XCTAssertEqual(system.active.count, 1)

        XCTAssertTrue(model.ringing.isEmpty)
    }

    @MainActor
    func testMasterPauseKeepsScansAndIndividualChoicesAcrossRelaunch() async throws {
        let (_, reader, _, store) = makeDelivery()
        store.value.leadMinutes = [10, 5, 2, 1]
        let system = RecordingSystemAlarms()
        let model = AlarmAppModel(reader: reader, settingsStore: store, now: { [now] in now }, systemAlarms: system)
        await model.refresh()
        let alerts = model.alerts
        guard alerts.count == 4 else { return XCTFail("Expected four checkpoints") }
        model.setSkipped(alerts[1], skipped: true)
        model.setSkipped(alerts[2], skipped: true)
        model.testAlarm()
        await model.waitForSystemAlarms()
        XCTAssertFalse(system.active.isEmpty)
        await model.setMasterPaused(true)
        await model.setMasterPaused(true)
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertTrue(store.value.masterPaused)
        let restored = AlarmAppModel(reader: reader, settingsStore: store, now: { [now] in now }, systemAlarms: system)
        await restored.refreshInBackground()
        XCTAssertEqual(restored.alerts.count, 4)
        restored.setSkipped(alerts[2], skipped: false)
        restored.setSkipped(alerts[3], skipped: true)
        restored.undoSkip()
        restored.setSkipped(alerts[3], skipped: true)
        restored.testAlarm()
        await restored.waitForSystemAlarms()
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertFalse(restored.testPending)
        await restored.setMasterPaused(false)
        await restored.setMasterPaused(false)
        XCTAssertEqual(Set(store.value.skipped.keys), [alerts[1].id, alerts[3].id])
        XCTAssertEqual(system.active.count, 1)
        XCTAssertEqual(store.value.systemAlarms?.values.first?.atMillis, alerts[2].atMillis)
    }

    @MainActor
    func testPauseStopsRingingAndOnlyRestoresFutureSnoozes() async throws {
        for elapsed in [30.0, 61.0] {
            let (_, reader, _, store) = makeDelivery()
            let system = RecordingSystemAlarms()
            var clock = now
            let model = AlarmAppModel(reader: reader, settingsStore: store, now: { clock }, systemAlarms: system)
            await model.refresh()
            let original = try XCTUnwrap(system.active.first?.id)
            try await model.systemAlarmAction(id: original, snooze: true)
            let snooze = try XCTUnwrap(system.active.first?.id)
            model.testAlarm()
            await model.waitForSystemAlarms()
            let test = try XCTUnwrap(system.active.first { $0.id != snooze }?.id)
            clock = now.addingTimeInterval(5)
            system.active = [.init(id: test, alerting: true), .init(id: snooze, alerting: false)]
            await model.setMasterPaused(true)
            XCTAssertTrue(system.active.isEmpty)
            XCTAssertTrue(model.ringing.isEmpty)
            XCTAssertEqual(store.value.snoozes.count, 1)
            try await model.systemAlarmAction(id: test, snooze: true)
            clock = now.addingTimeInterval(elapsed)
            await model.setMasterPaused(false)
            try await model.systemAlarmAction(id: snooze, snooze: true)
            XCTAssertEqual(system.active.count, elapsed < 60 ? 1 : 0)
            XCTAssertFalse(system.active.contains { $0.id == snooze })
            XCTAssertEqual(store.value.snoozes.count, elapsed < 60 ? 1 : 0)
        }
    }

    @MainActor
    func testPauseInvalidatesInFlightSchedule() async {
        let (_, reader, _, store) = makeDelivery()
        let system = RecordingSystemAlarms()
        system.pauseSchedule = true
        let model = AlarmAppModel(reader: reader, settingsStore: store, now: { [now] in now }, systemAlarms: system)
        let refresh = Task { await model.refresh() }
        await system.waitForSchedule()
        await model.setMasterPaused(true)
        system.releaseSchedule()
        await refresh.value
        XCTAssertTrue(system.active.isEmpty)
        XCTAssertTrue((store.value.systemAlarms ?? [:]).isEmpty)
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

actor PausedFilterReader: CalendarReading {
    let calendar: DeviceCalendar
    let event: CalendarEvent
    private var query: CheckedContinuation<CalendarRead, Never>?
    private var waiter: CheckedContinuation<Void, Never>?

    init(calendar: DeviceCalendar, event: CalendarEvent) {
        self.calendar = calendar
        self.event = event
    }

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
        query?.resume(returning: CalendarRead(access: .allowed, calendars: [calendar], events: [event]))
        query = nil
    }
}

@MainActor
final class RecordingSystemAlarms: SystemAlarmScheduling {
    var access = SystemAlarmAccess.allowed
    var authorizationRequest: (() async -> SystemAlarmAccess)?
    var active: [SystemAlarmSnapshot] = []
    var scheduled: [(id: UUID, atMillis: Int64, title: String, sound: AlarmSound)] = []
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
    func requestAccess() async throws -> SystemAlarmAccess {
        if let authorizationRequest { return await authorizationRequest() }
        return access
    }
    func snapshots() throws -> [SystemAlarmSnapshot] { active }
    func schedule(id: UUID, atMillis: Int64, title: String, sound: AlarmSound) async throws {
        if failSchedule { throw AppIssue.systemAlarmUnavailable }
        if rejectExistingID, active.contains(where: { $0.id == id }) { throw AppIssue.systemAlarmUnavailable }
        if pauseSchedule {
            await withCheckedContinuation { continuation in
                scheduling = continuation
                schedulingWaiter?.resume()
                schedulingWaiter = nil
            }
        }
        scheduled.append((id, atMillis, title, sound))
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

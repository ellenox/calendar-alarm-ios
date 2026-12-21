import XCTest
import EventKit
@testable import CalendarAlarm

final class AlarmRulesTests: XCTestCase {
    private let now: Int64 = 1_800_000_000_000

    func testCalendarURLUsesMeetingDateInAppleReferenceSeconds() {
        XCTAssertEqual(calendarDateURL(beginMillis: 978_307_200_000)?.absoluteString, "calshow:0.0")
        XCTAssertEqual(calendarDateURL(beginMillis: 978_393_600_000)?.absoluteString, "calshow:86400.0")
    }

    func testRingingTitleDistinguishesTestAlarmFromMissingCalendarEvent() {
        XCTAssertEqual(RingingDelivery(id: UUID(), alert: nil, isTest: true).title, "Calendar Alarm test")
        XCTAssertEqual(RingingDelivery(id: UUID(), alert: nil, isTest: false).title, "Calendar meeting")
    }

    private var event: CalendarEvent {
        CalendarEvent(eventId: "event:📅", calendarId: "work:α", beginMillis: now + 600_000,
                      endMillis: now + 3_600_000, title: "Invented meeting")
    }

    private var settings: AppSettings {
        var value = AppSettings()
        value.calendars[event.calendarId] = CalendarPreference(enabled: true, allTimedEvents: false)
        return value
    }

    // C01: selected, future, attendee-backed timed meetings only.
    func testEligibilityExclusions() {
        XCTAssertEqual(plan(event).count, 1)
        XCTAssertTrue(alarmPlan(events: [event], settings: AppSettings(), nowMillis: now).isEmpty)
        var excluded = event
        excluded.allDay = true
        XCTAssertTrue(plan(excluded).isEmpty)
        excluded = event
        excluded.cancelled = true
        XCTAssertTrue(plan(excluded).isEmpty)
        excluded = event
        excluded.declined = true
        XCTAssertTrue(plan(excluded).isEmpty)
        excluded = event
        excluded.hasAttendees = false
        XCTAssertTrue(plan(excluded).isEmpty)
        XCTAssertTrue(plan(occurrence(begin: now, end: now + 1)).isEmpty)
        XCTAssertTrue(plan(occurrence(begin: event.beginMillis, end: event.beginMillis)).isEmpty)
        XCTAssertTrue(plan(occurrence(begin: now - 1, end: now - 1)).isEmpty)
    }

    // C02: the explicit all-timed option changes only the attendee requirement.
    func testDefaultEnabledCalendarIncludesAppointments() {
        var value = AppSettings()
        value.calendars[event.calendarId] = CalendarPreference(enabled: true)
        var appointment = event
        appointment.hasAttendees = false
        XCTAssertEqual(alarmPlan(events: [appointment], settings: value, nowMillis: now).count, 1)
    }

    func testAllTimedEventsStillRespectExclusions() {
        var value = settings
        value.calendars[event.calendarId]?.allTimedEvents = true
        var appointment = event
        appointment.hasAttendees = false
        XCTAssertEqual(alarmPlan(events: [appointment], settings: value, nowMillis: now).count, 1)
        appointment.allDay = true
        XCTAssertTrue(alarmPlan(events: [appointment], settings: value, nowMillis: now).isEmpty)
        appointment.allDay = false
        appointment.cancelled = true
        XCTAssertTrue(alarmPlan(events: [appointment], settings: value, nowMillis: now).isEmpty)
        appointment.cancelled = false
        appointment.declined = true
        XCTAssertTrue(alarmPlan(events: [appointment], settings: value, nowMillis: now).isEmpty)
    }

    // C03: all supported offsets, per-calendar replacement, no duplicate checkpoints.
    func testMultipleTimesAndCalendarOverride() {
        let future = occurrence(begin: now + 259_200_000, end: now + 262_800_000)
        var value = settings
        value.leadMinutes = alarmTimeOptions
        let planned = alarmPlan(events: [future, future], settings: value, nowMillis: now)
        XCTAssertEqual(planned.map(\.leadMinutes), alarmTimeOptions.reversed().map { $0 })
        for alert in planned {
            XCTAssertEqual(alert.originalAtMillis, future.beginMillis - Int64(alert.leadMinutes) * 60_000)
        }
        value.calendars[event.calendarId]?.customLeadMinutes = [60]
        XCTAssertEqual(alarmPlan(events: [future], settings: value, nowMillis: now).map(\.leadMinutes), [60])
    }

    // C04: seven-day inclusive horizon, no replay of missed checkpoints.
    func testSchedulingBoundaries() {
        let rows = [
            occurrence(begin: now + 30_000, end: now + 3_600_000),
            occurrence(begin: now + 60_000, end: now + 3_600_000),
            occurrence(begin: now + schedulingHorizonMillis, end: now + schedulingHorizonMillis + 60_000),
            occurrence(begin: now + schedulingHorizonMillis + 1, end: now + schedulingHorizonMillis + 60_000)
        ]
        XCTAssertEqual(alarmPlan(events: rows, settings: settings, nowMillis: now).map(\.beginMillis),
                       [now + 60_000, now + schedulingHorizonMillis])
    }

    // C05: operational keys retain the existing UTF-16 lengths and Codable fields.
    func testStableIdentityAndSettingsRoundTrip() throws {
        let checkpoint = try XCTUnwrap(plan(event).first)
        XCTAssertEqual(checkpoint.identity, "ios:8:event:📅:6:work:α:\(event.beginMillis):1")
        let decoded = try JSONDecoder().decode(AlertCheckpoint.self, from: JSONEncoder().encode(checkpoint))
        XCTAssertEqual(checkpoint, decoded)
        let renamed = CalendarEvent(eventId: event.eventId, calendarId: event.calendarId,
                                beginMillis: event.beginMillis, endMillis: event.endMillis, title: "Renamed fixture")
        XCTAssertEqual(plan(renamed).first?.identity, checkpoint.identity)
        XCTAssertNotEqual(plan(occurrence(begin: event.beginMillis + 1, end: event.endMillis)).first?.identity,
                          checkpoint.identity)
    }

    func testMuteIdentitiesAreScopedByOpaqueCalendarOccurrenceAndSeriesIds() {
        var recurring = event
        recurring.isRepeating = true
        recurring.seriesId = "master:α"
        XCTAssertEqual(occurrenceMuteIdentity(recurring),
                       "occurrence:6:work:α:8:event:📅:\(event.beginMillis)")
        XCTAssertEqual(seriesMuteIdentity(recurring), "series:6:work:α:8:master:α")
        XCTAssertNil(seriesMuteIdentity(event))
        XCTAssertNil(seriesMuteIdentity(calendarId: event.calendarId, seriesId: nil))
    }

    func testMuteBlocksDeliveryButKeepsPlannedCheckpointVisibleForTurnedOff() throws {
        let checkpoint = try XCTUnwrap(plan(event).first)
        var value = settings
        value.occurrenceMutes = [occurrenceMuteIdentity(event): event.endMillis + 1]
        XCTAssertTrue(isMuted(event, settings: value, nowMillis: now))
        XCTAssertEqual(alarmPlan(events: [event], settings: value, nowMillis: now).count, 1)
        XCTAssertFalse(validateAlarm(checkpoint, current: event, settings: value,
                                     nowMillis: checkpoint.originalAtMillis))

        var recurring = event
        recurring.isRepeating = true
        recurring.seriesId = "series"
        value.occurrenceMutes = nil
        value.seriesMutes = [try XCTUnwrap(seriesMuteIdentity(recurring))]
        XCTAssertTrue(isMuted(recurring, settings: value, nowMillis: now))
        XCTAssertFalse(validateAlarm(checkpoint, current: recurring, settings: value,
                                     nowMillis: checkpoint.originalAtMillis))
    }

    func testExpiredOccurrenceMuteDoesNotBlockCurrentDelivery() throws {
        let checkpoint = try XCTUnwrap(plan(event).first)
        var value = settings
        value.occurrenceMutes = [occurrenceMuteIdentity(event): now]
        XCTAssertFalse(isMuted(event, settings: value, nowMillis: now))
        XCTAssertTrue(validateAlarm(checkpoint, current: event, settings: value,
                                    nowMillis: checkpoint.originalAtMillis))
    }

    // C06: trigger-time checks reject deleted/moved/cancelled/declined/changed settings.
    func testStaleAndEarlyTriggersAreHarmless() throws {
        let checkpoint = try XCTUnwrap(plan(event).first)
        let fire = checkpoint.originalAtMillis
        XCTAssertTrue(validateAlarm(checkpoint, current: event, settings: settings, nowMillis: fire))
        XCTAssertFalse(validateAlarm(checkpoint, current: nil, settings: settings, nowMillis: fire))
        XCTAssertFalse(validateAlarm(checkpoint, current: occurrence(begin: event.beginMillis + 1, end: event.endMillis), settings: settings, nowMillis: fire))
        for change in [0, 1, 2, 3] {
            var changed = event
            switch change {
            case 0: changed.cancelled = true
            case 1: changed.declined = true
            case 2: changed.allDay = true
            default: changed.hasAttendees = false
            }
            XCTAssertFalse(validateAlarm(checkpoint, current: changed, settings: settings, nowMillis: fire))
        }
        XCTAssertFalse(validateAlarm(checkpoint, current: event, settings: AppSettings(), nowMillis: fire))
        var value = settings
        value.leadMinutes = [10]
        XCTAssertFalse(validateAlarm(checkpoint, current: event, settings: value, nowMillis: fire))
        XCTAssertFalse(validateAlarm(checkpoint, current: event, settings: settings, nowMillis: fire - 1))
        XCTAssertFalse(validateAlarm(checkpoint, current: event, settings: settings, nowMillis: event.endMillis))
    }

    // C06/C09: validation permits at-start and snoozed delivery while still ongoing.
    func testAtStartAndOngoingDelivery() throws {
        var value = settings
        value.leadMinutes = [0]
        let checkpoint = try XCTUnwrap(alarmPlan(events: [event], settings: value, nowMillis: now).first)
        XCTAssertTrue(validateAlarm(checkpoint, current: event, settings: value, nowMillis: event.beginMillis))
        XCTAssertTrue(validateAlarm(checkpoint, current: event, settings: value, nowMillis: event.beginMillis + 60_000))
        XCTAssertTrue(alarmPlan(events: [event], settings: value, nowMillis: event.beginMillis).isEmpty)
    }

    func testPlanIsOrderedAndIdempotent() {
        let later = occurrence(begin: event.beginMillis + 60_000, end: event.endMillis)
        let first = alarmPlan(events: [later, event, event], settings: settings, nowMillis: now)
        XCTAssertEqual(first.map(\.beginMillis), [event.beginMillis, later.beginMillis])
        XCTAssertEqual(first, alarmPlan(events: [later, event, event], settings: settings, nowMillis: now))
    }

    func testOpaqueProviderIdsAndCalendarsRemainIndependent() throws {
        let other = CalendarEvent(eventId: event.eventId, calendarId: "other:📆",
                                  beginMillis: event.beginMillis, endMillis: event.endMillis, title: "Invented other")
        var value = settings
        value.calendars[other.calendarId] = CalendarPreference(enabled: true)
        let planned = alarmPlan(events: [event, other, other], settings: value, nowMillis: now)
        XCTAssertEqual(planned.count, 2)
        XCTAssertEqual(Set(planned.map(\.identity)).count, 2)
        XCTAssertEqual(planned, alarmPlan(events: [other, event], settings: value, nowMillis: now))
        let checkpoint = try XCTUnwrap(planned.first { $0.calendarId == event.calendarId })
        XCTAssertFalse(validateAlarm(checkpoint, current: other, settings: value, nowMillis: checkpoint.originalAtMillis))
        let malformed = AlertCheckpoint(eventId: checkpoint.eventId, calendarId: checkpoint.calendarId,
                                        beginMillis: checkpoint.beginMillis, originalAtMillis: checkpoint.originalAtMillis + 1,
                                        leadMinutes: checkpoint.leadMinutes)
        XCTAssertFalse(validateAlarm(malformed, current: event, settings: value, nowMillis: malformed.originalAtMillis))
    }

    func testUnsupportedOffsetsAndMissedCheckpointsAreIgnored() {
        var value = settings
        value.leadMinutes = [-1, 3]
        XCTAssertTrue(alarmPlan(events: [event], settings: value, nowMillis: now).isEmpty)
        value.leadMinutes = [10, 1]
        XCTAssertEqual(alarmPlan(events: [event], settings: value, nowMillis: now + 1).map(\.leadMinutes), [1])
        let invalid = AlertCheckpoint(eventId: event.eventId, calendarId: event.calendarId,
                                      beginMillis: event.beginMillis, originalAtMillis: now, leadMinutes: 3)
        XCTAssertFalse(validateAlarm(invalid, current: event, settings: value, nowMillis: now))
    }

    func testEventKitResponseAndRepeatingMapping() {
        XCTAssertEqual(eventKitResponse(nil), .noReply)
        XCTAssertEqual(currentUserResponse(nil), .noReply)
        XCTAssertEqual(eventKitResponse(.accepted), .accepted)
        XCTAssertEqual(eventKitResponse(.tentative), .tentative)
        XCTAssertEqual(eventKitResponse(.declined), .declined)
        XCTAssertEqual(eventKitRepeating(hasRecurrenceRules: false, isDetached: true, hasOccurrenceDate: false), true)
        XCTAssertEqual(eventKitRepeating(hasRecurrenceRules: false, isDetached: false, hasOccurrenceDate: true), true)
        XCTAssertEqual(eventKitRepeating(hasRecurrenceRules: false, isDetached: false, hasOccurrenceDate: false), false)
        XCTAssertEqual(eventKitSeriesIdentity(externalIdentifier: "series:provider",
                                               calendarItemIdentifier: "item:occurrence"), "series:provider")
        XCTAssertEqual(eventKitSeriesIdentity(externalIdentifier: nil,
                                               calendarItemIdentifier: "item:fallback"), "item:fallback")
        XCTAssertEqual(eventKitSeriesIdentity(externalIdentifier: "",
                                               calendarItemIdentifier: "item:fallback"), "item:fallback")
    }

    func testRSVPAndRepeatFiltersApplyToPlanningIncludingMissingResponse() throws {
        var value = settings
        value.calendars[event.calendarId]?.eventFilters = EventFilters()
        let missing = event
        let accepted = CalendarEvent(eventId: "accepted", calendarId: event.calendarId,
                                     beginMillis: event.beginMillis, endMillis: event.endMillis,
                                     title: event.title, response: .accepted)
        let declined = CalendarEvent(eventId: "declined", calendarId: event.calendarId,
                                     beginMillis: event.beginMillis, endMillis: event.endMillis,
                                     title: event.title, declined: true, response: .declined)
        XCTAssertEqual(try checkedAlarmPlan(events: [missing, accepted, declined], settings: value, nowMillis: now).checkpoints.count, 2)

        var repeatingFilters = EventFilters()
        repeatingFilters.repeatChoice = .repeating
        value.calendars[event.calendarId]?.eventFilters = repeatingFilters
        var exception = event
        exception.isRepeating = true
        XCTAssertEqual(alarmPlan(events: [event, exception], settings: value, nowMillis: now).count, 1)
        exception.cancelled = true
        XCTAssertTrue(alarmPlan(events: [exception], settings: value, nowMillis: now).isEmpty)
    }

    func testTitleRulesSupportContainsExactRegexIncludesExcludesAndAnyAll() throws {
        var value = settings
        var filters = EventFilters()
        filters.titleRules = [EventTitleRule(effect: .include, match: .contains, pattern: "invented")]
        value.calendars[event.calendarId]?.eventFilters = filters
        XCTAssertEqual(try checkedAlarmPlan(events: [event], settings: value, nowMillis: now).checkpoints.count, 1)

        filters.titleRules = [EventTitleRule(effect: .include, match: .exact, pattern: "INVENTED MEETING")]
        value.calendars[event.calendarId]?.eventFilters = filters
        XCTAssertEqual(try checkedAlarmPlan(events: [event], settings: value, nowMillis: now).checkpoints.count, 1)

        filters.titleRules = [EventTitleRule(effect: .include, match: .regex, pattern: "invented\\s+meeting")]
        value.calendars[event.calendarId]?.eventFilters = filters
        XCTAssertEqual(try checkedAlarmPlan(events: [event], settings: value, nowMillis: now).checkpoints.count, 1)

        filters.titleRules = [
            EventTitleRule(effect: .include, match: .contains, pattern: "Invented"),
            EventTitleRule(effect: .include, match: .contains, pattern: "Review")
        ]
        filters.titleMode = .any
        value.calendars[event.calendarId]?.eventFilters = filters
        XCTAssertEqual(try checkedAlarmPlan(events: [event], settings: value, nowMillis: now).checkpoints.count, 1)
        filters.titleMode = .all
        value.calendars[event.calendarId]?.eventFilters = filters
        XCTAssertTrue(try checkedAlarmPlan(events: [event], settings: value, nowMillis: now).checkpoints.isEmpty)

        filters.titleRules.append(EventTitleRule(effect: .exclude, match: .contains, pattern: "invented"))
        value.calendars[event.calendarId]?.eventFilters = filters
        XCTAssertTrue(try checkedAlarmPlan(events: [event], settings: value, nowMillis: now).checkpoints.isEmpty)
    }

    func testInvalidAndOverlongTitleRulesFailClosed() throws {
        var value = settings
        var filters = EventFilters()
        filters.titleRules = [EventTitleRule(effect: .include, match: .regex, pattern: "[")]
        value.calendars[event.calendarId]?.eventFilters = filters
        let invalid = try checkedAlarmPlan(events: [event], settings: value, nowMillis: now)
        XCTAssertTrue(invalid.checkpoints.isEmpty)
        XCTAssertEqual(invalid.filterError, .invalidPattern(0))

        filters.titleRules = [EventTitleRule(effect: .include, match: .regex, pattern: String(repeating: "a", count: maximumEventTitlePatternLength + 1))]
        XCTAssertEqual(validateEventFilters(filters), .patternTooLong(0))
        XCTAssertThrowsError(try eventFilterPreview(events: [event], calendarId: event.calendarId,
                                                    preference: value.preference(for: event.calendarId),
                                                    defaultTimes: [1], filters: filters, nowMillis: now))
    }

    func testLongRegexTitleIsBounded() throws {
        let longTitle = CalendarEvent(eventId: event.eventId, calendarId: event.calendarId,
                                      beginMillis: event.beginMillis, endMillis: event.endMillis,
                                      title: String(repeating: "a", count: 4_097))
        var value = settings
        var filters = EventFilters()
        filters.titleRules = [EventTitleRule(effect: .include, match: .regex, pattern: "(a+)+$")]
        value.calendars[event.calendarId]?.eventFilters = filters
        let result = try checkedAlarmPlan(events: [longTitle], settings: value, nowMillis: now)
        XCTAssertTrue(result.checkpoints.isEmpty)
        XCTAssertEqual(result.filterError, .matchTooSlow(0))
    }

    func testCatastrophicRegexMatchStopsAtItsDeadline() throws {
        let longNearMatch = CalendarEvent(eventId: event.eventId, calendarId: event.calendarId,
                                          beginMillis: event.beginMillis, endMillis: event.endMillis,
                                          title: String(repeating: "a", count: 4_000) + "b")
        var value = settings
        var filters = EventFilters()
        filters.titleRules = [EventTitleRule(effect: .include, match: .regex, pattern: "(a+)+$")]
        value.calendars[event.calendarId]?.eventFilters = filters
        let result = try checkedAlarmPlan(events: [longNearMatch], settings: value, nowMillis: now)
        XCTAssertTrue(result.checkpoints.isEmpty)
        XCTAssertEqual(result.filterError, .matchTooSlow(0))
    }

    func testPreviewCountsUniqueEventsAndReturnsNextThreeForDisabledCalendar() throws {
        var preference = CalendarPreference(enabled: false)
        let rows = (1...5).map { offset in
            CalendarEvent(eventId: "preview-\(offset)", calendarId: event.calendarId,
                          beginMillis: event.beginMillis + Int64(offset) * 60_000,
                          endMillis: event.endMillis + Int64(offset) * 60_000,
                          title: "Invented \(offset)")
        }
        preference.eventFilters = EventFilters()
        let preview = try eventFilterPreview(events: rows + [rows[0]], calendarId: event.calendarId,
                                             preference: preference, defaultTimes: [1], filters: EventFilters(), nowMillis: now)
        XCTAssertEqual(preview.count, 5)
        XCTAssertEqual(preview.upcoming.map(\.eventId), ["preview-1", "preview-2", "preview-3"])
        XCTAssertFalse(preference.enabled)
    }

    private func plan(_ event: CalendarEvent) -> [AlertCheckpoint] {
        alarmPlan(events: [event], settings: settings, nowMillis: now)
    }

    private func occurrence(begin: Int64, end: Int64) -> CalendarEvent {
        CalendarEvent(eventId: event.eventId, calendarId: event.calendarId, beginMillis: begin,
                      endMillis: end, title: event.title)
    }
}

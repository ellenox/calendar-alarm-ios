import SwiftUI
import XCTest
@testable import CalendarAlarm

final class SettingsTests: XCTestCase {
    func testDefaultsKeepEveryCalendarOff() {
        let settings = AppSettings()
        XCTAssertFalse(settings.preference(for: "new-calendar").enabled)
        XCTAssertTrue(settings.preference(for: "new-calendar").allTimedEvents)
        XCTAssertEqual(settings.leadMinutes, [1])
        XCTAssertEqual(settings.setupStage, .welcome)
    }

    func testSoundRoundTripAndLegacyDefault() throws {
        var settings = AppSettings()
        XCTAssertEqual(settings.sound, .deviceDefault)
        for sound in [AlarmSound.bell, .chime, .deviceDefault] {
            settings.sound = sound
            let data = try PropertyListEncoder().encode(settings)
            let loaded = try PropertyListDecoder().decode(AppSettings.self, from: data)
            XCTAssertEqual(loaded.sound, sound)
        }
    }

    func testSavedMeetingsOnlyChoiceSurvivesRoundTrip() throws {
        var settings = AppSettings()
        settings.calendars["calendar"] = CalendarPreference(enabled: true, allTimedEvents: false)
        let data = try PropertyListEncoder().encode(settings)
        let loaded = try PropertyListDecoder().decode(AppSettings.self, from: data)
        XCTAssertFalse(loaded.preference(for: "calendar").allTimedEvents)
    }

    func testEditingDisabledCalendarDoesNotEnableItAndSurvivesRoundTrip() throws {
        var settings = AppSettings()
        settings.calendars["opaque:calendar/α"] = CalendarPreference(
            enabled: false, allTimedEvents: true, customLeadMinutes: [10, 1]
        )
        let data = try PropertyListEncoder().encode(settings)
        let loaded = try PropertyListDecoder().decode(AppSettings.self, from: data)
        XCTAssertFalse(loaded.preference(for: "opaque:calendar/α").enabled)
        XCTAssertTrue(loaded.preference(for: "opaque:calendar/α").allTimedEvents)
        XCTAssertEqual(loaded.times(for: "opaque:calendar/α"), [10, 1])
    }

    func testEventFiltersRoundTripWithoutEnablingCalendar() throws {
        var settings = AppSettings()
        var preference = CalendarPreference(enabled: false)
        var filters = EventFilters()
        filters.responses = [.accepted, .declined]
        filters.repeatChoice = .repeating
        filters.titleMode = .all
        filters.titleRules = [EventTitleRule(effect: .include, match: .regex, pattern: "Planning.*Review")]
        preference.eventFilters = filters
        settings.calendars["calendar"] = preference
        let data = try PropertyListEncoder().encode(settings)
        let loaded = try PropertyListDecoder().decode(AppSettings.self, from: data)
        XCTAssertFalse(loaded.preference(for: "calendar").enabled)
        XCTAssertEqual(loaded.preference(for: "calendar").eventFilters, filters)
    }

    func testOccurrenceAndSeriesMutePreferencesRoundTrip() throws {
        var settings = AppSettings()
        settings.occurrenceMutes = ["occurrence:8:calendar:5:event:1": 9_000_000]
        settings.seriesMutes = ["series:8:calendar:6:series"]
        let data = try PropertyListEncoder().encode(settings)
        XCTAssertEqual(try PropertyListDecoder().decode(AppSettings.self, from: data), settings)
    }

    func testLegacySettingsWithoutMuteFieldsAndSnoozeMetadataStillLoad() throws {
        let checkpoint = AlertCheckpoint(eventId: "event", calendarId: "calendar", beginMillis: 600_000,
                                         originalAtMillis: 0, leadMinutes: 10)
        var settings = AppSettings()
        settings.snoozes[checkpoint.identity] = SnoozedCheckpoint(checkpoint: checkpoint, dueMillis: 60_000)
        var root = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: PropertyListEncoder().encode(settings), options: [], format: nil) as? [String: Any])
        root.removeValue(forKey: "occurrenceMutes")
        root.removeValue(forKey: "seriesMutes")
        var snoozes = try XCTUnwrap(root["snoozes"] as? [String: [String: Any]])
        var snooze = try XCTUnwrap(snoozes[checkpoint.identity])
        snooze.removeValue(forKey: "seriesId")
        snooze.removeValue(forKey: "cancelledByMute")
        snoozes[checkpoint.identity] = snooze
        root["snoozes"] = snoozes
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        let loaded = try PropertyListDecoder().decode(AppSettings.self, from: data)
        XCTAssertNil(loaded.occurrenceMutes)
        XCTAssertNil(loaded.seriesMutes)
        XCTAssertNil(loaded.snoozes[checkpoint.identity]?.seriesId)
        XCTAssertNil(loaded.snoozes[checkpoint.identity]?.cancelledByMute)
    }

    func testLegacyCalendarPreferenceWithoutFiltersStillLoads() throws {
        var settings = AppSettings()
        settings.calendars["calendar"] = CalendarPreference(enabled: false)
        var root = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: PropertyListEncoder().encode(settings), options: [], format: nil) as? [String: Any])
        let calendars = try XCTUnwrap(root["calendars"] as? [String: [String: Any]])
        var preference = try XCTUnwrap(calendars["calendar"])
        preference.removeValue(forKey: "eventFilters")
        root["calendars"] = ["calendar": preference]
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        let loaded = try PropertyListDecoder().decode(AppSettings.self, from: data)
        XCTAssertNil(loaded.preference(for: "calendar").eventFilters)
    }

    func testInvalidRegexCannotBePersisted() throws {
        let suiteName = "calendar-alarm-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        var settings = AppSettings()
        var preference = CalendarPreference()
        var filters = EventFilters()
        filters.titleRules = [EventTitleRule(effect: .include, match: .regex, pattern: "[")]
        preference.eventFilters = filters
        settings.calendars["calendar"] = preference
        XCTAssertThrowsError(try DeviceSettings(defaults: defaults).save(settings))
    }

    func testMultipleTimesRetainLastChoice() {
        XCTAssertEqual(togglingTime(1, in: [1]), [1])
        XCTAssertEqual(togglingTime(10, in: [1]), [1, 10])
        XCTAssertEqual(togglingTime(1, in: [1, 10]), [10])
    }

    func testSettingsStorePersistsPreferencesInIsolatedSuite() throws {
        let suiteName = "calendar-alarm-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = DeviceSettings(defaults: defaults)
        var settings = try store.load()
        XCTAssertFalse(settings.masterPaused)
        settings.masterPaused = true
        settings.quickAlarms = [QuickAlarm(id: "quick-" + UUID().uuidString, atMillis: 120_000, label: "Break")]
        settings.appearance = .dark
        settings.setupStage = .deferred
        settings.leadMinutes = [5, 1]
        try store.save(settings)
        let loaded = try store.load()
        XCTAssertEqual(loaded.quickAlarms, settings.quickAlarms)
        XCTAssertTrue(loaded.masterPaused)
        XCTAssertEqual(loaded.appearance, .dark)
        XCTAssertEqual(loaded.setupStage, .deferred)
        XCTAssertEqual(loaded.leadMinutes, [5, 1])
    }

    func testCorruptSettingsProduceExplicitFailure() {
        let suiteName = "calendar-alarm-tests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Could not create isolated settings suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(Data([0, 1, 2]), forKey: DeviceSettings.storageKey)
        XCTAssertThrowsError(try DeviceSettings(defaults: defaults).load())
    }

    func testLegacySettingsWithoutSystemRecordsStillLoad() throws {
        var encoded = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: PropertyListEncoder().encode(AppSettings()), options: [], format: nil) as? [String: Any])
        encoded.removeValue(forKey: "systemAlarms")
        let data = try PropertyListSerialization.data(fromPropertyList: encoded, format: .binary, options: 0)
        let loaded = try PropertyListDecoder().decode(AppSettings.self, from: data)
        XCTAssertNil(loaded.systemAlarms)
        XCTAssertEqual(loaded.leadMinutes, [1])
    }

    func testSystemRecordsPersistOnlyOperationalData() throws {
        var settings = AppSettings()
        let checkpoint = AlertCheckpoint(eventId: "opaque:α", calendarId: "calendar", beginMillis: 600_000,
                                         originalAtMillis: 0, leadMinutes: 10)
        settings.systemAlarms = [UUID().uuidString: SystemAlarmRecord(checkpoint: checkpoint, atMillis: 0,
                                                                    expiresMillis: 4_000_000, isSnooze: false)]
        let data = try PropertyListEncoder().encode(settings)
        XCTAssertEqual(try PropertyListDecoder().decode(AppSettings.self, from: data), settings)
        let root = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
        let records = try XCTUnwrap(root["systemAlarms"] as? [String: [String: Any]])
        let record = try XCTUnwrap(records.values.first)
        XCTAssertEqual(Set(record.keys), ["checkpoint", "atMillis", "expiresMillis", "isSnooze", "confirmed"])
    }

    func testEmptyOrUnsupportedLeadTimesCannotBePersisted() throws {
        let suiteName = "calendar-alarm-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = DeviceSettings(defaults: defaults)
        var settings = AppSettings()
        settings.leadMinutes = []
        XCTAssertThrowsError(try store.save(settings))
        settings.leadMinutes = [3]
        XCTAssertThrowsError(try store.save(settings))
    }
}

@MainActor
final class AppearanceTests: XCTestCase {
    func testTextContrastInBothAppearances() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            func luminance(_ color: Color) -> Double {
                let resolved = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
                var red = CGFloat.zero, green = CGFloat.zero, blue = CGFloat.zero, alpha = CGFloat.zero
                XCTAssertTrue(resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
                func linear(_ channel: Double) -> Double {
                    channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
            }
            func check(_ text: Color, on background: Color) {
                let a = luminance(text), b = luminance(background)
                XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5)
            }
            for background in [AppTheme.paper, AppTheme.surface, AppTheme.ringingSurface, AppTheme.attentionSurface] {
                check(AppTheme.ink, on: background)
                check(AppTheme.muted, on: background)
            }
            check(AppTheme.accent, on: AppTheme.paper)
            check(AppTheme.onAccent, on: AppTheme.accent)
            check(AppTheme.attention, on: AppTheme.attentionSurface)
        }
    }

    func testLongAlarmContentFitsCompactWidthAndGrowsWithTextSize() {
        let event = CalendarEvent(eventId: "e", calendarId: "c", beginMillis: 60000, endMillis: 120000,
                                  title: String(repeating: "LongMeetingName", count: 5))
        let checkpoint = AlertCheckpoint(eventId: "e", calendarId: "c", beginMillis: 60000, originalAtMillis: 0, leadMinutes: 1)
        let alert = UpcomingAlert(checkpoint: checkpoint, event: event, atMillis: 0)
        func measure(_ size: DynamicTypeSize) -> CGSize {
            let content = VStack {
                NextAlarmCard(title: "Planned alarm", alert: .calendar(alert), calendar: "Example calendar", enabled: .constant(true), switchToFocus: .constant(nil)) {}
                AgendaRow(alert: .calendar(alert), calendar: "Example calendar", enabled: .constant(true), switchToFocus: .constant(nil)) {}
                SettingsOptionRow(title: "Alarm availability", value: "Requires iOS 26")
            }.dynamicTypeSize(size)
            let host = UIHostingController(rootView: content)
            let size = host.sizeThatFits(in: CGSize(width: 272, height: 20000))
            // SwiftUI rounds child frames to the display pixel grid.
            let pixel = 1 / max(1, host.traitCollection.displayScale)
            XCTAssertLessThanOrEqual(size.width, 272 + pixel)
            return size
        }
        let normal = measure(.large)
        let expanded = measure(.accessibility5)
        XCTAssertGreaterThan(expanded.height, normal.height)
    }
}

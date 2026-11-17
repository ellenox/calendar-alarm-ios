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
        settings.appearance = .dark
        settings.setupStage = .deferred
        settings.leadMinutes = [5, 1]
        try store.save(settings)
        let loaded = try store.load()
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

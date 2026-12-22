import Foundation

enum AppAppearance: String, Codable, CaseIterable {
    case system, light, dark

    var label: String {
        switch self {
        case .system: return "Device setting"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

enum OnboardingStage: String, Codable {
    case welcome, calendars, timing, capability, complete, deferred

    var isActive: Bool { self != .complete && self != .deferred }
}

enum CalendarAccess: Equatable, Sendable {
    case notRequested, allowed, denied, restricted, writeOnly, unavailable
}

enum NotificationAccess: Equatable, Sendable {
    case notRequested, allowed, denied, unavailable
}

enum EventResponse: String, Codable, CaseIterable, Hashable, Sendable {
    case accepted, tentative, noReply, declined
}

enum EventRepeatChoice: String, Codable, CaseIterable, Equatable, Sendable {
    case any, repeating, oneTime
}

enum EventTitleEffect: String, Codable, Equatable, Sendable {
    case include, exclude
}

enum EventTitleMatch: String, Codable, Equatable, Sendable {
    case contains, exact, regex
}

enum EventTitleMode: String, Codable, Equatable, Sendable {
    case any, all
}

struct EventTitleRule: Codable, Equatable, Sendable {
    var effect: EventTitleEffect
    var match: EventTitleMatch
    var pattern: String
}

struct EventFilters: Codable, Equatable, Sendable {
    var responses: Set<EventResponse> = [.accepted, .tentative, .noReply]
    var repeatChoice = EventRepeatChoice.any
    var titleMode = EventTitleMode.any
    var titleRules: [EventTitleRule] = []
}

struct PreparedEventFilter: Sendable {
    let filters: EventFilters
    let response: EventResponse?
    let declined: Bool
    let isRepeating: Bool
    let result: Result<Bool, EventFilterError>
}

enum AppIssue: Error, Equatable {
    case calendarAccess, calendarUnavailable, storageUnavailable, systemAlarmUnavailable, filterUnavailable
    case notificationPermissionDenied, notificationUnavailable

    var message: String {
        switch self {
        case .notificationPermissionDenied: return "Allow notifications in iPhone Settings to show the silent test notification."
        case .notificationUnavailable: return "The silent test notification could not be scheduled. Try again."
        case .systemAlarmUnavailable: return "System alarms could not be updated. Some alarms may be missing or out of date. Try refreshing."
        case .calendarAccess: return "Allow calendar access to find meetings on this phone."
        case .calendarUnavailable: return "Your calendars could not be read. Try refreshing."
        case .storageUnavailable: return "Settings could not be loaded or saved. Please try again."
        case .filterUnavailable: return "The event filters could not be applied. Review them and try again."
        }
    }
}

struct CalendarPreference: Codable, Equatable, Sendable {
    var enabled = false
    var allTimedEvents = true
    var customLeadMinutes: [Int]?
    var eventFilters: EventFilters?
}

enum AlarmSound: String, Codable, CaseIterable {
    case deviceDefault, bell, chime

    var label: String {
        switch self {
        case .deviceDefault: "Device default"
        case .bell: "Bell"
        case .chime: "Chime"
        }
    }
}

struct AppSettings: Codable, Equatable {
    var calendars: [String: CalendarPreference] = [:]
    var leadMinutes = [1]
    private var selectedSound: AlarmSound?
    var sound: AlarmSound {
        get { selectedSound ?? .deviceDefault }
        set { selectedSound = newValue == .deviceDefault ? nil : newValue }
    }
    var appearance = AppAppearance.system
    var setupStage = OnboardingStage.welcome
    var skipped: [String: Int64] = [:]
    var occurrenceMutes: [String: Int64]?
    var seriesMutes: Set<String>?
    var consumed: [String: Int64] = [:]
    var snoozes: [String: SnoozedCheckpoint] = [:]
    var quickAlarms: [QuickAlarm]?
    var systemAlarms: [String: SystemAlarmRecord]?
    // Older property lists have no pause key.
    private var paused: Bool?
    var masterPaused: Bool {
        get { paused ?? false }
        set { paused = newValue ? true : nil }
    }

    func preference(for id: String) -> CalendarPreference {
        calendars[id] ?? CalendarPreference()
    }

    func times(for id: String) -> [Int] {
        preference(for: id).customLeadMinutes ?? leadMinutes
    }
}

let alarmTimeOptions = [0, 1, 2, 5, 10, 30, 60, 1440, 2880]

func togglingTime(_ time: Int, in selected: [Int]) -> [Int] {
    guard alarmTimeOptions.contains(time) else { return selected }
    if !selected.contains(time) { return (selected + [time]).sorted() }
    return selected.count > 1 ? selected.filter { $0 != time } : selected
}

func alarmTimeLabel(_ minutes: Int) -> String {
    switch minutes {
    case 0: return "At start"
    case 60: return "1 hour before"
    case 1440: return "1 day before"
    case 2880: return "2 days before"
    default: return "\(minutes) \(minutes == 1 ? "minute" : "minutes") before"
    }
}

func timingSummary(_ times: [Int]) -> String {
    times.sorted(by: >).map(alarmTimeLabel).joined(separator: " · ")
}

struct DeviceCalendar: Identifiable, Sendable {
    let id: String
    let name: String
    let source: String
}

struct CalendarEvent: Sendable {
    let eventId: String
    let calendarId: String
    let beginMillis: Int64
    let endMillis: Int64
    let title: String
    var seriesId: String? = nil
    var allDay = false
    var cancelled = false
    var declined = false
    var hasAttendees = true
    var response: EventResponse?
    var isRepeating = false
    var preparedFilter: PreparedEventFilter?

    var effectiveResponse: EventResponse { response ?? (declined ? .declined : .noReply) }
}

struct CalendarRead: Sendable {
    let access: CalendarAccess
    var calendars: [DeviceCalendar] = []
    var events: [CalendarEvent] = []
}

struct AlertCheckpoint: Codable, Equatable {
    let eventId: String
    let calendarId: String
    let beginMillis: Int64
    let originalAtMillis: Int64
    let leadMinutes: Int

    // Preserve existing persisted keys: Kotlin string lengths counted UTF-16 code units.
    var identity: String {
        "ios:\(eventId.utf16.count):\(eventId):\(calendarId.utf16.count):\(calendarId):\(beginMillis):\(leadMinutes)"
    }
}

struct SnoozedCheckpoint: Codable, Equatable {
    let checkpoint: AlertCheckpoint
    let dueMillis: Int64
    var seriesId: String? = nil
    var cancelledByMute: Bool? = nil
}

enum AlarmOffScope: Equatable {
    case checkpoint, occurrence, series
}

struct QuickAlarm: Identifiable, Codable, Equatable {
    let id: String
    let atMillis: Int64
    let label: String
    var isSnooze = false

    var title: String { label.isEmpty ? "Quick alarm" : label }
}

enum AgendaItem: Identifiable {
    case calendar(UpcomingAlert)
    case quick(QuickAlarm)

    var id: String {
        switch self {
        case .calendar(let alert): alert.id
        case .quick(let alarm): alarm.id
        }
    }

    var atMillis: Int64 {
        switch self {
        case .calendar(let alert): alert.atMillis
        case .quick(let alarm): alarm.atMillis
        }
    }
}

struct UpcomingAlert: Identifiable {
    let checkpoint: AlertCheckpoint
    let event: CalendarEvent
    let atMillis: Int64
    var isSnooze = false

    var id: String { checkpoint.identity }
}

struct RingingDelivery: Identifiable {
    let id: UUID
    let alert: UpcomingAlert?
    let isTest: Bool
    var quick: QuickAlarm?

    var title: String {
        if let quick { return quick.title }
        if isTest { return "Calendar Alarm test" }
        guard let title = alert?.event.title, !title.isEmpty else { return "Calendar meeting" }
        return title
    }
}

func epochMillis(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1_000) }
func dateFromMillis(_ value: Int64) -> Date { Date(timeIntervalSince1970: Double(value) / 1_000) }

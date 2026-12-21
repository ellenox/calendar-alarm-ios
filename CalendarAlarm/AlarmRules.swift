import Foundation

let schedulingHorizonMillis: Int64 = 7 * 24 * 60 * 60_000
let maximumEventTitleRules = 32
let maximumEventTitlePatternLength = 120
private let maximumRegexTitleLength = 4_096
private let maximumRegexEvaluationSeconds = 0.02

enum EventFilterError: Error, Equatable, Sendable {
    case tooManyRules
    case patternTooLong(Int)
    case invalidPattern(Int)
    case matchTooSlow(Int)
    case unavailable

    var message: String {
        switch self {
        case .tooManyRules:
            return "Use at most 32 title rules."
        case .patternTooLong(let index):
            return "Title rule \(index + 1) must be 120 characters or fewer."
        case .invalidPattern(let index):
            return "Check the regular expression in title rule \(index + 1)."
        case .matchTooSlow(let index):
            return "Title rule \(index + 1) took too long. Try a simpler pattern."
        case .unavailable:
            return "The filters could not be checked. Try again."
        }
    }
}

struct EventFilterPreview: Sendable {
    let count: Int
    let upcoming: [CalendarEvent]
}

struct AlarmPlanResult {
    let checkpoints: [AlertCheckpoint]
    let filterError: EventFilterError?
}

func validateEventFilters(_ filters: EventFilters) -> EventFilterError? {
    guard filters.titleRules.count <= maximumEventTitleRules else { return .tooManyRules }
    for (index, rule) in filters.titleRules.enumerated() {
        guard rule.pattern.utf16.count <= maximumEventTitlePatternLength else { return .patternTooLong(index) }
        guard rule.match == .regex, !rule.pattern.isEmpty else { continue }
        do {
            _ = try NSRegularExpression(pattern: rule.pattern, options: [.caseInsensitive])
        } catch {
            return .invalidPattern(index)
        }
    }
    return nil
}

private func titleRuleMatches(_ rule: EventTitleRule, title: String, index: Int) throws -> Bool {
    switch rule.match {
    case .contains:
        let pattern = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.range(of: pattern, options: [.caseInsensitive, .literal]) != nil
    case .exact:
        let pattern = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.compare(pattern, options: [.caseInsensitive, .literal]) == .orderedSame
    case .regex:
        guard title.utf16.count <= maximumRegexTitleLength else { throw EventFilterError.matchTooSlow(index) }
        let expression: NSRegularExpression
        do {
            expression = try NSRegularExpression(pattern: rule.pattern, options: [.caseInsensitive])
        } catch {
            throw EventFilterError.invalidPattern(index)
        }
        let deadline = ProcessInfo.processInfo.systemUptime + maximumRegexEvaluationSeconds
        var matched = false
        var timedOut = false
        var cancelled = false
        expression.enumerateMatches(in: title, options: [.reportProgress, .reportCompletion],
                                    range: NSRange(title.startIndex..., in: title)) { result, flags, stop in
            if Task.isCancelled {
                cancelled = true
                stop.pointee = true
            } else if flags.contains(.internalError) || ProcessInfo.processInfo.systemUptime >= deadline {
                timedOut = true
                stop.pointee = true
            } else if result != nil {
                matched = true
                stop.pointee = true
            }
        }
        if cancelled { throw CancellationError() }
        if timedOut || ProcessInfo.processInfo.systemUptime >= deadline { throw EventFilterError.matchTooSlow(index) }
        return matched
    }
}

private func matchesEventFilters(_ event: CalendarEvent, filters: EventFilters) throws -> Bool {
    if let error = validateEventFilters(filters) { throw error }
    guard filters.responses.contains(event.effectiveResponse) else { return false }
    switch filters.repeatChoice {
    case .any:
        break
    case .repeating where !event.isRepeating:
        return false
    case .oneTime where event.isRepeating:
        return false
    case .repeating, .oneTime:
        break
    }

    var matchingIncludes: [Bool] = []
    for (index, rule) in filters.titleRules.enumerated() {
        let termIsBlank = rule.match == .regex
            ? rule.pattern.isEmpty
            : rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard !termIsBlank else { continue }
        let matched = try titleRuleMatches(rule, title: event.title, index: index)
        if rule.effect == .exclude, matched { return false }
        if rule.effect == .include { matchingIncludes.append(matched) }
    }
    guard !matchingIncludes.isEmpty else { return true }
    return filters.titleMode == .any ? matchingIncludes.contains(true) : !matchingIncludes.contains(false)
}

func prepareEventFilters(events: [CalendarEvent], preferences: [String: CalendarPreference]) -> [CalendarEvent] {
    var prepared: [CalendarEvent] = []
    prepared.reserveCapacity(events.count)
    for original in events {
        guard !Task.isCancelled else { return events }
        let filters = preferences[original.calendarId]?.eventFilters ?? EventFilters()
        let result: Result<Bool, EventFilterError>
        do {
            result = .success(try matchesEventFilters(original, filters: filters))
        } catch is CancellationError {
            return events
        } catch let error as EventFilterError {
            result = .failure(error)
        } catch {
            result = .failure(.unavailable)
        }
        var event = original
        event.preparedFilter = PreparedEventFilter(filters: filters, response: event.response,
                                                   declined: event.declined, isRepeating: event.isRepeating,
                                                   result: result)
        prepared.append(event)
    }
    return prepared
}

private func eventMatchesFilters(_ event: CalendarEvent, filters: EventFilters) throws -> Bool {
    if let prepared = event.preparedFilter,
       prepared.filters == filters,
       prepared.response == event.response,
       prepared.declined == event.declined,
       prepared.isRepeating == event.isRepeating {
        return try prepared.result.get()
    }
    return try matchesEventFilters(event, filters: filters)
}

private func eligible(_ event: CalendarEvent, settings: AppSettings, nowMillis: Int64) throws -> Bool {
    let preference = settings.preference(for: event.calendarId)
    guard preference.enabled, !event.allDay, !event.cancelled,
          event.endMillis > nowMillis, event.endMillis > event.beginMillis,
          preference.allTimedEvents || event.hasAttendees else { return false }
    return try eventMatchesFilters(event, filters: preference.eventFilters ?? EventFilters())
}

func eligibleEvents(events: [CalendarEvent], settings: AppSettings, nowMillis: Int64) throws -> [CalendarEvent] {
    var matching: [CalendarEvent] = []
    for event in events {
        try Task.checkCancellation()
        guard event.beginMillis > nowMillis,
              event.beginMillis <= nowMillis + schedulingHorizonMillis,
              try eligible(event, settings: settings, nowMillis: nowMillis) else { continue }
        matching.append(event)
    }
    return matching
}

func alarmPlan(events: [CalendarEvent], settings: AppSettings, nowMillis: Int64) -> [AlertCheckpoint] {
    do {
        return try checkedAlarmPlan(events: events, settings: settings, nowMillis: nowMillis).checkpoints
    } catch {
        return []
    }
}

func checkedAlarmPlan(events: [CalendarEvent], settings: AppSettings, nowMillis: Int64) throws -> AlarmPlanResult {
    var seen = Set<String>()
    var planned: [AlertCheckpoint] = []
    var filterError: EventFilterError?
    for event in events {
        try Task.checkCancellation()
        guard event.beginMillis > nowMillis,
              event.beginMillis <= nowMillis + schedulingHorizonMillis else { continue }
        do {
            guard try eligible(event, settings: settings, nowMillis: nowMillis) else { continue }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as EventFilterError {
            filterError = filterError ?? error
            continue
        } catch {
            filterError = filterError ?? .unavailable
            continue
        }
        for minutes in settings.times(for: event.calendarId) where alarmTimeOptions.contains(minutes) {
            let at = event.beginMillis - Int64(minutes) * 60_000
            let alert = AlertCheckpoint(eventId: event.eventId, calendarId: event.calendarId,
                                        beginMillis: event.beginMillis, originalAtMillis: at, leadMinutes: minutes)
            guard at >= nowMillis, seen.insert(alert.identity).inserted else { continue }
            planned.append(alert)
        }
    }
    let ordered = planned.sorted {
        $0.originalAtMillis == $1.originalAtMillis
            ? $0.identity < $1.identity : $0.originalAtMillis < $1.originalAtMillis
    }
    return AlarmPlanResult(checkpoints: ordered, filterError: filterError)
}

func validateAlarm(_ checkpoint: AlertCheckpoint, current: CalendarEvent?, settings: AppSettings, nowMillis: Int64) -> Bool {
    do {
        return try checkedValidateAlarm(checkpoint, current: current, settings: settings, nowMillis: nowMillis)
    } catch {
        return false
    }
}

func occurrenceMuteIdentity(eventId: String, calendarId: String, beginMillis: Int64) -> String {
    "occurrence:\(calendarId.utf16.count):\(calendarId):\(eventId.utf16.count):\(eventId):\(beginMillis)"
}

func occurrenceMuteIdentity(_ event: CalendarEvent) -> String {
    occurrenceMuteIdentity(eventId: event.eventId, calendarId: event.calendarId,
                           beginMillis: event.beginMillis)
}

func seriesMuteIdentity(calendarId: String, seriesId: String?) -> String? {
    guard let seriesId, !seriesId.isEmpty else { return nil }
    return "series:\(calendarId.utf16.count):\(calendarId):\(seriesId.utf16.count):\(seriesId)"
}

func seriesMuteIdentity(_ event: CalendarEvent) -> String? {
    guard event.isRepeating else { return nil }
    return seriesMuteIdentity(calendarId: event.calendarId, seriesId: event.seriesId)
}

func isMuted(_ event: CalendarEvent, settings: AppSettings, nowMillis: Int64) -> Bool {
    let occurrence = occurrenceMuteIdentity(event)
    if let expiry = settings.occurrenceMutes?[occurrence], expiry > nowMillis { return true }
    guard let series = seriesMuteIdentity(event) else { return false }
    return settings.seriesMutes?.contains(series) == true
}

func checkedValidateAlarm(_ checkpoint: AlertCheckpoint, current: CalendarEvent?, settings: AppSettings,
                          nowMillis: Int64) throws -> Bool {
    guard let event = current,
          event.eventId == checkpoint.eventId, event.calendarId == checkpoint.calendarId,
          event.beginMillis == checkpoint.beginMillis,
          alarmTimeOptions.contains(checkpoint.leadMinutes),
          settings.times(for: event.calendarId).contains(checkpoint.leadMinutes),
          !isMuted(event, settings: settings, nowMillis: nowMillis) else { return false }
    return try eligible(event, settings: settings, nowMillis: nowMillis)
        && checkpoint.originalAtMillis == event.beginMillis - Int64(checkpoint.leadMinutes) * 60_000
        && nowMillis >= checkpoint.originalAtMillis
}

func eventFilterPreview(events: [CalendarEvent], calendarId: String, preference: CalendarPreference,
                        defaultTimes: [Int], filters: EventFilters, nowMillis: Int64) throws -> EventFilterPreview {
    if let error = validateEventFilters(filters) { throw error }
    var previewPreference = preference
    previewPreference.enabled = true
    previewPreference.eventFilters = filters
    var settings = AppSettings()
    settings.leadMinutes = defaultTimes
    settings.calendars[calendarId] = previewPreference
    let candidates = prepareEventFilters(events: events.filter { $0.calendarId == calendarId },
                                         preferences: [calendarId: previewPreference])
    let matching = try eligibleEvents(events: candidates, settings: settings, nowMillis: nowMillis)
    var unique: [CalendarEvent] = []
    var seen = Set<String>()
    for event in matching {
        let key = "\(event.eventId.utf16.count):\(event.eventId):\(event.beginMillis)"
        if seen.insert(key).inserted { unique.append(event) }
    }
    unique.sort { left, right in
        left.beginMillis == right.beginMillis ? left.eventId < right.eventId : left.beginMillis < right.beginMillis
    }
    return EventFilterPreview(count: unique.count, upcoming: Array(unique.prefix(3)))
}

import Foundation

let schedulingHorizonMillis: Int64 = 7 * 24 * 60 * 60_000

func alarmPlan(events: [CalendarEvent], settings: AppSettings, nowMillis: Int64) -> [AlertCheckpoint] {
    var seen = Set<String>()
    var planned: [AlertCheckpoint] = []
    for event in events {
        guard event.beginMillis > nowMillis,
              event.beginMillis <= nowMillis + schedulingHorizonMillis,
              eligible(event, settings: settings, nowMillis: nowMillis) else { continue }
        for minutes in settings.times(for: event.calendarId) where alarmTimeOptions.contains(minutes) {
            let at = event.beginMillis - Int64(minutes) * 60_000
            let alert = AlertCheckpoint(eventId: event.eventId, calendarId: event.calendarId,
                                        beginMillis: event.beginMillis, originalAtMillis: at, leadMinutes: minutes)
            guard at >= nowMillis, seen.insert(alert.identity).inserted else { continue }
            planned.append(alert)
        }
    }
    return planned.sorted {
        $0.originalAtMillis == $1.originalAtMillis
            ? $0.identity < $1.identity : $0.originalAtMillis < $1.originalAtMillis
    }
}

func validateAlarm(_ checkpoint: AlertCheckpoint, current: CalendarEvent?, settings: AppSettings, nowMillis: Int64) -> Bool {
    guard let event = current,
          event.eventId == checkpoint.eventId, event.calendarId == checkpoint.calendarId,
          event.beginMillis == checkpoint.beginMillis,
          eligible(event, settings: settings, nowMillis: nowMillis),
          alarmTimeOptions.contains(checkpoint.leadMinutes),
          settings.times(for: event.calendarId).contains(checkpoint.leadMinutes) else { return false }
    return checkpoint.originalAtMillis == event.beginMillis - Int64(checkpoint.leadMinutes) * 60_000
        && nowMillis >= checkpoint.originalAtMillis
}

private func eligible(_ event: CalendarEvent, settings: AppSettings, nowMillis: Int64) -> Bool {
    let preference = settings.preference(for: event.calendarId)
    return preference.enabled && !event.allDay && !event.cancelled && !event.declined
        && event.endMillis > nowMillis && event.endMillis > event.beginMillis
        && (preference.allTimedEvents || event.hasAttendees)
}

import EventKit
import Foundation

func eventKitResponse(_ status: EKParticipantStatus?) -> EventResponse {
    switch status {
    case .accepted: .accepted
    case .tentative: .tentative
    case .declined: .declined
    default: .noReply
    }
}

func currentUserResponse(_ attendees: [EKParticipant]?) -> EventResponse {
    guard let attendee = attendees?.first(where: \.isCurrentUser) else { return .noReply }
    return eventKitResponse(attendee.participantStatus)
}

func eventKitRepeating(hasRecurrenceRules: Bool, isDetached: Bool, hasOccurrenceDate: Bool) -> Bool {
    hasRecurrenceRules || isDetached || hasOccurrenceDate
}

func eventKitSeriesIdentity(externalIdentifier: String?, calendarItemIdentifier: String) -> String {
    // EventKit provides no immutable recurrence-master key for moved detached occurrences.
    guard let externalIdentifier, !externalIdentifier.isEmpty else { return calendarItemIdentifier }
    return externalIdentifier
}

protocol CalendarReading: Sendable {
    func requestAccess() async throws -> CalendarAccess
    func read(calendarIds: Set<String>, from: Date, until: Date) async throws -> CalendarRead
}

actor EventKitCalendarReader: CalendarReading {
    private let store = EKEventStore()

    func requestAccess() async throws -> CalendarAccess {
        do {
            _ = try await store.requestFullAccessToEvents()
            return currentAccess()
        } catch {
            if currentAccess() != .allowed { throw AppIssue.calendarAccess }
            throw AppIssue.calendarUnavailable
        }
    }

    func read(calendarIds: Set<String>, from: Date, until: Date) async throws -> CalendarRead {
        let access = currentAccess()
        guard access == .allowed else { return CalendarRead(access: access) }
        // EventKit calls are synchronous. Actor isolation keeps provider work off the UI actor.
        let calendars = store.calendars(for: .event)
        let selected = calendars.filter { calendarIds.contains($0.calendarIdentifier) }
        let events: [EKEvent]
        if selected.isEmpty {
            events = []
        } else {
            let predicate = store.predicateForEvents(withStart: from, end: until, calendars: selected)
            events = store.events(matching: predicate)
        }
        guard currentAccess() == .allowed else { throw AppIssue.calendarAccess }
        return CalendarRead(
            access: .allowed,
            calendars: calendars.map {
                DeviceCalendar(id: $0.calendarIdentifier, name: $0.title, source: $0.source?.title ?? "Device calendar")
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
            events: try events.map { event in
                guard let calendar = event.calendar,
                      let start = event.startDate,
                      let end = event.endDate else { throw AppIssue.calendarUnavailable }
                let response = currentUserResponse(event.attendees)
                return CalendarEvent(
                    eventId: event.eventIdentifier ?? event.calendarItemIdentifier,
                    calendarId: calendar.calendarIdentifier,
                    beginMillis: epochMillis(start),
                    endMillis: epochMillis(end),
                    title: event.title ?? "",
                    seriesId: eventKitSeriesIdentity(
                        externalIdentifier: event.calendarItemExternalIdentifier,
                        calendarItemIdentifier: event.calendarItemIdentifier
                    ),
                    allDay: event.isAllDay,
                    cancelled: event.status == .canceled,
                    declined: response == .declined,
                    hasAttendees: !(event.attendees ?? []).isEmpty,
                    response: response,
                    isRepeating: eventKitRepeating(hasRecurrenceRules: event.hasRecurrenceRules,
                                                   isDetached: event.isDetached,
                                                   hasOccurrenceDate: event.occurrenceDate != nil)
                )
            }
        )
    }

    private func currentAccess() -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .notDetermined: return .notRequested
        case .fullAccess: return .allowed
        case .denied: return .denied
        case .restricted: return .restricted
        case .writeOnly: return .writeOnly
        @unknown default: return .unavailable
        }
    }
}

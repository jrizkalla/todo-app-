import CoreLocation
import EventKit
import Foundation
import OSLog

/// A calendar the user can put an event in, flattened out of EventKit.
struct CalendarChoice: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let colorHex: String
}

/// The app's only writes to the system calendars: the two halves of converting
/// between a to-do and an event. See `CalendarConverter`.
extension CalendarEventStore: CalendarEventWriting {

    func createEvent(_ draft: EventDraft, replacing old: EventKey?) throws -> EventKey {
        guard hasAccess else { throw CalendarWriteError.noAccess }
        guard let calendar = eventStore.calendar(withIdentifier: draft.calendarID),
              calendar.allowsContentModifications
        else { throw CalendarWriteError.calendarUnavailable }

        let event = EKEvent(eventStore: eventStore)
        event.calendar = calendar
        event.title = draft.title
        event.notes = draft.notes.isEmpty ? nil : draft.notes
        event.isAllDay = draft.isAllDay
        if let timeZone = draft.timeZone { event.timeZone = timeZone }
        event.startDate = draft.start
        event.endDate = draft.end
        event.url = draft.url
        if let place = draft.place {
            let location = EKStructuredLocation(title: place.title)
            location.geoLocation = CLLocation(latitude: place.latitude, longitude: place.longitude)
            location.radius = place.radius
            event.structuredLocation = location
        } else {
            event.location = draft.location
        }
        event.alarms = draft.alarms.map { alarm in
            switch alarm {
            case .relative(let offset): EKAlarm(relativeOffset: offset)
            case .absolute(let date): EKAlarm(absoluteDate: date)
            }
        }
        if let availability = draft.availability.flatMap(EKEventAvailability.init(rawValue:)),
           availability != .notSupported {
            event.availability = availability
        }

        try eventStore.save(event, span: .thisEvent, commit: true)

        let key = EventKey(identifier: event.eventIdentifier, start: event.startDate)
        noteWrite(replacing: old, with: key)
        return key
    }

    func removeEvent(_ key: EventKey) throws -> EventDraft {
        guard hasAccess else { throw CalendarWriteError.noAccess }
        guard let event = find(currentKey(for: key)) else { throw CalendarWriteError.eventNotFound }

        // Asked again here, not just when the menu was drawn: the event may
        // have gained invitees since.
        let convertibility = Self.convertibility(of: event)
        guard convertibility == .allowed else { throw CalendarWriteError.notConvertible(convertibility) }

        let draft = Self.draft(of: event)
        // This occurrence only. The rest of a repeating event is untouched.
        try eventStore.remove(event, span: .thisEvent, commit: true)
        noteWrite()
        return draft
    }

    func report(_ error: Error) {
        AppLog.calendar.error("Calendar write failed: \(error, privacy: .public)")
        writeError = error.localizedDescription
    }

    nonisolated static func convertibility(of event: EKEvent) -> EventConvertibility {
        if !event.calendar.allowsContentModifications { return .readOnlyCalendar }
        if event.hasAttendees { return .hasInvitees }
        return .allowed
    }

    private func find(_ key: EventKey) -> EKEvent? {
        let nearby = eventStore.events(matching: eventStore.predicateForEvents(
            withStart: key.start, end: key.start.addingTimeInterval(1), calendars: nil
        ))
        if let match = nearby.first(where: {
            $0.eventIdentifier == key.identifier && $0.startDate == key.start
        }) {
            return match
        }
        // Moved since, in Calendar perhaps. For a repeating event the
        // identifier alone names the first occurrence, not the one meant.
        guard let moved = eventStore.event(withIdentifier: key.identifier),
              !moved.hasRecurrenceRules
        else { return nil }
        return moved
    }

    private static func draft(of event: EKEvent) -> EventDraft {
        let place: EventDraft.Place? = event.structuredLocation.flatMap { location in
            guard let coordinate = location.geoLocation?.coordinate else { return nil }
            return EventDraft.Place(
                title: location.title ?? event.location ?? "",
                latitude: coordinate.latitude,
                longitude: coordinate.longitude,
                radius: location.radius
            )
        }
        return EventDraft(
            calendarID: event.calendar.calendarIdentifier,
            title: event.title ?? "Untitled Event",
            notes: event.notes ?? "",
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            location: event.location,
            place: place,
            url: event.url,
            alarms: (event.alarms ?? []).map { alarm in
                alarm.absoluteDate.map(EventDraft.Alarm.absolute) ?? .relative(alarm.relativeOffset)
            },
            availability: event.availability.rawValue,
            timeZone: event.timeZone
        )
    }

    // MARK: Calendars to write to

    /// Read the calendars an event can be put in, off the main actor for the
    /// same reason `fetchEvents` is.
    nonisolated static func fetchWritableCalendars() async -> [CalendarChoice] {
        await Task.detached(priority: .utility) {
            let calendars = EKEventStore().calendars(for: .event)
                .filter(\.allowsContentModifications)
            // Two accounts often each have a "Calendar"; those say whose.
            let titles = Dictionary(grouping: calendars, by: \.title)
            return calendars
                .map { calendar in
                    let isShared = (titles[calendar.title]?.count ?? 0) > 1
                    let account = calendar.source?.title ?? ""
                    return CalendarChoice(
                        id: calendar.calendarIdentifier,
                        title: isShared && !account.isEmpty
                            ? "\(calendar.title) (\(account))" : calendar.title,
                        colorHex: hexString(from: calendar.cgColor)
                    )
                }
                .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }.value
    }
}

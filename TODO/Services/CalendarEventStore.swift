import Foundation
import OSLog
import EventKit
import SwiftUI

/// A system calendar event, flattened out of EventKit.
///
/// The calendar view renders this rather than `EKEvent` directly so the view
/// has no EventKit dependency and the type stays `Sendable` and comparable.
struct CalendarEvent: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let calendarTitle: String
    /// The owning calendar's color, so events look like they do in Calendar.app.
    let colorHex: String
    let location: String?
    /// Where that is, when it was picked from the map.
    var coordinate: Coordinate?
    /// How to find the event again to convert it. Nil for one never saved.
    var key: EventKey?
    /// Whether it can become a to-do.
    var convertibility: EventConvertibility = .readOnlyCalendar

    var duration: TimeInterval { end.timeIntervalSince(start) }
}

/// Reads events from the system calendars.
///
/// The app shows the user's existing schedule alongside to-dos, and leaves it
/// alone except where the user converts one to the other. Those writes are in
/// `CalendarEventStore+Writing.swift`.
@MainActor
@Observable
final class CalendarEventStore {
    static let shared: CalendarEventStore = {
        let store = CalendarEventStore()
        store.watchCalendars()
        return store
    }()

    let eventStore = EKEventStore()

    /// Counts the app's own calendar writes. Views that load events put it in
    /// their reload key, so a converted event appears or goes without the user
    /// having to leave the page and come back.
    private(set) var revision = 0

    /// Calendars an event can be added to, kept ready for the menus that list
    /// them. Empty without access.
    private(set) var writableCalendars: [CalendarChoice] = []

    /// Why the last calendar write failed, until the user has read it.
    var writeError: String?

    /// Events undo has remade, by the key they had before. See `currentKey`.
    @ObservationIgnored private var replacements: [EventKey: EventKey] = [:]
    @ObservationIgnored private var calendarWatcher: Task<Void, Never>?

    /// Events for the currently displayed range.
    private(set) var events: [CalendarEvent] = []
    /// Set when access has been checked at least once, so the UI can tell
    /// "no events" from "not asked yet".
    private(set) var didCheckAccess = false

    var hasAccess: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    /// Request read access to the user's calendars.
    @discardableResult
    func requestAccess() async -> Bool {
        defer { didCheckAccess = true }
        do {
            let granted = try await eventStore.requestFullAccessToEvents()
            if granted { await refreshWritableCalendars() }
            return granted
        } catch {
            AppLog.calendar.error("Calendar access failed: \(error, privacy: .public)")
            return false
        }
    }

    /// Keep `writableCalendars` current as calendars are added and removed.
    private func watchCalendars() {
        calendarWatcher = Task { [weak self] in
            await self?.refreshWritableCalendars()
            let changes = NotificationCenter.default.notifications(named: .EKEventStoreChanged)
            for await _ in changes.map({ _ in () }) {
                await self?.refreshWritableCalendars()
            }
        }
    }

    private func refreshWritableCalendars() async {
        let calendars = hasAccess ? await Self.fetchWritableCalendars() : []
        // Any change to any event lands here, and assigning an equal list
        // would still redraw everything reading it.
        if calendars != writableCalendars { writableCalendars = calendars }
    }

    /// Record that the app changed the calendars, and what replaced what.
    func noteWrite(replacing old: EventKey? = nil, with new: EventKey? = nil) {
        if let old, let new { replacements[currentKey(for: old)] = new }
        revision += 1
    }

    /// The key an event goes by now.
    ///
    /// Undo cannot restore an event, only make another like it, and the new one
    /// has its own identifier. Older entries in the undo history were recorded
    /// against the original and still have to find it.
    func currentKey(for key: EventKey) -> EventKey {
        var current = key
        while let next = replacements[current], next != current { current = next }
        return current
    }

    /// Calendars the user can choose between in settings.
    func availableCalendars() -> [EKCalendar] {
        guard hasAccess else { return [] }
        return eventStore.calendars(for: .event)
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Load events between two dates from the enabled calendars.
    ///
    /// - Parameter calendarIdentifiers: Which calendars to read; `nil` means
    ///   the system's default calendar, and empty means none.
    ///
    /// `async`, and the fetch itself runs off the main actor, because
    /// `events(matching:)` is a *synchronous* cross-process call into
    /// `calendaraccessd` that also expands recurring events. Its cost scales
    /// with the range and with how many calendars the user subscribes to, so
    /// on the main thread it read as the app randomly freezing — the reload
    /// fires on every change of the visible range, which is to say on ordinary
    /// day-to-day navigation.
    ///
    /// Only the fetch is moved. `EKEventStore` is not `Sendable`, so the store
    /// is used inside one `nonisolated` hop that returns already-flattened
    /// `CalendarEvent` values, and no `EKEvent` ever crosses back.
    func loadEvents(from start: Date, to end: Date, calendarIdentifiers: [String]?) async {
        guard hasAccess else {
            events = []
            return
        }

        let calendars = resolveCalendars(calendarIdentifiers)
        guard !calendars.isEmpty else {
            events = []
            return
        }

        let identifiers = calendars.map(\.calendarIdentifier)
        events = await Self.fetchEvents(from: start, to: end, calendarIdentifiers: identifiers)
    }

    /// Events between two dates, handed back rather than kept in `events`.
    ///
    /// For the views that need a range of their own while another is on
    /// screen — the month grid, a day's list page. `events` belongs to
    /// whichever grid loaded it last, so a month that wrote its six weeks
    /// there would empty the day grid stacked over it, and the reverse.
    func fetchEvents(from start: Date, to end: Date, calendarIdentifiers: [String]?) async -> [CalendarEvent] {
        guard hasAccess else { return [] }
        let calendars = resolveCalendars(calendarIdentifiers)
        guard !calendars.isEmpty else { return [] }
        return await Self.fetchEvents(
            from: start, to: end, calendarIdentifiers: calendars.map(\.calendarIdentifier)
        )
    }

    /// Today's and tomorrow's events, for the Today screen. Empty while the
    /// user has calendar events off, or without access.
    func fetchSummaryEvents(settings: AppSettings) async -> [CalendarEvent] {
        guard settings.showCalendarEvents else { return [] }
        let start = settings.calendar.startOfDay(for: Date())
        guard let end = settings.calendar.date(byAdding: .day, value: 2, to: start) else { return [] }
        return await fetchEvents(from: start, to: end, calendarIdentifiers: settings.visibleCalendars)
    }

    /// The blocking half of `loadEvents`, off the main actor.
    ///
    /// Builds its own `EKEventStore`: the type is not `Sendable`, and the
    /// shared instance belongs to the main actor. Resolving the calendars by
    /// identifier here keeps every EventKit object local to this call.
    private nonisolated static func fetchEvents(
        from start: Date,
        to end: Date,
        calendarIdentifiers: [String]
    ) async -> [CalendarEvent] {
        await Task.detached(priority: .userInitiated) {
            let store = EKEventStore()
            let calendars = store.calendars(for: .event)
                .filter { calendarIdentifiers.contains($0.calendarIdentifier) }
            guard !calendars.isEmpty else { return [] }

            let predicate = store.predicateForEvents(
                withStart: start, end: end, calendars: calendars
            )
            return store.events(matching: predicate).map(Self.makeEvent)
        }.value
    }

    /// The system's default calendar, pre-selected when the user has not
    /// chosen.
    var defaultCalendarIdentifier: String? {
        guard hasAccess else { return nil }
        return eventStore.defaultCalendarForNewEvents?.calendarIdentifier
    }

    /// Drop loaded events, used when the user turns the integration off.
    func clear() {
        events = []
    }

    /// Calendars to read.
    ///
    /// `nil` means never chosen, so only the system's default calendar is read
    /// rather than every subscribed calendar. Empty is a deliberate "none".
    private func resolveCalendars(_ identifiers: [String]?) -> [EKCalendar] {
        let all = eventStore.calendars(for: .event)

        guard let identifiers else {
            return eventStore.defaultCalendarForNewEvents.map { [$0] } ?? []
        }
        return all.filter { identifiers.contains($0.calendarIdentifier) }
    }

    private nonisolated static func makeEvent(_ event: EKEvent) -> CalendarEvent {
        CalendarEvent(
            // `eventIdentifier` repeats across occurrences of a recurring event,
            // so the start date is folded in to keep ids unique per occurrence.
            id: "\(event.eventIdentifier ?? UUID().uuidString)-\(event.startDate.timeIntervalSince1970)",
            title: event.title ?? "Untitled Event",
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            calendarTitle: event.calendar.title,
            colorHex: hexString(from: event.calendar.cgColor),
            location: event.location,
            coordinate: event.structuredLocation?.geoLocation.map(Coordinate.init),
            key: event.eventIdentifier.map { EventKey(identifier: $0, start: event.startDate) },
            convertibility: convertibility(of: event)
        )
    }

    /// Convert a calendar's `CGColor` to the `#RRGGBB` form the app uses.
    nonisolated static func hexString(from color: CGColor?) -> String {
        guard let components = color?.components, components.count >= 3 else {
            return Theme.Palette.defaultSpaceColor
        }
        let r = Int((components[0] * 255).rounded())
        let g = Int((components[1] * 255).rounded())
        let b = Int((components[2] * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

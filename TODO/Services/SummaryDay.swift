//
//  SummaryDay.swift
//  TODO
//

import Foundation

/// The two days the Today screen has a page for.
enum SummaryDay: Int, CaseIterable, Identifiable {
    case today, tomorrow

    var id: Self { self }

    var title: String {
        switch self {
        case .today: "Today"
        case .tomorrow: "Tomorrow"
        }
    }

    /// The list holding this day's to-dos.
    var list: ListDestination {
        switch self {
        case .today: .today
        case .tomorrow: .tomorrow
        }
    }

    /// The start of the day, as of `now`.
    func start(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: rawValue, to: today)
            ?? today.addingTimeInterval(Double(rawValue) * 24 * 3600)
    }

    /// The ones of `events` that touch this day.
    ///
    /// The end is exclusive: a meeting that ran up to midnight belongs to the
    /// day before, not to both.
    func events(in events: [CalendarEvent], now: Date = Date(), calendar: Calendar = .current) -> [CalendarEvent] {
        let start = start(now: now, calendar: calendar)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        return events.filter { $0.start < end && ($0.end > start || $0.start >= start) }
    }
}

// MARK: Which day to open on

extension SummaryDay {
    /// The hour from which a finished day gives way to the next: 7pm.
    static let eveningHour = 19

    /// The page the Today screen opens on: tomorrow once it is evening and
    /// nothing is left of today, otherwise today.
    static func opening(
        at now: Date,
        todos: [Todo],
        events: [CalendarEvent],
        calendar: Calendar = .current
    ) -> SummaryDay {
        guard calendar.component(.hour, from: now) >= eveningHour,
              isTodayDone(at: now, todos: todos, events: events, calendar: calendar)
        else { return .today }
        return .tomorrow
    }

    /// Whether today has no to-do left open and no event still to end.
    ///
    /// Counts what the Today list holds, so work carried over from earlier days
    /// keeps today open too, whatever the "Show overdue" setting says. That is
    /// stricter than the day's progress (`progressDescriptor`), which measures
    /// today's own plan and can read "All done" with a backlog.
    ///
    /// All-day events are left out: a birthday runs until midnight, but there
    /// is nothing left of it to do.
    static func isTodayDone(
        at now: Date,
        todos: [Todo],
        events: [CalendarEvent],
        calendar: Calendar = .current
    ) -> Bool {
        // Projects go first, as in `progressCounted`: one dated today would
        // otherwise hide its own to-dos.
        let left = TodoQueries.today(
            todos.filter { !$0.isProject }, calendar: calendar, now: now
        )
        guard left.isEmpty else { return false }
        return !SummaryDay.today.events(in: events, now: now, calendar: calendar)
            .contains { !$0.isAllDay && $0.end > now }
    }
}

/// The line on the wallpaper of the Tomorrow page: how much the day holds and
/// when it starts.
///
/// Written here rather than by the model, whose one headline is about today.
enum TomorrowStatus {
    static func phrase(todos: Int, events: Int, firstStart: Date? = nil) -> String {
        var parts: [String] = []
        if todos > 0 { parts.append(todos == 1 ? "1 to-do" : "\(todos) to-dos") }
        if events > 0 { parts.append(events == 1 ? "1 event" : "\(events) events") }
        guard !parts.isEmpty else { return "Nothing planned for tomorrow." }

        let count = parts.joined(separator: " and ") + " tomorrow"
        guard let firstStart else { return count + "." }
        return "\(count), starting at \(firstStart.formatted(date: .omitted, time: .shortened))."
    }

    /// The phrase for what is actually planned. Counts what the cards show,
    /// so an all-day event, which has no place on either, is not in it.
    static func phrase(
        todos: [Todo],
        events: [CalendarEvent],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let day = SummaryDay.tomorrow.start(now: now, calendar: calendar)
        let planned = TodoQueries.day(todos.filter { !$0.isProject }, on: day, calendar: calendar)
        let timed = SummaryDay.tomorrow.events(in: events, now: now, calendar: calendar)
            .filter { !$0.isAllDay }

        let starts = TodoQueries.timed(planned, on: day, calendar: calendar).compactMap(\.assignedDate)
            // One already running at midnight starts the day at midnight.
            + timed.map { max($0.start, day) }
        return phrase(todos: planned.count, events: timed.count, firstStart: starts.min())
    }
}

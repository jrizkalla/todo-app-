import Testing
import Foundation
import SwiftData
@testable import TODO

/// The Calendar tab's day list and month grid: which list a day opens as, what
/// that list holds, and how a busy week packs into the month.
@MainActor
struct CalendarDayListTests {

    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer.appContainer(inMemory: true)
        return ModelContext(container)
    }

    private var calendar: Calendar { Calendar.current }

    private func day(offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: Date()))!
    }

    // MARK: Which list a day is

    /// Today and tomorrow open as the lists of those names, so paging onto
    /// them in the calendar shows exactly what the Lists tab does; any other
    /// day is a plain day list, keyed by its start.
    @Test func calendarDaysOpenAsTodayTomorrowOrTheirOwnList() {
        let now = day(offset: 0).addingTimeInterval(15 * 3600)

        #expect(ListDestination.forCalendarDay(now, calendar: calendar, now: now) == .today)
        #expect(
            ListDestination.forCalendarDay(day(offset: 1).addingTimeInterval(60), calendar: calendar, now: now)
                == .tomorrow
        )
        #expect(
            ListDestination.forCalendarDay(day(offset: 2).addingTimeInterval(3600), calendar: calendar, now: now)
                == .day(day(offset: 2))
        )
        #expect(
            ListDestination.forCalendarDay(day(offset: -1), calendar: calendar, now: now)
                == .day(day(offset: -1))
        )
    }

    // MARK: What a day holds

    /// A day's list is that day's work only — not the day before or after, and
    /// not overdue work, which stays in Today.
    @Test func dayHoldsOnlyThatDaysWork() throws {
        let context = try makeContext()
        let before = Todo(title: "Before", assignedDate: day(offset: 2))
        let on = Todo(title: "On", assignedDate: day(offset: 3).addingTimeInterval(9 * 3600))
        let after = Todo(title: "After", assignedDate: day(offset: 4))
        let overdue = Todo(title: "Overdue", assignedDate: day(offset: -2))
        let done = Todo(title: "Done", assignedDate: day(offset: 3))
        [before, on, after, overdue, done].forEach(context.insert)
        done.setState(.completed)
        try context.save()

        let all = [before, on, after, overdue, done]
        let target = day(offset: 3)

        #expect(TodoQueries.day(all, on: target, calendar: calendar).map(\.title) == ["On"])
        #expect(
            TodoQueries.todos(for: .day(target), in: context, calendar: calendar).map(\.title)
                == ["On"]
        )
        #expect(
            Set(TodoQueries.todos(
                for: .day(target), in: context, calendar: calendar, includeResolved: true
            ).map(\.title)) == ["On", "Done"]
        )
    }

    /// Dropping a row on a day's list schedules it for that day, keeping its
    /// time, and clears any week it was planned for instead.
    @Test func droppingOnADayListSchedulesForThatDay() throws {
        let context = try makeContext()
        let todo = Todo(title: "Move me", assignedDate: day(offset: 0).addingTimeInterval(14 * 3600))
        todo.assignedHasTime = true
        context.insert(todo)
        try context.save()

        let target = day(offset: 5)
        let moved = TodoDropAction.apply(.day(target), to: todo, store: TodoStore(context: context), calendar: calendar)

        #expect(moved)

        let assigned = try #require(todo.assignedDate)
        #expect(calendar.isDate(assigned, inSameDayAs: target))
        #expect(calendar.component(.hour, from: assigned) == 14)
    }
}

#if os(iOS)
/// How one week of the month grid packs its chips into lanes.
@MainActor
struct MonthWeekLayoutTests {

    private var calendar: Calendar { Calendar.current }

    private func week() -> [Date?] {
        let start = calendar.dateInterval(of: .weekOfYear, for: Date())!.start
        return (0..<7).map { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    private func event(_ title: String, from start: Date, days: Int = 0, hours: Double = 1, allDay: Bool = false) -> CalendarEvent {
        let end = days > 0
            ? calendar.date(byAdding: .day, value: days, to: start)!
            : start.addingTimeInterval(hours * 3600)
        return CalendarEvent(
            id: title, title: title, start: start, end: end, isAllDay: allDay,
            calendarTitle: "Test", colorHex: "#FF9500", location: nil
        )
    }

    /// An event over several days is one chip across them, on the top lane,
    /// and the days it crosses fill in beneath it.
    @Test func multiDayEventsSpanTheirDaysOnTheTopLane() throws {
        let days = week()
        let monday = try #require(days[1])
        let trip = event("Trip", from: monday, days: 3, allDay: true)
        let meeting = event("Meeting", from: try #require(days[2]).addingTimeInterval(10 * 3600))

        let layout = MonthWeekLayout.make(
            days: days, todosByDay: [:], events: [trip, meeting],
            calendar: calendar, visibleLanes: 3
        )

        let tripChip = try #require(layout.chips.first { $0.title == "Trip" })
        #expect(tripChip.column == 1 && tripChip.span == 3 && tripChip.lane == 0)
        let meetingChip = try #require(layout.chips.first { $0.title == "Meeting" })
        #expect(meetingChip.column == 2 && meetingChip.lane == 1)
    }

    /// A day with more than fits shows the first few and counts the rest, so
    /// the "+N" under it adds up to what is on that day.
    @Test func overflowIsCountedNotDrawn() throws {
        let days = week()
        let wednesday = try #require(days[3])
        let todos = (0..<5).map { Todo(title: "To-do \($0)", assignedDate: wednesday) }
        todos.enumerated().forEach { $0.element.sortIndex = $0.offset }
        let events = [event("Call", from: wednesday.addingTimeInterval(9 * 3600))]

        let layout = MonthWeekLayout.make(
            days: days, todosByDay: [wednesday: todos], events: events,
            calendar: calendar, visibleLanes: 3
        )

        let drawn = layout.chips.filter { $0.column == 3 }
        #expect(drawn.count == 3)
        #expect(layout.hidden[3] == 3)
        #expect(layout.count(at: 3) == 6)
        // Untimed to-dos keep their list order ahead of timed items.
        #expect(drawn.sorted { $0.lane < $1.lane }.map(\.title) == ["To-do 0", "To-do 1", "To-do 2"])
    }
}
#endif

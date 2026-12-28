import Testing
import Foundation
import SwiftData
@testable import TODO

/// The Today screen's two pages: which one it opens on, and what the Tomorrow
/// page holds.
@MainActor
struct SummaryDayTests {

    private func makeContext() throws -> ModelContext {
        ModelContext(try ModelContainer.appContainer(inMemory: true))
    }

    private var calendar: Calendar { Calendar.current }

    /// An hour on the day `offset` days from today.
    private func time(_ hour: Int, _ minute: Int = 0, day offset: Int = 0) -> Date {
        let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: Date()))!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
    }

    private func todo(
        _ title: String = "To-do", at date: Date?, timed: Bool = false, due: Date? = nil,
        isProject: Bool = false, in context: ModelContext
    ) -> Todo {
        let todo = Todo(title: title, assignedDate: date, dueDate: due, isProject: isProject)
        todo.assignedHasTime = timed
        context.insert(todo)
        return todo
    }

    private func event(_ title: String = "Event", from start: Date, to end: Date, allDay: Bool = false) -> CalendarEvent {
        CalendarEvent(
            id: "\(title)-\(start.timeIntervalSince1970)", title: title, start: start, end: end,
            isAllDay: allDay, calendarTitle: "Work", colorHex: "#0A84FF", location: nil
        )
    }

    private func opening(at now: Date, _ todos: [Todo] = [], _ events: [CalendarEvent] = []) -> SummaryDay {
        .opening(at: now, todos: todos, events: events, calendar: calendar)
    }

    // MARK: Opening day

    @Test func finishedDayGivesWayAtSeven() {
        #expect(opening(at: time(18, 59)) == .today)
        #expect(opening(at: time(19)) == .tomorrow)
        #expect(opening(at: time(23, 59)) == .tomorrow)
        // Past midnight it is a new day, with all of it to come.
        #expect(opening(at: time(0, 30)) == .today)
    }

    @Test func openWorkKeepsToday() throws {
        let context = try makeContext()
        let untimed = todo(at: time(0), in: context)
        let missed = todo(at: time(9), timed: true, in: context)
        let due = todo(at: nil, due: time(0), in: context)

        for open in [untimed, missed, due] {
            #expect(opening(at: time(20), [open]) == .today)
            open.setState(.completed)
            #expect(opening(at: time(20), [open]) == .tomorrow)
        }
    }

    @Test func tomorrowsWorkDoesNotKeepToday() throws {
        let context = try makeContext()
        let next = todo(at: time(0, day: 1), in: context)

        #expect(opening(at: time(20), [next]) == .tomorrow)
    }

    /// Work carried over from earlier days is still left to do.
    @Test func backlogKeepsToday() throws {
        let context = try makeContext()
        let planned = todo(at: time(0, day: -3), in: context)
        let due = todo(at: nil, due: time(0, day: -3), in: context)

        for old in [planned, due] {
            #expect(opening(at: time(20), [old]) == .today)
            old.setState(.completed)
            #expect(opening(at: time(20), [old]) == .tomorrow)
        }
    }

    @Test func projectDoesNotHideItsOwnWork() throws {
        let context = try makeContext()
        let project = todo(at: time(0), isProject: true, in: context)
        #expect(opening(at: time(20), [project]) == .tomorrow)

        let step = todo(at: time(0), in: context)
        project.addSubtask(step)
        #expect(opening(at: time(20), [project, step]) == .today)
    }

    @Test func eventStillToEndKeepsToday() {
        let dinner = event(from: time(19), to: time(21))

        #expect(opening(at: time(20), [], [dinner]) == .today)
        #expect(opening(at: time(21), [], [dinner]) == .tomorrow)
    }

    @Test func allDayAndTomorrowsEventsDoNotKeepToday() {
        let birthday = event(from: time(0), to: time(0, day: 1), allDay: true)
        let meeting = event(from: time(9, day: 1), to: time(10, day: 1))

        #expect(opening(at: time(20), [], [birthday, meeting]) == .tomorrow)
    }

    // MARK: Events by day

    @Test func eventsAreSplitByDay() {
        let toMidnight = event("a", from: time(22), to: time(0, day: 1))
        let overMidnight = event("b", from: time(23), to: time(1, day: 1))
        let tomorrow = event("c", from: time(9, day: 1), to: time(10, day: 1))
        let all = [toMidnight, overMidnight, tomorrow]

        #expect(SummaryDay.today.events(in: all, now: time(12)).map(\.title) == ["a", "b"])
        #expect(SummaryDay.tomorrow.events(in: all, now: time(12)).map(\.title) == ["b", "c"])
    }

    // MARK: Tomorrow's cards

    private func window(_ todos: [Todo], _ events: [CalendarEvent] = []) -> InlineCalendarCard.Window {
        InlineCalendarCard.Window(
            card: InlineCalendarCard(
                todos: todos, events: events, day: time(0, day: 1), calendar: calendar,
                defaultDuration: 30 * 60
            ),
            now: time(20)
        )
    }

    /// All of the day, not the first couple of hours of it.
    @Test func scheduleCoversTheWholeOfTomorrow() throws {
        let context = try makeContext()
        let window = window(
            [todo("Standup", at: time(9, 30, day: 1), timed: true, in: context),
             todo("Tonight", at: time(21), timed: true, in: context)],
            [event("Dinner", from: time(19, day: 1), to: time(21, day: 1))]
        )

        #expect(Set(window.blocks.map(\.title)) == ["Standup", "Dinner"])
        #expect(window.isWholeDay)
        #expect(window.start == time(9, day: 1))
        #expect(window.hours.last! >= time(20, day: 1))
        #expect(window.hours.last! < time(0, day: 2))
    }

    @Test func eventOverMidnightStartsWithTheDay() {
        let window = window([], [event(from: time(22), to: time(2, day: 1))])

        #expect(window.start == time(0, day: 1))
        #expect(window.blocks.first?.start == time(0, day: 1))
        #expect(window.blocks.first?.duration == TimeInterval(7200))
    }

    @Test func emptyTomorrowHasNoSchedule() {
        #expect(window([]).blocks.isEmpty)
    }

    @Test func anyTimeHoldsWhatTheScheduleDoesNot() throws {
        let context = try makeContext()
        let untimed = todo("Untimed", at: time(0, day: 1), in: context)
        let timed = todo("Timed", at: time(9, day: 1), timed: true, in: context)
        // On neither card if judged only by having a time.
        let dueOnly = todo("Due", at: time(9), timed: true, due: time(0, day: 1), in: context)
        let today = todo("Today", at: time(0), in: context)

        let titles = TodoQueries.untimedTomorrow([untimed, timed, dueOnly, today], now: time(12)).map(\.title)
        #expect(Set(titles) == ["Untimed", "Due"])
        #expect(TodoListCard.hasContent(todos: [untimed], day: .tomorrow))
        #expect(!TodoListCard.hasContent(todos: [today, timed], day: .tomorrow))
    }

    // MARK: Headline

    @Test func headlineCountsTheDay() {
        #expect(TomorrowStatus.phrase(todos: 0, events: 0) == "Nothing planned for tomorrow.")
        #expect(TomorrowStatus.phrase(todos: 1, events: 0) == "1 to-do tomorrow.")
        #expect(TomorrowStatus.phrase(todos: 3, events: 1) == "3 to-dos and 1 event tomorrow.")
    }

    @Test func headlineStartsWithTheFirstThing() throws {
        let context = try makeContext()
        let phrase = TomorrowStatus.phrase(
            todos: [todo(at: time(11, day: 1), timed: true, in: context), todo(at: time(0, day: 1), in: context)],
            events: [
                event(from: time(9, day: 1), to: time(10, day: 1)),
                event(from: time(0, day: 1), to: time(0, day: 2), allDay: true),
            ],
            now: time(20)
        )
        let nine = time(9, day: 1).formatted(date: .omitted, time: .shortened)
        #expect(phrase == "2 to-dos and 1 event tomorrow, starting at \(nine).")
    }
}

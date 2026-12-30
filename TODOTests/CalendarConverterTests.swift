import EventKit
import Foundation
import SwiftData
import Testing
@testable import TODO

/// Converting between to-dos and calendar events, and undoing it.
///
/// Serialized because `UndoStack` is shared.
@MainActor
@Suite(.serialized)
struct CalendarConverterTests {

    /// A calendar held in memory that behaves the way EventKit does where it
    /// matters here: a remade event gets a new identifier.
    private final class FakeCalendar: CalendarEventWriting {
        var stored: [EventKey: EventDraft] = [:]
        var errors: [Error] = []
        var refusesWrites = false
        private var replacements: [EventKey: EventKey] = [:]
        private var count = 0

        func createEvent(_ draft: EventDraft, replacing old: EventKey?) throws -> EventKey {
            if refusesWrites { throw CalendarWriteError.calendarUnavailable }
            count += 1
            let key = EventKey(identifier: "event-\(count)", start: draft.start)
            stored[key] = draft
            if let old { replacements[current(old)] = key }
            return key
        }

        func removeEvent(_ key: EventKey) throws -> EventDraft {
            if refusesWrites { throw CalendarWriteError.calendarUnavailable }
            guard let draft = stored.removeValue(forKey: current(key)) else {
                throw CalendarWriteError.eventNotFound
            }
            return draft
        }

        func report(_ error: Error) { errors.append(error) }

        private func current(_ key: EventKey) -> EventKey {
            var key = key
            while let next = replacements[key] { key = next }
            return key
        }

        func event(_ key: EventKey, _ convertibility: EventConvertibility = .allowed) throws -> CalendarEvent {
            let draft = try #require(stored[key])
            return CalendarEvent(
                id: key.identifier, title: draft.title, start: draft.start, end: draft.end,
                isAllDay: draft.isAllDay, calendarTitle: "Work", colorHex: "#FF9500",
                location: draft.location, key: key, convertibility: convertibility
            )
        }
    }

    private let calendar = Calendar.current
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var today: Date { calendar.startOfDay(for: now) }
    private var stack: UndoStack { .shared }

    private func makeConverter() throws -> (CalendarConverter, FakeCalendar) {
        UndoStack.shared.reset()
        let container = try ModelContainer.appContainer(inMemory: true)
        let fake = FakeCalendar()
        let store = TodoStore(context: ModelContext(container))
        return (CalendarConverter(store: store, events: fake, syncReminders: { _ in }), fake)
    }

    private func todos(_ converter: CalendarConverter) throws -> [Todo] {
        try converter.store.context.fetch(FetchDescriptor<Todo>())
    }

    private func toEvent(_ todo: Todo, _ converter: CalendarConverter) -> Bool {
        converter.convertToEvent(todo, in: "work", defaultDuration: 900, calendar: calendar, now: now)
    }

    private func draft(of todo: Todo) -> EventDraft {
        CalendarConverter.draft(
            from: todo, calendarID: "work", defaultDuration: 900, calendar: calendar, now: now
        )
    }

    // MARK: What the event looks like

    @Test func aTimedTodoKeepsItsTimeAndLength() throws {
        let (converter, _) = try makeConverter()
        let start = today.addingTimeInterval(10 * 3600)
        let todo = converter.store.createTodo(title: "Call **Dana**", notes: "Bring figures", assignedDate: start)
        todo.assignedHasTime = true

        #expect(draft(of: todo).end == start.addingTimeInterval(900))
        todo.duration = 3600

        let result = draft(of: todo)
        #expect(result.title == "Call Dana")
        #expect(result.notes == "Bring figures")
        #expect(result.start == start)
        #expect(result.end == start.addingTimeInterval(3600))
        #expect(!result.isAllDay)
        #expect(result.calendarID == "work")
    }

    /// An event needs a day even when the to-do has none.
    @Test func anUntimedTodoBecomesAnAllDayEventOnItsBestDay() throws {
        let (converter, _) = try makeConverter()
        let store = converter.store
        let day = { (offset: Int) in calendar.date(byAdding: .day, value: offset, to: today)! }

        #expect(draft(of: store.createTodo(title: "Dated", assignedDate: day(-3))).start == day(-3))
        #expect(draft(of: store.createTodo(title: "Due", dueDate: day(4))).start == day(4))
        #expect(draft(of: store.createTodo(title: "Overdue", dueDate: day(-4))).start == today)
        #expect(draft(of: store.createTodo(title: "Nothing")).start == today)

        let nextWeek = store.createTodo(title: "Next week")
        nextWeek.weekAnchor = day(7)
        #expect(draft(of: nextWeek).start == day(7))
        nextWeek.weekAnchor = day(-2)
        #expect(draft(of: nextWeek).start == today)

        #expect(draft(of: nextWeek).isAllDay)
        #expect(draft(of: nextWeek).end == today)
    }

    @Test func subtasksAndDateRemindersReachTheEvent() throws {
        let (converter, _) = try makeConverter()
        let todo = converter.store.createTodo(title: "Pack", notes: "Two bags", assignedDate: today)
        converter.store.addSubtask(to: todo, title: "Socks")
        let alert = today.addingTimeInterval(8 * 3600)
        converter.store.addDateReminder(to: todo, at: alert)

        let result = draft(of: todo)
        #expect(result.notes == "Two bags\n\n- [ ] Socks")
        #expect(result.alarms == [.absolute(alert)])
    }

    @Test func projectsAndRepeatingSeriesAreNotOffered() throws {
        let (converter, fake) = try makeConverter()
        let project = converter.store.createTodo(title: "Launch", isProject: true)
        #expect(!CalendarConverter.canConvert(project))
        #expect(!toEvent(project, converter))
        #expect(fake.stored.isEmpty)
        #expect(try todos(converter).count == 1)
    }

    // MARK: To-do to event

    @Test func undoBringsBackTheWholeTodoAndRemovesTheEvent() throws {
        let (converter, fake) = try makeConverter()
        let store = converter.store
        let space = store.createSpace(name: "Home")
        let todo = store.createTodo(title: "Call **Dana**", notes: "Figures", space: space, assignedDate: today)
        let uuid = todo.uuid
        let created = todo.createdAt
        store.addSubtask(to: todo, title: "Find number")
        let reminderID = store.addDateReminder(to: todo, at: today).uuid
        store.addLocationReminder(to: todo, latitude: 1, longitude: 2, placeName: "Office")

        #expect(toEvent(todo, converter))
        #expect(fake.stored.count == 1)
        #expect(try todos(converter).isEmpty)
        #expect(stack.toast?.name == "Convert to Event")

        stack.undo(in: store.context)
        #expect(fake.stored.isEmpty)
        let back = try #require(TodoQueries.todo(uuid: uuid, in: store.context))
        #expect(back.title == "Call **Dana**")
        #expect(back.space?.name == "Home")
        #expect(back.createdAt == created)
        #expect(back.subtaskList.map(\.title) == ["Find number"])
        #expect(back.reminderList.count == 2)
        #expect(back.reminderList.contains { $0.uuid == reminderID })
        #expect(back.reminderList.contains { $0.placeName == "Office" && $0.latitude == 1 })
        #expect(try todos(converter).count == 2)

        // An edit made since the undo goes into the event that redo makes.
        back.title = "Email Dana"
        stack.redo(in: store.context)
        #expect(try todos(converter).isEmpty)
        #expect(fake.stored.values.map(\.title) == ["Email Dana"])

        stack.undo(in: store.context)
        #expect(fake.stored.isEmpty)
        #expect(TodoQueries.todo(uuid: uuid, in: store.context)?.title == "Email Dana")
    }

    /// A calendar that refuses must not cost the user their to-do.
    @Test func aRefusedEventLeavesTheTodoAlone() throws {
        let (converter, fake) = try makeConverter()
        let todo = converter.store.createTodo(title: "Milk")
        fake.refusesWrites = true

        #expect(!toEvent(todo, converter))
        #expect(try todos(converter).count == 1)
        #expect(fake.errors.count == 1)
        #expect(!stack.canUndo)
    }

    /// Undo still brings the to-do back when the event cannot be removed.
    @Test func undoRestoresTheTodoEvenIfTheEventIsGone() throws {
        let (converter, fake) = try makeConverter()
        #expect(toEvent(converter.store.createTodo(title: "Milk"), converter))
        fake.stored.removeAll()

        stack.undo(in: converter.store.context)
        #expect(try todos(converter).map(\.title) == ["Milk"])
        #expect(fake.errors.count == 1)
    }

    // MARK: Event to to-do

    private func meeting() -> EventDraft {
        EventDraft(
            calendarID: "work", title: "Standup", notes: "Agenda",
            start: today.addingTimeInterval(34 * 3600), end: today.addingTimeInterval(35 * 3600),
            location: "Room 4", url: URL(string: "https://example.com/a"),
            alarms: [.relative(-600), .absolute(today.addingTimeInterval(-86400))],
            availability: 1
        )
    }

    @Test func anEventBecomesATodoAndUndoRemakesItInFull() throws {
        let (converter, fake) = try makeConverter()
        let original = meeting()
        let key = try fake.createEvent(original, replacing: nil)

        let todo = try #require(converter.convertToTodo(try fake.event(key), calendar: calendar, now: now))
        let uuid = todo.uuid
        #expect(fake.stored.isEmpty)
        #expect(todo.title == "Standup")
        #expect(todo.notes == "Agenda\n\nRoom 4\nhttps://example.com/a")
        #expect(todo.assignedDate == original.start)
        #expect(todo.assignedHasTime)
        #expect(todo.duration == 3600)
        // The alert already past is not one to set again.
        #expect(todo.reminderList.map(\.fireDate) == [original.start.addingTimeInterval(-600)])
        #expect(stack.toast?.name == "Convert to To-Do")
        #expect(stack.toast?.created == [uuid])

        stack.undo(in: converter.store.context)
        #expect(try todos(converter).isEmpty)
        #expect(Array(fake.stored.values) == [original])

        stack.redo(in: converter.store.context)
        #expect(fake.stored.isEmpty)
        #expect(TodoQueries.todo(uuid: uuid, in: converter.store.context)?.reminderList.count == 1)

        stack.undo(in: converter.store.context)
        #expect(Array(fake.stored.values) == [original])
    }

    @Test func anAllDayEventBecomesAnUntimedTodo() throws {
        let (converter, fake) = try makeConverter()
        let key = try fake.createEvent(
            EventDraft(calendarID: "work", title: "Trip", start: today,
                       end: today.addingTimeInterval(3 * 86400 - 1), isAllDay: true),
            replacing: nil
        )
        let todo = try #require(converter.convertToTodo(try fake.event(key), calendar: calendar, now: now))
        #expect(todo.assignedDate == today)
        #expect(!todo.assignedHasTime)
        #expect(todo.duration == nil)
    }

    @Test func eventsUndoCouldNotRemakeAreRefused() throws {
        let (converter, fake) = try makeConverter()
        let key = try fake.createEvent(meeting(), replacing: nil)
        for blocked in [EventConvertibility.readOnlyCalendar, .hasInvitees] {
            #expect(converter.convertToTodo(try fake.event(key, blocked)) == nil)
        }
        #expect(fake.stored.count == 1)
        #expect(try todos(converter).isEmpty)
    }

    /// The event cannot be written back, so the to-do is all that is left.
    @Test func aFailedUndoKeepsTheTodo() throws {
        let (converter, fake) = try makeConverter()
        let key = try fake.createEvent(meeting(), replacing: nil)
        converter.convertToTodo(try fake.event(key), calendar: calendar, now: now)
        fake.refusesWrites = true

        stack.undo(in: converter.store.context)
        #expect(try todos(converter).count == 1)
        #expect(fake.errors.count == 1)
    }

    /// To-do to event to to-do, walked all the way back and forth: remaking
    /// the event under a new identifier must not strand the older entry.
    @Test func aRoundTripUndoesAndRedoesCompletely() throws {
        let (converter, fake) = try makeConverter()
        let context = converter.store.context
        let first = converter.store.createTodo(title: "Milk").uuid
        #expect(toEvent(try #require(TodoQueries.todo(uuid: first, in: context)), converter))
        let key = try #require(fake.stored.keys.first)
        let second = try #require(converter.convertToTodo(try fake.event(key), calendar: calendar, now: now)).uuid

        for _ in 0..<2 {
            stack.undo(in: context)
            #expect(fake.stored.count == 1)
            #expect(try todos(converter).isEmpty)
            stack.undo(in: context)
            #expect(fake.stored.isEmpty)
            #expect(try todos(converter).map(\.uuid) == [first])
            stack.redo(in: context)
            #expect(fake.stored.count == 1)
            #expect(try todos(converter).isEmpty)
            stack.redo(in: context)
            #expect(fake.stored.isEmpty)
            #expect(try todos(converter).map(\.uuid) == [second])
        }
        #expect(fake.errors.isEmpty)
    }
}

#if targetEnvironment(simulator)
/// The same conversions against EventKit itself, in a calendar of their own.
///
/// Only ever in a simulator, so they cannot touch anyone's real calendars, and
/// only where access has been granted:
/// `xcrun simctl privacy <udid> grant calendar com.johnrizkalla.app.TODO`.
@MainActor
@Suite(.serialized, .enabled(if: EKEventStore.authorizationStatus(for: .event) == .fullAccess))
struct CalendarWritingTests {
    private let events = CalendarEventStore()

    private func withCalendar(_ body: (EKCalendar) async throws -> Void) async throws {
        let calendar = EKCalendar(for: .event, eventStore: events.eventStore)
        calendar.title = "Converter Tests"
        calendar.source = try #require(events.eventStore.sources.first { $0.sourceType == .local })
        try events.eventStore.saveCalendar(calendar, commit: true)
        defer { try? events.eventStore.removeCalendar(calendar, commit: true) }
        try await body(calendar)
    }

    private func load(_ calendar: EKCalendar, days: Int = 10) async -> [CalendarEvent] {
        let start = Calendar.current.startOfDay(for: Date())
        return await events.fetchEvents(
            from: start, to: start.addingTimeInterval(Double(days) * 86400),
            calendarIdentifiers: [calendar.calendarIdentifier]
        ).sorted { $0.start < $1.start }
    }

    @Test func anEventSurvivesBeingRemovedAndRemade() async throws {
        try await withCalendar { calendar in
            let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86400 + 36000)
            let written = EventDraft(
                calendarID: calendar.calendarIdentifier, title: "Standup", notes: "Agenda",
                start: start, end: start.addingTimeInterval(1800),
                location: "Room 4", url: URL(string: "https://example.com/a"),
                alarms: [.relative(-600)]
            )
            let key = try events.createEvent(written, replacing: nil)
            let shown = try #require(await load(calendar).first)
            #expect(shown.key == key)
            #expect(shown.convertibility == .allowed)

            let removed = try events.removeEvent(key)
            #expect(await load(calendar).isEmpty)
            #expect(removed.title == written.title)
            #expect(removed.notes == written.notes)
            #expect(removed.location == written.location)
            #expect(removed.url == written.url)
            #expect(removed.alarms == written.alarms)

            _ = try events.createEvent(removed, replacing: key)
            #expect(await load(calendar).count == 1)
            // Found through the key it had before it was remade.
            #expect(try events.removeEvent(key) == removed)
            #expect(await load(calendar).isEmpty)
        }
    }

    @Test func anAllDayEventCoversOneDay() async throws {
        try await withCalendar { calendar in
            let day = Calendar.current.startOfDay(for: Date())
            let key = try events.createEvent(
                EventDraft(calendarID: calendar.calendarIdentifier, title: "Day",
                           start: day, end: day, isAllDay: true),
                replacing: nil
            )
            let shown = try #require(await load(calendar).first)
            #expect(shown.isAllDay)
            #expect(shown.start == day)
            #expect(shown.end > day)
            #expect(shown.end <= day.addingTimeInterval(86400))

            // And comes back the same size after an undo.
            _ = try events.createEvent(try events.removeEvent(key), replacing: key)
            #expect(await load(calendar).map(\.end) == [shown.end])
        }
    }

    /// Converting one occurrence leaves the others where they are.
    @Test func onlyOneOccurrenceOfARepeatingEventIsRemoved() async throws {
        try await withCalendar { calendar in
            let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(36000)
            let event = EKEvent(eventStore: events.eventStore)
            event.calendar = calendar
            event.title = "Daily"
            event.startDate = start
            event.endDate = start.addingTimeInterval(1800)
            event.addRecurrenceRule(EKRecurrenceRule(
                recurrenceWith: .daily, interval: 1, end: EKRecurrenceEnd(occurrenceCount: 4)
            ))
            try events.eventStore.save(event, span: .futureEvents, commit: true)

            let before = await load(calendar)
            #expect(before.count == 4)
            let key = try #require(before[2].key)
            let removed = try events.removeEvent(key)
            #expect(removed.start == before[2].start)
            #expect(await load(calendar).map(\.start) == [0, 1, 3].map { before[$0].start })

            _ = try events.createEvent(removed, replacing: key)
            #expect(await load(calendar).map(\.start) == before.map(\.start))

            // The others keep their own keys: only this one was remade.
            _ = try events.removeEvent(try #require(before[0].key))
            #expect(await load(calendar).map(\.start) == before.dropFirst().map(\.start))
        }
    }
}
#endif

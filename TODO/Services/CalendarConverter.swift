import Foundation
import OSLog
import SwiftData

/// Which event a conversion is about.
///
/// The start is part of it because EventKit gives every occurrence of a
/// repeating event the same identifier, and converting Tuesday's standup must
/// not reach for Monday's.
struct EventKey: Hashable, Sendable {
    let identifier: String
    let start: Date
}

/// Everything needed to write an event, and to write it back after an undo.
///
/// EventKit has no way to un-delete: a removed event can only be made again,
/// so whatever is not held here is gone for good once an event is converted.
struct EventDraft: Equatable, Sendable {
    /// When an event alerts, relative to its start or at a set moment.
    enum Alarm: Equatable, Sendable {
        case relative(TimeInterval)
        case absolute(Date)

        func fireDate(eventStart: Date) -> Date {
            switch self {
            case .relative(let offset): eventStart.addingTimeInterval(offset)
            case .absolute(let date): date
            }
        }
    }

    /// The map pin behind `location`, when the event has one.
    struct Place: Equatable, Sendable {
        var title: String
        var latitude: Double
        var longitude: Double
        var radius: Double
    }

    var calendarID: String
    var title: String
    var notes: String = ""
    var start: Date
    var end: Date
    var isAllDay: Bool = false
    var location: String?
    var place: Place?
    var url: URL?
    var alarms: [Alarm] = []
    /// `EKEventAvailability`'s raw value. Nil leaves the calendar's default.
    var availability: Int?
    var timeZone: TimeZone?
}

/// Whether an event can become a to-do, and what stands in the way if not.
///
/// The two refusals are the cases undo could not put right: an event that
/// cannot be removed at all, and one with invitees, where removing it can send
/// everybody a cancellation and EventKit cannot invite them again.
enum EventConvertibility: Equatable, Sendable {
    case allowed
    case readOnlyCalendar
    case hasInvitees

    /// Shown under the disabled menu item.
    var reason: String? {
        switch self {
        case .allowed: nil
        case .readOnlyCalendar: "This calendar can't be changed"
        case .hasInvitees: "This event has invitees"
        }
    }
}

enum CalendarWriteError: LocalizedError, Equatable {
    case noAccess
    case calendarUnavailable
    case eventNotFound
    case notConvertible(EventConvertibility)

    var errorDescription: String? {
        switch self {
        case .noAccess: "Kalends doesn't have access to your calendars."
        case .calendarUnavailable: "That calendar is no longer available, or can't be changed."
        case .eventNotFound: "The event couldn't be found. It may have been changed or deleted in another app."
        case .notConvertible(let why): (why.reason ?? "This event can't be converted") + "."
        }
    }
}

/// The two writes a conversion makes to the system calendars.
///
/// A protocol so the conversion and its undo can be tested without a calendar
/// database or the permission to use one.
@MainActor
protocol CalendarEventWriting: AnyObject {
    /// Add an event.
    ///
    /// - Parameter replacing: the event this one brings back, when undo or
    ///   redo is remaking it. The remade event has a new identifier, and
    ///   anything else in the history still refers to the old one.
    func createEvent(_ draft: EventDraft, replacing old: EventKey?) throws -> EventKey

    /// Remove an event, handing back what it was.
    func removeEvent(_ key: EventKey) throws -> EventDraft

    /// Tell the user a write did not happen.
    func report(_ error: Error)
}

/// Turns to-dos into calendar events and calendar events into to-dos.
///
/// A conversion is a move, not a copy: one side is made and the other removed,
/// recorded as a single undoable action. The calendar write always goes first,
/// being the half that can be refused, so a refusal leaves the user with what
/// they started with.
@MainActor
struct CalendarConverter {
    let store: TodoStore
    let events: any CalendarEventWriting
    /// Bring pending notifications in line after to-dos with reminders came or
    /// went. Without it a converted to-do's reminder still fires.
    let syncReminders: @MainActor (ModelContext) -> Void

    init(
        store: TodoStore,
        events: any CalendarEventWriting = CalendarEventStore.shared,
        syncReminders: @escaping @MainActor (ModelContext) -> Void = Self.resyncNotifications
    ) {
        self.store = store
        self.events = events
        self.syncReminders = syncReminders
    }

    /// What one conversion has to remember between undo and redo.
    ///
    /// A class because it changes each time the history is walked: a remade
    /// event has a new identifier, and the to-do may have been edited since.
    private final class Record {
        var key: EventKey?
        var draft: EventDraft?
        var snapshots: [TodoStore.TodoSnapshot] = []
    }

    // MARK: To-do to event

    /// Whether the menu offers to make this to-do an event.
    ///
    /// Not a project, which is a place other to-dos live, and not the to-do
    /// that defines a repeating series, which has no day of its own.
    static func canConvert(_ todo: Todo) -> Bool {
        !todo.isProject && !todo.isRecurrenceTemplate
    }

    /// Replace a to-do with an event in the given calendar.
    @discardableResult
    func convertToEvent(
        _ todo: Todo,
        in calendarID: String,
        defaultDuration: TimeInterval,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> Bool {
        guard Self.canConvert(todo) else { return false }

        let record = Record()
        // Also what redo runs. It drafts from the to-do as it stands then, so
        // an edit made between the undo and the redo reaches the event.
        let events = self.events
        let syncReminders = self.syncReminders
        let perform: @MainActor (Todo, ModelContext) -> Bool = { todo, context in
            let draft = Self.draft(
                from: todo, calendarID: calendarID,
                defaultDuration: defaultDuration, calendar: calendar, now: now
            )
            do {
                record.key = try events.createEvent(draft, replacing: record.key)
            } catch {
                events.report(error)
                return false
            }
            record.snapshots = Self.take(todo, from: context, syncReminders: syncReminders)
            return true
        }

        guard perform(todo, store.context) else { return false }

        let uuid = record.snapshots[0].uuid
        UndoStack.shared.record(
            UndoableAction(
                name: "Convert to Event",
                revert: { context in
                    // The to-do comes back whatever happens to the event: a
                    // leftover event is an annoyance, a lost to-do is not.
                    Self.putBack(record.snapshots, in: context, syncReminders: syncReminders)
                    guard let key = record.key else { return }
                    do {
                        _ = try events.removeEvent(key)
                    } catch {
                        events.report(error)
                    }
                },
                reapply: { context in
                    guard let live = TodoQueries.todo(uuid: uuid, in: context) else { return }
                    _ = perform(live, context)
                }
            )
        )
        return true
    }

    /// The event a to-do becomes.
    ///
    /// Timed when the to-do has a time, all-day otherwise. Subtasks go into
    /// the notes as a checklist, since an event has nowhere else to keep them.
    static func draft(
        from todo: Todo,
        calendarID: String,
        defaultDuration: TimeInterval,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> EventDraft {
        let title = todo.plainTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let checklist = ExportService.markdown(for: todo.orderedSubtasks)
        let notes = [todo.notes, checklist].filter { !$0.isEmpty }.joined(separator: "\n\n")

        let (day, hasTime) = placement(of: todo, calendar: calendar, now: now)
        let start = hasTime ? day : calendar.startOfDay(for: day)

        return EventDraft(
            calendarID: calendarID,
            title: title.isEmpty ? "Untitled" : title,
            notes: notes,
            start: start,
            // EventKit counts the last day of an all-day event in, so one day
            // is an event that ends the day it starts.
            end: hasTime
                ? start.addingTimeInterval(todo.effectiveDuration(defaultDuration: defaultDuration))
                : start,
            isAllDay: !hasTime,
            alarms: todo.reminderList
                .filter { $0.kind == .dateTime && $0.isActive }
                .compactMap(\.fireDate)
                .sorted()
                .map(EventDraft.Alarm.absolute)
        )
    }

    /// When a to-do's event is.
    ///
    /// An event has to be on some day, and a to-do need not be. In order: the
    /// day it is scheduled for, a deadline still ahead, the week it is planned
    /// for, and failing all of those, today.
    private static func placement(
        of todo: Todo, calendar: Calendar, now: Date
    ) -> (day: Date, hasTime: Bool) {
        let today = calendar.startOfDay(for: now)
        if let assigned = todo.assignedDate { return (assigned, todo.assignedHasTime) }
        if let due = todo.dueDate, due >= today { return (due, todo.dueHasTime) }
        if let week = todo.weekAnchor { return (max(week, today), false) }
        return (today, false)
    }

    // MARK: Event to to-do

    /// Replace an event with a to-do on the same day and at the same time.
    @discardableResult
    func convertToTodo(
        _ event: CalendarEvent,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> Todo? {
        guard event.convertibility == .allowed, let key = event.key else { return nil }

        let draft: EventDraft
        do {
            draft = try events.removeEvent(key)
        } catch {
            events.report(error)
            return nil
        }

        let todo = makeTodo(from: draft, calendar: calendar, now: now)

        let record = Record()
        record.key = key
        record.draft = draft
        let uuid = todo.uuid
        let events = self.events
        let syncReminders = self.syncReminders

        UndoStack.shared.record(
            UndoableAction(
                name: "Convert to To-Do",
                created: [uuid],
                revert: { context in
                    guard let draft = record.draft else { return }
                    do {
                        record.key = try events.createEvent(draft, replacing: record.key)
                    } catch {
                        // The to-do is all that is left of the event, so it
                        // stays.
                        events.report(error)
                        return
                    }
                    guard let live = TodoQueries.todo(uuid: uuid, in: context) else { return }
                    record.snapshots = Self.take(live, from: context, syncReminders: syncReminders)
                },
                reapply: { context in
                    guard let key = record.key, !record.snapshots.isEmpty else { return }
                    do {
                        record.draft = try events.removeEvent(key)
                    } catch {
                        events.report(error)
                        return
                    }
                    Self.putBack(record.snapshots, in: context, syncReminders: syncReminders)
                }
            )
        )
        return todo
    }

    /// The to-do an event becomes.
    ///
    /// A to-do has no place or link of its own, so those go in the notes, and
    /// alerts still to come carry over as reminders. An event over several days
    /// lands on its first.
    private func makeTodo(from draft: EventDraft, calendar: Calendar, now: Date) -> Todo {
        var details: [String] = []
        if let location = draft.location, !location.isEmpty { details.append(location) }
        if let url = draft.url?.absoluteString, !draft.notes.contains(url) { details.append(url) }
        let notes = [draft.notes, details.joined(separator: "\n")]
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")

        let todo = store.createTodo(
            title: draft.title,
            notes: notes,
            assignedDate: draft.isAllDay ? calendar.startOfDay(for: draft.start) : draft.start
        )
        let length = draft.end.timeIntervalSince(draft.start)
        store.update(todo) {
            $0.assignedHasTime = !draft.isAllDay
            $0.duration = !draft.isAllDay && length > 0 ? length : nil
        }

        let alerts = Set(draft.alarms.map { $0.fireDate(eventStart: draft.start) }).filter { $0 > now }
        for alert in alerts.sorted() {
            store.addDateReminder(to: todo, at: alert)
        }
        if !alerts.isEmpty { syncReminders(store.context) }
        return todo
    }

    // MARK: Moving to-dos in and out of the store

    /// Delete a to-do and everything under it, handing back what they were.
    private static func take(
        _ todo: Todo,
        from context: ModelContext,
        syncReminders: @MainActor (ModelContext) -> Void
    ) -> [TodoStore.TodoSnapshot] {
        let snapshots = ([todo] + todo.descendants).map(TodoStore.TodoSnapshot.init)
        context.delete(todo)
        TodoStore(context: context).save()
        if snapshots.contains(where: { !$0.reminders.isEmpty }) { syncReminders(context) }
        return snapshots
    }

    private static func putBack(
        _ snapshots: [TodoStore.TodoSnapshot],
        in context: ModelContext,
        syncReminders: @MainActor (ModelContext) -> Void
    ) {
        TodoStore(context: context).restore(snapshots)
        if snapshots.contains(where: { !$0.reminders.isEmpty }) { syncReminders(context) }
    }

    /// Schedule every reminder in the store again.
    ///
    /// All of them, because `syncAll` replaces whatever was pending with what
    /// it is given.
    static func resyncNotifications(in context: ModelContext) {
        let reminders = (try? context.fetch(FetchDescriptor<Reminder>())) ?? []
        Task { await NotificationScheduler.shared.syncAll(reminders: reminders) }
    }
}

import Testing
import Foundation
import SwiftData
@testable import TODO

/// `TodoStore.createTodo(in:)` — what the create button and its hold picker
/// use to make a to-do "in" a list.
///
/// The rule all of these check is the one the button promises: the new to-do
/// is in the list it was created from, by that list's own query, so it is
/// still there once the user stops typing in it.
@MainActor
struct CreateInDestinationTests {

    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer.appContainer(inMemory: true)
        return ModelContext(container)
    }

    private var calendar: Calendar { Calendar.current }

    /// Whether `destination`'s own query, finished the way the list finishes
    /// it, returns `todo`.
    private func list(
        _ destination: ListDestination, contains todo: Todo, in context: ModelContext
    ) throws -> Bool {
        let descriptor = TodoQueries.descriptor(
            for: destination, calendar: calendar, includeResolved: false, includeOverdue: true
        )
        let rows = TodoQueries.finish(try context.fetch(descriptor), for: destination)
        return rows.contains { $0.uuid == todo.uuid }
    }

    @Test(arguments: [
        ListDestination.inbox, .today, .tomorrow, .thisWeek, .nextWeek, .anytime,
    ])
    func landsInTheFixedList(_ destination: ListDestination) throws {
        let context = try makeContext()
        let todo = TodoStore(context: context).createTodo(in: destination, calendar: calendar)

        #expect(try list(destination, contains: todo, in: context))
    }

    /// The hold picker's three targets are exclusive: a to-do made for This
    /// Week is not also put in Today, and one made for the Inbox is in neither.
    @Test func pickerTargetsDoNotOverlap() throws {
        let context = try makeContext()
        let store = TodoStore(context: context)

        let inbox = store.createTodo(in: .inbox, calendar: calendar)
        let week = store.createTodo(in: .thisWeek, calendar: calendar)

        #expect(try !list(.today, contains: inbox, in: context))
        #expect(try !list(.thisWeek, contains: inbox, in: context))
        #expect(try !list(.today, contains: week, in: context))
        #expect(try !list(.inbox, contains: week, in: context))
        #expect(week.assignedDate == nil)
    }

    /// Anytime is a bucket, not a date rule: a blank to-do with no home would
    /// otherwise file itself into the Inbox and leave the list it was made in.
    @Test func anytimeKeepsAHomelessTodo() throws {
        let context = try makeContext()
        let todo = TodoStore(context: context).createTodo(in: .anytime, calendar: calendar)

        #expect(todo.bucket == .anytime)
        #expect(try !list(.inbox, contains: todo, in: context))
    }

    @Test func calendarDayDatesToThatDay() throws {
        let context = try makeContext()
        let day = calendar.date(byAdding: .day, value: 5, to: calendar.startOfDay(for: Date()))!
        let todo = TodoStore(context: context).createTodo(in: .day(day), calendar: calendar)

        #expect(todo.assignedDate == day)
        #expect(try list(.day(day), contains: todo, in: context))
    }

    @Test func spaceHomesIt() throws {
        let context = try makeContext()
        let store = TodoStore(context: context)
        let space = store.createSpace(name: "Home")

        let todo = store.createTodo(in: .space(space.uuid), calendar: calendar)

        #expect(todo.space?.uuid == space.uuid)
        #expect(todo.parent == nil)
        #expect(try list(.space(space.uuid), contains: todo, in: context))
    }

    @Test func projectParentsItInTheProjectsSpace() throws {
        let context = try makeContext()
        let store = TodoStore(context: context)
        let space = store.createSpace(name: "Work")
        let project = store.createTodo(title: "Launch", space: space, isProject: true)

        let todo = store.createTodo(in: .project(project.uuid), calendar: calendar)

        #expect(todo.parent?.uuid == project.uuid)
        #expect(todo.space?.uuid == space.uuid)
        #expect(try list(.project(project.uuid), contains: todo, in: context))
    }
}

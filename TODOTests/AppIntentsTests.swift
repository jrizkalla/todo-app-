import Testing
import Foundation
import SwiftData
@testable import TODO

/// The Siri and Spotlight layer: entity snapshots, where an opened to-do
/// lands, how spoken dates are read, and the intents' effect on the store.
@MainActor
struct AppIntentsTests {

    private func makeStore() throws -> (TodoStore, ModelContext) {
        let container = try ModelContainer.appContainer(inMemory: true)
        let context = ModelContext(container)
        return (TodoStore(context: context), context)
    }

    /// 10:00 on a fixed Wednesday, so "today" and "this week" are stable.
    private let now: Date = {
        var components = DateComponents()
        components.year = 2026
        components.month = 10
        components.day = 21
        components.hour = 10
        return Calendar.current.date(from: components)!
    }()

    private var calendar: Calendar { .current }

    // MARK: Entity snapshots

    @Test func entityCarriesEveryField() throws {
        let (store, _) = try makeStore()
        let space = store.createSpace(name: "Home")
        let project = store.createTodo(title: "Kitchen", space: space, isProject: true)
        let todo = store.createTodo(
            title: "Paint walls",
            notes: "Eggshell finish",
            space: space,
            parent: project,
            dueDate: calendar.date(byAdding: .day, value: -1, to: now)
        )
        todo.duration = 90 * 60
        store.addSubtask(to: todo, title: "Buy paint")

        let entity = TodoEntity(todo, now: now)

        #expect(entity.id == todo.uuid)
        #expect(entity.title == "Paint walls")
        #expect(entity.notes == "Eggshell finish")
        #expect(entity.status == .open)
        #expect(entity.list == "Home")
        #expect(entity.spaceName == "Home")
        #expect(entity.parentTitle == "Kitchen")
        #expect(entity.isOverdue)
        #expect(entity.duration?.converted(to: .minutes).value == 90)
        #expect(entity.subtasks == ["Buy paint"])
        #expect(entity.openSubtaskCount == 1)
        #expect(entity.plainText.contains("Eggshell finish"))
        #expect(entity.plainText.contains("- Buy paint"))
    }

    @Test func untitledRowsStillHaveSomethingToSay() throws {
        let (store, _) = try makeStore()
        let todo = store.createTodo(title: "   ")

        #expect(TodoEntity(todo).spokenTitle == "Untitled")
    }

    @Test func projectEntityListsItsItems() throws {
        let (store, _) = try makeStore()
        let project = store.createTodo(title: "Trip", isProject: true)
        let done = store.addSubtask(to: project, title: "Book flights")
        store.addSubtask(to: project, title: "Pack")
        _ = store.setState(done, to: .completed)

        let entity = ProjectEntity(project)

        #expect(entity.items == ["Book flights", "Pack"])
        #expect(entity.openItemCount == 1)
    }

    // MARK: Opening

    @Test func openingLandsOnTheMostSpecificList() throws {
        let (store, context) = try makeStore()
        let space = store.createSpace(name: "Work")
        let project = store.createTodo(title: "Launch", space: space, isProject: true)
        let inProject = store.createTodo(title: "Write post", space: space, parent: project)
        let nested = store.addSubtask(to: inProject, title: "Draft")
        let inSpace = store.createTodo(title: "Expenses", space: space)
        let inbox = store.createTodo(title: "Unsorted")
        let finished = store.createTodo(title: "Old")
        _ = store.setState(finished, to: .completed)
        _ = context

        #expect(IntentNavigation.destination(for: project, now: now) == .project(project.uuid))
        #expect(IntentNavigation.destination(for: inProject, now: now) == .project(project.uuid))
        #expect(IntentNavigation.destination(for: nested, now: now) == .project(project.uuid))
        #expect(IntentNavigation.destination(for: inSpace, now: now) == .space(space.uuid))
        #expect(IntentNavigation.destination(for: inbox, now: now) == .inbox)
        #expect(IntentNavigation.destination(for: finished, now: now) == .logbook)
    }

    @Test func unfiledWorkIsPlacedByDate() throws {
        let (store, _) = try makeStore()
        let startOfToday = calendar.startOfDay(for: now)

        let overdue = store.createTodo(title: "Late", assignedDate: calendar.date(byAdding: .day, value: -3, to: startOfToday))
        let today = store.createTodo(title: "Now", assignedDate: startOfToday)
        let dueToday = store.createTodo(
            title: "Owed",
            assignedDate: calendar.date(byAdding: .day, value: 10, to: startOfToday),
            dueDate: startOfToday
        )
        let tomorrow = store.createTodo(title: "Soon", assignedDate: calendar.date(byAdding: .day, value: 1, to: startOfToday))
        let later = store.createTodo(title: "Later", assignedDate: calendar.date(byAdding: .day, value: 30, to: startOfToday))
        let subtask = store.addSubtask(to: today, title: "Part")

        #expect(IntentNavigation.destination(for: overdue, now: now) == .today)
        #expect(IntentNavigation.destination(for: today, now: now) == .today)
        #expect(IntentNavigation.destination(for: dueToday, now: now) == .today)
        #expect(IntentNavigation.destination(for: tomorrow, now: now) == .tomorrow)
        #expect(IntentNavigation.destination(for: later, now: now) == .anytime)
        // Drawn under its parent, so found where its parent is.
        #expect(IntentNavigation.destination(for: subtask, now: now) == .today)
    }

    /// What the undo toast's Open button does after something is created.
    @Test func openingWhatWasJustCreated() throws {
        let (store, context) = try makeStore()
        let space = store.createSpace(name: "Work")
        let filed = store.createTodo(title: "Expenses", space: space)
        let other = store.createTodo(title: "Unsorted")
        let project = store.createTodo(title: "Launch", isProject: true)

        let one = try #require(IntentNavigation.landing(forCreated: [filed.uuid], in: context, now: now))
        #expect(one.list == .space(space.uuid))
        #expect(one.todo?.uuid == filed.uuid)

        let several = try #require(
            IntentNavigation.landing(forCreated: [filed.uuid, other.uuid], in: context, now: now)
        )
        #expect(several.list == .recentlyAdded)
        #expect(several.todo == nil)

        let asList = try #require(IntentNavigation.landing(forCreated: [project.uuid], in: context, now: now))
        #expect(asList.list == .project(project.uuid))
        #expect(asList.todo == nil)

        #expect(IntentNavigation.landing(forCreated: [UUID()], in: context, now: now) == nil)
    }

    @Test func openingANewRepeatingTodoOpensItsOccurrence() throws {
        let (store, context) = try makeStore()
        let todo = store.createTodo(title: "Stretch", assignedDate: calendar.startOfDay(for: Date()))
        store.setRecurrence(RecurrenceRule(mode: .onSchedule, frequency: .daily, interval: 1), on: todo)
        let occurrence = try #require(todo.currentRecurrenceInstance)

        let landing = try #require(IntentNavigation.landing(forCreated: [todo.uuid], in: context))
        #expect(landing.todo?.uuid == occurrence.uuid)
        #expect(landing.list == .today)
    }

    @Test func navigatorAnswersARequestOnce() {
        let navigator = IntentNavigator()
        let id = UUID()
        navigator.request(.todo(id))

        #expect(navigator.take() == .todo(id))
        #expect(navigator.take() == nil)
    }

    // MARK: Dates

    @Test func midnightReadsAsAWholeDay() {
        let midnight = calendar.startOfDay(for: now)

        #expect(!IntentDates.hasTime(midnight, explicit: nil))
        #expect(IntentDates.hasTime(now, explicit: nil))
        #expect(IntentDates.hasTime(midnight, explicit: true))
        #expect(!IntentDates.hasTime(now, explicit: false))
        #expect(IntentDates.normalized(now, hasTime: false) == midnight)
    }

    @Test func aSpokenDateIsTakenOutOfTheTitle() throws {
        let parsed = try #require(SpokenSchedule(parsing: "Call the plumber tomorrow"))

        #expect(parsed.title == "Call the plumber")
        let date = try #require(parsed.date?.date)
        #expect(calendar.isDateInTomorrow(date))
        #expect(parsed.week == nil)
    }

    @Test func aSpokenWeekIsTakenOutOfTheTitle() throws {
        let parsed = try #require(SpokenSchedule(parsing: "Renew passport next week"))

        #expect(parsed.title == "Renew passport")
        #expect(parsed.week == .nextWeek)
        #expect(parsed.date == nil)
    }

    @Test func aTitleThatIsOnlyADateIsKept() {
        #expect(SpokenSchedule(parsing: "tomorrow") == nil)
        #expect(SpokenSchedule(parsing: "Buy milk") == nil)
    }

    // MARK: Reading out lists

    @Test func listSummaryNamesTheFirstFew() throws {
        let (store, _) = try makeStore()
        let entities = (1...7).map { TodoEntity(store.createTodo(title: "Item \($0)")) }

        #expect(GetTodosIntent.summary(of: [], in: "Today") == "Nothing in Today.")
        #expect(GetTodosIntent.summary(of: Array(entities.prefix(1)), in: "Inbox") == "1 to-do in Inbox: Item 1.")

        let long = GetTodosIntent.summary(of: entities, in: "Inbox")
        #expect(long.hasPrefix("7 to-dos in Inbox: Item 1, Item 2"))
        #expect(long.contains("2 more"))
        #expect(!long.contains("Item 6"))
    }
}

/// The intents themselves, run against the app's shared container — which,
/// under the test host, is an in-memory store (see
/// `ModelContainer.appContainerWithFallback`). Serialized because they share it.
@MainActor
@Suite(.serialized)
struct AppIntentPerformTests {

    private var context: ModelContext { IntentStore.context }

    private func cleanUp(_ todos: [Todo]) {
        for todo in todos { context.delete(todo) }
        try? context.save()
    }

    @Test func addingFilesIntoTheProjectAndItsSpace() async throws {
        let store = IntentStore.store
        let space = store.createSpace(name: "Garden")
        let project = store.createTodo(title: "Beds", space: space, isProject: true)
        defer {
            cleanUp([project])
            context.delete(space)
        }

        var intent = AddTodoIntent()
        intent.title = "Plant tulips"
        intent.project = ProjectEntity(project)
        intent.readsDateFromTitle = true
        _ = try await intent.perform()

        let added = try #require(project.subtaskList.first)
        #expect(added.title == "Plant tulips")
        #expect(added.space?.uuid == space.uuid)
        #expect(added.bucket == .space)
    }

    @Test func addingReadsTheDateOutOfTheTitle() async throws {
        var intent = AddTodoIntent()
        intent.title = "Water plants tomorrow"
        intent.readsDateFromTitle = true
        _ = try await intent.perform()

        let descriptor = FetchDescriptor<Todo>(predicate: #Predicate { $0.title == "Water plants" })
        let added = try #require(try context.fetch(descriptor).first)
        defer { cleanUp([added]) }

        let date = try #require(added.assignedDate)
        #expect(Calendar.current.isDateInTomorrow(date))
        #expect(!added.assignedHasTime)
        #expect(added.bucket == .anytime)
    }

    @Test func addingAnEmptyTitleIsRefused() async throws {
        var intent = AddTodoIntent()
        intent.title = "   "
        intent.readsDateFromTitle = true

        await #expect(throws: (any Error).self) {
            _ = try await intent.perform()
        }
    }

    @Test func settingStatusGoesThroughTheStore() async throws {
        let todo = IntentStore.store.createTodo(title: "Call the bank")
        defer { cleanUp([todo]) }

        let intent = SetTodoStatusIntent(todo: TodoEntity(todo), status: .completed)
        _ = try await intent.perform()

        #expect(todo.state == .completed)
        #expect(todo.resolvedAt != nil)
    }

    @Test func schedulingWithoutADateOrClearAsks() async throws {
        let todo = IntentStore.store.createTodo(title: "Someday")
        defer { cleanUp([todo]) }

        var intent = ScheduleTodoIntent()
        intent.todo = TodoEntity(todo)
        intent.clears = false

        await #expect(throws: (any Error).self) {
            _ = try await intent.perform()
        }
        #expect(todo.assignedDate == nil)
    }

    @Test func schedulingForAWeekClearsTheDay() async throws {
        let todo = IntentStore.store.createTodo(title: "Taxes", assignedDate: Date())
        defer { cleanUp([todo]) }

        var intent = ScheduleTodoIntent()
        intent.todo = TodoEntity(todo)
        intent.week = .nextWeek
        intent.clears = false
        _ = try await intent.perform()

        #expect(todo.assignedDate == nil)
        #expect(todo.weekSchedule() == .nextWeek)
    }

    @Test func clearingTheDueDateWinsOverADateLeftFilledIn() async throws {
        let todo = IntentStore.store.createTodo(title: "Renew passport", dueDate: Date())
        defer { cleanUp([todo]) }

        var intent = SetTodoDueDateIntent()
        intent.todo = TodoEntity(todo)
        intent.dueDate = Date()
        intent.clears = true
        _ = try await intent.perform()

        #expect(todo.dueDate == nil)
        #expect(!todo.dueHasTime)
    }

    @Test func editingAppendsToNotes() async throws {
        let todo = IntentStore.store.createTodo(title: "Return shoes", notes: "Size 10")
        defer { cleanUp([todo]) }

        var intent = EditTodoIntent()
        intent.todo = TodoEntity(todo)
        intent.notes = "Bring the receipt"
        intent.appendsNotes = true
        _ = try await intent.perform()

        #expect(todo.notes == "Size 10\n\nBring the receipt")
        #expect(todo.title == "Return shoes")
    }

    @Test func aProjectCannotMoveIntoAProject() async throws {
        let store = IntentStore.store
        let outer = store.createTodo(title: "Outer", isProject: true)
        let inner = store.createTodo(title: "Inner", isProject: true)
        defer { cleanUp([outer, inner]) }

        var intent = MoveTodoIntent()
        intent.todo = TodoEntity(inner)
        intent.project = ProjectEntity(outer)
        intent.toInbox = false

        await #expect(throws: (any Error).self) {
            _ = try await intent.perform()
        }
        #expect(inner.parent == nil)
    }
}

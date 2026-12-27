import Testing
import Foundation
import SwiftData
@testable import TODO

/// Per-list sort and grouping: the ordering rules, the sections they produce,
/// and the options rows that remember the choice.
@MainActor
struct ListArrangementTests {

    private func makeContext() throws -> ModelContext {
        ModelContext(try ModelContainer.appContainer(inMemory: true))
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func todo(
        _ title: String,
        index: Int,
        state: CompletionState = .open,
        at date: Date? = nil,
        hasTime: Bool = false,
        space: Space? = nil,
        parent: Todo? = nil
    ) -> Todo {
        let todo = Todo(
            title: title, state: state, assignedDate: date, assignedHasTime: hasTime,
            space: space, parent: parent
        )
        todo.sortIndex = index
        return todo
    }

    private func titles(_ todos: [Todo]) -> [String] { todos.map(\.title) }

    private let day = Date(timeIntervalSince1970: 1_790_000_000)

    // MARK: Sorting

    @Test func manualOrderFollowsSortIndexWithResolvedLast() {
        let rows = [
            todo("C", index: 2),
            todo("Done", index: 0, state: .completed),
            todo("A", index: 0),
            todo("B", index: 1),
        ]
        #expect(titles(ListArrangement.sorted(rows, by: .manual)) == ["A", "B", "C", "Done"])
    }

    @Test func timedOrderPutsScheduledFirstThenFallsBackToManual() {
        let startOfDay = calendar.startOfDay(for: day)
        let rows = [
            todo("Unscheduled 2", index: 5),
            todo("Nine", index: 9, at: startOfDay.addingTimeInterval(9 * 3600), hasTime: true),
            todo("Unscheduled 1", index: 1),
            todo("Tomorrow", index: 0, at: startOfDay.addingTimeInterval(24 * 3600)),
            todo("All day", index: 3, at: startOfDay),
            todo("Done", index: 0, state: .completed, at: startOfDay),
            todo("Eight", index: 8, at: startOfDay.addingTimeInterval(8 * 3600), hasTime: true),
        ]
        #expect(titles(ListArrangement.sorted(rows, by: .timed, calendar: calendar)) == [
            "All day", "Eight", "Nine", "Tomorrow", "Unscheduled 1", "Unscheduled 2", "Done",
        ])
    }

    @Test func timedOrderBreaksTiesByManualOrder() {
        let nine = calendar.startOfDay(for: day).addingTimeInterval(9 * 3600)
        let rows = [
            todo("Second", index: 2, at: nine, hasTime: true),
            todo("First", index: 1, at: nine, hasTime: true),
        ]
        #expect(titles(ListArrangement.sorted(rows, by: .timed, calendar: calendar)) == ["First", "Second"])
    }

    // MARK: Grouping

    @Test func ungroupedIsOneHeaderlessSection() {
        let sections = ListArrangement.sections(
            [todo("A", index: 0), todo("Done", index: 1, state: .completed)],
            sort: .manual, grouping: .none
        )
        #expect(sections.count == 1)
        #expect(sections[0].title == nil)
        #expect(titles(sections[0].todos) == ["A", "Done"])
    }

    @Test func scheduleGroupingSplitsByAssignedDayWithCompletedLast() {
        let sections = ListArrangement.sections(
            [
                todo("Loose", index: 0),
                todo("Dated", index: 1, at: day),
                todo("Done", index: 2, state: .completed, at: day),
            ],
            sort: .manual, grouping: .schedule, calendar: calendar
        )
        #expect(sections.map(\.title) == ["Scheduled", "Unscheduled", "Completed"])
        #expect(sections.map { titles($0.todos) } == [["Dated"], ["Loose"], ["Done"]])
    }

    /// A day list's rows all have that day, so it splits on having a time.
    @Test func dayListsCountOnlyTimedRowsAsScheduled() {
        let start = calendar.startOfDay(for: day)
        let sections = ListArrangement.sections(
            [
                todo("All day", index: 0, at: start),
                todo("Nine", index: 1, at: start.addingTimeInterval(9 * 3600), hasTime: true),
            ],
            sort: .manual, grouping: .schedule, dateScope: .day, calendar: calendar
        )
        #expect(sections.map { titles($0.todos) } == [["Nine"], ["All day"]])
    }

    /// A week list's rows all fall in the week, so it splits on having a day.
    @Test func rangeListsCountRowsWithADayAsScheduled() {
        let start = calendar.startOfDay(for: day)
        let weekOnly = Todo(title: "This week", weekSchedule: .thisWeek)
        let sections = ListArrangement.sections(
            [
                weekOnly,
                todo("All day", index: 1, at: start),
                todo("Nine", index: 2, at: start.addingTimeInterval(9 * 3600), hasTime: true),
            ],
            sort: .manual, grouping: .schedule, dateScope: .range, calendar: calendar
        )
        #expect(sections.map { titles($0.todos) } == [["All day", "Nine"], ["This week"]])
    }

    /// Elsewhere any plan counts, whether a day or a week.
    @Test func undatedListsCountAWeekAsScheduled() {
        let weekOnly = Todo(title: "This week", weekSchedule: .thisWeek)
        weekOnly.sortIndex = 1
        let sections = ListArrangement.sections(
            [todo("Loose", index: 0), weekOnly, todo("Dated", index: 2, at: day)],
            sort: .manual, grouping: .schedule, dateScope: .undated, calendar: calendar
        )
        #expect(sections.map { titles($0.todos) } == [["This week", "Dated"], ["Loose"]])
    }

    @Test func listsDeclareTheirDateScope() {
        #expect(ListDestination.today.dateScope == .day)
        #expect(ListDestination.tomorrow.dateScope == .day)
        #expect(ListDestination.thisWeek.dateScope == .range)
        #expect(ListDestination.nextWeek.dateScope == .range)
        #expect(ListDestination.inbox.dateScope == .undated)
        #expect(ListDestination.anytime.dateScope == .undated)
        #expect(ListDestination.space(UUID()).dateScope == .undated)
        #expect(ListDestination.project(UUID()).dateScope == .undated)
    }

    @Test func placeGroupingFollowsSidebarOrder() throws {
        let context = try makeContext()
        let work = Space(name: "Work", sortIndex: 1)
        let home = Space(name: "Home", sortIndex: 0)
        context.insert(work)
        context.insert(home)

        let launch = todo("Launch", index: 0, space: work)
        launch.isProject = true
        context.insert(launch)

        let rows = [
            todo("Ship it", index: 0, parent: launch),
            todo("Email", index: 1, space: work),
            todo("Garden", index: 2, space: home),
            todo("Stray", index: 3),
            todo("Old", index: 4, state: .completed, space: home),
            launch,
        ]
        rows.forEach(context.insert)

        let sections = ListArrangement.sections(rows, sort: .manual, grouping: .place)
        #expect(sections.map(\.title) == ["No Space", "Home", "Work", "Launch", "Completed"])
        #expect(sections.map { titles($0.todos) } == [
            ["Stray"], ["Garden"], ["Launch", "Email"], ["Ship it"], ["Old"],
        ])
    }

    /// Concatenating the sections is the order the cursor walks, so it must
    /// keep every row exactly once.
    @Test func sectionsKeepEveryRowOnce() {
        let rows = (0..<6).map { todo("\($0)", index: $0, at: $0.isMultiple(of: 2) ? day : nil) }
        for grouping in ListGrouping.allCases {
            let flat = ListArrangement.sections(rows, sort: .timed, grouping: grouping)
                .flatMap(\.todos)
            #expect(Set(flat.map(\.uuid)) == Set(rows.map(\.uuid)))
            #expect(flat.count == rows.count)
        }
    }

    // MARK: Options

    @Test func optionsDefaultToManualAndUngrouped() throws {
        let store = ListViewOptionsStore(context: try makeContext())
        #expect(store.options(for: .today) == nil)
    }

    @Test func optionsAreRememberedPerList() throws {
        let store = ListViewOptionsStore(context: try makeContext())
        store.setSort(.timed, for: .today)
        store.setGrouping(.place, for: .today)
        store.setGrouping(.schedule, for: .inbox)

        #expect(store.options(for: .today)?.sort == .timed)
        #expect(store.options(for: .today)?.grouping == .place)
        #expect(store.options(for: .inbox)?.sort == .manual)
        #expect(store.options(for: .inbox)?.grouping == .schedule)
    }

    /// Two devices writing before they sync each create a row; the next write
    /// keeps the newest and removes the rest.
    @Test func aWriteFoldsSyncedDuplicates() throws {
        let context = try makeContext()
        let older = ListViewOptions(listKey: ListDestination.today.optionsKey)
        older.sort = .timed
        older.modifiedAt = Date(timeIntervalSinceNow: -60)
        let newer = ListViewOptions(listKey: ListDestination.today.optionsKey)
        newer.grouping = .schedule
        context.insert(older)
        context.insert(newer)

        let store = ListViewOptionsStore(context: context)
        #expect(store.options(for: .today)?.grouping == .schedule)

        store.setSort(.timed, for: .today)
        let rows = try context.fetch(FetchDescriptor<ListViewOptions>())
        #expect(rows.count == 1)
        #expect(rows.first?.sort == .timed)
        #expect(rows.first?.grouping == .schedule)
    }

    @Test func optionKeysAreStable() {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        #expect(ListDestination.today.optionsKey == "today")
        #expect(ListDestination.space(id).optionsKey == "space:11111111-2222-3333-4444-555555555555")
        #expect(ListDestination.project(id).optionsKey == "project:11111111-2222-3333-4444-555555555555")
    }

    // MARK: Headings that navigate

    @Test func placeHeadingsLeadToTheirProjectOrSpace() throws {
        let context = try makeContext()
        let work = Space(name: "Work", symbolName: "briefcase", colorHex: "#0A84FF", sortIndex: 0)
        context.insert(work)
        let project = Todo(title: "Launch", isProject: true)
        context.insert(project)
        project.move(toSpace: work)
        let inside = todo("Inside", index: 0)
        context.insert(inside)
        project.addSubtask(inside)
        let loose = todo("Loose", index: 1)
        context.insert(loose)
        loose.move(toSpace: work)
        let unfiled = todo("Unfiled", index: 2)
        context.insert(unfiled)
        let done = todo("Done", index: 3, state: .completed)
        context.insert(done)

        let sections = ListArrangement.sections(
            [inside, loose, unfiled, done], sort: .manual, grouping: .place
        )
        #expect(sections.map(\.destination) == [
            nil, .space(work.uuid), .project(project.uuid), nil,
        ])
    }

    @Test func scheduleHeadingsLeadNowhere() {
        let sections = ListArrangement.sections(
            [todo("A", index: 0, at: day), todo("B", index: 1)], sort: .manual, grouping: .schedule
        )
        #expect(sections.allSatisfy { $0.destination == nil })
    }

    @Test func listNavigatorHandsOverARequestOnce() {
        let navigator = ListNavigator()
        let id = UUID()
        navigator.open(.project(id))
        #expect(navigator.take() == .project(id))
        #expect(navigator.take() == nil)
    }
}

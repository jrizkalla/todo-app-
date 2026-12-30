import AppIntents
import Foundation
import Observation
import SwiftData

/// "Open *the dentist* in TODO", and what a tap on a Spotlight result runs.
///
/// An `OpenIntent` whose target is the indexed entity is how the system knows
/// what to do with that entity's search result — so this one intent serves
/// Siri, Shortcuts, and Spotlight alike.
struct OpenTodoIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open To-Do"
    static let description = IntentDescription(
        "Opens a to-do in Kalends.",
        categoryName: "Navigation"
    )

    @Parameter(title: "To-Do", requestValueDialog: "Which to-do?")
    var target: TodoEntity

    init() {}

    init(target: TodoEntity) {
        self.target = target
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentNavigator.shared.request(.todo(target.id))
        return .result()
    }
}

/// Open a space's list — and what a tap on a space in Spotlight runs.
struct OpenSpaceIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Space"
    static let description = IntentDescription(
        "Opens a space in Kalends.",
        categoryName: "Navigation"
    )

    @Parameter(title: "Space", requestValueDialog: "Which space?")
    var target: SpaceEntity

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentNavigator.shared.request(.space(target.id))
        return .result()
    }
}

/// Hands "show this" from an intent to whichever window is open.
///
/// An `OpenIntent` runs in the app's process but outside any view: it can
/// foreground the app, and it can say what to show, but only a window can
/// show it. So it leaves a request here and `RootView` takes it — the same
/// one-shot hand-off `PendingCapture` does for the Control Center button, kept
/// in memory because both ends are in one process.
///
/// Taking clears it, so two open windows cannot both answer one request.
@MainActor
@Observable
final class IntentNavigator {
    static let shared = IntentNavigator()

    enum Request: Equatable {
        case todo(UUID)
        case space(UUID)
    }

    private(set) var pending: Request?

    func request(_ request: Request) {
        pending = request
    }

    func take() -> Request? {
        defer { pending = nil }
        return pending
    }
}

/// Which list a to-do is found in, for landing on it from outside the app.
///
/// The most specific home wins: a project shows its own list, finished work
/// is in the Logbook, filed work is in its project or space, and only unfiled
/// work is placed by date. A subtask of an unfiled to-do is placed by its
/// top-level ancestor, since that is the row it is drawn under.
enum IntentNavigation {
    /// Where to go to see to-dos that were just created, and the one to open
    /// there. `nil` once none of them exist any more.
    ///
    /// One is opened in the list it lives in. Several may be spread over as
    /// many lists, so they are shown together in Recently Added.
    static func landing(
        forCreated ids: [UUID],
        in context: ModelContext,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (list: ListDestination, todo: Todo?)? {
        let todos = ids.compactMap { TodoQueries.todo(uuid: $0, in: context) }
        guard let first = todos.first else { return nil }
        guard todos.count == 1 else { return (.recentlyAdded, nil) }

        // A repeating to-do is drawn as its current occurrence, not as the
        // template that was created to hold its schedule.
        let shown = first.currentRecurrenceInstance ?? first
        let list = destination(for: shown, now: now, calendar: calendar)
        // A project is its own list, so it opens as one.
        return (list, shown.isProject ? nil : shown)
    }

    static func destination(
        for todo: Todo,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ListDestination {
        if todo.isProject { return .project(todo.uuid) }
        if todo.state.isResolved { return .logbook }
        if let project = todo.ancestors.first(where: \.isProject) { return .project(project.uuid) }

        let root = todo.ancestors.last ?? todo
        if let space = root.space ?? todo.space { return .space(space.uuid) }
        if root.bucket == .inbox { return .inbox }

        let startOfToday = calendar.startOfDay(for: now)
        guard let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday),
              let startOfDayAfter = calendar.date(byAdding: .day, value: 1, to: startOfTomorrow)
        else { return .anytime }

        // Overdue work lives in Today, so anything dated before tomorrow does.
        let dates = [root.assignedDate, root.dueDate].compactMap { $0 }
        if dates.contains(where: { $0 < startOfTomorrow }) { return .today }
        if let assigned = root.assignedDate, assigned < startOfDayAfter { return .tomorrow }
        switch root.weekSchedule(now: now, calendar: calendar) {
        case .thisWeek: return .thisWeek
        case .nextWeek: return .nextWeek
        case nil: return .anytime
        }
    }
}

import Foundation
import Observation

/// One screen pushed on top of a tab's own.
struct ListRoute: Hashable {
    enum Screen: Hashable {
        case list(ListDestination)
        /// A list's own calendar, on top of that list.
        case calendar(ListDestination)
        /// A to-do's page, opened from a pushed list.
        case todo(Todo)
    }

    let screen: Screen
    /// Its place in the stack, counted from the first pushed screen. What
    /// tells two visits to the same list apart.
    let depth: Int
}

/// The screens pushed on top of one tab, and the way to push another from
/// anywhere inside it: a group heading naming a project or space, or a project
/// scheduled among a day's to-dos.
///
/// An object rather than a closure in the environment: a closure is a new value
/// every time the shell redraws, which would redraw every list and calendar
/// page that reads it. One per tab per window, so a list opens over the screen
/// it was asked for from, and Back returns there.
@MainActor
@Observable
final class ListNavigator {
    /// Bound to the tab's `NavigationStack`, which shortens it on Back.
    var path: [ListRoute] = []

    /// The list or calendar in front, looking past a to-do's page: a list
    /// with one of its to-dos open is still the list being worked in.
    var topList: ListRoute? {
        path.last { if case .todo = $0.screen { false } else { true } }
    }

    func open(_ destination: ListDestination) {
        push(.list(destination))
    }

    func openCalendar(for destination: ListDestination) {
        push(.calendar(destination))
    }

    func popToRoot() {
        if !path.isEmpty { path = [] }
    }

    /// The to-do whose page is open directly on top of `route`.
    func openTodo(over route: ListRoute) -> Todo? {
        let above = route.depth + 1
        guard path.indices.contains(above), case .todo(let todo) = path[above].screen else { return nil }
        return todo
    }

    /// Open `todo`'s page on top of `route`, or close the one that is there.
    func setOpenTodo(_ todo: Todo?, over route: ListRoute) {
        guard path.indices.contains(route.depth), openTodo(over: route) != todo else { return }
        path = Array(path.prefix(route.depth + 1))
        if let todo { push(.todo(todo)) }
    }

    private func push(_ screen: ListRoute.Screen) {
        // A second tap before the first push has covered the row would
        // otherwise open the same screen twice.
        guard path.last?.screen != screen else { return }
        path.append(ListRoute(screen: screen, depth: path.count))
    }
}

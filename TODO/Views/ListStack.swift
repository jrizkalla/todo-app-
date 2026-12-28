import SwiftUI
import SwiftData

/// A tab's navigation stack: its own screen, with projects, spaces and lists'
/// calendars pushed on top of it by the tab's `ListNavigator`.
struct ListStack<Root: View>: View {
    @Bindable var navigator: ListNavigator
    var windowID: UUID?
    /// Whether this stack's tab is the one on screen.
    var isShowing: Bool
    @ViewBuilder var root: Root

    var body: some View {
        NavigationStack(path: $navigator.path) {
            root.navigationDestination(for: ListRoute.self) { route in
                ListRouteScreen(
                    route: route,
                    navigator: navigator,
                    windowID: windowID,
                    isShowing: isShowing
                )
                // Again, as well as on the stack below: inside a split view, a
                // pushed screen does not inherit what the stack was given, and
                // nothing could be opened from it.
                .environment(navigator)
            }
        }
        .environment(navigator)
    }
}

/// A pushed screen.
///
/// To-dos open as routes of their own here rather than through
/// `todoDetailDestination(selection:)`: a second item destination for `Todo` in
/// one stack presents from the root and drops everything pushed since.
private struct ListRouteScreen: View {
    let route: ListRoute
    let navigator: ListNavigator
    let windowID: UUID?
    let isShowing: Bool

    /// The to-do this screen is editing in a sheet or, on a Mac, a popover.
    @State private var presentedTodo: Todo?

    var body: some View {
        switch route.screen {
        case .list(let destination):
            TodoListView(
                destination: destination,
                selectedTodo: listSelection,
                windowID: windowID,
                isShowing: isShowing,
                isCovered: isCovered
            )
            .frame(maxWidth: .infinity)
        case .calendar(let destination):
            CalendarView(
                selectedTodo: $presentedTodo,
                destination: destination,
                onShowList: { navigator.path = Array(navigator.path.prefix(route.depth)) },
                windowID: windowID,
                isShowing: isShowing && !isCovered
            )
            .todoDetailSheet(selection: $presentedTodo)
        case .todo(let todo):
            TodoDetailView(todo: todo)
        }
    }

    /// Whether another list or calendar is on top of this one. Every screen in
    /// the stack stays alive, and only the one in front answers the keyboard.
    private var isCovered: Bool { navigator.topList != route }

    private var listSelection: Binding<Todo?> {
        #if os(macOS)
        $presentedTodo
        #else
        Binding(
            get: { navigator.openTodo(over: route) },
            set: { navigator.setOpenTodo($0, over: route) }
        )
        #endif
    }
}

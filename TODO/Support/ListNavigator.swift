import Foundation
import Observation

/// "Show this list", asked for from anywhere inside a window: a group heading
/// naming a project or space, or a project scheduled among a day's to-dos.
///
/// A request `RootView` watches for rather than a closure in the environment:
/// a closure is a new value every time the shell redraws, which would redraw
/// every list and calendar page that reads it. One per window, so a tap in one
/// never moves another.
@MainActor
@Observable
final class ListNavigator {
    private(set) var pending: ListDestination?

    func open(_ destination: ListDestination) {
        pending = destination
    }

    /// Take the waiting request, clearing it so the same list can be asked for
    /// again later.
    func take() -> ListDestination? {
        defer { if pending != nil { pending = nil } }
        return pending
    }
}

import Foundation
import SwiftData

/// How a list turns a filtered set of to-dos into the rows actually drawn.
///
/// Two rules interact here, and getting them wrong is what put the same to-do
/// on screen twice:
///
/// 1. Most lists nest a to-do's subtasks under it, so a subtask is already on
///    screen without being a top-level row of its own.
/// 2. The focused row is pinned on screen even after it stops matching the
///    list, so accepting a suggestion mid-word does not yank it away. Rows the
///    list is *holding* — see `InboxImportHold` — are pinned the same way, for
///    the rest of the visit rather than only while they have the caret.
///
/// Applied naively, rule 2 re-adds a subtask that rule 1 has already drawn.
/// Keeping both in one place — and out of the view — makes that interaction
/// testable rather than something only reproducible by hand.
///
/// Main-actor-isolated for the same reason `TodoQueries` is: reading `@Model`
/// properties off the main actor is not safe.
@MainActor
enum ListRowComposition {

    /// Whether `destination` draws subtasks nested under their parent.
    ///
    /// The Logbook lists finished work flat, and search results are flat too: a
    /// matching subtask is a result in its own right, so nesting it under a
    /// parent that also matched would show it twice.
    static func nestsSubtasks(destination: ListDestination, isSearching: Bool) -> Bool {
        destination != .logbook && !isSearching
    }

    /// The subtasks drawn beneath `todo`, empty where the list is already flat.
    ///
    /// A *project* never draws its children here, however the list is
    /// configured. A project is a container the user opens, and spilling its
    /// checklist into Today or Anytime buries the surrounding work under one
    /// project's contents. The row's own checklist badge already says how many
    /// of its subtasks are done, and opening the project is what shows them.
    static func nestedSubtasks(
        of todo: Todo,
        destination: ListDestination,
        isSearching: Bool
    ) -> [Todo] {
        guard !todo.isProject else { return [] }
        return nestsSubtasks(destination: destination, isSearching: isSearching)
            ? todo.orderedSubtasks
            : []
    }

    /// Whether `todo` is already on screen as a nested child of one of `rows`.
    ///
    /// Only the immediate parent is considered, matching `nestedSubtasks`,
    /// which nests exactly one level deep. A parent that is a *project* draws
    /// none of its children, so its subtasks are not on screen through it —
    /// kept in step with `nestedSubtasks` so the focused row is never dropped
    /// on the grounds that something else already drew it.
    static func isDrawnAsNestedSubtask(
        _ todo: Todo,
        in rows: [Todo],
        destination: ListDestination,
        isSearching: Bool
    ) -> Bool {
        guard nestsSubtasks(destination: destination, isSearching: isSearching) else { return false }
        guard let parent = todo.parent, !parent.isProject else { return false }
        return rows.contains { $0.uuid == parent.uuid }
    }

    /// The top-level rows to draw, pinning the held and focused to-dos on
    /// screen without duplicating one that is already drawn.
    ///
    /// Held rows go after the list's own, in the order they were held, and the
    /// focused row after those. All of them pass through the same check, so a
    /// row that is both held and focused, or a held subtask already nested
    /// under its parent, is still drawn exactly once.
    static func rows(
        filtered: [Todo],
        focused: Todo?,
        held: [Todo] = [],
        destination: ListDestination,
        isSearching: Bool
    ) -> [Todo] {
        var result = filtered

        for pinned in held + [focused].compactMap({ $0 }) {
            guard !result.contains(where: { $0.uuid == pinned.uuid }) else { continue }
            guard !isDrawnAsNestedSubtask(
                pinned,
                in: result,
                destination: destination,
                isSearching: isSearching
            ) else { continue }

            result.append(pinned)
        }
        return result
    }
}

/// What the Inbox has just imported from Reminders, held on screen until the
/// user leaves it.
///
/// An import lands each reminder through the same refiling every to-do gets,
/// so one carrying a start date files straight into Today, and anything the
/// user then dates, files or completes leaves the Inbox's predicate too. Seen
/// from the list, a row the user just pulled in would vanish the moment it
/// landed, or the moment they started triaging it, with no sign of where it
/// went. Holding the imported rows for the rest of the visit lets the user see
/// what arrived and sort it out in place. Leaving and coming back is the
/// natural point to let the Inbox's own rules decide again.
///
/// Purely UI state: it is never saved and changes nothing about the to-dos.
/// Where an imported to-do is filed, and whether it carries the new dot, is
/// exactly what it would have been without the hold. The hold only adds rows
/// to what the Inbox draws, through the same pin that keeps the focused row
/// on screen, rather than being a second way of keeping rows visible.
///
/// Held by identifier rather than by object, so a to-do deleted while held
/// simply stops resolving instead of leaving a dangling model on screen.
struct InboxImportHold: Equatable {
    /// The imported to-dos, in the order they were imported.
    private(set) var ids: [UUID] = []

    /// Hold newly imported to-dos for the rest of this visit.
    mutating func hold(_ imported: [UUID]) {
        ids += imported.filter { !ids.contains($0) }
    }

    /// The user has left the Inbox, so its rules apply again on return.
    mutating func release() {
        ids = []
    }

    /// The held to-dos that still exist, for `ListRowComposition.rows`.
    ///
    /// Empty outside the Inbox: the hold is about the list the import happened
    /// in, and a list that is not the Inbox has nothing to hold.
    ///
    /// One fetch for the whole hold rather than a point fetch per row: this
    /// runs on every redraw of the list, and an import can bring in dozens.
    @MainActor
    func todos(for destination: ListDestination, in context: ModelContext) -> [Todo] {
        guard destination == .inbox, !ids.isEmpty else { return [] }
        let held = ids
        let fetched = (try? context.fetch(FetchDescriptor<Todo>(
            predicate: #Predicate<Todo> { held.contains($0.uuid) }
        ))) ?? []
        let byID = Dictionary(fetched.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }
}

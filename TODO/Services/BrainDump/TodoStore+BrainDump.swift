import Foundation
import SwiftData

extension TodoStore {
    /// Create every to-do the Brain Dump overlay staged, as one action that a
    /// single undo takes back.
    ///
    /// Undo deletes what was created, including any occurrence a repeating
    /// to-do generated on the way in; redo creates them again from the same
    /// staged values.
    ///
    /// - Returns: the created to-dos, in the order they were staged.
    @discardableResult
    func create(staged items: [StagedTodo]) -> [Todo] {
        guard !items.isEmpty else { return [] }

        let created = UndoStack.shared.performingSilently {
            let todos = items.map(insert)
            save()
            return todos
        }

        let ids = CreatedIDs(created.map(\.uuid))
        UndoStack.shared.record(
            UndoableAction(
                name: items.count == 1 ? "Add To-Do" : "Add \(items.count) To-Dos",
                created: ids.value,
                revert: { context in
                    for uuid in ids.value {
                        guard let todo = TodoQueries.todo(uuid: uuid, in: context) else { continue }
                        for instance in todo.recurrenceInstanceList { context.delete(instance) }
                        context.delete(todo)
                    }
                    TodoStore(context: context).save()
                },
                reapply: { context in
                    let store = TodoStore(context: context)
                    let again = items.map(store.insert)
                    store.save()
                    ids.value = again.map(\.uuid)
                }
            )
        )
        return created
    }

    /// The ids undo looks for, replaced when redo creates fresh rows.
    private final class CreatedIDs {
        var value: [UUID]
        init(_ value: [UUID]) { self.value = value }
    }

    private func insert(_ item: StagedTodo) -> Todo {
        var space: Space?
        var parent: Todo?
        switch item.home {
        case .project(let id, _):
            parent = TodoQueries.todo(uuid: id, in: context)
            space = parent?.space
        case .space(let id, _):
            space = TodoQueries.space(uuid: id, in: context)
        case nil:
            break
        }

        var assignedDate: Date?
        var weekSchedule: WeekSchedule?
        switch item.schedule {
        case .day(let date, _): assignedDate = date
        case .week(let week): weekSchedule = week
        case .none, .anytime: break
        }

        let todo = createTodo(
            title: item.title,
            notes: item.notes,
            space: space,
            parent: parent,
            assignedDate: assignedDate,
            dueDate: item.deadline?.date,
            weekSchedule: weekSchedule
        )
        if case .day(_, let hasTime) = item.schedule { todo.assignedHasTime = hasTime }
        todo.dueHasTime = item.deadline?.hasTime ?? false
        todo.duration = item.duration
        // Someday: no date, but sorted, so Anytime rather than the Inbox. A
        // to-do with a home is already filed there and stays.
        if item.schedule == .anytime, space == nil, parent == nil {
            todo.bucket = .anytime
        }
        if let alert = item.alert {
            addDateReminder(to: todo, at: alert)
        }
        if let rule = item.recurrence {
            setRecurrence(rule, on: todo)
        }
        return todo
    }
}

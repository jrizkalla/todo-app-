import Foundation
import SwiftData

/// Recording the actions that undo covers.
///
/// Kept beside `TodoStore` rather than inside it so the mutation API stays a
/// plain list of verbs, and so the snapshot machinery — which is only ever
/// about undo — does not sit in the middle of it.
///
/// ## What gets recorded
///
/// The actions that take a row *off the screen it was on*, or destroy
/// something: scheduling, completing, moving, deleting, duplicating,
/// promoting. After any of these the user is looking at a list that no longer
/// contains what they just acted on, and putting it back by hand means finding
/// it first. Everything else — typing a title, editing notes — leaves the thing
/// in front of the user and is not worth a history entry.
extension TodoStore {

    /// The fields undo has to put back.
    ///
    /// A value rather than a reference to the `Todo`: the whole point is to
    /// hold what the to-do *was*, so it has to survive the change being undone
    /// — and, in the delete case, the object's removal from the store.
    struct TodoSnapshot {
        let uuid: UUID
        let title: String
        let notes: String
        let state: CompletionState
        let bucket: Bucket
        let assignedDate: Date?
        let assignedHasTime: Bool
        let weekAnchor: Date?
        let duration: TimeInterval?
        let dueDate: Date?
        let dueHasTime: Bool
        let isProject: Bool
        let colorHex: String?
        let sortIndex: Int
        let resolvedAt: Date?
        let spaceID: UUID?
        let parentID: UUID?
        /// The recurrence schedule, so undoing a change to one puts the whole
        /// rule back rather than leaving a half-edited series.
        ///
        /// `recurrenceRule` is a projection over several columns, so restoring
        /// it restores all of them at once — but `recurrenceNextDate` is not
        /// part of the rule and has to be carried separately, or an undone
        /// pause would resume pointing at the wrong date.
        let recurrenceRule: RecurrenceRule?
        let recurrenceNextDate: Date?
        let recurrenceTemplateID: UUID?
        /// Where the to-do came from and when. Only `reinsert` uses these: no
        /// action changes them, but a deleted row takes them with it, and a
        /// row that forgot its reminder would be imported a second time.
        let createdAt: Date
        let importedFromReminders: Bool
        let sourceReminderID: String?
        /// Reminders deleted along with the to-do. Also only for `reinsert`.
        let reminders: [ReminderSnapshot]

        @MainActor
        init(_ todo: Todo) {
            uuid = todo.uuid
            title = todo.title
            notes = todo.notes
            state = todo.state
            bucket = todo.bucket
            assignedDate = todo.assignedDate
            assignedHasTime = todo.assignedHasTime
            weekAnchor = todo.weekAnchor
            duration = todo.duration
            dueDate = todo.dueDate
            dueHasTime = todo.dueHasTime
            isProject = todo.isProject
            colorHex = todo.colorHex
            sortIndex = todo.sortIndex
            resolvedAt = todo.resolvedAt
            spaceID = todo.space?.uuid
            parentID = todo.parent?.uuid
            recurrenceRule = todo.recurrenceRule
            recurrenceNextDate = todo.recurrenceNextDate
            recurrenceTemplateID = todo.recurrenceTemplate?.uuid
            createdAt = todo.createdAt
            importedFromReminders = todo.importedFromReminders
            sourceReminderID = todo.sourceReminderID
            reminders = todo.reminderList.map(ReminderSnapshot.init)
        }

        /// Write these fields back onto a live to-do.
        ///
        /// Deliberately assigns the stored properties directly rather than
        /// going through `update`/`move`: those apply the filing rules, which
        /// is exactly what must not happen here. Undo restores a recorded
        /// state; re-deriving the bucket from the restored dates would be the
        /// app making a fresh decision instead of putting things back.
        @MainActor
        func apply(to todo: Todo, in context: ModelContext) {
            todo.title = title
            todo.notes = notes
            todo.state = state
            todo.bucket = bucket
            todo.assignedDate = assignedDate
            todo.assignedHasTime = assignedHasTime
            // Restored raw, like every other column here: the anchor is what
            // was recorded, and re-reading it as "this week"/"next week" on the
            // way back would have undo make a fresh decision. Without this,
            // undoing a week schedule left the week in place and only the
            // cleared date came back — the row ended up in two lists.
            todo.weekAnchor = weekAnchor
            todo.duration = duration
            todo.dueDate = dueDate
            todo.dueHasTime = dueHasTime
            todo.isProject = isProject
            todo.colorHex = colorHex
            todo.sortIndex = sortIndex
            todo.resolvedAt = resolvedAt
            todo.space = spaceID.flatMap { TodoQueries.space(uuid: $0, in: context) }
            todo.parent = parentID.flatMap { TodoQueries.todo(uuid: $0, in: context) }
            todo.recurrenceRule = recurrenceRule
            todo.recurrenceNextDate = recurrenceNextDate
            todo.recurrenceTemplate = recurrenceTemplateID
                .flatMap { TodoQueries.todo(uuid: $0, in: context) }
            todo.touch()
        }

        /// Recreate a to-do that was deleted.
        ///
        /// The `uuid` is carried over, so anything else undo restores can still
        /// find this row by identifier — a subtask's parent link, for instance.
        @MainActor
        @discardableResult
        func reinsert(into context: ModelContext) -> Todo {
            let todo = Todo()
            todo.uuid = uuid
            todo.createdAt = createdAt
            todo.importedFromReminders = importedFromReminders
            todo.sourceReminderID = sourceReminderID
            context.insert(todo)
            apply(to: todo, in: context)
            for reminder in reminders { reminder.reinsert(on: todo, in: context) }
            return todo
        }
    }

    /// A reminder as it was before its to-do was deleted.
    struct ReminderSnapshot {
        let uuid: UUID
        let kind: ReminderKind
        let fireDate: Date?
        let latitude: Double?
        let longitude: Double?
        let radius: Double
        let placeName: String?
        let trigger: LocationTrigger
        let isActive: Bool
        let createdAt: Date

        @MainActor
        init(_ reminder: Reminder) {
            uuid = reminder.uuid
            kind = reminder.kind
            fireDate = reminder.fireDate
            latitude = reminder.latitude
            longitude = reminder.longitude
            radius = reminder.radius
            placeName = reminder.placeName
            trigger = reminder.trigger
            isActive = reminder.isActive
            createdAt = reminder.createdAt
        }

        @MainActor
        func reinsert(on todo: Todo, in context: ModelContext) {
            let reminder = Reminder(
                kind: kind,
                fireDate: fireDate,
                latitude: latitude,
                longitude: longitude,
                radius: radius,
                placeName: placeName,
                trigger: trigger,
                todo: todo
            )
            // The identifier its notification is scheduled under.
            reminder.uuid = uuid
            reminder.isActive = isActive
            reminder.createdAt = createdAt
            context.insert(reminder)
        }
    }

    /// Put back to-dos that were deleted together.
    ///
    /// Parents first, so a subtask's `parentID` finds its parent already back
    /// in the store rather than restoring an orphan, then a second pass to
    /// re-link any child restored before its own parent.
    func restore(_ snapshots: [TodoSnapshot]) {
        for snapshot in snapshots where snapshot.parentID == nil {
            snapshot.reinsert(into: context)
        }
        for snapshot in snapshots where snapshot.parentID != nil {
            snapshot.reinsert(into: context)
        }
        for snapshot in snapshots {
            guard let live = TodoQueries.todo(uuid: snapshot.uuid, in: context) else { continue }
            snapshot.apply(to: live, in: context)
        }
        save()
    }

    // MARK: Recording

    /// Run `mutate` and record how to put `todo` back.
    ///
    /// The common shape: snapshot, change, record. The redo closure re-applies
    /// the *after* snapshot rather than re-running `mutate`, so redo cannot
    /// take a second reading of "now" and land somewhere different from where
    /// the original action did.
    func recordingUndo(
        _ name: String,
        on todo: Todo,
        mutate: () -> Void
    ) {
        let before = TodoSnapshot(todo)
        // The verbs `mutate` calls record on their own when used directly; here
        // they are steps inside one action, so only this recording counts.
        UndoStack.shared.performingSilently(mutate)
        let after = TodoSnapshot(todo)

        UndoStack.shared.record(
            UndoableAction(
                name: name,
                revert: { context in
                    guard let live = TodoQueries.todo(uuid: before.uuid, in: context) else { return }
                    before.apply(to: live, in: context)
                    TodoStore(context: context).save()
                },
                reapply: { context in
                    guard let live = TodoQueries.todo(uuid: after.uuid, in: context) else { return }
                    after.apply(to: live, in: context)
                    TodoStore(context: context).save()
                }
            )
        )
    }

    /// Record an action that changed several to-dos at once — a cascade, or a
    /// delete that took subtasks with it.
    func recordingUndo(
        _ name: String,
        on todos: [Todo],
        mutate: () -> Void
    ) {
        let before = todos.map(TodoSnapshot.init)
        UndoStack.shared.performingSilently(mutate)
        // Re-read after the change: a cascade may have resolved rows that were
        // not in the original list.
        let after = before.compactMap { snapshot in
            TodoQueries.todo(uuid: snapshot.uuid, in: context).map(TodoSnapshot.init)
        }

        UndoStack.shared.record(
            UndoableAction(
                name: name,
                revert: { context in
                    let store = TodoStore(context: context)
                    for snapshot in before {
                        if let live = TodoQueries.todo(uuid: snapshot.uuid, in: context) {
                            snapshot.apply(to: live, in: context)
                        } else {
                            snapshot.reinsert(into: context)
                        }
                    }
                    store.save()
                },
                reapply: { context in
                    let store = TodoStore(context: context)
                    for snapshot in after {
                        if let live = TodoQueries.todo(uuid: snapshot.uuid, in: context) {
                            snapshot.apply(to: live, in: context)
                        }
                    }
                    store.save()
                }
            )
        )
    }
}

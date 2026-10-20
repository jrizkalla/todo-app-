import AppIntents
import CoreSpotlight
import CoreTransferable
import Foundation
import SwiftData

/// A to-do — or a project, which is the same row — as Siri, Shortcuts, and
/// Spotlight see it.
///
/// A snapshot rather than a handle: entities cross into other processes and
/// outlive the `ModelContext` they came from, so every field is copied out
/// when the entity is made, and intents that change something look the row up
/// again by `id` (see `IntentStore.todo`). `Todo.uuid` is the identity because
/// it is the one id that is stable across processes and devices.
///
/// Every field the app shows is a `@Property`, which is what makes it
/// something Siri can answer questions about and Shortcuts can filter on — "the
/// whole to-do", not just its title.
struct TodoEntity: IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "To-Do",
        numericFormat: "\(placeholder: .int) to-dos",
        synonyms: ["Task", "Todo", "Item"]
    )

    static let defaultQuery = TodoEntityQuery()

    var id: UUID

    @Property(title: "Title")
    var title: String

    @Property(title: "Notes")
    var notes: String

    @Property(title: "Status")
    var status: TodoStatus

    @Property(title: "Is Project")
    var isProject: Bool

    /// Where it is filed: "Inbox", "Anytime", or the space's name.
    @Property(title: "List")
    var list: String

    @Property(title: "Space")
    var spaceName: String?

    /// The project or to-do this sits under, when it is a subtask.
    @Property(title: "Parent")
    var parentTitle: String?

    @Property(title: "Scheduled Date")
    var scheduledDate: Date?

    @Property(title: "Scheduled at a Time")
    var scheduledHasTime: Bool

    @Property(title: "Planned Week")
    var plannedWeek: TodoWeek?

    @Property(title: "Due Date")
    var dueDate: Date?

    @Property(title: "Due at a Time")
    var dueHasTime: Bool

    @Property(title: "Duration")
    var duration: Measurement<UnitDuration>?

    @Property(title: "Is Overdue")
    var isOverdue: Bool

    /// The recurrence sentence — "every Monday at 9 AM" — when it repeats.
    @Property(title: "Repeats")
    var repeats: String?

    @Property(title: "Subtasks")
    var subtasks: [String]

    @Property(title: "Open Subtasks")
    var openSubtaskCount: Int

    @Property(title: "Created")
    var createdAt: Date

    @Property(title: "Modified")
    var modifiedAt: Date

    /// When it was completed or cancelled.
    @Property(title: "Resolved")
    var resolvedAt: Date?

    init(_ todo: Todo, now: Date = Date()) {
        id = todo.uuid
        title = todo.title
        notes = todo.notes
        status = TodoStatus(todo.state)
        isProject = todo.isProject
        list = todo.space?.name ?? todo.bucket.label
        spaceName = todo.space?.name
        parentTitle = todo.parent?.title
        scheduledDate = todo.assignedDate
        scheduledHasTime = todo.assignedHasTime
        plannedWeek = todo.weekSchedule(now: now).map(TodoWeek.init)
        dueDate = todo.dueDate
        dueHasTime = todo.dueHasTime
        duration = todo.duration.map { Measurement(value: $0 / 60, unit: .minutes) }
        isOverdue = todo.isOverdue(now: now)
        repeats = todo.effectiveRecurrenceRule?.summary
        let ordered = todo.orderedSubtasks
        subtasks = ordered.map(\.title)
        openSubtaskCount = ordered.filter { !$0.state.isResolved }.count
        createdAt = todo.createdAt
        modifiedAt = todo.modifiedAt
        resolvedAt = todo.resolvedAt
    }

    /// The title as it should be read out. A row the user never named still
    /// needs something to call it.
    var spokenTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled" : trimmed
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(spokenTitle)",
            subtitle: "\(subtitle)",
            image: .init(systemName: isProject ? "list.bullet" : status.state.symbolName)
        )
    }

    /// "Work · Due tomorrow · Repeats every Monday"
    private var subtitle: String {
        var parts = [parentTitle ?? list]
        if let scheduledDate {
            parts.append(IntentDates.spoken(scheduledDate, hasTime: scheduledHasTime).capitalizedFirst)
        } else if let plannedWeek {
            parts.append(plannedWeek.schedule.label)
        }
        if let dueDate {
            parts.append("Due \(IntentDates.spoken(dueDate, hasTime: dueHasTime))")
        }
        if status.state.isResolved {
            parts.append(status.state.label)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Spotlight

    /// What Spotlight — and Siri's semantic index, which reads the same
    /// entries — knows about the to-do.
    ///
    /// Built on `defaultAttributeSet` so the entry stays associated with this
    /// entity, which is what lets a tap on the result run `OpenTodoIntent`.
    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.title = spokenTitle
        attributes.displayName = spokenTitle
        attributes.contentDescription = subtitle
        attributes.textContent = plainText
        attributes.keywords = keywords
        attributes.startDate = scheduledDate
        attributes.dueDate = dueDate
        attributes.completionDate = status == .completed ? resolvedAt : nil
        if scheduledDate != nil {
            attributes.allDay = NSNumber(value: !scheduledHasTime)
        }
        attributes.contentCreationDate = createdAt
        attributes.contentModificationDate = modifiedAt
        return attributes
    }

    private var keywords: [String] {
        var words = [isProject ? "project" : "to-do", status.state.label, list]
        if let parentTitle { words.append(parentTitle) }
        if let plannedWeek { words.append(plannedWeek.schedule.label) }
        if isOverdue { words.append("overdue") }
        if repeats != nil { words.append("repeating") }
        return words
    }

    // MARK: Text

    /// The whole to-do as readable text, for "Use Model", Siri, and anything
    /// else that wants the content rather than the fields.
    var plainText: String {
        var lines = ["\(isProject ? "Project" : "To-do"): \(spokenTitle)"]
        lines.append("Status: \(status.state.label)")
        lines.append("List: \(list)")
        if let parentTitle { lines.append("Parent: \(parentTitle)") }
        if let scheduledDate {
            lines.append("Scheduled: \(IntentDates.spoken(scheduledDate, hasTime: scheduledHasTime))")
        }
        if let plannedWeek { lines.append("Planned for: \(plannedWeek.schedule.label)") }
        if let dueDate { lines.append("Due: \(IntentDates.spoken(dueDate, hasTime: dueHasTime))") }
        if isOverdue { lines.append("Overdue") }
        if let duration {
            lines.append("Duration: \(ParsedSuggestion.describe(duration: duration.converted(to: .seconds).value))")
        }
        if let repeats { lines.append("Repeats: \(repeats)") }
        if !subtasks.isEmpty {
            lines.append("Subtasks (\(openSubtaskCount) open):")
            lines.append(contentsOf: subtasks.map { "- \($0)" })
        }
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNotes.isEmpty {
            lines.append("Notes:")
            lines.append(trimmedNotes)
        }
        return lines.joined(separator: "\n")
    }
}

extension TodoEntity: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.plainText)
    }
}

/// How Siri and Shortcuts find to-dos: by id, by what was said, or all of them.
///
/// `EnumerableEntityQuery` is what gives Shortcuts its "Find To-Dos" action,
/// with a filter for every `@Property` above — so any question about the data
/// can be asked without an intent written for it.
struct TodoEntityQuery: EntityStringQuery, EnumerableEntityQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [TodoEntity] {
        let ids = identifiers
        let descriptor = FetchDescriptor<Todo>(predicate: #Predicate { ids.contains($0.uuid) })
        let byID = Dictionary(
            TodoQueries.fetch(descriptor, in: IntentStore.context).map { ($0.uuid, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        // In the order asked for, which is the order Siri will read them in.
        return identifiers.compactMap { byID[$0] }.map { TodoEntity($0) }
    }

    /// Open work first, then history — "mark the dentist one done" almost
    /// always means the dentist appointment that is still open.
    @MainActor
    func entities(matching string: String) async throws -> [TodoEntity] {
        let context = IntentStore.context
        let open = TodoSearch.matches(query: string, scope: .unresolved, context: context)
        let resolved = TodoSearch.matches(query: string, scope: .resolved, context: context)
        return (open + resolved).map { TodoEntity($0) }
    }

    /// What Siri offers when it asks "which one?": open work, most recently
    /// touched first. Series templates are left out — the occurrence is the
    /// thing to act on.
    @MainActor
    func suggestedEntities() async throws -> [TodoEntity] {
        let resolvedRaws = [CompletionState.completed.rawValue, CompletionState.cancelled.rawValue]
        var descriptor = FetchDescriptor<Todo>(
            predicate: #Predicate {
                !resolvedRaws.contains($0.stateRaw) && $0.recurrenceModeRaw == nil
            }
        )
        descriptor.sortBy = [SortDescriptor(\Todo.modifiedAt, order: .reverse)]
        descriptor.fetchLimit = 50
        return TodoQueries.fetch(descriptor, in: IntentStore.context).map { TodoEntity($0) }
    }

    @MainActor
    func allEntities() async throws -> [TodoEntity] {
        var descriptor = FetchDescriptor<Todo>()
        descriptor.sortBy = [SortDescriptor(\Todo.modifiedAt, order: .reverse)]
        let now = Date()
        return TodoQueries.fetch(descriptor, in: IntentStore.context).map { TodoEntity($0, now: now) }
    }
}

private extension String {
    /// "tomorrow" → "Tomorrow", leaving the rest alone.
    var capitalizedFirst: String {
        prefix(1).uppercased() + dropFirst()
    }
}

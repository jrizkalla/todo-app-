import AppIntents
import Foundation
import SwiftData

/// A project, as a *place to put things* — "add this to the Kitchen project".
///
/// Projects are to-dos (`Todo.isProject`), and as to-dos they are already
/// `TodoEntity`s: that is how Siri reads, completes, or reschedules one. This
/// second type exists for parameters that need a container, so Siri's "which
/// project?" offers projects and nothing else. It is not indexed in Spotlight —
/// the `TodoEntity` for the same row already is, and one row should not appear
/// twice.
struct ProjectEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Project",
        numericFormat: "\(placeholder: .int) projects"
    )

    static let defaultQuery = ProjectEntityQuery()

    var id: UUID

    @Property(title: "Title")
    var title: String

    @Property(title: "Notes")
    var notes: String

    @Property(title: "Status")
    var status: TodoStatus

    @Property(title: "Space")
    var spaceName: String?

    @Property(title: "Due Date")
    var dueDate: Date?

    /// Titles of the to-dos directly inside it.
    @Property(title: "To-Dos")
    var items: [String]

    @Property(title: "Open To-Dos")
    var openItemCount: Int

    init(_ project: Todo) {
        id = project.uuid
        title = project.title
        notes = project.notes
        status = TodoStatus(project.state)
        spaceName = project.space?.name
        dueDate = project.dueDate
        let children = project.orderedSubtasks
        items = children.map(\.title)
        openItemCount = children.filter { !$0.state.isResolved }.count
    }

    var spokenTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled Project" : trimmed
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(spokenTitle)",
            subtitle: "\(spaceName ?? "No Space") · \(openItemCount) open",
            image: .init(systemName: "list.bullet")
        )
    }
}

struct ProjectEntityQuery: EntityStringQuery, EnumerableEntityQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [ProjectEntity] {
        let ids = identifiers
        let descriptor = FetchDescriptor<Todo>(
            predicate: #Predicate { $0.isProject && ids.contains($0.uuid) }
        )
        return TodoQueries.fetch(descriptor, in: IntentStore.context).map(ProjectEntity.init)
    }

    @MainActor
    func entities(matching string: String) async throws -> [ProjectEntity] {
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return try await suggestedEntities() }
        return TodoQueries.projects(in: IntentStore.context)
            .filter { $0.title.localizedStandardContains(needle) }
            .map(ProjectEntity.init)
    }

    /// Projects still in play — a finished project is not somewhere new work
    /// goes.
    @MainActor
    func suggestedEntities() async throws -> [ProjectEntity] {
        TodoQueries.projects(in: IntentStore.context)
            .filter { !$0.state.isResolved }
            .map(ProjectEntity.init)
    }

    @MainActor
    func allEntities() async throws -> [ProjectEntity] {
        TodoQueries.projects(in: IntentStore.context).map(ProjectEntity.init)
    }
}

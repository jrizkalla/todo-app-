import AppIntents
import CoreSpotlight
import Foundation
import SwiftData

/// A space, as Siri, Shortcuts, Spotlight, and the Focus Filter UI see it.
///
/// Focus filters are configured in Settings, outside the app, so the spaces the
/// user picks there have to be addressable without a live `ModelContext`. The
/// entity carries the space's `uuid` as its identifier and a snapshot of the
/// rest; intents resolve it back to the real `Space` when they run — see
/// `IntentStore.space`.
struct SpaceEntity: IndexedEntity, Identifiable, Hashable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Space",
        numericFormat: "\(placeholder: .int) spaces",
        synonyms: ["Area"]
    )

    static let defaultQuery = SpaceEntityQuery()

    var id: UUID

    @Property(title: "Name")
    var name: String

    /// Titles of the projects filed in the space.
    @Property(title: "Projects")
    var projects: [String]

    @Property(title: "Open To-Dos")
    var openCount: Int

    /// Whether the active Focus is hiding the space in the app right now.
    @Property(title: "Hidden by Focus")
    var isHiddenByFocus: Bool

    /// Display-only, so not a `@Property`: a symbol name is not something
    /// anyone asks Siri about.
    var symbolName: String

    init(
        id: UUID,
        name: String,
        symbolName: String,
        projects: [String] = [],
        openCount: Int = 0,
        isHiddenByFocus: Bool = false
    ) {
        self.id = id
        self.symbolName = symbolName
        self.name = name
        self.projects = projects
        self.openCount = openCount
        self.isHiddenByFocus = isHiddenByFocus
    }

    @MainActor
    init(_ space: Space, in context: ModelContext) {
        self.init(
            id: space.uuid,
            name: space.name.isEmpty ? "Untitled Space" : space.name,
            symbolName: space.symbolName,
            projects: TodoQueries.projects(inSpace: space.uuid, in: context).map(\.title),
            openCount: TodoQueries.openCount(inSpace: space.uuid, in: context),
            isHiddenByFocus: space.isHiddenByFocus
        )
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            image: .init(systemName: symbolName)
        )
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.title = name
        attributes.displayName = name
        attributes.contentDescription = "\(openCount) open · \(projects.count) projects"
        attributes.keywords = ["space"] + projects
        return attributes
    }

    // `Hashable` by identity: two snapshots of one space are the same space,
    // which is what the Focus filter's selection compares.
    static func == (lhs: SpaceEntity, rhs: SpaceEntity) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Supplies spaces to Siri, Shortcuts, and the Focus Filter picker in Settings.
///
/// Every space, Focus-hidden ones included: hiding a space is about what the
/// user is looking at in the app, and the Focus Filter picker in particular has
/// to offer the spaces the current Focus hid, or a space could never be shown
/// again.
struct SpaceEntityQuery: EntityStringQuery, EnumerableEntityQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [SpaceEntity] {
        try allSpaces().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [SpaceEntity] {
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return try allSpaces() }
        return try allSpaces().filter { $0.name.localizedStandardContains(needle) }
    }

    @MainActor
    func suggestedEntities() async throws -> [SpaceEntity] {
        try allSpaces()
    }

    @MainActor
    func allEntities() async throws -> [SpaceEntity] {
        try allSpaces()
    }

    /// Every space, in sidebar order.
    @MainActor
    private func allSpaces() throws -> [SpaceEntity] {
        let context = IntentStore.context
        return try context.fetch(TodoQueries.allSpacesDescriptor())
            .map { SpaceEntity($0, in: context) }
    }
}

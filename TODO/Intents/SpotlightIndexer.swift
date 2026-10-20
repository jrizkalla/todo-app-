import AppIntents
import CoreData
import CoreSpotlight
import Foundation
import OSLog
import SwiftData

/// Keeps Spotlight — and through it Siri's semantic index, which reads the
/// same entries — in step with the store.
///
/// Two paths, because neither is enough alone:
///
/// * **Incremental**, on every save from any `ModelContext` in the app. Driven
///   by SwiftData's save notifications rather than by `TodoStore.save()`,
///   because a dozen places save without going through the store, and an
///   index that silently missed their edits would be worse than none.
/// * **Full**, shortly after launch, once a day after that, and after an
///   iCloud import. This is what catches what the incremental path cannot see:
///   writes from the widget's process, rows a cascade delete removed, and the
///   fields that change with the calendar rather than with an edit — whether
///   a to-do is overdue, whether its week is this week or next.
///
/// Every index operation runs on one serial chain, so a full rebuild and an
/// incremental update can never interleave and leave a stale entry behind.
@MainActor
final class SpotlightIndexer {
    static let shared = SpotlightIndexer()

    private let index = CSSearchableIndex.default()
    private var observers: [NSObjectProtocol] = []

    /// The tail of the serial chain of index operations.
    private var chain: Task<Void, Never>?

    /// Edits collected since the last flush. Saves come in bursts — typing a
    /// title saves as it goes — so they are gathered and written together.
    private var changed = Changes()
    private var flushScheduled = false

    /// What the index last saw each row called, so a rename can re-index the
    /// rows that show that name: a space's to-dos, a parent's subtasks.
    private var indexedTitles: [UUID: String] = [:]
    private var indexedSpaceNames: [UUID: String] = [:]

    private var lastFullIndex: Date?
    private var fullIndexScheduled = false

    private struct Changes {
        var todos: Set<UUID> = []
        var spaces: Set<UUID> = []
        /// Rows whose children carry their name and must be re-indexed with it.
        var renamedTodos: Set<UUID> = []
        var renamedSpaces: Set<UUID> = []
        var deletedTodos: Set<UUID> = []
        var deletedSpaces: Set<UUID> = []

        var isEmpty: Bool {
            todos.isEmpty && spaces.isEmpty && deletedTodos.isEmpty && deletedSpaces.isEmpty
        }
    }

    /// Begin indexing. Safe to call more than once.
    func start() {
        guard observers.isEmpty,
              !ModelContainer.isRunningTests,
              CSSearchableIndex.isIndexingAvailable()
        else { return }

        // `queue: nil` so this runs synchronously inside the save, while the
        // context still knows what it is about to write — once the save
        // finishes, a deleted row's id is gone with it.
        observers.append(NotificationCenter.default.addObserver(
            forName: ModelContext.willSave, object: nil, queue: nil
        ) { [weak self] notification in
            // Only the main actor's contexts. A background context saving is
            // not one this type can read safely; the next full pass covers it.
            guard Thread.isMainThread, let context = notification.object as? ModelContext else { return }
            MainActor.assumeIsolated { self?.collect(from: context) }
        })

        observers.append(NotificationCenter.default.addObserver(
            forName: ModelContext.didSave, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleFlush() }
        })

        // An import from another device does not say what it changed, so
        // treat it as "anything may have" — the same call the widget reloader
        // makes.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSPersistentCloudKitContainer.eventChangedNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                    as? NSPersistentCloudKitContainer.Event,
                  event.type == .import, event.endDate != nil, event.succeeded
            else { return }
            MainActor.assumeIsolated { self?.scheduleFullIndex(after: .seconds(5)) }
        })

        // Not at launch itself: building every entity is main-actor work, and
        // the first frames belong to the user.
        scheduleFullIndex(after: .seconds(3))
    }

    /// Rebuild if the index has not been rebuilt today.
    ///
    /// Called on returning to the foreground, which is when a day can have
    /// turned over — and "overdue" and "this week" with it.
    func refreshIfStale(now: Date = Date(), calendar: Calendar = .current) {
        guard !observers.isEmpty else { return }
        if let lastFullIndex, calendar.isDate(lastFullIndex, inSameDayAs: now) { return }
        scheduleFullIndex(after: .seconds(1))
    }

    // MARK: Incremental

    /// Note what a save is about to write.
    private func collect(from context: ModelContext) {
        for model in context.insertedModelsArray + context.changedModelsArray {
            if let todo = model as? Todo {
                changed.todos.insert(todo.uuid)
                // The parent lists this row among its subtasks, and the space
                // counts it — both are stale now too.
                if let parent = todo.parent { changed.todos.insert(parent.uuid) }
                if let space = todo.space { changed.spaces.insert(space.uuid) }
                if let indexed = indexedTitles[todo.uuid], indexed != todo.title {
                    changed.renamedTodos.insert(todo.uuid)
                }
            } else if let space = model as? Space {
                changed.spaces.insert(space.uuid)
                if let indexed = indexedSpaceNames[space.uuid], indexed != space.name {
                    changed.renamedSpaces.insert(space.uuid)
                }
            }
        }

        for model in context.deletedModelsArray {
            if let todo = model as? Todo {
                // The cascade takes the subtasks too, but only this row is in
                // the deleted list — so name them while they can still be read.
                changed.deletedTodos.insert(todo.uuid)
                changed.deletedTodos.formUnion(todo.descendants.map(\.uuid))
                if let parent = todo.parent { changed.todos.insert(parent.uuid) }
                if let space = todo.space { changed.spaces.insert(space.uuid) }
            } else if let space = model as? Space {
                changed.deletedSpaces.insert(space.uuid)
                for todo in space.todoList {
                    changed.deletedTodos.insert(todo.uuid)
                    changed.deletedTodos.formUnion(todo.descendants.map(\.uuid))
                }
            }
        }
    }

    private func scheduleFlush() {
        guard !flushScheduled, !changed.isEmpty else { return }
        flushScheduled = true

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            flushScheduled = false
            flush()
        }
    }

    /// Write the collected edits.
    private func flush() {
        let changes = changed
        changed = Changes()
        guard !changes.isEmpty else { return }

        let context = IntentStore.context

        var todoIDs = changes.todos
        for id in changes.renamedTodos {
            let children = FetchDescriptor<Todo>(predicate: #Predicate { $0.parent?.uuid == id })
            todoIDs.formUnion(TodoQueries.fetch(children, in: context).map(\.uuid))
        }
        for id in changes.renamedSpaces {
            let contents = FetchDescriptor<Todo>(predicate: #Predicate { $0.space?.uuid == id })
            todoIDs.formUnion(TodoQueries.fetch(contents, in: context).map(\.uuid))
        }
        todoIDs.subtract(changes.deletedTodos)
        let spaceIDs = changes.spaces.subtracting(changes.deletedSpaces)

        // Snapshots are taken now, on the main actor, before anything awaits:
        // entities are plain values, and the index write that follows does not
        // touch the store.
        let todos = Self.todos(withIDs: todoIDs, in: context).map { TodoEntity($0) }
        let spaces = Self.spaces(withIDs: spaceIDs, in: context).map { SpaceEntity($0, in: context) }
        remember(todos: todos, spaces: spaces)
        for id in changes.deletedTodos { indexedTitles[id] = nil }
        for id in changes.deletedSpaces { indexedSpaceNames[id] = nil }

        let deletedTodos = Array(changes.deletedTodos)
        let deletedSpaces = Array(changes.deletedSpaces)
        let index = index

        enqueue("update") {
            if !deletedTodos.isEmpty {
                try await index.deleteAppEntities(identifiedBy: deletedTodos, ofType: TodoEntity.self)
            }
            if !deletedSpaces.isEmpty {
                try await index.deleteAppEntities(identifiedBy: deletedSpaces, ofType: SpaceEntity.self)
            }
            if !todos.isEmpty { try await index.indexAppEntities(todos) }
            if !spaces.isEmpty { try await index.indexAppEntities(spaces) }
            AppLog.intents.debug("""
                Spotlight update: \(todos.count) to-dos, \(spaces.count) spaces, \
                \(deletedTodos.count + deletedSpaces.count) removed
                """)
        }
    }

    // MARK: Full

    private func scheduleFullIndex(after delay: Duration) {
        guard !fullIndexScheduled else { return }
        fullIndexScheduled = true

        Task { @MainActor in
            try? await Task.sleep(for: delay)
            fullIndexScheduled = false
            indexEverything()
        }
    }

    /// Replace the whole index with the store as it is now.
    ///
    /// Delete-then-add rather than a diff: the index cannot be asked what it
    /// holds, so the only way to be sure nothing stale survives — a row deleted
    /// by the widget, or on another device — is to start from empty.
    func indexEverything() {
        let context = IntentStore.context
        let now = Date()

        let todos = TodoQueries.fetch(FetchDescriptor<Todo>(), in: context).map { TodoEntity($0, now: now) }
        let spaces = ((try? context.fetch(FetchDescriptor<Space>())) ?? []).map { SpaceEntity($0, in: context) }

        indexedTitles = [:]
        indexedSpaceNames = [:]
        remember(todos: todos, spaces: spaces)
        lastFullIndex = now

        let index = index
        enqueue("rebuild") {
            try await index.deleteAppEntities(ofType: TodoEntity.self)
            try await index.deleteAppEntities(ofType: SpaceEntity.self)
            // In batches, so a large history is not one enormous request.
            for start in stride(from: 0, to: todos.count, by: 500) {
                try await index.indexAppEntities(Array(todos[start..<min(start + 500, todos.count)]))
            }
            try await index.indexAppEntities(spaces)
            AppLog.intents.info("Spotlight rebuild: \(todos.count) to-dos, \(spaces.count) spaces")
        }

        // The App Shortcut phrases that name a to-do ("Complete *X* in TODO")
        // are built from the suggested entities, which have just changed.
        TodoAppShortcuts.updateAppShortcutParameters()
    }

    // MARK: Helpers

    private func remember(todos: [TodoEntity], spaces: [SpaceEntity]) {
        for todo in todos { indexedTitles[todo.id] = todo.title }
        for space in spaces { indexedSpaceNames[space.id] = space.name }
    }

    /// Run `operation` after every operation queued before it.
    private func enqueue(_ label: String, _ operation: @escaping @Sendable () async throws -> Void) {
        let previous = chain
        chain = Task {
            await previous?.value
            do {
                try await operation()
            } catch {
                AppLog.intents.error("Spotlight \(label, privacy: .public) failed: \(error, privacy: .public)")
            }
        }
    }

    private static func todos(withIDs ids: Set<UUID>, in context: ModelContext) -> [Todo] {
        guard !ids.isEmpty else { return [] }
        let ids = Array(ids)
        return TodoQueries.fetch(FetchDescriptor<Todo>(predicate: #Predicate { ids.contains($0.uuid) }), in: context)
    }

    private static func spaces(withIDs ids: Set<UUID>, in context: ModelContext) -> [Space] {
        guard !ids.isEmpty else { return [] }
        let ids = Array(ids)
        return (try? context.fetch(FetchDescriptor<Space>(predicate: #Predicate { ids.contains($0.uuid) }))) ?? []
    }
}

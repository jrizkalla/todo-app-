import Foundation
import OSLog
import SwiftData

/// Reads and writes each list's `ListViewOptions`.
///
/// The one place that knows a list may have more than one row — see the note
/// on `ListViewOptions` — so callers ask for "this list's options" and never
/// see the duplicates.
@MainActor
struct ListViewOptionsStore {
    let context: ModelContext

    /// Every row filed under `key`, newest first, so `.first` is the winner.
    static func descriptor(forKey key: String) -> FetchDescriptor<ListViewOptions> {
        FetchDescriptor<ListViewOptions>(
            predicate: #Predicate { $0.listKey == key },
            sortBy: [SortDescriptor(\.modifiedAt, order: .reverse)]
        )
    }

    /// The options in force for `destination`, or `nil` when the user has
    /// never changed them and the defaults apply.
    func options(for destination: ListDestination) -> ListViewOptions? {
        options(forKey: destination.optionsKey)
    }

    func options(forKey key: String) -> ListViewOptions? {
        var descriptor = Self.descriptor(forKey: key)
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    func setSort(_ sort: ListSort, for destination: ListDestination) {
        update(forKey: destination.optionsKey) { $0.sort = sort }
    }

    func setGrouping(_ grouping: ListGrouping, for destination: ListDestination) {
        update(forKey: destination.optionsKey) { $0.grouping = grouping }
    }

    /// Apply `change` to the list's row, creating it if there is none.
    ///
    /// Any duplicates sync left behind are deleted here rather than on read:
    /// a read happens on every redraw, and deleting during one would mutate
    /// the store underneath the `@Query` that triggered it.
    func update(forKey key: String, _ change: (ListViewOptions) -> Void) {
        let rows = (try? context.fetch(Self.descriptor(forKey: key))) ?? []

        let options: ListViewOptions
        if let newest = rows.first {
            options = newest
            for duplicate in rows.dropFirst() {
                context.delete(duplicate)
            }
        } else {
            options = ListViewOptions(listKey: key)
            context.insert(options)
        }

        change(options)
        options.modifiedAt = Date()

        do {
            try context.save()
        } catch {
            AppLog.data.error("Saving list options failed: \(error, privacy: .public)")
        }
    }
}

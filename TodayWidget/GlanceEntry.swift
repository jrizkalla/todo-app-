import Foundation
import SwiftData
import SwiftUI
import WidgetKit

/// The day reduced to what a glance-sized widget can show: a count, and one
/// title.
///
/// Shared by the progress widget and the lock screen's inline line rather than
/// each loading its own, because the two are visible at the same moment on the
/// same device. Two loaders would be two chances to disagree about which task
/// is next, and a lock screen that names one task above the clock while the
/// home screen names another is the app contradicting itself.
struct GlanceEntry: TimelineEntry {
    let date: Date

    /// Today's finished work, and everything the day holds.
    let done: Int
    let total: Int

    /// The next thing to do, or `nil` when the Today list holds nothing open.
    /// Can be work carried over from an earlier day, which the counts leave out.
    let next: TodoSnapshot?

    /// Whether the shared store could not be opened — the one failure the user
    /// can act on, by launching the app once.
    let isUnavailable: Bool

    /// One arc per counted task, in its color, for the progress ring.
    var segments: [ProgressSegment] = []

    /// Everything planned for today is resolved. Distinct from an *empty* day: one
    /// has been finished, the other never had anything on it, and a ring that
    /// reads "full" is only earned by the first.
    var isComplete: Bool { total > 0 && done == total }

    /// Nothing is scheduled or due at all.
    var isEmpty: Bool { total == 0 }

    /// Finished share of the day, in `0...1`.
    ///
    /// An empty day reads as zero rather than dividing by one it does not have.
    /// The ring shows nothing in that case — see `ProgressRing` — so the value
    /// only has to be in range, not meaningful.
    var fraction: Double {
        guard total > 0 else { return 0 }
        return Double(done) / Double(total)
    }

    /// How many are still open.
    var remaining: Int { max(total - done, 0) }

    /// What the ring draws: the tasks' own segments, or plain ones made from
    /// the counts when an entry was built without them, so a preview or
    /// placeholder still draws a ring that matches its numbers.
    var ringSegments: [ProgressSegment] {
        guard segments.count != total else { return segments }
        return (0..<total).map { ProgressSegment(colorHex: nil, isDone: $0 < done) }
    }

    static let placeholder = GlanceEntry(
        date: .now,
        done: 3,
        total: 5,
        next: .init(id: UUID(), title: "Standup", time: "9:30 AM", colorHex: nil),
        isUnavailable: false,
        segments: [
            .init(colorHex: "#0A84FF", isDone: true),
            .init(colorHex: "#FF9F0A", isDone: true),
            .init(colorHex: "#0A84FF", isDone: true),
            .init(colorHex: "#32D74B", isDone: false),
            .init(colorHex: "#FF9F0A", isDone: false),
        ]
    )
}

extension GlanceEntry {
    /// Read today's progress and next task out of the shared store.
    ///
    /// Two fetches, because the two facts cover different work. The count is
    /// the day's own plan, from the same `TodoQueries.progressDescriptor` as
    /// the bar in the app. The next task comes from the whole Today list, so
    /// work carried over from earlier days is still offered once nothing of
    /// today's is left to name.
    @MainActor
    static func load(now: Date = Date()) -> GlanceEntry {
        guard let container = try? ModelContainer.widgetContainer() else {
            return GlanceEntry(
                date: now, done: 0, total: 0, next: nil, isUnavailable: true
            )
        }

        let counted = TodoQueries.fetch(
            TodoQueries.progressDescriptor(now: now), in: container.mainContext
        )
        let progress = TodoQueries.widgetProgress(counted)

        let open = TodoQueries.todos(for: .today, in: container.mainContext, now: now)
        let next = TodoQueries.widgetNextUp(open, now: now)

        return GlanceEntry(
            date: now,
            done: progress.done,
            total: progress.total,
            next: next.map { todo in
                TodoSnapshot(
                    id: todo.uuid,
                    title: todo.title.isEmpty ? "Untitled" : todo.title,
                    time: todo.assignedHasTime && todo.assignedDate != nil
                        ? todo.assignedDate!.formatted(date: .omitted, time: .shortened)
                        : nil,
                    colorHex: todo.resolvedColorHex
                )
            },
            isUnavailable: false,
            segments: ProgressSegment.segments(for: counted)
        )
    }

    /// When a glance widget's contents stop being true on their own.
    ///
    /// Two things move without anyone editing anything: the day rolls over at
    /// midnight, and the next task changes when the current one's slot runs
    /// out. Waking at the earlier of those keeps the named task honest without
    /// polling — every *edit* already reloads these timelines explicitly.
    @MainActor
    static func nextRefresh(after now: Date, calendar: Calendar = .current) -> Date {
        let midnight = calendar.startOfDay(for: now.addingTimeInterval(24 * 3600))

        guard let container = try? ModelContainer.widgetContainer() else { return midnight }

        let todos = TodoQueries.todos(for: .today, in: container.mainContext, now: now)

        // The moment each timed item stops being "upcoming" — the one boundary
        // that can promote a different task to the head of the list.
        let boundaries = todos.compactMap { todo -> Date? in
            guard todo.assignedHasTime, let start = todo.assignedDate else { return nil }
            return start.addingTimeInterval(todo.duration ?? TodoQueries.widgetNowWindow)
        }

        let nextBoundary = boundaries.filter { $0 > now }.min()
        return min(nextBoundary ?? midnight, midnight)
    }
}

import AppIntents
import SwiftData
import SwiftUI
import WidgetKit

/// Home screen widget listing today's unfinished work.
///
/// Shows what the Today screen's schedule and "Any Time" cards show between
/// them, in one list: today's work, timed or not, and anything due or overdue.
/// See `TodoQueries.widgetToday`.
///
/// Reads the app's SwiftData store directly out of the shared app group rather
/// than caching a snapshot in `UserDefaults`, so the widget can never show a
/// list the app has already moved on from. Completing an item goes through the
/// same `Todo.setState` the app calls, which is why a tick here survives the
/// next launch instead of being undone by it.
struct TodayWidget: Widget {
    static let kind = "TodayWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: TodayTimelineProvider()) { entry in
            TodayWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                // Anywhere but a row, a checkbox or the +.
                .widgetURL(AppURL.today())
        }
        .configurationDisplayName("Today")
        .description("Everything on today's list, including timed work.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: Timeline

struct TodayEntry: TimelineEntry {
    let date: Date
    let items: [TodoSnapshot]
    /// Items beyond the ones that fit, so the widget can say "+3 more".
    let overflow: Int
    /// Set when the shared store could not be opened, which is the one failure
    /// the user can act on (the app has not been launched yet, or the App Group
    /// capability is missing from the build).
    let isUnavailable: Bool

    static let placeholder = TodayEntry(
        date: .now,
        items: [
            .init(id: UUID(), title: "Standup", time: "9:30 AM", colorHex: nil),
            .init(id: UUID(), title: "Water the plants", time: nil, colorHex: nil),
            .init(id: UUID(), title: "Reply to Sam", time: nil, colorHex: nil),
            .init(id: UUID(), title: "Renew the lease", time: nil, colorHex: nil),
        ],
        overflow: 0,
        isUnavailable: false
    )
}

/// A to-do flattened for display.
///
/// The widget renders this rather than the `@Model` itself so the view never
/// touches a managed object off the main actor, and so the timeline entry stays
/// a plain value.
struct TodoSnapshot: Identifiable, Hashable {
    let id: UUID
    let title: String
    /// Formatted time of day, or `nil` for work not pinned to one. Preformatted
    /// here because the entry has to stay a plain value, and because the
    /// provider is the last place that still holds the `Date`.
    let time: String?
    let colorHex: String?
}

struct TodayTimelineProvider: TimelineProvider {
    /// Most rows the largest family can show.
    private static let maxItems = 8

    func placeholder(in context: Context) -> TodayEntry { .placeholder }

    func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) {
        completion(context.isPreview ? .placeholder : loadEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
        let now = Date()
        let entry = loadEntry(now: now)

        // Refresh at the next midnight, when "today" changes and the list is
        // wrong by definition. Edits in the app reload the widget explicitly,
        // so there is nothing to gain from polling in between.
        let midnight = Calendar.current.startOfDay(for: now.addingTimeInterval(24 * 3600))

        // ...except that the order is now a function of the clock: an item
        // moves from "soon" to "now" to "past" without anything being edited.
        // Waking at the next such boundary keeps the widget's ranking true
        // without polling — midnight remains the backstop when nothing is
        // timed.
        let next = min(nextRankBoundary(after: now) ?? midnight, midnight)

        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    /// The next moment some to-do changes band, if any is still to come today.
    ///
    ///
    /// Only the boundaries actually crossed by today's items count, so a day
    /// with nothing timed schedules no extra wake-ups at all.
    @MainActor
    private func nextRankBoundary(after now: Date) -> Date? {
        guard let container = try? ModelContainer.widgetContainer() else { return nil }
        let today = TodoQueries.widgetToday(in: container.mainContext, now: now)

        return today
            .compactMap { todo -> [Date]? in
                guard todo.assignedHasTime, let start = todo.assignedDate else { return nil }
                // The one boundary left that reorders the list: falling out of
                // the day's run of upcoming work and into "past". Crossing into
                // "soon" or "now" no longer moves a row — see `WidgetRank` —
                // so waking the widget for either would redraw the same list.
                return [start.addingTimeInterval(todo.duration ?? TodoQueries.widgetNowWindow)]
            }
            .flatMap { $0 }
            .filter { $0 > now }
            .min()
    }

    /// Read today's unfinished work from the shared store.
    ///
    /// The rows come from `TodoQueries.widgetToday`. The *order* is the widget's
    /// own: timed work by the clock, then untimed work, with already-passed
    /// slots last. See `TodoQueries.widgetOrdered`.
    @MainActor
    private func loadEntry(now: Date = Date()) -> TodayEntry {
        guard let container = try? ModelContainer.widgetContainer() else {
            return TodayEntry(date: now, items: [], overflow: 0, isUnavailable: true)
        }

        // Filtered by SQLite rather than by pulling the whole store across and
        // narrowing it here — a widget has a hard memory budget, and faulting in
        // every to-do ever written to read the top few is what exceeds it.
        // Ordered before the cut, not after: the widget only shows a few rows,
        // so the ranking has to decide *which* ones survive `prefix`.
        let today = TodoQueries.widgetToday(in: container.mainContext, now: now)

        let snapshots = today.prefix(Self.maxItems).map { todo in
            TodoSnapshot(
                id: todo.uuid,
                title: todo.title.isEmpty ? "Untitled" : todo.title,
                time: Self.timeLabel(for: todo),
                colorHex: todo.resolvedColorHex
            )
        }

        return TodayEntry(
            date: .now,
            items: Array(snapshots),
            overflow: max(today.count - Self.maxItems, 0),
            isUnavailable: false
        )
    }

    /// The time of day an item is pinned to, or `nil` for untimed work.
    ///
    /// Only `assignedHasTime` items get a label: a due date without a time says
    /// nothing about when in the day to act, and stamping midnight on it would
    /// invent a schedule the user never set.
    private static func timeLabel(for todo: Todo) -> String? {
        guard todo.assignedHasTime, let assigned = todo.assignedDate else { return nil }
        return assigned.formatted(date: .omitted, time: .shortened)
    }
}

// MARK: View

struct TodayWidgetView: View {
    let entry: TodayEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    /// How many rows fit in the current family.
    private var visibleCount: Int {
        switch family {
        case .systemSmall: 3
        case .systemMedium: 4
        default: 8
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            if entry.isUnavailable {
                Text("Open Kalends to get started.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if entry.items.isEmpty {
                Spacer(minLength: 0)
                Label("All clear", systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: Theme.RowScale.widget.rowGap) {
                    ForEach(entry.items.prefix(visibleCount)) { item in
                        // The small family drops the times: its rows are about
                        // 123pt wide, so a title of any ordinary length plus a
                        // time truncates the title. Which item it is matters
                        // more there than when it is due.
                        TodayWidgetRow(item: item, showsTime: family != .systemSmall)
                    }
                }

                if remaining > 0 {
                    Text("+\(remaining) more")
                        .font(Theme.RowScale.widget.overflowFont)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Items that did not fit here, plus any the provider already trimmed.
    private var remaining: Int {
        max(entry.items.count - visibleCount, 0) + entry.overflow
    }

    /// Titled to match the app's Today destination, star and all — the widget is
    /// that list on the home screen, so it carries the same name and symbol as
    /// `ListDestination.today` rather than one of its own.
    ///
    /// The + is the app's create button: it opens Brain Dump ready to type.
    private var header: some View {
        HStack(spacing: 8) {
            Label("Today", systemImage: "star")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tint)

            Spacer()

            if !entry.items.isEmpty {
                Text("\(entry.items.count + entry.overflow)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Button(intent: OpenBrainDumpIntent(typing: true)) {
                addSymbol
                    // No taller than the caption beside it, so the header
                    // keeps its height and the list keeps its rows.
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add to-dos")
        }
    }

    /// A white + on a tinted disc. The tinted and clear Home Screen styles
    /// draw a widget in one colour, keeping only each pixel's opacity, so a
    /// white + on a disc would come out a plain disc there: those get the
    /// symbol whose + is cut out of the disc instead.
    @ViewBuilder
    private var addSymbol: some View {
        if renderingMode == .fullColor {
            Image(systemName: "plus")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.tint, in: .circle)
        } else {
            Image(systemName: "plus.circle.fill")
                .resizable()
                .scaledToFit()
                .fontWeight(.bold)
                .widgetAccentable()
        }
    }
}

/// One row: a tappable checkbox and the title, which opens the app on the
/// to-do.
///
/// The checkbox is a `Button` wrapping an `AppIntent`, which is what lets it
/// complete the to-do in place instead of launching the app. It draws
/// `TodoCheckboxShape` — the same box the app's list and summary card use — so
/// the widget reads as the same list rather than a lookalike. Sizes and gaps
/// come from `Theme.RowScale.widget`.
private struct TodayWidgetRow: View {
    let item: TodoSnapshot
    let showsTime: Bool

    private let scale = Theme.RowScale.widget

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: scale.horizontalSpacing) {
            Button(intent: CompleteTodoIntent(todoID: item.id.uuidString)) {
                // Widget rows only ever list unfinished work, so the box is
                // always drawn open — ticking it removes the row.
                TodoCheckboxShape(state: .open, tint: tint, scale: scale)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Complete \(item.title)")
            // Match the baseline nudge the app's rows use, so the box sits on
            // the title's optical baseline rather than its text box.
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }

            Link(destination: AppURL.today(todo: item.id)) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(item.title)
                        .font(scale.titleFont)
                        .lineLimit(1)

                    // The whole width of the row, not only the words.
                    Spacer(minLength: 4)

                    if showsTime, let time = item.time {
                        Text(time)
                            .font(scale.metadataFont)
                            .foregroundStyle(.secondary)
                            // A time is short and fixed-width; the title is
                            // neither. Let the title take the truncation so the
                            // time never arrives half-drawn ("9:3…"), which
                            // would read as a wrong time rather than a
                            // shortened one.
                            .layoutPriority(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .foregroundStyle(.primary)
        }
    }

    private var tint: Color {
        item.colorHex.map { Color(hex: $0) } ?? .accentColor
    }
}

#if DEBUG
#Preview("Today", as: .systemMedium) {
    TodayWidget()
} timeline: {
    TodayEntry.placeholder
    TodayEntry(date: .now, items: [], overflow: 0, isUnavailable: false)
}
#endif

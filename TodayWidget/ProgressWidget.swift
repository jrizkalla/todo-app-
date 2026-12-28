import SwiftData
import SwiftUI
import WidgetKit

/// How much of today is done, as a ring.
///
/// The counterpart to `TodayWidget`: that one lists the work, this one measures
/// it. A list answers "what is there?", which needs room for several rows; a
/// fraction answers "how far in am I?", which needs almost none — so this is
/// the one that earns a small slot.
///
/// The medium family adds the single most useful row the extra width can hold:
/// the next thing to do. Not the *first few* things — four short rows is what
/// `TodayWidget` at medium already is, and a second widget that is a worse copy
/// of the first is not worth a home screen slot. One task, named clearly, is
/// what this widget adds to the ring.
///
/// On the Lock Screen it comes in the two accessory shapes that can hold a
/// ring: the circle, which is the ring and its count alone, and the rectangle,
/// which adds the count in words and the next task beside it.
struct ProgressWidget: Widget {
    static let kind = "TodayProgressWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: GlanceTimelineProvider()) { entry in
            ProgressWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Progress")
        .description("How much of today is done, and what's next.")
        .supportedFamilies(Self.families)
    }

    /// The Lock Screen families exist only where there is a Lock Screen — see
    /// `InlineNextWidget`.
    private static var families: [WidgetFamily] {
        #if os(macOS)
        [.systemSmall, .systemMedium]
        #else
        [.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular]
        #endif
    }
}

// MARK: Timeline

struct GlanceTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> GlanceEntry { .placeholder }

    func getSnapshot(in context: Context, completion: @escaping (GlanceEntry) -> Void) {
        completion(context.isPreview ? .placeholder : GlanceEntry.load())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<GlanceEntry>) -> Void) {
        let now = Date()
        let entry = GlanceEntry.load(now: now)
        completion(
            Timeline(entries: [entry], policy: .after(GlanceEntry.nextRefresh(after: now)))
        )
    }
}

// MARK: View

struct ProgressWidgetView: View {
    let entry: GlanceEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        switch family {
        #if !os(macOS)
        case .accessoryCircular:
            circular
        case .accessoryRectangular:
            rectangular
        #endif
        default:
            Group {
                if entry.isUnavailable {
                    unavailable
                } else if family == .systemMedium {
                    medium
                } else {
                    small
                }
            }
            // Anywhere but the medium's next task.
            .widgetURL(AppURL.today())
        }
    }

    /// Whether the system is about to throw the tasks' colors away — always on
    /// the Lock Screen, and on a tinted home screen. The ring then draws in one
    /// ink so done and remaining still differ by brightness, which is all that
    /// survives.
    private var monochrome: Bool { renderingMode != .fullColor }

    /// Small: the ring, and the word for what it is.
    private var small: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            Spacer(minLength: 0)

            HStack {
                Spacer(minLength: 0)
                ProgressRing(entry: entry, diameter: 74, monochrome: monochrome)
                Spacer(minLength: 0)
            }

            Spacer(minLength: 0)

            Text(caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Medium: the header across the top, then the ring beside the next task.
    ///
    /// The header spans the width rather than sitting in the ring's column,
    /// because it names the whole widget and not the ring alone. Below it the
    /// two halves are centred against each other, so the ring and the title sit
    /// on one optical line instead of the ring hanging below a block of text.
    private var medium: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            HStack(spacing: 14) {
                ProgressRing(entry: entry, diameter: 62, monochrome: monochrome)

                Group {
                    if let next = entry.next {
                        Link(destination: AppURL.today(todo: next.id)) {
                            nextUp(next)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .foregroundStyle(.primary)
                    } else {
                        Text(caption)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Takes the slack left under the header, so the pair sits centred in
            // it rather than pinned to the top with a gap below.
            .frame(maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The next task beside the medium ring. Tapping it opens the app there.
    private func nextUp(_ next: TodoSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(nextLabel)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            Text(next.title)
                .font(.callout.weight(.medium))
                // Two lines, because this is the one title the widget shows:
                // truncating it to fit a column that has room to spare would
                // hide the very thing the row is for.
                .lineLimit(2)

            if let time = next.time {
                Text(time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    #if !os(macOS)
    /// Lock Screen circle: the ring and the count, on the system's own disc.
    ///
    /// Sized from the slot rather than fixed, since the circle's size varies
    /// by device. The ring's stroke is centred on its frame, so the diameter
    /// leaves room for the half that sits outside it.
    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()

            if entry.isUnavailable {
                Image(systemName: "star")
                    .font(.title3.weight(.semibold))
            } else {
                GeometryReader { proxy in
                    let size = min(proxy.size.width, proxy.size.height)
                    ProgressRing(entry: entry, diameter: size * 0.76, monochrome: monochrome)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    /// Lock Screen rectangle: a small ring, the count in words, and the next
    /// task — the medium widget's content at Lock Screen size.
    ///
    /// The ring carries no count of its own here. The line beside it already
    /// says "3 of 5", and numbers small enough to fit inside a ring this size
    /// would be too small to read.
    private var rectangular: some View {
        HStack(spacing: 8) {
            if !entry.isUnavailable {
                ProgressRing(entry: entry, diameter: 34, monochrome: monochrome, showsCount: false)
                    .padding(3)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.isUnavailable ? "Today" : rectangularHeadline)
                    .font(.headline)
                    .widgetAccentable()

                Text(rectangularDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var rectangularHeadline: String {
        if entry.isEmpty { return "Today" }
        return "\(entry.done) of \(entry.total) done"
    }

    /// The next task when there is one; otherwise what the ring means in words.
    private var rectangularDetail: String {
        if entry.isUnavailable { return "Open Kalends to get started." }
        guard let next = entry.next else { return caption }
        return next.time.map { "\($0) · \(next.title)" } ?? next.title
    }
    #endif

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            Spacer(minLength: 0)
            Text("Open Kalends to get started.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Named and marked like the app's Today destination, as `TodayWidget` is —
    /// both stand in for the same list, so both carry its name and star.
    private var header: some View {
        Label("Today", systemImage: "star")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tint)
    }

    /// Whether the named task is the day's next appointment or simply the next
    /// thing to pick up.
    ///
    /// Worth distinguishing: "Next" beside an untimed task would imply a slot
    /// it does not have, and the user would go looking for a time that is not
    /// there.
    private var nextLabel: String {
        entry.next?.time == nil ? "Up next" : "Next"
    }

    /// What the ring means in words, for the cases a fraction cannot say.
    private var caption: String {
        if entry.isEmpty { return "Nothing scheduled" }
        if entry.isComplete { return "All done" }
        return "\(entry.remaining) to go"
    }
}

/// The ring, with the count inside it.
///
/// The arcs are `TaskProgressRing`'s, shared with the summary's progress card;
/// what this adds is the inside. A custom ring rather than `Gauge` or
/// `ProgressView` because the inside of the ring is the most valuable space in
/// the widget — at small size it is the only place the actual numbers fit —
/// and the stock styles fill it with their own label.
private struct ProgressRing: View {
    let entry: GlanceEntry
    let diameter: CGFloat
    var monochrome = false
    /// Off where the count is already printed beside the ring, and the ring is
    /// too small for numbers inside it to be legible.
    var showsCount = true

    var body: some View {
        TaskProgressRing(
            segments: entry.ringSegments,
            diameter: diameter,
            monochrome: monochrome
        ) {
            if showsCount || entry.isComplete { label }
        }
        .accessibilityElement()
        .accessibilityLabel("Today's progress")
        .accessibilityValue(
            entry.isEmpty ? "Nothing scheduled" : "\(entry.done) of \(entry.total) done"
        )
    }

    @ViewBuilder
    private var label: some View {
        if entry.isEmpty {
            Image(systemName: "calendar")
                .font(.system(size: diameter * 0.26, weight: .medium))
                .foregroundStyle(.secondary)
        } else if entry.isComplete {
            // The fraction is still "5 of 5", but a finished day has earned
            // something better to look at than arithmetic.
            Image(systemName: "checkmark")
                .font(.system(size: diameter * 0.34, weight: .bold))
                .foregroundStyle(.tint)
        } else {
            VStack(spacing: -1) {
                Text("\(entry.done)")
                    .font(.system(size: diameter * 0.3, weight: .semibold, design: .rounded))
                Text("of \(entry.total)")
                    .font(.system(size: diameter * 0.16, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            // The ring's inside is a circle, so a long "of 12" needs room to
            // shrink rather than be clipped by the stroke.
            .minimumScaleFactor(0.7)
            .lineLimit(1)
        }
    }
}

#if DEBUG
#Preview("Progress small", as: .systemSmall) {
    ProgressWidget()
} timeline: {
    GlanceEntry.placeholder
    GlanceEntry(date: .now, done: 5, total: 5, next: nil, isUnavailable: false)
    GlanceEntry(date: .now, done: 0, total: 0, next: nil, isUnavailable: false)
}

#Preview("Progress medium", as: .systemMedium) {
    ProgressWidget()
} timeline: {
    GlanceEntry.placeholder
    GlanceEntry(
        date: .now,
        done: 2,
        total: 6,
        next: .init(id: UUID(), title: "Water the plants", time: nil, colorHex: nil),
        isUnavailable: false
    )
    GlanceEntry(date: .now, done: 4, total: 4, next: nil, isUnavailable: false)
}

#if !os(macOS)
#Preview("Progress circular", as: .accessoryCircular) {
    ProgressWidget()
} timeline: {
    GlanceEntry.placeholder
    GlanceEntry(date: .now, done: 5, total: 5, next: nil, isUnavailable: false)
    GlanceEntry(date: .now, done: 0, total: 0, next: nil, isUnavailable: false)
}

#Preview("Progress rectangular", as: .accessoryRectangular) {
    ProgressWidget()
} timeline: {
    GlanceEntry.placeholder
    GlanceEntry(date: .now, done: 4, total: 4, next: nil, isUnavailable: false)
    GlanceEntry(date: .now, done: 0, total: 0, next: nil, isUnavailable: false)
}
#endif
#endif

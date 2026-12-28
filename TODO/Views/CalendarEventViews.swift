import SwiftUI

/// A system calendar event as a row in a day's list.
///
/// One line, the way the timeline's all-day row shows an event: the title on
/// a tint of the calendar's color, with that color as a bar down the leading
/// edge. A day's events sit above its to-dos, and the to-dos are what the list
/// is for — a full row an event, with its location and times, pushed them off
/// the screen. The times stay in the accessibility label. There is nothing to
/// tap; a long press offers to make it a to-do, as events do everywhere else.
struct CalendarEventRow: View {
    let event: CalendarEvent

    var body: some View {
        let color = Color(hex: event.colorHex)

        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(color)
                .frame(width: 3)

            Text(event.title.isEmpty ? "Untitled" : event.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 3)
        .padding(.leading, 5)
        .padding(.trailing, 8)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(color.opacity(0.1))
        }
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .calendarEventMenu(for: event)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        let when = event.isAllDay
            ? "all day"
            : "\(event.start.formatted(date: .omitted, time: .shortened)) to \(event.end.formatted(date: .omitted, time: .shortened))"
        return "Calendar event: \(event.title), \(when)"
    }
}

/// A day's calendar events, as a panel of their own above the day's to-dos.
///
/// As tall as its events up to `maxHeight`, and scrolling past that, so a busy
/// day's calendar never takes more than its share of the screen from the
/// to-dos beneath it. `collapsedBy` folds that many points of it away, the
/// events sliding up out of sight as it goes, so whoever owns the panel can
/// fold it as gradually as it likes.
struct CalendarEventsPanel: View {
    let events: [CalendarEvent]
    let maxHeight: CGFloat
    var horizontalInset: CGFloat = 0
    /// How much of the panel is folded away: 0 shows all of it, `fullHeight`
    /// none.
    var collapsedBy: CGFloat = 0

    /// What the events measure laid out in full, learned from the stack
    /// itself and handed up so the owner knows how tall the panel is.
    ///
    /// Measured rather than left to the layout: offered a quarter of the page,
    /// a `ScrollView` takes all of it, so one event sat alone in the middle of
    /// a band of empty space. A `ViewThatFits` choosing between the plain stack
    /// and the scrolling one did the same once the two were framed together.
    @Binding var contentHeight: CGFloat

    /// The panel's height with nothing folded away.
    static func fullHeight(contentHeight: CGFloat, maxHeight: CGFloat) -> CGFloat {
        min(contentHeight, max(maxHeight, 0))
    }

    private var fullHeight: CGFloat {
        Self.fullHeight(contentHeight: contentHeight, maxHeight: maxHeight)
    }

    private var visibleHeight: CGFloat {
        max(fullHeight - collapsedBy, 0)
    }

    var body: some View {
        ScrollView(.vertical) {
            stack
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    contentHeight = height
                }
        }
        // Scrolls only when the events outgrow the cap.
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.automatic)
        .frame(height: fullHeight)
        // Folding trims the top, so the events slide up and away under
        // whatever sits above the panel, the way a list's rows scroll off.
        .frame(height: visibleHeight, alignment: .bottom)
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Calendar events")
        .accessibilityHidden(fullHeight > 0 && visibleHeight == 0)
    }

    private var stack: some View {
        VStack(spacing: 4) {
            ForEach(events) { event in
                CalendarEventRow(event: event)
            }
        }
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, 8)
    }
}

/// One thing on a day in the month grid: an event, or a to-do.
///
/// Clipped rather than truncated when the title is longer than the chip, the
/// way Calendar's month view cuts a title off at the cell's edge instead of
/// spending a column's width on an ellipsis.
struct CalendarMonthChip: View {
    enum Style {
        /// A calendar event, filled in its calendar's color.
        case event(colorHex: String)
        /// A to-do: a ring in its tint beside its title, on a neutral fill.
        case todo(tint: Color, isDone: Bool)
    }

    let title: String
    let style: Style

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 2) {
            if case .todo(let tint, let isDone) = style {
                Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(tint)
            }
            label
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(textColor)
                .fixedSize()
        }
        .padding(.horizontal, 3)
        // `minWidth: 0` so the chip keeps the width it is given: the title
        // underneath is fixed at its full length and would otherwise widen it.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(fill)
        }
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    /// A to-do's title as the rest of the app shows it, with its inline
    /// markdown; an event's as it comes.
    @ViewBuilder
    private var label: some View {
        switch style {
        case .event:
            Text(title.isEmpty ? "Untitled" : title)
        case .todo(_, let isDone):
            InlineMarkdownText(markdown: title.isEmpty ? "Untitled" : title, strikethrough: isDone)
        }
    }

    private var fill: Color {
        switch style {
        case .event(let hex): Color(hex: hex).opacity(colorScheme == .dark ? 0.32 : 0.22)
        case .todo: Color.secondary.opacity(0.13)
        }
    }

    /// An event's own color, pulled toward the text color so it stays legible
    /// on its own tinted fill.
    private var textColor: Color {
        switch style {
        case .event(let hex):
            colorScheme == .dark
                ? Color(hex: hex).mix(with: .white, by: 0.35)
                : Color(hex: hex).mix(with: .black, by: 0.3)
        case .todo:
            .primary
        }
    }
}

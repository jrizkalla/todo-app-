import SwiftUI

/// A system calendar event as a row in a day's list.
///
/// Laid out the way Calendar's list of a day is: the calendar's color as a bar
/// down the leading edge, the title and location stacked beside it, and the
/// times at the trailing edge. Read-only, like events everywhere else in the
/// app — there is nothing to tap.
struct CalendarEventRow: View {
    let event: CalendarEvent

    var body: some View {
        let color = Color(hex: event.colorHex)

        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(color)
                .frame(width: 4)

            VStack(alignment: .leading, spacing: 2) {
                Text(event.title)
                    .font(.body.weight(.semibold))
                    .lineLimit(2)
                if let location = event.location, !location.isEmpty {
                    Text(location)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 2) {
                if event.isAllDay {
                    Text("all-day")
                } else {
                    Text(event.start.formatted(date: .omitted, time: .shortened))
                    Text(event.end.formatted(date: .omitted, time: .shortened))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .monospacedDigit()
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            RoundedRectangle(cornerRadius: Theme.Metrics.cornerRadius, style: .continuous)
                .fill(color.opacity(0.1))
        }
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

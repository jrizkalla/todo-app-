import SwiftUI

/// The quiet row of metadata badges under a to-do's title: dates, duration,
/// reminders, subtasks and space.
///
/// Its own view so the list's rows and the Today cards draw the same line,
/// rather than the cards approximating it.
struct TodoStatusLine: View {
    let todo: Todo
    let showsSpace: Bool
    /// Off where every row is already on the same day, like the Today cards,
    /// so the line is not one long repeated date. Overdue work still says so.
    var showsAssignedDate = true

    private struct Badge: Identifiable {
        let id = UUID()
        let text: String
        let symbol: String
        let color: Color
    }

    /// Only the fields that are actually set produce a badge, keeping rows
    /// uncluttered.
    private var badges: [Badge] {
        var badges: [Badge] = []

        // The recurring glyph goes first, before the dates it qualifies: this
        // row's date is one occurrence of a series rather than a one-off, and
        // reading "today" before learning that would be reading it wrong.
        if todo.isRecurring {
            badges.append(Badge(
                text: "",
                symbol: todo.recurrenceSymbolName,
                color: todo.isDormantRecurrenceTemplate ? .orange : .secondary
            ))
        }
        
        if let date = todo.assignedDate ?? todo.dueDate, date < Date() && !Calendar.current.isDateInToday(date) && todo.state != .completed {
            badges.append(.init(
                text: "Overdue",
                symbol: "exclamationmark.triangle",
                color: .red
            ))
        }

        if showsAssignedDate, let assigned = todo.assignedDate {
            badges.append(Badge(
                text: ParsedSuggestion.describe(assigned, hasTime: todo.assignedHasTime),
                symbol: "calendar",
                color: .secondary
            ))
        } else if let week = todo.weekSchedule() {
            // `else if` because the two are mutually exclusive by construction
            // — see `Todo.scheduleForWeek`. Written as a branch rather than as
            // a second `if` so that a row which somehow held both would show
            // the more precise answer instead of contradicting itself.
            badges.append(Badge(
                text: week.label,
                symbol: week.symbolName,
                color: .secondary
            ))
        }

        if let due = todo.dueDate {
            badges.append(Badge(
                text: ParsedSuggestion.describe(due, hasTime: todo.dueHasTime),
                symbol: "target",
                color: todo.isOverdue ? Theme.Palette.overdue : .secondary
            ))
        }

        if let duration = todo.duration {
            badges.append(Badge(
                text: ParsedSuggestion.describe(duration: duration),
                symbol: "clock",
                color: .secondary
            ))
        }

        if !todo.reminderList.isEmpty {
            badges.append(Badge(
                text: "\(todo.reminderList.count)",
                symbol: "bell",
                color: .secondary
            ))
        }

        let subtasks = todo.subtaskList
        if !subtasks.isEmpty {
            let done = subtasks.filter { $0.state.isResolved }.count
            badges.append(Badge(
                text: "\(done)/\(subtasks.count)",
                symbol: "checklist",
                color: .secondary
            ))
        }

        if showsSpace, let space = todo.space {
            badges.append(Badge(text: space.name, symbol: space.symbolName, color: Color(hex: space.colorHex)))
        }

        return badges
    }
    
    /// The "this is a schedule, not a task" marker on a template drawing its
    /// own row.
    ///
    /// The spec asks a series with no occurrence to be visibly not a real
    /// to-do. Without this it is indistinguishable from an ordinary item, and
    /// ticking its checkbox would look like completing work that was never
    /// scheduled. Pairs with the dashed border, which carries the same fact at
    /// a distance the caption cannot.
    ///
    /// A paused or cancelled series names its state, since that is *why* it has
    /// no occurrence and it is the thing the user came to change. An active one
    /// with nothing scheduled — a series past its end date — reads simply as a
    /// schedule.
    @ViewBuilder
    private var templateMarker: some View {
        if todo.standsInForItsSeries {
            let tint: Color = todo.isDormantRecurrenceTemplate ? .orange : .secondary
            Text(templateMarkerText)
                .font(.caption2)
                .fontWeight(.medium)
                .foregroundStyle(tint)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background {
                    Capsule().strokeBorder(tint.opacity(0.5), lineWidth: 1)
                }
        }
    }

    private var templateMarkerText: String {
        switch todo.effectiveRecurrenceRule?.status {
        case .cancelled: "Cancelled series"
        case .paused: "Paused series"
        default: "Schedule"
        }
    }

    var body: some View {
        HStack {
            templateMarker

            ForEach(badges) { badge in
                HStack(spacing: 3) {
                    Image(systemName: badge.symbol)
                        .foregroundStyle(badge.color.opacity(0.85))
                        .font(.footnote)
                    // A glyph-only badge — the recurring marker — carries no
                    // text, and an empty `Text` would still claim spacing.
                    if !badge.text.isEmpty {
                        Text(badge.text)
                            .foregroundStyle(Color.secondary)
                            .font(.footnote)
                    }
                }
            }
        }
        .padding([.top], 1)
    }}

extension Todo {
    /// A paused series is drawn as a pause glyph rather than the cycling arrows.
    ///
    /// The distinction matters at a glance: the arrows say "this comes back",
    /// and on a template that is exactly what is *not* happening right now.
    var recurrenceSymbolName: String {
        guard let rule = effectiveRecurrenceRule else {
            return "arrow.trianglehead.2.clockwise.rotate.90"
        }
        switch rule.status {
        case .active: return "arrow.trianglehead.2.clockwise.rotate.90"
        case .paused: return "pause.circle"
        case .cancelled: return "xmark.circle"
        }
    }
}

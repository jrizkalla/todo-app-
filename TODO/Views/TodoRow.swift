//
//  TodoRow.swift
//  TODO
//
//  Created by John Rizkalla on 8/10/26.
//

import SwiftUI

/// One line in a todo list: checkbox, title, and a quiet row of metadata badges
/// that only appear when they carry information.
///
/// Selecting a row only tints it: nothing in it moves or changes size, whether
/// it is the only row selected or one of ten. While it *is* the only one, its
/// title can be typed into and a chevron leads to the full editor; putting the
/// caret in it is what opens the notes below the title.
///
/// The row deliberately captures no taps of its own. Selecting is the *list's*
/// decision, not the row's: a tap means different things depending on what else
/// is selected, and a row that selected itself would also have to fight the
/// enclosing `List` for the same tap. So the row only reports, through
/// `onShowDetail`, the one gesture that is unambiguously its own — the chevron
/// — and the list attaches the tap that selects a row.
struct TodoRow : View {
    var todo: Todo
    let showsSpace: Bool
    /// True when this row is selected, alone or with others.
    let isSelected: Bool
    /// True when this is the *only* row selected, which is when its title can
    /// be typed into and the chevron is there to press.
    var isSoleSelection: Bool = false
    /// True while the caret is in this row, which is when the notes and the
    /// repeat schedule are revealed.
    var isEditing: Bool = false
    /// True for a row just created, until its title has the caret.
    var wantsCaret: Bool = false
    /// Whether rows show the circle that says a tap adds or removes them. iOS
    /// only: on a Mac the modifier keys say it.
    var showsSelectionCircle: Bool = false
    /// Where this row's tint meets its neighbours', so a run of selected rows
    /// draws as one block.
    var selectionMark = SelectionMark()

    var onToggle: (Todo) -> Void
    var onSelectState: (CompletionState) -> Void
    var onTitleChange: (String) -> Void
    var onNotesChange: (Todo) -> Void
    var menu: () -> AnyView
    var onSubmitTitle: () -> Void
    var onShowDetail : (Todo) -> Void
    /// Opens the recurrence panel for this row.
    ///
    /// Optional so the previews and any surface without a panel to present can
    /// leave the chip inert rather than having to fake one.
    var onEditRecurrence: ((Todo) -> Void)?

    /// Which row's title currently holds focus, keyed by todo id.
    ///
    /// Owned by the list rather than the row, because the list is what acts on
    /// it: creating a to-do focuses its title, leaving a row that was never
    /// given one discards it, and the suggestion chips follow whichever title
    /// is being typed into. A row keeping its own title focus would leave all
    /// three with nothing to observe.
    @FocusState.Binding var focusedTodoID: UUID?

    /// The least height a title takes, so the label and the slightly taller
    /// field it is swapped for come out the same and the row does not shift.
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var titleHeight: CGFloat = 22
    #else
    private let titleHeight: CGFloat = 0
    #endif

    @State var todoTitle = ""
    @State var todoDescription = ""

    /// Which row's notes hold the caret, owned by the list like the title's:
    /// the list has to know someone is typing to keep its action bar away.
    @FocusState.Binding var focusedNotesID: UUID?

    /// True when this row's title holds the keyboard.
    private var isTitleFocused: Bool { focusedTodoID == todo.uuid }

    /// True when this row's notes hold the keyboard.
    private var isDescriptionFocused: Bool { focusedNotesID == todo.uuid }

    /// Take the caret out of whichever of this row's fields holds it.
    /// Returns whether one did, so an Escape with nothing to drop passes on.
    @discardableResult
    private func dropCaret() -> Bool {
        guard isTitleFocused || isDescriptionFocused else { return false }
        if isTitleFocused { focusedTodoID = nil }
        if isDescriptionFocused { focusedNotesID = nil }
        return true
    }

    var body: some View {
        #if DEBUG && DEBUG_UI
        Self._printChanges()
        #endif
        return VStack(alignment: .leading) {
            HStack(alignment: .top) {
                TodoCheckbox(
                    state: todo.state,
                    tint: todo.color,
                    onToggle: { onToggle(todo) },
                    onSelect: onSelectState
                )

                // A fixed gap rather than the stack's own, which differs under
                // a label and under a text field — enough to see the row shift
                // as selecting it swaps one for the other.
                VStack(alignment: .leading, spacing: Theme.Metrics.rowLineSpacing) {
                    // Swapped at once rather than cross-faded, so the title
                    // does not flicker as the row is selected.
                    if isSoleSelection {
                        TextField("TODO title", text: $todoTitle, axis: .vertical)
                            .focused($focusedTodoID, equals: todo.uuid)
                            .textFieldStyle(.plain)
                            .lineLimit(1...6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        // Return commits the field on macOS rather than
                        // inserting a newline, so it arrives here and never as
                        // text. `onChange(of: todoTitle)` below covers the
                        // other half — on iOS the same vertical field inserts a
                        // newline instead and never submits. Both routes end in
                        // `submitTitle()`, which is why the two platforms
                        // behave the same despite disagreeing about the key.
                        //
                        // The keystroke `onSubmit` was once suspected of
                        // dropping is safe now: this reads `todoTitle`, which
                        // SwiftUI has already updated, and the list defers
                        // creating the next row by a runloop turn anyway.
                            .onSubmit(submitTitle)
                            .foregroundStyle(todo.state.isResolved ? .secondary : .primary)
                            .strikethrough(todo.state == .completed)
                            .frame(minHeight: titleHeight)
                            .transition(.identity)
                    } else {
                        Text((try? AttributedString(markdown: todo.title)) ?? .init(todo.title))
                            .lineLimit(1...6)
                            .foregroundStyle(todo.state.isResolved ? .secondary : .primary)
                            .strikethrough(todo.state == .completed)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .frame(minHeight: titleHeight)
                            .transition(.identity)
                    }

                    statusLine

                    // Only while the row is being edited.
                    if isEditing {
                        recurrenceChip

                        TextField("TODO description", text: $todoDescription, axis: .vertical)
                            .focused($focusedNotesID, equals: todo.uuid)
                            .textFieldStyle(.plain)
                            .lineLimit(1...6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                #if os(macOS)
                // Escape lets go of the caret, as it does in any Mac editor.
                // Around both fields so it answers from the notes as well as
                // the title. The row stays selected; a second Escape, which the
                // list pane answers, puts it down. Both hooks, because AppKit
                // may deliver Escape as a key press or as `cancelOperation:`.
                .onKeyPress(.escape) { dropCaret() ? .handled : .ignored }
                .onExitCommand { _ = dropCaret() }
                #endif
                // Deliberately no `contentShape` here. The two fields inside
                // take their own taps, so a hit area over the whole column only
                // makes the *gaps* between them greedy. It swallowed every tap before the list's
                // row gesture could see it, which is why a second tap on a
                // to-do appeared to do nothing.

                // The way into the full editor, while this row alone is
                // selected. A real button rather than a tap gesture, so it
                // keeps its hit area and accessibility action inside the
                // enclosing `List`.
                Button { onShowDetail(todo) } label: {
                    Image(systemName: "chevron.right")
                        .foregroundStyle(todo.color)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show Details")
                .frame(width: isSoleSelection ? nil : 0)
                .frame(height: isSoleSelection ? nil : 0)
                .opacity(isSoleSelection ? 1 : 0)
                .allowsHitTesting(isSoleSelection)
                .accessibilityHidden(!isSoleSelection)
                .clipped()

                // Kept mounted and clipped away, so the badges make room for
                // it as it arrives rather than jumping.
                SelectionCircle(isSelected: isSelected)
                    .frame(width: showsSelectionCircle ? nil : 0, alignment: .trailing)
                    .opacity(showsSelectionCircle ? 1 : 0)
                    .clipped()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        // Pinned to the top so the extra height all appears below the title.
        //
        // Without an explicit alignment the row grows from its centre, which
        // pushes the title up by half the notes' height as it opens and reads
        // as the row jumping rather than opening.
        .frame(maxWidth: .infinity, alignment: .top)
        .contextMenu {
            // Empty, and so never raised, while the row is being edited: a
            // long press there belongs to the text.
            if !isEditing { menu() }
        }
        .padding([.leading, .trailing], 7)
        // The same whether or not the row is selected, so selecting moves
        // nothing.
        .padding([.top, .bottom], Theme.Metrics.rowPadding)
        // Clipped so the notes stay inside the row as it opens and closes.
        .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.cornerRadius))
        .overlay(templateBorder)
        .background { selectionBackground }
        .animation(Theme.Animation.rowExpand, value: isEditing)
        .animation(Theme.Animation.selection, value: isSelected)
        .animation(Theme.Animation.selection, value: isSoleSelection)
        .animation(Theme.Animation.selection, value: selectionMark)
        .animation(Theme.Animation.selection, value: showsSelectionCircle)
        .onAppear {
            todoTitle = todo.title
            todoDescription = todo.notes
        }
        // Asked for by the row rather than set by the list, which cannot know
        // when the field exists: runs as the row is built, or as it is asked
        // if it already was. A turn later, so the field is in place.
        .task(id: wantsCaret) {
            guard wantsCaret else { return }
            await Task.yield()
            focusedTodoID = todo.uuid
        }
        // Pick up edits made elsewhere — an accepted suggestion stripping a
        // date out of the title, or the detail editor rewriting the notes.
        //
        // Deliberately *not* gated on the field being unfocused. Accepting a
        // chip is the main case this exists for, and the chips are only ever on
        // screen while the title has the caret — so a `!isTitleFocused` guard
        // here skipped precisely the rewrite it was written to deliver, leaving
        // "today" in the field after the user had scheduled it. The stale local
        // copy then won the next keystroke and put the phrase back.
        //
        // What the guard was protecting against is the echo of the user's own
        // typing: `todoTitle` is written through to `todo.title` below, which
        // re-enters here. Comparing against `todoTitle` is enough to tell the
        // two apart — an echo already matches and is dropped, while a rewrite
        // from elsewhere differs and is adopted.
        .onChange(of: todo.title) { _, newValue in
            guard todoTitle != newValue else { return }
            todoTitle = newValue
        }
        .onChange(of: todo.notes) { _, newValue in
            guard !isDescriptionFocused, todoDescription != newValue else { return }
            todoDescription = newValue
        }
        // Moving the selection on takes the keyboard with it, so it is never
        // left in a to-do the user is no longer on.
        .onChange(of: isSoleSelection) { oldValue, newValue in
            guard oldValue && !newValue else { return }
            dropCaret()
        }
        // Written through as the user types rather than on blur: the list
        // debounces the save behind these, and the suggestion chips are drawn
        // from the title as it stands right now.
        .onChange(of: todoTitle) { _, newValue in
            // A newline reaching the binding means Return arrived as text
            // rather than as a key — the iOS vertical field, and paste or
            // dictation on any platform. `onKeyPress` above has already
            // handled the ordinary macOS case.
            guard newValue.contains("\n") else {
                guard todo.title != newValue else { return }
                todo.title = newValue
                onTitleChange(newValue)
                return
            }
            submitTitle()
        }
        .onChange(of: todoDescription) { _, newValue in
            guard todo.notes != newValue else { return }
            todo.notes = newValue
            onNotesChange(todo)
        }
    }
    
    /// Commit the title and ask the list for the next to-do.
    ///
    /// Shared by both routes Return can take — the key press, and a newline
    /// landing in the binding — so the two cannot drift into behaving
    /// differently. Stripping the newline matters for the second: leaving it in
    /// would persist a title with a trailing blank line.
    private func submitTitle() {
        let cleaned = todoTitle
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespaces)

        todoTitle = cleaned
        if todo.title != cleaned { todo.title = cleaned }
        onTitleChange(cleaned)
        onSubmitTitle()
    }

    /// A template standing in for its series is drawn dashed.
    ///
    /// The row is a *schedule*, not a task: there is no occurrence of it to do
    /// right now, and ticking its checkbox is not completing today's work. A
    /// dashed outline says that at a glance and in every list, without adding a
    /// badge that would have to compete with the ones the row already carries.
    ///
    /// Its colour follows the schedule's state rather than the to-do's: a
    /// paused or cancelled series is already flagged orange by its chip and its
    /// marker, and matching that keeps one series speaking with one voice.
    @ViewBuilder
    private var templateBorder: some View {
        if todo.standsInForItsSeries {
            RoundedRectangle(cornerRadius: Theme.Metrics.cornerRadius)
                .strokeBorder(
                    todo.isDormantRecurrenceTemplate ? .orange : todo.color.opacity(0.7),
                    style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                )
        }
    }

    /// The tint that says the row is selected.
    ///
    /// Square where it meets a selected neighbour and rounded where the run
    /// ends, and grown out over the gap the list leaves around the row, so a
    /// run of selected rows draws as one continuous shape.
    private var selectionBackground: some View {
        let radius = Theme.Metrics.selectionCornerRadius
        let mark = selectionMark
        return UnevenRoundedRectangle(
            topLeadingRadius: mark.joinsAbove ? 0 : radius,
            bottomLeadingRadius: mark.joinsBelow ? 0 : radius,
            bottomTrailingRadius: mark.joinsBelow ? 0 : radius,
            topTrailingRadius: mark.joinsAbove ? 0 : radius
        )
        // Opaque, so where two rows' tints overlap across the seam between
        // them the overlap does not show as a darker line.
        .fill(Color.selectionFill)
        .padding(EdgeInsets(
            top: -mark.bleed.top,
            leading: -mark.bleed.leading,
            bottom: -mark.bleed.bottom,
            trailing: -mark.bleed.trailing
        ))
        .opacity(isSelected ? 1 : 0)
    }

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
                symbol: recurrenceSymbol,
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

        if let assigned = todo.assignedDate {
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
    
    /// A paused series is drawn as a pause glyph rather than the cycling arrows.
    ///
    /// The distinction matters at a glance: the arrows say "this comes back",
    /// and on a template that is exactly what is *not* happening right now.
    private var recurrenceSymbol: String {
        guard let rule = todo.effectiveRecurrenceRule else {
            return "arrow.trianglehead.2.clockwise.rotate.90"
        }
        switch rule.status {
        case .active: return "arrow.trianglehead.2.clockwise.rotate.90"
        case .paused: return "pause.circle"
        case .cancelled: return "xmark.circle"
        }
    }

    /// The clickable summary of the schedule, shown only while editing.
    ///
    /// Text rather than a full control, per the spec: it reads as a sentence
    /// ("every Monday at 3 PM") and only reveals itself as tappable by being
    /// tinted. A button-shaped control here would compete with the checkbox and
    /// the chevron for a row that is mostly text.
    @ViewBuilder
    private var recurrenceChip: some View {
        if let rule = todo.effectiveRecurrenceRule {
            Button {
                onEditRecurrence?(todo)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: recurrenceSymbol)
                        .font(.caption2)
                    Text(rule.summary)
                        .font(.caption)
                        .lineLimit(1)
                }
                .foregroundStyle(rule.status.generatesInstances ? Color.accentColor : .orange)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background {
                    Capsule().fill(
                        (rule.status.generatesInstances ? Color.accentColor : .orange)
                            .opacity(0.12)
                    )
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(onEditRecurrence == nil)
            .accessibilityLabel("Repeats \(rule.summary). Edit schedule")
        }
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

    @ViewBuilder
    var statusLine: some View {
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
    }
}


#if DEBUG

/// Owns the selection and the tap that drives it, the way the real list
/// does — the row itself captures neither.
struct TodoRowHost : View {

    var todos: [Todo]

    @State var selectedTodo: Todo?
    @FocusState private var focusedTodoID: UUID?
    @FocusState private var focusedNotesID: UUID?

    var body: some View {
        VStack(alignment: .leading) {
            ForEach(todos) { todo in
                TodoRow(
                    todo: todo,
                    showsSpace: true,
                    isSelected: selectedTodo?.uuid == todo.uuid,
                    isSoleSelection: selectedTodo?.uuid == todo.uuid,
                    isEditing: focusedTodoID == todo.uuid || focusedNotesID == todo.uuid,
                    onToggle: { todo in
                        switch todo.state {
                        case .open, .cancelled, .started:
                            todo.state = .completed
                        case .completed:
                            todo.state = .open
                        }
                    },
                    onSelectState: { _ in
                        print("state changed")
                    },
                    onTitleChange: {
                        print("Title changed: \($0)")
                    }, onNotesChange: {
                        print("Notes changed: \($0.notes)")
                    }, menu: {
                        AnyView(EmptyView())
                    },
                    onSubmitTitle: {},
                    onShowDetail: { print("Show detail: \($0.title)") },
                    focusedTodoID: $focusedTodoID,
                    focusedNotesID: $focusedNotesID
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    guard selectedTodo?.uuid != todo.uuid else { return }
                    selectedTodo = todo
                }
            }
            Spacer()
        }
        .padding([.top], 30)
        .padding([.leading, .trailing])
    }
}

#Preview {
    let focused = PreviewData.todo(titled: "Renew passport")
    TodoRowHost(
        todos: [
            PreviewData.todo(titled: "Review"),
            PreviewData.todo(titled: "Standup"),
            PreviewData.todo(titled: "Pay the"),
            focused,

            PreviewData.project,
            PreviewData.imported,
        ],
        selectedTodo: focused
    )
    .previewEnvironment()
}

#endif

/// Where a row sits in a run of selected rows, and how far its tint has to
/// reach to meet its neighbours'.
struct SelectionMark: Equatable {
    /// The row drawn directly above is selected too.
    var joinsAbove = false
    /// The row drawn directly below is selected too.
    var joinsBelow = false
    /// The gap around the row the list leaves empty, which the tint covers so
    /// neighbouring selected rows touch.
    var bleed = EdgeInsets()
}

/// The circle a row shows at its trailing edge while rows are being selected
/// on iOS: the system's own pair of marks, as in any list being edited.
private struct SelectionCircle: View {
    let isSelected: Bool

    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .symbolRenderingMode(.palette)
            .foregroundStyle(
                isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.tertiary),
                Color.accentColor
            )
            .padding(.leading, 6)
    }
}

private extension Color {
    /// The selection tint, mixed down onto the list's background so it is
    /// opaque. See `TodoRow.selectionBackground`.
    ///
    /// Mixed per appearance: a dark one needs a stronger share of the accent,
    /// or a selected row barely shows against black.
    static let selectionFill: Color = {
        func mix(isDark: Bool) -> Double {
            isDark ? Theme.Metrics.selectionOpacityDark : Theme.Metrics.selectionOpacity
        }
        #if os(macOS)
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            var mixed = NSColor.controlAccentColor
            appearance.performAsCurrentDrawingAppearance {
                let base = NSColor.textBackgroundColor.usingColorSpace(.sRGB) ?? .textBackgroundColor
                let tint = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .controlAccentColor
                mixed = base.blended(withFraction: mix(isDark: isDark), of: tint) ?? tint
            }
            return mixed
        })
        #else
        return Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let base = Color(uiColor: UIColor.systemBackground.resolvedColor(with: traits))
            let tint = Color(uiColor: UIColor(Color.accentColor).resolvedColor(with: traits))
            return UIColor(base.mix(with: tint, by: mix(isDark: isDark), in: .device))
        })
        #endif
    }()
}

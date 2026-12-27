import SwiftUI
import SwiftData

/// A list's own calendar, pushed on top of it.
///
/// A wrapper rather than pushing the `ListDestination` directly: the list
/// already navigates on to-dos, and a bare destination value would be
/// indistinguishable from any other route carrying one.
struct CalendarRoute: Hashable {
    let destination: ListDestination
}

/// The main list pane for a sidebar destination.
/// The list pane, wrapped so its query can be rebuilt.
///
/// A `@Query`'s predicate is fixed when the view is initialized, but two things
/// it depends on — the destination and the Show Resolved preference — both
/// change while the app is running. This wrapper gives the inner view an
/// identity built from those, so SwiftUI recreates it (and with it the query)
/// whenever either moves. Without this the list would keep answering with the
/// previous destination's predicate.
struct TodoListView: View {
    let destination: ListDestination

    @Environment(AppSettings.self) private var settings

    @Binding var selectedTodo: Todo?
    var createRequest: Binding<Int>?
    var capturedTodo: Binding<CapturedTodo?>?

    /// The window this list belongs to, so a menu command aimed at another
    /// window is not answered here as well.
    var windowID: UUID?

    /// Whether this list is the one the user is looking at.
    ///
    /// Every tab's view stays alive once visited, so "exists" and "is on
    /// screen" are different questions, and the commands that act on the open
    /// screen — Cmd+N, Cmd+F — have to ask the second one. Defaults to `true`
    /// for the callers that only ever build a list when it is showing.
    var isShowing: Bool = true

    /// The day this list is a page of, when it is one page of the Calendar
    /// tab's day pager. `nil` everywhere else, which changes nothing.
    ///
    /// A page shares its screen with the calendar's chrome and with the pages
    /// either side of it, so it stands back from what a list on a screen of
    /// its own owns: the title, since the calendar already names the day; the
    /// toolbar and the search field, which there is one of per screen and so
    /// only the page in front offers; and the sideways swipes on its rows,
    /// because sideways is how the pager moves between days. In exchange it
    /// lists the day's calendar events above its rows, the way Calendar's
    /// list of a day does.
    var calendarDay: Date? = nil

    /// This list's own answer to "show completed", when the user has given one.
    ///
    /// `nil` means the Settings preference stands. Held per *destination* —
    /// cleared below when the list changes — so flipping the toggle in Today
    /// says nothing about what Anytime should show.
    @State private var showResolvedOverride: Bool?

    /// The same, for overdue work. See `AppSettings.showOverdue`.
    @State private var showOverdueOverride: Bool?

    /// What the Inbox has just imported, kept on screen until the user leaves.
    ///
    /// Held here rather than in the list below because the list is rebuilt
    /// whenever its query changes, and flipping "show completed" mid-triage is
    /// not leaving the Inbox. Released wherever this view stops showing the
    /// Inbox: another destination, or another tab. See `InboxImportHold`.
    @State private var importHold = InboxImportHold()

    private var includeResolved: Bool {
        showResolvedOverride ?? settings.showResolved
    }

    private var includeOverdue: Bool {
        showOverdueOverride ?? settings.showOverdue
    }

    var body: some View {
        #if DEBUG && DEBUG_UI
        Self._printChanges()
        #endif
        return DestinationTodoList(
            destination: destination,
            includeResolved: includeResolved,
            includeOverdue: includeOverdue,
            showResolvedOverride: $showResolvedOverride,
            showOverdueOverride: $showOverdueOverride,
            importHold: $importHold,
            selectedTodo: $selectedTodo,
            createRequest: createRequest,
            capturedTodo: capturedTodo,
            windowID: windowID,
            isShowing: isShowing,
            calendarDay: calendarDay
        )
        .id(QueryIdentity(
            destination: destination,
            includeResolved: includeResolved,
            includeOverdue: includeOverdue,
            weekStart: WeekMath.startOfWeek(
                containing: Date(), calendar: settings.calendar
            ),
            dayStart: destination == .recentlyAdded
                ? settings.calendar.startOfDay(for: Date())
                : nil
        ))
        // A per-list override belongs to the list it was set on; the next one
        // starts from the user's preference again.
        .onChange(of: destination) { _, _ in
            showResolvedOverride = nil
            showOverdueOverride = nil
            importHold.release()
        }
        // A tab's list stays alive behind the others, so switching tabs does
        // not change the destination; it is still leaving the Inbox.
        .onChange(of: isShowing) { _, showing in
            if !showing { importHold.release() }
        }
    }

    /// What the row query is built from. A change to any of these rebuilds it.
    private struct QueryIdentity: Hashable {
        let destination: ListDestination
        let includeResolved: Bool
        let includeOverdue: Bool

        /// The current week, so the query is rebuilt when the week turns over.
        ///
        /// The other lists survive without this because their predicates are
        /// *ranges* — "dated before the end of today" stays broadly right as
        /// the clock moves, and a stale bound shows slightly wrong rows rather
        /// than none. The week lists compare `weekAnchor` for **equality**
        /// against an anchor computed from the `now` passed in at construction,
        /// and a `@Query`'s descriptor is fixed once built. So a view built
        /// before the boundary goes on asking for the *previous* week's anchor,
        /// which no row carries any more, and the list renders empty — the bug
        /// this field exists to prevent.
        ///
        /// Day-granular and derived from the week, not from `Date()` itself: it
        /// has to change exactly once per week, or every redraw would get a new
        /// identity and tear the whole list down.
        let weekStart: Date

        /// Today, for the one list whose rows are defined by it.
        ///
        /// Recently Added's lower bound is the start of the day the query was
        /// built on, so a view left alive overnight would go on showing
        /// yesterday's additions. `nil` everywhere else, so no other list is
        /// rebuilt at midnight on its account.
        let dayStart: Date?
    }
}

private struct DestinationTodoList: View {
    let destination: ListDestination

    /// Whether finished work is in the query, and the per-list switch that can
    /// change it. See `TodoListView.showResolvedOverride`.
    let includeResolved: Bool
    @Binding var showResolvedOverride: Bool?

    /// The same, for work dated before today.
    let includeOverdue: Bool
    @Binding var showOverdueOverride: Bool?

    /// Imported rows held on screen for this visit. See
    /// `TodoListView.importHold`.
    @Binding var importHold: InboxImportHold

    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings
    /// Takes the window to another list. Absent in previews, where headings
    /// are plain text and a project row taps like any other.
    @Environment(ListNavigator.self) private var navigator: ListNavigator?

    /// This destination's rows, filtered and sorted by SQLite.
    ///
    /// The query carries the destination's `#Predicate` (see `TodoQueries`)
    /// rather than fetching every to-do in the store and narrowing it in the
    /// body. It stays a `@Query` rather than becoming a plain `context.fetch`
    /// because that is what keeps the list live: SwiftUI re-runs a `@Query`
    /// when the store changes, and a fetch in a computed property would go
    /// stale after every edit.
    ///
    /// The residual in-memory passes that no predicate can express — cycle
    /// filtering, and the `assignedDate ?? dueDate` ordering — are applied to
    /// this already-narrowed page in `filteredTodos`.
    @Query private var destinationTodos: [Todo]
    /// Every space, in display order.
    ///
    /// Sorted by SQLite rather than re-sorted at each use site. Deliberately
    /// *not* Focus-filtered: hiding a space from the sidebar says what the user
    /// is looking at now, not where work is allowed to be filed.
    @Query(TodoQueries.allSpacesDescriptor())
    private var spaces: [Space]

    /// This list's sort and grouping, newest first — see `ListViewOptions` for
    /// why there can be more than one row. A `@Query` so a change synced from
    /// another device rearranges the list without a relaunch.
    @Query private var viewOptionRows: [ListViewOptions]

    @Binding var selectedTodo: Todo?

    /// The window this list is in; see `TodoListView.windowID`.
    var windowID: UUID?

    /// Whether this list is on screen; see `TodoListView.isShowing`.
    var isShowing: Bool = true

    /// See `TodoListView.calendarDay`.
    var calendarDay: Date?

    /// Incremented by the app-wide create button. The list answers by adding a
    /// row here and focusing its title — see `createTodoInCurrentList`.
    ///
    /// A counter rather than a flag so two taps in a row both register; the
    /// button lives in `RootView` and has no way to know when this finished.
    var createRequest: Binding<Int>?

    /// A to-do the app just created somewhere else — Cmd+N, the create
    /// button's hold picker, a tap on a screen that is not a list — to be
    /// selected here with its title focused.
    ///
    /// Every list is handed the same one; only the list it was created for,
    /// and only while that list is on screen, claims it. See
    /// `RootView.reveal(_:in:)`. Cleared once claimed.
    var capturedTodo: Binding<CapturedTodo?>?

    /// Builds the row query from the destination and the resolved preference.
    ///
    /// A `@Query`'s descriptor is fixed at initialization, which is why the
    /// wrapper above gives this view an identity that changes whenever either
    /// input does — that is what recreates it, and rebuilds the query.
    init(
        destination: ListDestination,
        includeResolved: Bool,
        includeOverdue: Bool = true,
        showResolvedOverride: Binding<Bool?> = .constant(nil),
        showOverdueOverride: Binding<Bool?> = .constant(nil),
        importHold: Binding<InboxImportHold> = .constant(InboxImportHold()),
        selectedTodo: Binding<Todo?>,
        createRequest: Binding<Int>? = nil,
        capturedTodo: Binding<CapturedTodo?>? = nil,
        windowID: UUID? = nil,
        isShowing: Bool = true,
        calendarDay: Date? = nil
    ) {
        self.destination = destination
        self.includeResolved = includeResolved
        self.includeOverdue = includeOverdue
        self._showResolvedOverride = showResolvedOverride
        self._showOverdueOverride = showOverdueOverride
        self._importHold = importHold
        self._selectedTodo = selectedTodo
        self.createRequest = createRequest
        self.capturedTodo = capturedTodo
        self.windowID = windowID
        self.isShowing = isShowing
        self.calendarDay = calendarDay

        _destinationTodos = Query(
            TodoQueries.descriptor(
                for: destination,
                calendar: AppSettings.shared.calendar,
                includeResolved: includeResolved,
                includeOverdue: includeOverdue
            )
        )
        _viewOptionRows = Query(ListViewOptionsStore.descriptor(forKey: destination.optionsKey))
    }

    /// Set while waiting on the user's answer to the cascade prompt.
    @State private var pendingCascade: PendingCascade?
    /// Set while confirming a delete that would take other items with it.
    @State private var pendingDeletion: Todo?
    /// The to-do whose scheduling panel is open, from a leading swipe.
    @State private var schedulingTodo: Todo?
    /// True when the scheduling panel was opened from the keyboard, which is
    /// what earns it the typed-date field.
    @State private var schedulingFromKeyboard = false
    /// The to-do whose "move to" picker is open, from Cmd+M.
    @State private var movingTodo: Todo?
    /// The to-do whose recurrence panel is open, from the row's schedule chip
    /// or the context menu.
    @State private var repeatingTodo: Todo?

    /// The selected rows: one after a tap or an arrow key, several once more
    /// are added, none most of the time.
    ///
    /// Separate from `focusedTodoID`, which is text-field focus: a row can be
    /// selected without the caret being in its title, and that distinction is
    /// what lets Cmd+K toggle a row rather than typing into it.
    @State private var selection = TodoMultiSelection()
    /// The row the caret is in, title or notes.
    ///
    /// Settled a turn behind the two focus states rather than read from them:
    /// moving from a title to its notes leaves neither focused for a moment,
    /// and the row must not close and reopen in between.
    @State private var editingID: UUID?
    /// The row just created and still being typed into for the first time.
    ///
    /// On iOS it is put down once typing ends: creating a to-do is not a way
    /// of asking to select things.
    @State private var draftID: UUID?
    /// The new row that is still to take the caret.
    ///
    /// The list only builds rows near the screen, so one created past the end
    /// of it has no field to focus yet. The row takes the caret itself once it
    /// exists — see `TodoRow.wantsCaret` — and the list scrolls to it if need
    /// be.
    @State private var awaitingCaretID: UUID?
    /// Set while the bulk scheduling panel is open.
    @State private var isSchedulingSelection = false
    /// Set while the deadline panel is open over the selection.
    @State private var isSettingSelectionDeadline = false
    /// Set while the bulk "move to" picker is open.
    @State private var isMovingSelection = false
    /// Set while confirming a bulk delete.
    @State private var isConfirmingBulkDelete = false
    /// What the user has typed into the pull-down search field, if anything.
    @State private var searchText = ""

    /// How far a calendar page's events panel is folded away, moved by the
    /// list's scrolling. A reference this view never reads the fold from, so
    /// a frame of scrolling redraws the panel and not every row beneath it.
    @State private var eventsPanelFold = EventsPanelFold()
    /// What the events panel's events measure in full; see
    /// `CalendarEventsPanel.contentHeight`.
    @State private var eventsContentHeight: CGFloat = 0
    /// The height of the page the list fills, which caps the panel.
    @State private var listPageHeight: CGFloat = 0

    /// Set while this list's calendar is pushed on top of it.
    @State private var calendarRoute: CalendarRoute?

    /// The to-do the pushed calendar is editing.
    ///
    /// Separate from `selectedTodo` because the two are presented differently:
    /// a row picked in this list pushes a page, while a block picked on the
    /// calendar opens a sheet over it. See `todoDetailSheet(selection:)` for
    /// why the calendar cannot push — a second navigation destination for
    /// `Todo` in one stack presents from the root and drops the calendar.
    @State private var calendarSelectedTodo: Todo?

    /// Suggestion chips for whichever row's title has focus.
    @State private var suggestionModel = TitleSuggestionModel()
    /// Debounces the save and suggestion refresh behind title editing.
    @State private var titleEditTask: Task<Void, Never>?
    @State private var notesEditTask: Task<Void, Never>?
    /// The row whose title field is focused. There is no separate edit mode.
    @FocusState private var focusedTodoID: UUID?
    /// The row whose notes field is focused.
    @FocusState private var focusedNotesID: UUID?
    /// Whether the search field holds the keyboard, so Cmd+F can put it there.
    @FocusState private var isSearchFocused: Bool

    /// Whether the list pane itself holds the keyboard.
    ///
    /// `onKeyPress` only delivers to a *focused* view, and a `List` full of
    /// text fields never takes focus on its own — so without somewhere for the
    /// pane's own focus to live, the arrow keys were being dropped on the floor
    /// whenever the caret was not in a title. Selecting a row hands focus here,
    /// which is what makes the arrows work after a tap or a Cmd+F escape.
    @FocusState private var isListFocused: Bool

    @State private var importer = RemindersImporter.shared

    /// The day's calendar events, on a calendar day page. Always empty
    /// otherwise — see `TodoListView.calendarDay`.
    @State private var dayEvents: [CalendarEvent] = []

    private var store: TodoStore { TodoStore(context: context) }

    /// Whether this list is a page of the calendar's day pager.
    private var isCalendarPage: Bool { calendarDay != nil }

    /// Whether this list puts its items in the navigation bar.
    ///
    /// Always, for a list on a screen of its own — that is how it has always
    /// behaved. A calendar page only while it is the page in front: its
    /// neighbours are alive too, and each adding a Select button would put
    /// three of them in the bar.
    private var showsToolbar: Bool { !isCalendarPage || isShowing }

    /// Pending reminders only surface in the Inbox, which is where the spec
    /// says unorganized items collect — and not while searching, where the only
    /// rows on screen should be ones that matched.
    private var showsPendingReminders: Bool {
        destination == .inbox && !importer.pending.isEmpty && !isSearching
    }

    /// Split into the groups below rather than written as one chain.
    ///
    /// The modifiers this view needs are numerous enough that the whole chain
    /// as a single expression stopped type-checking in reasonable time — the
    /// compiler gave up on it outright. Each group is now its own function, so
    /// several small expressions are solved instead of one large one.
    ///
    /// Only the grouping is new: the modifiers keep the order they had, since
    /// each group wraps the one before it exactly as the chain did. Read the
    /// `.modifiedBy` calls top to bottom and the order is the original one.
    var body: some View {
        #if DEBUG && DEBUG_UI
        Self._printChanges()
        #endif
        // Resolved *once* per redraw, here at the top, and handed to everything
        // below that needs it.
        //
        // `visibleTodos` runs the destination's whole query chain — a SwiftData
        // fetch plus the residual in-memory passes — and `visibleRowOrder` runs
        // that chain *and* walks `nestedSubtasks` for every row it returns.
        // Each was a computed property, so every reference re-ran the whole
        // thing: the list content read one, and two separate `onChange`
        // observers read the other, which put three full query chains and a
        // `nestedSubtasks` pass per row into every single body evaluation.
        // During a scroll, where SwiftUI evaluates the body continuously, that
        // is what made the pane hang.
        let sections = visibleSections
        let rows = sections.flatMap(\.todos)
        let order = rowOrder(of: rows)
        return droppableList(sections, rows: rows)
            .modifiedBy(creationHandling)
            .modifiedBy(lifecycle)
            .modifiedBy { keyboardHandling($0, order: order) }
            .modifiedBy(presentations)
            .modifiedBy { multiSelectHandling($0, rows: rows, order: order) }
    }

    /// Answering the app-wide create button and Cmd+N, and the pushed calendar.
    private func creationHandling(_ content: some View) -> some View {
        content
            // The app-wide button asks; the list is what knows how to answer.
            //
            // Ignored while searching: the results are a filtered view, and
            // something created into it would vanish the moment it failed to match
            // what is still in the field.
            .onChange(of: createRequest?.wrappedValue) { _, _ in
                guard !isSearching else { return }
                // The list stays alive underneath its pushed calendar, so both
                // would answer the one button and a single tap would create two
                // to-dos. Whichever is on top is the one the user meant.
                guard !isShowingCalendar else { return }
                createTodoInCurrentList()
            }
            // Cmd+N created the to-do already, in the Inbox; this list only has to
            // put the caret in it. Unlike `createRequest` there is nothing to
            // create here — the shortcut works from tabs that have no list at all,
            // so `RootView` does the creating and hands the row over.
            .onChange(of: capturedTodo?.wrappedValue) { _, _ in claimCapturedTodo() }
            // The capture usually arrives together with the navigation that
            // shows this list, so the list may only now be coming on screen,
            // or only now be built at all.
            .onChange(of: isShowing) { _, showing in
                if showing { claimCapturedTodo() }
            }
            .onAppear { claimCapturedTodo() }
            // A calendar page leaves the title to the calendar, which names
            // the day above it. Applied or not for the life of the view, never
            // switched, so the list's identity does not depend on it.
            .applying(if: !isCalendarPage) {
                $0.navigationTitle(title)
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.large)
                #endif
            }
            .toolbar { if showsToolbar { toolbar } }
            // Pushed rather than presented: it is the same list seen another way,
            // so Back returns to the rows it was opened from.
            //
            // Not on a calendar page, which lives in a lazy pager — where
            // SwiftUI ignores a navigation destination — and is a day list,
            // which never offers a calendar of its own.
            .applying(if: !isCalendarPage) {
                $0.navigationDestination(item: $calendarRoute) { route in
                    CalendarView(
                        selectedTodo: $calendarSelectedTodo,
                        destination: route.destination,
                        createRequest: createRequest,
                        onShowList: { calendarRoute = nil },
                        windowID: windowID,
                        // The list underneath this one stands down while it is
                        // pushed — see `isShowingList` — so the calendar takes over
                        // the screen's commands, but only while the tab holding
                        // both is itself the one on screen.
                        isShowing: isShowing
                    )
                    .todoDetailSheet(selection: $calendarSelectedTodo)
                }
            }
            // Leaving the calendar takes its editor with it, so a sheet cannot
            // outlive the screen that raised it.
            .onChange(of: calendarRoute) { _, route in
                if route == nil { calendarSelectedTodo = nil }
            }
            // A calendar opened from one list has no meaning in the next.
            .onChange(of: destination) { _, _ in calendarRoute = nil }
    }

    /// Arrival and departure: what a list clears when it opens, closes, or is
    /// swapped for another.
    private func lifecycle(_ content: some View) -> some View {
        content
            // Visiting a list is what "viewing" means, so its dots clear on arrival.
            //
            // A calendar page counts as visited once it is the page in front:
            // the pager builds the days either side before anyone can see them.
            .task(id: ViewedTrigger(destination: destination, isVisible: !isCalendarPage || isShowing)) {
                guard !isCalendarPage || isShowing else { return }
                markVisibleAsViewed()
            }
            .task(id: dayEventsKey) { await loadDayEvents() }
            // Switching lists drops focus, so the keyboard never follows the user
            // to a screen they did not open it on. The query goes with it: a search
            // typed in one list has no meaning in the next.
            .onChange(of: destination) { _, _ in
                dropCaret()
                searchText = ""
            }
            // Any panel raised from this list closes with it.
            //
            // The list is rebuilt from scratch whenever the destination or the
            // resolved preference changes — that is what `QueryIdentity` is for —
            // and a sheet still on screen when that happens is orphaned: its
            // presenter is gone, so the close button, the Escape key, and every
            // action inside it stop doing anything, and the only way out is to
            // quit the app.
            //
            // Reached most easily through the panels themselves, which is why it
            // matters: pausing a series refiles it from Today into Anytime, and a
            // user following it there with the panel open would strand it.
            .onDisappear {
                repeatingTodo = nil
                schedulingTodo = nil
                movingTodo = nil
                if awaitingCaretID != nil { dropCaret() }
            }
            .onChange(of: focusedTodoID) { previous, current in
                handleFocusChange(from: previous, to: current)
                caretMoved(to: current)
            }
            // Only the one selected row can be edited, so the selection moving
            // on from a row ends that, however it moved.
            .onChange(of: selection.sole) { _, sole in
                if let editingID, editingID != sole { dropCaret() }
            }
            .onChange(of: focusedNotesID) { previous, current in
                handleNotesFocusChange(from: previous)
                caretMoved(to: current)
            }
    }

    /// Where the pane's own focus lives, and the keys it answers.
    private func keyboardHandling(_ content: some View, order: [UUID]) -> some View {
        content
            // The pane has to be focusable for `onKeyPress` to reach it at all; the
            // key handlers below are attached to this same view so they fire while
            // the list — rather than one of its title fields — holds the keyboard.
            .focusable()
            .focused($isListFocused)
            // The focus this takes is a plumbing detail — it exists so the arrow
            // keys have somewhere to land — and is not a thing the user selected.
            // On macOS the system drew it as a ring around the entire pane, so
            // tapping one row lit up the whole list along with it.
            .focusEffectDisabled()
            // Arrow keys move the selection whenever the caret is not in a text
            // field — in a field the arrows belong to the text, which is why this
            // defers rather than competing for them.
            .onKeyPress(.upArrow) { moveCursor(.up) }
            .onKeyPress(.downArrow) { moveCursor(.down) }
            // Escape puts the selection down, the same key that closes every
            // other transient thing in the app. See `handleEscape`.
            .onKeyPress(.escape) { handleEscape() ? .handled : .ignored }
            #if os(macOS)
            // AppKit can route Escape as `cancelOperation:` instead of a key
            // press; this catches it there. Whichever fires first consumes it.
            .onExitCommand { _ = handleEscape() }
            #endif
            // Return opens the selected row, matching a double-click.
            .onKeyPress(.return) {
                guard focusedTodoID == nil, focusedNotesID == nil, let todo = soleTodo else { return .ignored }
                showDetail(for: todo)
                return .handled
            }
            .keyboardCommands(
                isActive: isKeyboardTarget,
                isShowing: isShowingList,
                windowID: windowID
            ) { command in
                perform(command)
            }
            // Keeps the selection free of rows that have left as the list
            // changes underneath it.
            .onChange(of: order) { previous, current in
                #if os(macOS)
                // On a Mac a lone row that leaves — completed out of Today —
                // passes the selection on, so the arrow keys keep their place.
                selection.reconcile(with: current, previousOrder: previous)
                #else
                selection.reconcile(with: current)
                #endif
            }
    }

    /// The chips, sheets and dialogs raised from this list.
    private func presentations(_ content: some View) -> some View {
        content
            // Chips for the focused title field sit above the keyboard on iOS and
            // at the window bottom on macOS, the same as in the detail editor.
            .suggestionBar(suggestionModel.suggestions) { suggestion in
                guard let todo = focusedTodo else { return }
                suggestionModel.apply(suggestion, to: todo, context: context, store: store)
            }
            .confirmationDialog(
                cascadePrompt,
                isPresented: .init(
                    get: { pendingCascade != nil },
                    set: { if !$0 { pendingCascade = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let pending = pendingCascade {
                    Button(pending.confirmLabel) {
                        store.setStateCascading(pending.todo, to: pending.target)
                        pendingCascade = nil
                    }
                    if let alternate = pending.alternateSubtaskState {
                        Button(pending.alternateLabel) {
                            store.setStateCascading(
                                pending.todo,
                                to: pending.target,
                                subtaskState: alternate
                            )
                            pendingCascade = nil
                        }
                    }
                    Button("Keep Subtasks", role: .cancel) {
                        pendingCascade = nil
                    }
                }
            }
            .sheet(item: $schedulingTodo) { todo in
                SchedulePickerView(
                    todo: todo,
                    onPick: { date, hasTime in
                        // Through `schedule` rather than a bare `update`, so the
                        // move is undoable: this is the action that takes the row
                        // off the list the user is looking at.
                        store.schedule(todo, to: date, hasTime: hasTime)
                        schedulingTodo = nil
                    },
                    onPickWeek: { week in
                        // Same verb, same undo entry: the user is answering "when",
                        // and how precisely they answered does not change what a
                        // mistaken tap costs them.
                        store.schedule(todo, forWeek: week)
                        schedulingTodo = nil
                    },
                    onAddReminder: {
                        // The full reminder editor lives in the detail view.
                        schedulingTodo = nil
                        selectedTodo = todo
                    },
                    onDismiss: { schedulingTodo = nil },
                    onRepeat: {
                        // Handed over rather than stacked: two sheets deep on a
                        // phone leaves no room for the panel itself.
                        schedulingTodo = nil
                        DispatchQueue.main.async { repeatingTodo = todo }
                    },
                    acceptsTypedDate: schedulingFromKeyboard
                )
                .fittedPickerSheet()
            }
            .sheet(item: $repeatingTodo) { todo in
                RecurrencePickerView(
                    todo: todo,
                    onPick: { rule in
                        store.setRecurrence(rule, on: todo)
                        repeatingTodo = nil
                    },
                    onSetStatus: { status in
                        store.setRecurrenceStatus(status, on: todo)
                        repeatingTodo = nil
                    },
                    onDismiss: { repeatingTodo = nil }
                )
                .presentationDetents([.medium, .large])
            }
            .sheet(item: $movingTodo) { todo in
                MoveDestinationView(
                    todo: todo,
                    onPick: { destination in
                        apply(destination, to: todo)
                        movingTodo = nil
                    },
                    onDismiss: { movingTodo = nil }
                )
                .presentationDetents([.medium])
            }
            .confirmationDialog(
                deletePrompt,
                isPresented: .init(
                    get: { pendingDeletion != nil },
                    set: { if !$0 { pendingDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let todo = pendingDeletion {
                    Button("Delete", role: .destructive) {
                        store.delete(todo)
                        pendingDeletion = nil
                    }
                    Button("Cancel", role: .cancel) { pendingDeletion = nil }
                }
            }
            .multiSelectPanels(
                isScheduling: $isSchedulingSelection,
                isSettingDeadline: $isSettingSelectionDeadline,
                deadlineTodo: selectedTodos.count == 1 ? selectedTodos.first : nil,
                isMoving: $isMovingSelection,
                isConfirmingDelete: $isConfirmingBulkDelete,
                deletePrompt: bulkDeletePrompt,
                // Cmd+S over a selection earns the typed-date field for the same
                // reason it does over one row: typing is why the panel opened.
                schedulingAcceptsTypedDate: schedulingFromKeyboard,
                onPickDate: { date, hasTime in
                    withAnimation(Theme.Animation.listChange) {
                        store.schedule(selectedTodos, to: date, hasTime: hasTime)
                    }
                },
                onPickWeek: { week in
                    withAnimation(Theme.Animation.listChange) {
                        store.schedule(selectedTodos, forWeek: week)
                    }
                },
                onPickDeadline: { date, hasTime in
                    withAnimation(Theme.Animation.listChange) {
                        store.setDeadline(selectedTodos, to: date, hasTime: hasTime)
                    }
                },
                onPickDestination: { destination in
                    withAnimation(Theme.Animation.listChange) {
                        apply(destination, to: selectedTodos)
                    }
                },
                onConfirmDelete: performBulkDelete
            )
    }

    /// Whether the action bar is up: something is selected, or iOS's Select
    /// mode is on, and nobody is typing. While the caret is in a row the space
    /// at the bottom belongs to the keyboard and the suggestion chips.
    private var showsSelectionBar: Bool { selection.isActive && editingID == nil }

    /// Keeping the selection, its bar, and the shell in step.
    private func multiSelectHandling(_ content: some View, rows: [Todo], order: [UUID]) -> some View {
        content
            // A selection assembled in one list means nothing in the next, and the
            // bar would otherwise sit over rows it was never about.
            .onChange(of: destination) { _, _ in selection.clear() }
            // Tell the shell, so the floating create button gets out of the bar's
            // corner. See `MultiSelectPresence`.
            .onChange(of: showsSelectionBar) { _, shows in
                MultiSelectPresence.shared.setActive(shows)
            }
            // A list left with a selection still up — switching tabs, or the pane
            // being torn down — must not leave the button hidden behind it.
            .onDisappear { MultiSelectPresence.shared.setActive(false) }
            #if os(iOS)
            .toolbar {
                if showsToolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // A way in that does not need a row to start from, and the
                    // way back out of any selection.
                    Button {
                        if selection.isActive {
                            endSelection()
                        } else {
                            withAnimation(Theme.Animation.selection) { selection.beginExplicit() }
                        }
                    } label: {
                        Label(
                            selection.isActive ? "Done" : "Select",
                            systemImage: selection.isActive
                                ? "checkmark.circle.fill"
                                : "checklist"
                        )
                    }
                    .help("Select to-dos to act on")
                }
                }
            }
            #endif
    }

    /// The pane accepts drops too, so a to-do can be dragged from the Inbox
    /// panel onto whatever list is open without aiming at its sidebar row.
    ///
    /// Attached to the whole pane rather than to the rows: dropping *between*
    /// two rows is the same intent as dropping on the list, and a target that
    /// only covered the rows would leave the empty space below them dead.
    private func droppableList(_ sections: [ListSection], rows: [Todo]) -> some View {
        searchableList(sections, rows: rows)
            // No drop indicator line, and so no hover tracking to feed one.
            //
            // Drawing it needed a second `DropDelegate` layered over this
            // pane's `dropDestination`, purely to follow the pointer. On macOS
            // that delegate competes for the drag: whichever way it answered
            // `validateDrop`, a drag that crossed this list stopped reaching
            // the sidebar, so a to-do could no longer be dragged from a list
            // onto a project or space — the app's main way of filing work.
            // Reordering by dragging is a convenience; moving a to-do between
            // projects is not, and one cost the other.
            //
            // `TodoDropIndicator` and its tests are left in place: the
            // arithmetic is correct and worth keeping for a future attempt
            // that can track the pointer without a competing drop target.
            .todoDropTarget(destination, store: store)
            // The bar goes over the whole pane, so it stays put while the list
            // scrolls underneath it.
            .multiSelectBar(isPresented: showsSelectionBar) { multiSelectBar(rows: rows) }
    }

    /// The list, plus its search field.
    ///
    /// `searchable` is attached here rather than to the `ZStack` in `body`: the
    /// floating create button is the ZStack's other child, and hanging the
    /// field off the stack leaves the revealed search bar unable to take focus.
    /// Bound to the scroll view directly it behaves normally, and the
    /// pull-down gesture has the right scroll view to attach to.
    private func searchableList(_ sections: [ListSection], rows: [Todo]) -> some View {
        listContent(sections, rows: rows)
            // Hidden by default and revealed by pulling the list down, so the
            // field costs nothing until it is wanted.
            //
            // Not on a calendar page: its neighbours in the pager would each
            // attach a field to the one navigation bar they share.
            .applying(if: !isCalendarPage) {
                $0.pullDownSearchable(
                    text: $searchText,
                    prompt: searchPrompt,
                    isFocused: $isSearchFocused
                )
            }
    }

    @ViewBuilder
    private func listContent(_ sections: [ListSection], rows: [Todo]) -> some View {
        if showsEventsPanel {
            // A calendar page's events, above its to-dos, the way Calendar's
            // list of a day reads — but in a panel of their own that stops
            // growing at a quarter of the page and scrolls past that, so the
            // to-dos the list is for stay on screen however busy the day is.
            //
            // Laid over the top of the list rather than above it, with the
            // rows starting where the panel ends, so it can fold away point
            // for point as the user scrolls into the to-dos and come back the
            // same way — the way Safari's toolbar gives the page the screen —
            // without the list changing size under their finger.
            self.rows(sections, visibleTodos: rows)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .overlay(alignment: .top) {
                    FoldingEventsPanel(
                        events: dayEvents,
                        maxHeight: eventsPanelMaxHeight,
                        horizontalInset: Theme.Metrics.listContentMargin + rowInsets.leading,
                        contentHeight: $eventsContentHeight,
                        fold: eventsPanelFold
                    )
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    listPageHeight = height
                }
        } else {
            self.rows(sections, visibleTodos: rows)
        }
    }

    /// The most of a calendar page its events panel takes.
    private static let eventsPanelShare: CGFloat = 0.25

    /// Whether this list shows a calendar day's events above its rows.
    private var showsEventsPanel: Bool { !dayEvents.isEmpty && !isSearching }

    private var eventsPanelMaxHeight: CGFloat {
        listPageHeight * Self.eventsPanelShare
    }

    /// How tall the events panel is with nothing folded away.
    private var eventsPanelFullHeight: CGFloat {
        CalendarEventsPanel.fullHeight(
            contentHeight: eventsContentHeight,
            maxHeight: eventsPanelMaxHeight
        )
    }

    /// Room left at the top of the rows for the events panel laid over them,
    /// its divider included.
    private var eventsPanelInset: CGFloat {
        showsEventsPanel ? eventsPanelFullHeight + 1 : 0
    }

    #if os(macOS)
    private let rowInsets = EdgeInsets(top: 8, leading: 5, bottom: 8, trailing: 5)
    #else
    private let rowInsets = EdgeInsets(top: 3, leading: 5, bottom: 3, trailing: 5)
    #endif
    
    @ViewBuilder
    private func rows(_ sections: [ListSection], visibleTodos: [Todo]) -> some View {
        let marks = selectionMarks(in: sections)
        // Resolved once here rather than per row: it is what a drag starting
        // on any selected row carries.
        let selected = selectedTodos(in: visibleTodos)
        if visibleTodos.isEmpty && isSearching {
            SearchEmptyState(query: searchText, scopeDescription: searchScopeDescription)
                .padding(.top, eventsPanelInset)
        } else if visibleTodos.isEmpty && !showsPendingReminders {
            // The project's own dates still belong on screen when it has no
            // to-dos yet: an empty project with a deadline is exactly the case
            // where the deadline is worth seeing.
            VStack(spacing: 0) {
                projectMetadataHeader
                    .padding(.horizontal)
                emptyState
            }
            .padding(.top, eventsPanelInset)
        } else {
            ScrollViewReader { proxy in
            List {
                // What the project itself is scheduled for, above the work it
                // holds. Shown only for a project — the cross-cutting lists are
                // date rules rather than things with dates of their own.
                if datedProject != nil {
                    projectMetadataHeader
                        .listRowInsets(rowInsets)
                        .listRowSeparator(.hidden)
                }

                // Waiting in the Reminders app, not yet copied here.
                if showsPendingReminders {
                    Section {
                        ForEach(importer.pending) { reminder in
                            PendingReminderRow(reminder: reminder) {
                                withAnimation(Theme.Animation.listChange) {
                                    if let imported = importer.importReminder(id: reminder.id, into: context) {
                                        importHold.hold([imported])
                                    }
                                }
                            }
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                        }
                    } header: {
                        PendingRemindersHeader(count: importer.pending.count) {
                            withAnimation(Theme.Animation.listChange) {
                                importHold.hold(importer.importAll(into: context).importedIDs)
                            }
                        }
                    }
                }

                ForEach(sections) { section in
                    if let title = section.title {
                        Section {
                            ForEach(section.todos) { todo in todoRow(todo, marks: marks, selected: selected) }
                        } header: {
                            ListSectionHeader(
                                title: title,
                                symbolName: section.symbolName,
                                colorHex: section.colorHex,
                                count: section.todos.count,
                                onOpen: openAction(for: section)
                            )
                        }
                    } else {
                        ForEach(section.todos) { todo in todoRow(todo, marks: marks, selected: selected) }
                    }
                }
                // No `onMove`. It is SwiftUI's own reordering gesture, and on
                // macOS it claims the drag as soon as the pointer moves inside
                // the list — drawing the insertion line and keeping the session
                // for itself. A drag that started in the list could then never
                // reach the sidebar, so a to-do could not be filed into a
                // project or space, which is the more valuable of the two.
                //
                // The rows stay draggable through `todoDraggable`, and every
                // destination accepts them through `todoDropTarget`.
                
                Spacer()
                    .frame(width: 50, height: 400)

            }
            .onScrollPhaseChange { oldPhase, newPhase in
                // Scrolling away takes the caret out of its row. The selection
                // stays: scrolling is how the next row to add is reached.
                if newPhase == .decelerating { dropCaret() }
                // Let go part-way, the panel finishes the move it was making.
                if newPhase == .idle {
                    eventsPanelFold.settle(fullHeight: eventsPanelFullHeight)
                }
            }
            // Measured from the top of the rows, insets included, so 0 is the
            // list resting at its top.
            .onScrollGeometryChange(for: ListScrollPosition.self) { geometry in
                ListScrollPosition(
                    offset: geometry.contentOffset.y + geometry.contentInsets.top,
                    maxOffset: geometry.contentSize.height
                        + geometry.contentInsets.top + geometry.contentInsets.bottom
                        - geometry.containerSize.height
                )
            } action: { old, new in
                guard showsEventsPanel else { return }
                eventsPanelFold.scrolled(from: old, to: new, fullHeight: eventsPanelFullHeight)
            }
            .listStyle(.plain)
            // A plain list on macOS draws flush to the pane edges, which puts
            // the checkboxes hard against the sidebar divider. The inset gives
            // the rows the same margin AppKit lists have.
            .contentMargins(
                .horizontal,
                Theme.Metrics.listContentMargin,
                for: .scrollContent
            )
            .contentMargins(.top, 10 + eventsPanelInset, for: .scrollContent)
            .contentMargins(.top, eventsPanelInset, for: .scrollIndicators)
            // Swiping down over the list dismisses the keyboard raised by
            // inline title editing.
            .scrollDismissesKeyboard(.interactively)
            .animation(Theme.Animation.listChange, value: visibleTodos.map(\.uuid))
            .task(id: awaitingCaretID) { await revealDraft(with: proxy) }
            }
            // The coordinate space these are measured against is declared in
            // `droppableList`, alongside the drop target that reports the
            // pointer, so both sides share an origin.
        }
    }

    /// One top-level row, with its nested subtasks and swipe actions.
    @ViewBuilder
    private func todoRow(_ todo: Todo, marks: [UUID: SelectionMark], selected: [Todo]) -> some View {
        let subtasks = nestedSubtasks(of: todo)
        VStack(spacing: 0) {
            TodoRow(
                todo: todo,
                showsSpace: showsSpaceBadge,
                // Deliberately not `selectedTodo`: that binding *presents the
                // editor* — it pushes the detail page on iOS and opens the
                // popover on macOS.
                isSelected: selection.contains(todo.uuid),
                isSoleSelection: selection.sole == todo.uuid,
                isEditing: editingID == todo.uuid,
                wantsCaret: awaitingCaretID == todo.uuid,
                showsSelectionCircle: showsSelectionCircles,
                selectionMark: marks[todo.uuid] ?? SelectionMark(),
                onToggle: { _ in handleToggle(todo) },
                onSelectState: { handleSetState(todo, to: $0) },
                onTitleChange: { handleTitleChange($0, for: todo) },
                onNotesChange: { _ in store.save() },
                menu: { AnyView(rowMenu(for: todo)) },
                onSubmitTitle: { createTodoAfterSubmit(from: todo) },
                onShowDetail: { _ in showDetail(for: todo) },
                onEditRecurrence: { openRecurrence(for: $0) },
                focusedTodoID: $focusedTodoID,
                focusedNotesID: $focusedNotesID
            )
            .modifiedBy {
                swipeToSelect($0, todo: todo, verticalBleed: EdgeInsets(
                    top: rowInsets.top, leading: 0,
                    bottom: subtasks.isEmpty ? rowInsets.bottom : 0, trailing: 0
                ))
            }
            // The tap that selects a row is attached here rather than inside
            // the row, which captures no taps of its own: only the list knows
            // what else is selected, and so what a tap means.
            .contentShape(Rectangle())
            .todoSelectionGesture(
                isSelecting: showsSelectionBar,
                onPlainTap: { handleRowTap(todo) },
                onToggle: { toggleSelection(of: todo) },
                onExtend: { extendSelection(to: todo) }
            )
            // A row in any list can be dragged to any other list,
            // to a space or project in the sidebar, or onto the
            // calendar. Suppressed while the row has the
            // caret, where a press belongs to the text field —
            // see `TodoDraggableModifier`. A selected row lifts
            // the whole selection with it.
            .todoDraggable(todo, group: selected, isEnabled: editingID != todo.uuid)
            // On macOS the editor opens as a popover pointing at
            // this row; on iOS this is a no-op and the detail page
            // is pushed instead.
            .todoDetailPopover(for: todo, selection: $selectedTodo)

            // Subtasks nest under their parent rather than
            // appearing as separate top-level rows — except in the
            // Logbook, which lists finished work flat, so nesting
            // would show a completed subtask twice.
            ForEach(subtasks) { subtask in
                TodoRow(
                    todo: subtask,
                    showsSpace: false,
                    isSelected: selection.contains(subtask.uuid),
                    isSoleSelection: selection.sole == subtask.uuid,
                    isEditing: editingID == subtask.uuid,
                    wantsCaret: awaitingCaretID == subtask.uuid,
                    showsSelectionCircle: showsSelectionCircles,
                    selectionMark: marks[subtask.uuid] ?? SelectionMark(),
                    onToggle: { _ in handleToggle(subtask) },
                    onSelectState: { handleSetState(subtask, to: $0) },
                    onTitleChange: { _ in },
                    onNotesChange: { _ in },
        //                                onTitleChange: { print("title change"); handleTitleChange($0, for: subtask) },
        //                                onNotesChange: { print("notes change"); handleNotesChange(for: $0) },
                    menu: { AnyView(rowMenu(for: subtask)) },
                    // Return inside a project adds another subtask
                    // to the same parent.
                    onSubmitTitle: { addSubtaskAfterSubmit(to: todo) },
                    onShowDetail: { _ in showDetail(for: subtask) },
                    onEditRecurrence: { openRecurrence(for: $0) },
                    focusedTodoID: $focusedTodoID,
                    focusedNotesID: $focusedNotesID
                )
                .modifiedBy {
                    swipeToSelect($0, todo: subtask, verticalBleed: EdgeInsets(
                        top: 0, leading: 0,
                        bottom: subtask.uuid == subtasks.last?.uuid ? rowInsets.bottom : 0, trailing: 0
                    ))
                }
                .padding(.leading, 28)
                .contentShape(Rectangle())
                .todoSelectionGesture(
                    isSelecting: showsSelectionBar,
                    onPlainTap: { handleRowTap(subtask) },
                    onToggle: { toggleSelection(of: subtask) },
                    onExtend: { extendSelection(to: subtask) }
                )
                // Dragging a subtask out is how it leaves its
                // parent — the drop destinations already detach it,
                // so this is the gesture for promoting work out of
                // a project as well as for scheduling it.
                .todoDraggable(subtask, group: selected, isEnabled: editingID != subtask.uuid)
                .todoDetailPopover(for: subtask, selection: $selectedTodo)
            }
        }
        .listRowInsets(
            rowInsets
        )
        .listRowSeparator(.hidden)
        #if os(macOS)
        // On iOS the trailing swipe selects, and deletes only when it is
        // carried all the way — see `swipeToSelect`.
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                requestDelete(todo)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        #endif
        // Leading swipe schedules, which is the most common edit
        // after creating something.
        //
        // Not on a calendar page, for the reason swipe-to-select is off there:
        // sideways is the pager's. "When" is still in the row's menu.
        .swipeActions(edge: .leading) {
            if !isCalendarPage {
                Button {
                    dropCaret()
                    schedulingTodo = todo
                } label: {
                    Label("When", systemImage: "calendar")
                }
                .tint(.blue)
            }
        }
    }

    // MARK: Swipe to select

    /// Whether rows show the circle that a tap fills or empties. iOS only: a
    /// Mac says it with the modifier keys.
    private var showsSelectionCircles: Bool {
        #if os(iOS)
        showsSelectionBar
        #else
        false
        #endif
    }

    /// Each row's place in a run of selected rows. Empty with nothing selected.
    ///
    /// Worked out per section: a header between two selected rows breaks the
    /// run, so they are drawn as two blocks rather than one spanning it.
    private func selectionMarks(in sections: [ListSection]) -> [UUID: SelectionMark] {
        guard selection.isActive else { return [:] }
        var marks: [UUID: SelectionMark] = [:]
        // How far a row's tint reaches sideways: nearly to the list's edge,
        // past the row's own inset.
        let side: CGFloat = rowInsets.leading - 3
        for section in sections {
            var lines: [(id: UUID, bleed: EdgeInsets)] = []
            for todo in section.todos {
                let subtasks = nestedSubtasks(of: todo)
                // A parent and its subtasks share one list row, stacked with
                // no gap, so only the outer edges of that row have an inset
                // for the tint to cover.
                lines.append((todo.uuid, EdgeInsets(
                    top: rowInsets.top,
                    leading: side,
                    bottom: subtasks.isEmpty ? rowInsets.bottom : 0,
                    trailing: side
                )))
                for (index, subtask) in subtasks.enumerated() {
                    lines.append((subtask.uuid, EdgeInsets(
                        top: 0,
                        // Back out past the subtask's indent, so a picked
                        // subtask lines up with a picked parent.
                        leading: side + 28,
                        bottom: index == subtasks.count - 1 ? rowInsets.bottom : 0,
                        trailing: side
                    )))
                }
            }
            for (index, line) in lines.enumerated() {
                let joinsAbove = index > 0 && selection.contains(lines[index - 1].id)
                let joinsBelow = index + 1 < lines.count && selection.contains(lines[index + 1].id)
                var bleed = line.bleed
                // The list leaves a little more between rows than their insets
                // — a seam the two tints would otherwise show either side of.
                // Reached over only where the neighbour is picked too, and only
                // across a gap between rows rather than within one.
                if joinsAbove && bleed.top > 0 { bleed.top += Self.rowSeam }
                if joinsBelow && bleed.bottom > 0 { bleed.bottom += Self.rowSeam }
                marks[line.id] = SelectionMark(
                    joinsAbove: joinsAbove,
                    joinsBelow: joinsBelow,
                    bleed: bleed
                )
            }
        }
        return marks
    }

    /// How much further apart the list draws two rows than their insets say.
    private static let rowSeam: CGFloat = 3

    /// The trailing swipe. A no-op on macOS, which keeps the system's
    /// swipe-to-delete.
    @ViewBuilder
    private func swipeToSelect(_ row: some View, todo: Todo, verticalBleed: EdgeInsets) -> some View {
        #if os(iOS)
        let id = todo.uuid
        row
            .todoSwipeToSelect(
                // Off on a calendar page, where a sideways swipe moves to the
                // next day — see `TodoListView.calendarDay`.
                isEnabled: editingID != id && !isCalendarPage,
                verticalBleed: verticalBleed,
                onSelect: { swipeSelect(todo) },
                // Straight to the store, with no confirmation even for a
                // parent: the swipe had to go all the way across, and the
                // delete — subtasks included — is one Undo away.
                onDelete: { withAnimation(Theme.Animation.listChange) { store.delete(todo) } }
            )
        #else
        row
        #endif
    }

    #if os(iOS)
    /// A swipe let go past the select threshold: flip the row.
    private func swipeSelect(_ todo: Todo) {
        dropCaret()
        withAnimation(Theme.Animation.selection) {
            selection.swipe(todo.uuid, in: visibleRowOrder)
        }
    }
    #endif

    /// The "nothing here" screen.
    ///
    /// Explicitly stretched to fill the pane. `ContentUnavailableView` sizes
    /// itself to its content, and the create button is an overlay aligned to
    /// this view's frame — so without the stretch the button pinned itself to
    /// the bottom-right of the *message*, leaving it floating mid-pane instead
    /// of in the corner of the window.
    private var emptyState: some View {
        ContentUnavailableView {
            Label(emptyTitle, systemImage: destination.symbolName)
        } description: {
            Text(emptyMessage)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .secondaryAction) {
            Toggle(isOn: Binding(
                get: { includeResolved },
                set: { showResolvedOverride = $0 }
            )) {
                Label(
                    includeResolved ? "Hide Completed" : "Show Completed",
                    systemImage: includeResolved ? "eye.slash" : "eye"
                )
            }
            .help(
                includeResolved
                ? "Hide completed items in this list"
                : "Show completed items in this list"
            )
        }
        // Only the lists that reach backwards in time can hide anything,
        // so the switch is offered only there. On Anytime or a project it
        // would be a control that visibly does nothing.
        if showsOverdueToggle {
            ToolbarItem(placement: .secondaryAction) {
                Toggle(isOn: Binding(
                    get: { includeOverdue },
                    set: { showOverdueOverride = $0 }
                )) {
                    Label(
                        includeOverdue ? "Hide Overdue" : "Show Overdue",
                        systemImage: includeOverdue
                        ? "calendar.badge.minus"
                        : "calendar.badge.exclamationmark"
                    )
                }
                .help(
                    includeOverdue
                    ? "Hide work dated before today"
                    : "Show work dated before today"
                )
            }
        }
        if offersArrangement {
            ToolbarItem(placement: .secondaryAction) {
                Menu {
                    Picker("Sort By", selection: Binding(
                        get: { listSort },
                        set: { newValue in
                            withAnimation(Theme.Animation.listChange) {
                                optionsStore.setSort(newValue, for: destination)
                            }
                        }
                    )) {
                        ForEach(ListSort.allCases, id: \.self) { option in
                            Label(option.label, systemImage: option.symbolName).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Sort By", systemImage: "arrow.up.arrow.down")
                }
                .help("Choose how this list is sorted")
            }
            ToolbarItem(placement: .secondaryAction) {
                Menu {
                    Picker("Group By", selection: Binding(
                        get: { listGrouping },
                        set: { newValue in
                            withAnimation(Theme.Animation.listChange) {
                                optionsStore.setGrouping(newValue, for: destination)
                            }
                        }
                    )) {
                        ForEach(availableGroupings, id: \.self) { option in
                            Label(option.label, systemImage: option.symbolName).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Group By", systemImage: "rectangle.3.group")
                }
                .help("Choose how this list is grouped")
            }
        }
        // A project's own title, dates and place are edited on its detail
        // page. Reaching it from here matters because the sidebar row and
        // this list both navigate to the project's *contents*: without
        // this, the only way to change a project was to find it as a row in
        // some other list.
        if let project = currentProject {
            ToolbarItem(placement: .secondaryAction) {
                Button {
                    showDetail(for: project)
                } label: {
                    Label("Edit Project…", systemImage: "slider.horizontal.3")
                }
                .help("Edit this project's title, dates, and place")
                // The project is not one of the rows below, so no row can
                // anchor its popover on macOS. The button that opens it
                // does instead; on iOS this is a no-op and the detail page
                // is pushed as usual.
                .todoDetailPopover(for: project, selection: $selectedTodo)
            }
        }
        // Only spaces and projects get one: the cross-cutting lists are
        // already covered by the Calendar tab, which shows the same days
        // unscoped, so a second entry point onto it would just be a
        // duplicate.
        if showsCalendarButton {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    // Focus belongs to the calendar now; a caret left in a
                    // row's title would keep the keyboard up over the grid.
                    dropCaret()
                    calendarRoute = CalendarRoute(destination: destination)
                } label: {
                    Label("Calendar", systemImage: "calendar")
                }
                .help("Show \(title) on a calendar")
            }
        }
        
    }

    /// Create a to-do belonging to the list currently on screen, and put the
    /// cursor in its title.
    ///
    /// The scheduling context comes from the destination, so a to-do added from
    /// Today is scheduled for today and one added inside a project belongs to
    /// that project — rather than everything landing in the Inbox.
    @discardableResult
    private func createTodoInCurrentList() -> Todo {
        let created = store.createTodo(in: destination, calendar: settings.calendar)
        beginDraft(created.uuid)
        return created
    }

    /// Take a to-do created elsewhere for this list, and put the caret in it.
    ///
    /// Only while the list is on screen: focusing a field in a tab nobody can
    /// see does nothing, and the capture would be spent on it. Whatever stands
    /// between the user and the row goes — a search that might not match a
    /// blank title, and the list's pushed calendar.
    private func claimCapturedTodo() {
        guard let captured = capturedTodo?.wrappedValue,
              captured.destination == destination,
              isShowing, !isCalendarPage
        else { return }
        capturedTodo?.wrappedValue = nil
        searchText = ""
        calendarRoute = nil
        beginDraft(captured.id)
    }

    /// Put the caret in a row just created.
    ///
    /// The selection moves with it: a row's title only takes the keyboard while
    /// it is the one row selected, so focusing any other swallowed everything
    /// typed into it.
    private func beginDraft(_ id: UUID) {
        selection.clear()
        selection.select(id)
        draftID = id
        // Ahead of the focus change, so the bar never flashes up first.
        editingID = id
        // One still waiting gives way to this one, and would be left blank.
        let overtaken = awaitingCaretID
        awaitingCaretID = id
        if let overtaken, overtaken != id { finishEditing(overtaken) }
    }

    /// The caret arrived in a row, or left one.
    private func caretMoved(to id: UUID?) {
        guard let id else {
            // A turn later, for the reason `editingID` gives.
            DispatchQueue.main.async {
                guard focusedTodoID == nil, focusedNotesID == nil,
                      awaitingCaretID == nil
                else { return }
                editingEnded()
            }
            return
        }
        editingID = id
        awaitingCaretID = nil
        // Typing in a row is also a way of choosing it. Without this, Cmd+K
        // after clicking into a title would act on whatever was selected last.
        if selection.sole != id { selection.select(id) }
        if draftID != id { draftID = nil }
    }

    private func editingEnded() {
        editingID = nil
        // A row abandoned before it ever had the caret has no focus change to
        // discard it on, and would be left behind blank.
        if let abandoned = awaitingCaretID {
            awaitingCaretID = nil
            finishEditing(abandoned)
        }
        #if os(iOS)
        if let draftID, selection.sole == draftID {
            withAnimation(Theme.Animation.selection) { selection.clear() }
        }
        #endif
        draftID = nil
    }

    /// Scroll to a new row that is too far off screen to have been built.
    ///
    /// Given a moment first: a row already on screen takes the caret in that
    /// time, and the list is left where it is.
    private func revealDraft(with proxy: ScrollViewProxy) async {
        guard let id = awaitingCaretID else { return }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, awaitingCaretID == id,
              let todo = TodoQueries.todo(uuid: id, in: context)
        else { return }
        // A nested subtask is drawn inside its parent's row.
        let row = visibleTodos.first { top in
            top.uuid == id || nestedSubtasks(of: top).contains { $0.uuid == id }
        }
        proxy.scrollTo((row ?? todo).id, anchor: .center)
    }

    /// Take the caret out of whichever row has it.
    ///
    /// Ends the editing at once, rather than leaving it to the focus change:
    /// that does not always arrive when the field goes away with the caret.
    private func dropCaret() {
        focusedTodoID = nil
        focusedNotesID = nil
        if editingID != nil { editingEnded() }
    }

    /// Create the next to-do after Return, once the field has committed.
    ///
    /// Moving focus in the same runloop pass as `onSubmit` drops the keystroke
    /// still in flight — the last character typed before Return never reaches
    /// the binding. Deferring by one turn lets it land first.
    private func createTodoAfterSubmit(from todo: Todo) {
        DispatchQueue.main.async {
            store.save()
            createTodoInCurrentList()
        }
    }

    /// Same deferral for a subtask created with Return inside a project.
    private func addSubtaskAfterSubmit(to parent: Todo) {
        DispatchQueue.main.async {
            store.save()
            let subtask = store.addSubtask(to: parent)
            beginDraft(subtask.uuid)
        }
    }

    /// Raise the recurrence panel, dropping focus so the keyboard does not sit
    /// over it.
    private func openRecurrence(for todo: Todo) {
        dropCaret()
        repeatingTodo = todo
    }

    /// A plain tap on a row.
    ///
    /// On iOS this is the tap that starts a selection: from then on every tap
    /// adds or removes a row — see `TodoSelectionGesture`. On a Mac it selects
    /// this row alone, and clicking the row already selected opens its detail.
    ///
    /// A tap that lands on the title field never arrives here: the field is an
    /// inner control and takes its own taps, so typing in the selected row is
    /// unaffected by this. Only taps that missed every control reach the row.
    ///
    /// A project is a list of its own, so tapping one goes there instead. Its
    /// details are in the row's menu and on the project's own screen.
    private func handleRowTap(_ todo: Todo) {
        if todo.isProject, navigator != nil {
            open(.project(todo.uuid))
            return
        }
        #if os(macOS)
        if selection.sole == todo.uuid {
            showDetail(for: todo)
            return
        }
        #endif
        dropCaret()
        withAnimation(Theme.Animation.selection) { selection.select(todo.uuid) }
        takeKeyboard()
    }

    /// What tapping a section's heading does: go to the project or space it
    /// names. `nil` where it names neither, or names the list already open —
    /// a space grouped by place has a heading for its own loose rows.
    private func openAction(for section: ListSection) -> (() -> Void)? {
        guard navigator != nil, let target = section.destination, target != destination
        else { return nil }
        return { open(target) }
    }

    /// Leave for another list, putting down whatever was in hand here.
    private func open(_ target: ListDestination) {
        endSelection()
        navigator?.open(target)
    }

    /// Open the detail view, dropping focus so the keyboard does not follow.
    private func showDetail(for todo: Todo) {
        dropCaret()
        selectedTodo = todo
    }

    // MARK: Keyboard

    /// Hand the keyboard to the list pane, which is what lets the arrow keys
    /// continue from the row just tapped. Without it nothing is listening for
    /// them until something else happens to focus the list.
    private func takeKeyboard() {
        isListFocused = true
    }

    /// Escape from the list pane: put the selection down.
    ///
    /// The row's own fields answer Escape first and only drop the caret, so
    /// from a title it is one press to stop typing and a second to deselect
    /// the row. Returns whether there was anything to drop.
    private func handleEscape() -> Bool {
        guard selection.isActive || editingID != nil else { return false }
        endSelection()
        return true
    }

    // MARK: Selection

    /// Add or remove one row — Cmd-click, or a tap once iOS has a selection.
    private func toggleSelection(of todo: Todo) {
        // The caret is in one row, and this is about several.
        dropCaret()
        withAnimation(Theme.Animation.selection) {
            selection.apply(.toggle, to: todo.uuid, in: visibleRowOrder)
        }
        takeKeyboard()
    }

    /// Shift-click: select from the anchor to this row.
    private func extendSelection(to todo: Todo) {
        dropCaret()
        withAnimation(Theme.Animation.selection) {
            selection.apply(.extend, to: todo.uuid, in: visibleRowOrder)
        }
        takeKeyboard()
    }

    /// Put the selection down: the Done button, and Escape.
    private func endSelection() {
        dropCaret()
        withAnimation(Theme.Animation.selection) { selection.clear() }
    }

    /// The selected to-dos, in the order they are drawn.
    ///
    /// Ordered rather than handed over as a set, so that actions which care
    /// about order — duplicating, which inserts each copy after its original —
    /// produce a result that matches what the user was looking at.
    private var selectedTodos: [Todo] {
        // The guard first, so nothing selected costs nothing: `visibleTodos` is
        // a whole query chain, and as an argument it would be evaluated before
        // the callee could decline to use it.
        guard selection.count > 0 else { return [] }
        return selectedTodos(in: visibleTodos)
    }

    /// The same, over rows the caller has already resolved.
    private func selectedTodos(in rows: [Todo]) -> [Todo] {
        guard selection.count > 0 else { return [] }
        var byID: [UUID: Todo] = [:]
        for todo in rows {
            byID[todo.uuid] = todo
            for subtask in nestedSubtasks(of: todo) {
                byID[subtask.uuid] = subtask
            }
        }
        return rowOrder(of: rows).compactMap { id in
            selection.contains(id) ? byID[id] : nil
        }
    }

    /// The bar along the bottom.
    ///
    /// With one row selected its buttons do what the same commands in the row's
    /// own menu do, which ask about subtasks and offer a repeat. With several
    /// they use the bulk verbs.
    private func multiSelectBar(rows: [Todo]) -> MultiSelectBar {
        let selected = selectedTodos(in: rows)
        let sole = selected.count == 1 ? selected.first : nil
        return MultiSelectBar(
            count: selected.count,
            allResolved: !selected.isEmpty && selected.allSatisfy { $0.state.isResolved },
            allProjects: !selected.isEmpty && selected.allSatisfy(\.isProject),
            spaces: spaces,
            onToggleAll: {
                if let sole { return handleToggle(sole) }
                withAnimation(Theme.Animation.listChange) { store.toggleAll(selected) }
            },
            onSetState: { state in
                if let sole { return handleSetState(sole, to: state) }
                withAnimation(Theme.Animation.listChange) { store.setState(selected, to: state) }
            },
            onSchedule: {
                // A tap on When is not the keyboard route in, so the panel opens
                // without the typed-date field even if Cmd+S opened it earlier.
                schedulingFromKeyboard = false
                if let sole {
                    schedulingTodo = sole
                } else {
                    isSchedulingSelection = true
                }
            },
            // One path for one row or many: a deadline has no repeat or reminder
            // rows to hand a single to-do, so the bulk panel and verb serve both.
            onDeadline: { isSettingSelectionDeadline = true },
            onMove: {
                if let sole {
                    movingTodo = sole
                } else {
                    isMovingSelection = true
                }
            },
            onMoveToSpace: { space in
                withAnimation(Theme.Animation.listChange) { store.move(selected, toSpace: space) }
            },
            onDuplicate: duplicateSelection,
            onSetIsProject: { promoted in
                withAnimation(Theme.Animation.listChange) {
                    store.setIsProject(selected, promoted)
                }
            },
            onDelete: {
                if let sole { return requestDelete(sole) }
                requestBulkDelete()
            },
            onSelectAll: selectAllRows,
            onDone: endSelection
        )
    }

    /// Delete the selection, asking first when it takes more with it.
    ///
    /// The same rule as the single-row delete: rows with nothing attached go
    /// straight away, since retyping one is cheaper than a dialog. A selection
    /// that would take subtasks down with it is worth a question, because the
    /// count of what actually goes is not visible from the rows.
    private func requestBulkDelete() {
        let selected = selectedTodos
        guard !selected.isEmpty else { return }

        if selected.allSatisfy({ $0.subtaskList.isEmpty }) {
            performBulkDelete()
        } else {
            isConfirmingBulkDelete = true
        }
    }

    private func performBulkDelete() {
        let selected = selectedTodos
        dropCaret()
        withAnimation(Theme.Animation.listChange) {
            store.delete(selected)
            selection.clear()
        }
    }

    /// Names what a bulk delete would take, including the subtasks that go
    /// with it — the part the rows on screen do not show.
    private var bulkDeletePrompt: String {
        let selected = selectedTodos
        let extra = selected.reduce(0) { $0 + $1.descendants.count }
        let rows = selected.count == 1 ? "1 to-do" : "\(selected.count) to-dos"
        guard extra > 0 else {
            return "Delete \(rows)? This cannot be undone."
        }
        let noun = extra == 1 ? "subtask" : "subtasks"
        return "Deleting \(rows) also deletes \(extra) \(noun). This cannot be undone."
    }

    /// Every row the arrow keys can land on, parents and their nested subtasks
    /// in the order they are drawn.
    ///
    /// Built from the same composition the list renders, so they walk
    /// exactly what is on screen — including a subtask nested under its parent,
    /// which is a row the user can see and therefore expects to reach.
    private var visibleRowOrder: [UUID] {
        rowOrder(of: visibleTodos)
    }

    /// The same, over rows that have already been resolved.
    ///
    /// The body computes the row list once and derives the order from *that*
    /// array rather than re-running the query chain — see the note in `body`.
    /// The property above stays for the event handlers, which run on a
    /// keystroke or a click rather than per frame and have no resolved list to
    /// hand: recomputing there costs one chain on an actual user action.
    private func rowOrder(of rows: [Todo]) -> [UUID] {
        rows.flatMap { [$0.uuid] + nestedSubtasks(of: $0).map(\.uuid) }
    }

    /// The selected row, when there is exactly one.
    private var soleTodo: Todo? {
        guard let id = selection.sole else { return nil }
        return TodoQueries.todo(uuid: id, in: context)
    }

    /// The to-do a keyboard command should act on.
    ///
    /// The selected row first, falling back to the row being edited — someone
    /// who clicked into a title and hit Cmd+S means *that* row.
    private var commandTarget: Todo? {
        soleTodo ?? focusedTodo ?? selectedTodo
    }

    /// Whether this list should be answering keyboard commands.
    ///
    /// A list that is off-screen still exists — every tab's view stays alive
    /// once visited — so without a gate all of them would respond to one
    /// keystroke at once.
    private var isKeyboardTarget: Bool {
        // The pushed calendar answers the same commands and shares
        // `selectedTodo` with this list, so the list stands down while it is on
        // top rather than both acting on one keystroke.
        guard isShowingList else { return false }
        return !selection.ids.isEmpty || editingID != nil || selectedTodo != nil
    }

    /// Whether this list is the surface the user is on.
    ///
    /// What the commands that act on the screen rather than on a row are gated
    /// on — Cmd+N, Cmd+F — which is why it does not ask for a selection: those
    /// are pressed most often on a list just opened, before anything is
    /// selected. The two conditions are the same ones `isKeyboardTarget` needs
    /// before it can even ask about the cursor: this list's tab has to be the
    /// one showing, and its pushed calendar — which answers the same commands
    /// — must not be on top of it.
    private var isShowingList: Bool {
        isShowing && !isShowingCalendar
    }

    /// Move the selection, unless a text field wants the arrow key.
    private func moveCursor(_ direction: KeyboardCursor.Direction) -> KeyPress.Result {
        guard focusedTodoID == nil, focusedNotesID == nil else { return .ignored }
        return selection.move(direction, in: visibleRowOrder) ? .handled : .ignored
    }

    /// Run a keyboard command against the selection.
    ///
    /// Every verb that can mean "all of these" takes the bulk path whenever
    /// several rows are selected: a shortcut that acted on one row while the bar
    /// along the bottom reported nine selected would be acting on a row the user
    /// had stopped thinking about, and silently — nothing on screen says which
    /// of the nine it picked. The bulk paths are the same ones that bar's own
    /// buttons use, so Cmd+S and When do the same thing to the same rows.
    ///
    /// Cmd+Return is the exception, below: a detail view shows one to-do.
    private func perform(_ command: KeyboardCommand) {
        switch command {
        case .create:
            guard !isSearching else { return }
            createTodoInCurrentList()

        case .search:
            // Focus belongs to the field now, not to a row.
            dropCaret()
            isSearchFocused = true

        case .schedule:
            if hasSeveralSelected {
                dropCaret()
                schedulingFromKeyboard = true
                isSchedulingSelection = true
                return
            }
            guard let todo = commandTarget else { return }
            dropCaret()
            schedulingFromKeyboard = true
            schedulingTodo = todo

        case .toggleDone:
            if hasSeveralSelected {
                let selected = selectedTodos
                withAnimation(Theme.Animation.listChange) { store.toggleAll(selected) }
                return
            }
            guard let todo = commandTarget else { return }
            handleToggle(todo)

        // Alone among these in having no bulk form: the detail view shows one
        // to-do, so with several selected this
        // does not pick one of many to open.
        case .showDetail:
            guard let todo = commandTarget else { return }
            showDetail(for: todo)

        case .move:
            if hasSeveralSelected {
                dropCaret()
                isMovingSelection = true
                return
            }
            guard let todo = commandTarget else { return }
            dropCaret()
            movingTodo = todo

        case .duplicate:
            if hasSeveralSelected {
                duplicateSelection()
                return
            }
            guard let todo = commandTarget else { return }
            duplicate(todo)

        case .delete:
            if hasSeveralSelected {
                dropCaret()
                requestBulkDelete()
                return
            }
            guard let todo = commandTarget else { return }
            dropCaret()
            requestDelete(todo)

        case .selectAll:
            selectAllRows()
        }
    }

    /// Whether a keyboard command should act on a batch rather than one row.
    private var hasSeveralSelected: Bool { selection.count > 1 }

    /// Copy every selected row, leaving the copies selected.
    ///
    /// The copies are what the user is about to edit.
    private func duplicateSelection() {
        let copies = store.duplicate(selectedTodos)
        withAnimation(Theme.Animation.listChange) {
            selection.selectAll(in: copies.map(\.uuid))
        }
    }

    /// Put every row on screen into the selection.
    ///
    /// "On screen" is the whole of it: the rows the current filter and search
    /// leave showing, subtasks included, which is the same order a shift-click
    /// ranges over. Selecting rows a filter is hiding would hand the action bar
    /// a count the user cannot account for.
    private func selectAllRows() {
        let order = visibleRowOrder
        guard !order.isEmpty else { return }
        // The caret has to leave the row it is in: the selection is about whole
        // to-dos, and a title still taking keystrokes underneath a bar offering
        // to delete nine of them is the wrong thing to leave on screen.
        dropCaret()
        withAnimation(Theme.Animation.selection) {
            selection.selectAll(in: order)
        }
    }

    /// Copy a to-do and select the copy.
    ///
    /// The selection follows the new row rather than staying on the original: the
    /// copy is what the user is about to edit — that is the point of
    /// duplicating — and it lands directly below, so the selection moving one
    /// row is what they would expect to see.
    private func duplicate(_ todo: Todo) {
        let copy = store.duplicate(todo)
        withAnimation(Theme.Animation.listChange) { selection.select(copy.uuid) }
    }

    /// Apply a picked move destination.
    private func apply(_ destination: MoveDestinationView.Destination, to todo: Todo) {
        switch destination {
        case .none:
            store.move(todo, toParent: nil)
            store.move(todo, toSpace: nil)
        case .space(let id):
            store.move(todo, toParent: nil)
            store.move(todo, toSpace: spaces.first { $0.uuid == id })
        case .project(let id):
            guard let project = TodoQueries.todo(uuid: id, in: context) else { return }
            _ = store.adopt(todo, asSubtaskOf: project)
        }
    }

    /// Apply a picked move destination to a whole selection.
    ///
    /// The same three cases as the single-row version, through the bulk verbs
    /// so the move is one undo entry rather than one per row.
    private func apply(_ destination: MoveDestinationView.Destination, to todos: [Todo]) {
        switch destination {
        case .none:
            store.move(todos, toParent: nil)
            store.move(todos, toSpace: nil)
        case .space(let id):
            store.move(todos, toParent: nil)
            store.move(todos, toSpace: spaces.first { $0.uuid == id })
        case .project(let id):
            guard let project = TodoQueries.todo(uuid: id, in: context) else { return }
            store.move(todos, toParent: project)
        }
    }

    @ViewBuilder
    private func rowMenu(for todo: Todo) -> some View {
        ControlGroup {
            StatusPicker(current: todo.state, tint: todo.color) { state in
                handleSetState(todo, to: state)
            }
        } label: {
            HStack {
                Image(systemName: "square.dotted")
                Text("State")
            }
        }.controlGroupStyle(.menu)
        
        Divider()
        // A first tap edits the title in place; the full editor is here and on
        // a second tap of an already-focused row.
        Button {
            showDetail(for: todo)
        } label: {
            Label("Show Details", systemImage: "info.circle")
        }

        Divider()

        Button {
            duplicate(todo)
        } label: {
            Label("Duplicate", systemImage: "plus.square.on.square.dashed")
        }

        Button {
            store.addSubtask(to: todo)
        } label: {
            Label("Add Subtask", systemImage: "plus.square.on.square")
        }

        Button {
            store.setIsProject(todo, !todo.isProject)
        } label: {
            Label(
                todo.isProject ? "Demote to To-Do" : "Make Project",
                systemImage: todo.isProject ? "arrow.down.square" : "arrow.up.square"
            )
        }

        Divider()

        Button {
            openRecurrence(for: todo)
        } label: {
            Label(
                todo.isRecurring ? "Edit Repeat…" : "Repeat…",
                systemImage: "arrow.trianglehead.2.clockwise.rotate.90"
            )
        }

        // Only an instance can be skipped: skipping means "this occurrence did
        // not happen, move the series on", which has no meaning for a to-do
        // that is not one of a series.
        if todo.isRecurrenceInstance {
            Button {
                withAnimation(Theme.Animation.listChange) {
                    store.skipRecurrenceInstance(todo)
                }
            } label: {
                Label("Skip This One", systemImage: "forward.end")
            }
        }

        if todo.isRecurring {
            let status = todo.effectiveRecurrenceRule?.status ?? .active
            Button {
                store.setRecurrenceStatus(status == .active ? .paused : .active, on: todo)
            } label: {
                Label(
                    status == .active ? "Pause Repeat" : "Resume Repeat",
                    systemImage: status == .active ? "pause.circle" : "play.circle"
                )
            }
        }

        Menu("Move to Space") {
            Button("None") { store.move(todo, toSpace: nil) }
            ForEach(spaces) { space in
                Button(space.name) { store.move(todo, toSpace: space) }
            }
        }

        Divider()

        Button(role: .destructive) {
            requestDelete(todo)
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    // MARK: Deleting

    /// Delete outright, or ask first when the delete would take more with it.
    ///
    /// A plain to-do with nothing attached is a cheap mistake to undo by
    /// retyping, so it goes immediately. A project or a parent takes its
    /// children down with it, which is not obvious from the row alone.
    private func requestDelete(_ todo: Todo) {
        if todo.subtaskList.isEmpty {
            store.delete(todo)
        } else {
            pendingDeletion = todo
        }
    }

    private var deletePrompt: String {
        guard let todo = pendingDeletion else { return "" }
        let count = todo.subtaskList.count
        let noun = count == 1 ? "subtask" : "subtasks"
        let kind = todo.isProject ? "project" : "to-do"
        return "Deleting this \(kind) also deletes its \(count) \(noun). This cannot be undone."
    }

    // MARK: Calendar events

    /// What the day's events depend on; a change to any of them reloads.
    private var dayEventsKey: DayEventsKey? {
        guard let calendarDay else { return nil }
        return DayEventsKey(
            day: calendarDay,
            showsEvents: settings.showCalendarEvents,
            calendars: settings.visibleCalendars
        )
    }

    /// Read the day's events on a calendar page. Nothing anywhere else.
    ///
    /// Through `fetchEvents`, never the shared `events` the grid draws from:
    /// the pages either side are loading their own days at the same time.
    private func loadDayEvents() async {
        guard let calendarDay, settings.showCalendarEvents else {
            dayEvents = []
            return
        }
        let eventStore = CalendarEventStore.shared
        if !eventStore.hasAccess {
            guard await eventStore.requestAccess() else { return }
        }

        let calendar = settings.calendar
        let start = calendar.startOfDay(for: calendarDay)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return }
        let events = await eventStore.fetchEvents(
            from: start, to: end, calendarIdentifiers: settings.visibleCalendars
        )
        // All-day first, then by start — the order Calendar lists a day in.
        dayEvents = events.sorted {
            if $0.isAllDay != $1.isAllDay { return $0.isAllDay }
            return $0.start < $1.start
        }
    }

    // MARK: Viewed tracking

    /// Subtasks to draw beneath a row, empty where the list is already flat.
    private func nestedSubtasks(of todo: Todo) -> [Todo] {
        ListRowComposition.nestedSubtasks(
            of: todo,
            destination: destination,
            isSearching: isSearching
        )
    }

    /// Clear the new flag on everything this list is showing, including the
    /// nested subtasks, which are on screen too.
    ///
    /// Keyed on the destination alone, so it runs when the user *arrives* at a
    /// list. Something landing in a list already on screen — an import, or a
    /// sync — keeps its dot until the user comes back, which is what makes the
    /// dot worth having.
    private func markVisibleAsViewed() {
        let shown = visibleTodos.flatMap { [$0] + $0.orderedSubtasks }
        store.markAsViewed(shown)
    }

    // MARK: Title editing

    /// Save as the user types, and keep the chips tracking the current title.
    ///
    /// There is nothing to "commit": edits land in the store immediately, so
    /// leaving the screen mid-word loses nothing.
    /// React to a keystroke in a row's title.
    ///
    /// Neither half of this runs inline any more. Saving wrote the whole
    /// context to disk on *every character*, and refreshing the suggestions
    /// rescanned every to-do to rebuild the parser's project list — together
    /// they made typing visibly stutter. The edit is already live in the model
    /// object; what is deferred is only persisting it and re-deriving the
    /// chips, neither of which the next keystroke depends on.
    ///
    /// The row is still saved promptly on blur, via `handleFocusChange`.
    private func handleTitleChange(_ newTitle: String, for todo: Todo) {
        titleEditTask?.cancel()
        titleEditTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }

            suggestionModel.refresh(for: newTitle, todo: todo, context: context)
            store.save()
        }
    }
    
    private func handleNotesChange(for todo: Todo) {
        notesEditTask?.cancel()
        notesEditTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            
            store.save()
        }
    }

    /// React to focus moving between rows.
    ///
    /// Leaving a row is the moment to refile it and to discard it if it was
    /// never given a title — the empty row a user creates and then abandons.
    private func handleFocusChange(from previous: UUID?, to current: UUID?) {
        // The debounced save is about to be superseded: leaving the row either
        // saves it outright below or deletes it, and a queued write must not
        // land against a to-do that no longer exists.
        titleEditTask?.cancel()

        if let previous {
            // Deferred, because the title blurring does not by itself mean the
            // user left the row: tapping the row's inline notes field blurs the
            // title one turn before the notes field takes focus. Discarding an
            // untitled row on that transient reading would delete the to-do out
            // from under someone who was only reaching for its notes.
            DispatchQueue.main.async {
                finishEditing(previous)
            }
        }

        guard let current, let todo = TodoQueries.todo(uuid: current, in: context) else {
            suggestionModel.clear()
            return
        }
        suggestionModel.refresh(for: todo.title, todo: todo, context: context)
    }

    /// The same for the notes, which are the last field left when a row is
    /// abandoned from there.
    private func handleNotesFocusChange(from previous: UUID?) {
        guard let previous else { return }
        DispatchQueue.main.async { finishEditing(previous) }
    }

    /// Save a row the caret has left, or discard it if it was never given
    /// anything. A no-op while either of its fields still has the caret.
    private func finishEditing(_ id: UUID) {
        guard focusedTodoID != id, focusedNotesID != id else { return }
        guard let todo = TodoQueries.todo(uuid: id, in: context) else { return }
        // Notes typed into a still-untitled row are content too, so the
        // row has earned its place even without a title.
        let isBlank = todo.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && todo.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if isBlank {
            store.delete(todo)
        } else {
            store.update(todo) { _ in }
        }
    }

    /// The new row waiting for the caret, kept on screen as the focused one is.
    private var awaitingTodo: Todo? {
        guard let id = awaitingCaretID else { return nil }
        return TodoQueries.todo(uuid: id, in: context)
    }

    /// The todo whose title has focus, for the suggestion bar.
    private var focusedTodo: Todo? {
        guard let id = focusedTodoID else { return nil }
        return TodoQueries.todo(uuid: id, in: context)
    }

    // MARK: State changes

    private func handleToggle(_ todo: Todo) {
        handleSetState(todo, to: todo.toggledState)
    }

    /// Route a state change through the store, raising the cascade prompt when
    /// unresolved subtasks block it.
    private func handleSetState(_ todo: Todo, to newState: CompletionState) {
        switch store.setState(todo, to: newState) {
        case .applied:
            break
        case .needsSubtaskConfirmation(let count):
            pendingCascade = PendingCascade(todo: todo, target: newState, blockedCount: count)
        }
    }

    /// Held as its own typed property rather than written inline in the
    /// dialog: `body` is already at the type-checker's limit, and an optional
    /// chain in a `String` position there is enough to push it over.
    private var cascadePrompt: String {
        pendingCascade?.prompt ?? ""
    }

    // MARK: Content

    /// Whether the search field currently holds something worth filtering on.
    private var isSearching: Bool {
        TodoSearch.isActive(searchText)
    }

    /// The rows to draw, arranged into sections by this list's options.
    ///
    /// Search results and the Logbook keep the order they arrive in: search
    /// ranks by match, and the Logbook is a history read newest first.
    private var visibleSections: [ListSection] {
        let rows = composedTodos
        guard offersArrangement, !isSearching else {
            return rows.isEmpty ? [] : [ListSection(id: "all", title: nil, todos: rows)]
        }
        return ListArrangement.sections(
            rows,
            sort: listSort,
            grouping: listGrouping,
            dateScope: destination.dateScope,
            calendar: settings.calendar
        )
    }

    /// The rows in the order they are drawn, sections flattened.
    private var visibleTodos: [Todo] {
        visibleSections.flatMap(\.todos)
    }

    /// Whether this list offers Sort By and Group By. Not the Logbook, where
    /// every row is finished and the order is the history itself — nor
    /// Recently Added, which is newest-first by definition.
    private var offersArrangement: Bool {
        destination != .logbook && destination != .recentlyAdded
    }

    private var listOptions: ListViewOptions? { viewOptionRows.first }

    private var listSort: ListSort { listOptions?.sort ?? .manual }

    /// The stored grouping, unless this list no longer offers it.
    private var listGrouping: ListGrouping {
        let grouping = listOptions?.grouping ?? .none
        return availableGroupings.contains(grouping) ? grouping : .none
    }

    /// Grouping by project inside a project would put every row under one
    /// header, so a project list offers the other groupings only.
    private var availableGroupings: [ListGrouping] {
        if case .project = destination {
            return ListGrouping.allCases.filter { $0 != .place }
        }
        return ListGrouping.allCases
    }

    private var optionsStore: ListViewOptionsStore { ListViewOptionsStore(context: context) }

    /// The destination's rows before arranging, or the search results.
    private var composedTodos: [Todo] {
        // A search replaces the list rather than narrowing what is already
        // there: the destination decides the *pool* to search, so searching
        // inside a project finds work anywhere in it, not only the handful of
        // rows that happened to pass the date filter.
        if isSearching {
            return TodoSearch.matches(query: searchText, in: destination, context: context)
        }

        // Keeps the focused row on screen even once it stops matching this list
        // — accepting "Schedule tomorrow" in Today would otherwise yank the row
        // out from under the cursor mid-word — without duplicating a focused
        // subtask that is already drawn nested under its parent. Rows the Inbox
        // just imported are kept the same way, until the user leaves.
        return ListRowComposition.rows(
            filtered: filteredTodos,
            focused: focusedTodo ?? awaitingTodo,
            held: importHold.todos(for: destination, in: context),
            destination: destination,
            isSearching: isSearching
        )
    }

    /// The destination's rows: what the query returned, plus the rules that
    /// could not be predicates. See `destinationTodos` and `TodoQueries.finish`.
    private var filteredTodos: [Todo] {
        TodoQueries.finish(destinationTodos, for: destination)
    }

    private var title: String {
        switch destination {
        case .space(let id):
            spaces.first { $0.uuid == id }?.name ?? "Space"
        case .project(let id):
            TodoQueries.todo(uuid: id, in: context)?.title ?? "Project"
        default:
            destination.title
        }
    }

    /// The project this list is showing, if it is showing one.
    private var currentProject: Todo? {
        guard case .project(let id) = destination else { return nil }
        return TodoQueries.todo(uuid: id, in: context)
    }

    /// The project whose dates are worth a header, if there is one.
    ///
    /// `nil` for every other destination: the cross-cutting lists are date
    /// *rules*, so there is nothing of their own to show, and a space's dates
    /// live on the space editor rather than on its to-dos. Also nil for a
    /// project with no dates at all, which would give an empty strip.
    private var datedProject: Todo? {
        guard let project = currentProject,
              project.assignedDate != nil || project.dueDate != nil
        else { return nil }
        return project
    }

    /// The project's own dates, drawn above the work it holds.
    @ViewBuilder
    private var projectMetadataHeader: some View {
        if let project = datedProject {
            ProjectMetadataHeader(project: project) { showDetail(for: project) }
        }
    }

    /// Placeholder naming what this field searches, since the same gesture in
    /// two different lists searches two different things.
    private var searchPrompt: String {
        switch destination {
        case .logbook: "Search Logbook"
        case .space, .project: "Search \(title)"
        default: "Search \(destination.title)"
        }
    }

    /// Fills the blank in "Nothing ⟨…⟩ matches" on the no-results screen.
    private var searchScopeDescription: String {
        switch destination {
        case .logbook: "in the Logbook"
        case .space, .project: "in “\(title)”"
        default: "in \(destination.title)"
        }
    }

    /// Whether this list offers a calendar of its own.
    ///
    /// Spaces and projects only. The date-driven lists — Today, Tomorrow, This
    /// Week — are already what the Calendar tab shows, and the Inbox and
    /// Anytime hold work with no date to lay out, so a grid of them would be
    /// empty by definition.
    private var showsCalendarButton: Bool {
        switch destination {
        case .space, .project: true
        default: false
        }
    }

    /// Only the lists whose window reaches back past today can hold overdue
    /// work, so only they offer the switch.
    ///
    /// Tomorrow deliberately does not: it has no backward reach by design —
    /// late work belongs in Today, where it cannot be missed — so there is
    /// nothing for the toggle to hide. The undated lists have no window at all.
    private var showsOverdueToggle: Bool {
        switch destination {
        case .today, .thisWeek: true
        default: false
        }
    }

    /// Whether the pushed calendar is the screen the user is looking at.
    private var isShowingCalendar: Bool { calendarRoute != nil }

    /// Show the space badge on cross-cutting lists where items come from
    /// several places.
    private var showsSpaceBadge: Bool {
        // Results from the Inbox's field can come from anywhere, so the badge
        // earns its place there too while a search is running.
        if isSearching { return true }

        return switch destination {
        case .today, .tomorrow, .day, .thisWeek, .nextWeek, .anytime, .logbook, .recentlyAdded: true
        default: false
        }
    }

    private var emptyTitle: String {
        switch destination {
        case .inbox: "Inbox Zero"
        case .today: "Nothing Today"
        case .tomorrow: "Nothing Tomorrow"
        case .thisWeek: "Nothing This Week"
        case .nextWeek: "Nothing Next Week"
        case .logbook: "No History Yet"
        case .recentlyAdded: "Nothing Added Today"
        case .day: "Nothing Scheduled"
        default: "Nothing Here"
        }
    }

    private var emptyMessage: String {
        switch destination {
        case .inbox: "New to-dos land here until you give them a date or a home."
        case .today: "Tap + to add something for today."
        case .tomorrow: "Tap + to add something for tomorrow."
        case .thisWeek: "Nothing is scheduled for this week."
        case .nextWeek: "Plan ahead — to-dos you schedule for next week collect here."
        case .logbook: "Completed and cancelled to-dos collect here."
        case .recentlyAdded: "To-dos you add today show up here, wherever they are filed."
        case .day: "Tap + to add something for this day."
        default: "Tap + to add a to-do."
        }
    }
}

/// A grouped list's section header: what the group is, and how many rows.
///
/// One that names a project or space is a way there, and shows a chevron to
/// say so.
private struct ListSectionHeader: View {
    let title: String
    let symbolName: String?
    let colorHex: String?
    let count: Int
    var onOpen: (() -> Void)?

    var body: some View {
        if let onOpen {
            Button(action: onOpen) { label.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityHint("Opens \(title)")
        } else {
            label
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            if let symbolName {
                Image(systemName: symbolName)
                    .foregroundStyle(colorHex.map { Color(hex: $0) } ?? .secondary)
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text("\(count)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if onOpen != nil {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }
}

#if DEBUG
/// Hosts the selection binding the list needs.
private struct TodoListPreviewHost: View {
    let destination: ListDestination
    @State private var selected: Todo?

    var body: some View {
        NavigationStack {
            TodoListView(destination: destination, selectedTodo: $selected)
        }
    }
}

#Preview("Today") {
    TodoListPreviewHost(destination: .today)
        .previewEnvironment()
}

#Preview("Tomorrow") {
    TodoListPreviewHost(destination: .tomorrow)
        .previewEnvironment()
}

#Preview("Inbox") {
    TodoListPreviewHost(destination: .inbox)
        .previewEnvironment()
}

#Preview("Project") {
    // A project shows its subtasks nested under it.
    TodoListPreviewHost(destination: .project(PreviewData.project.uuid))
        .previewEnvironment()
}

#Preview("Logbook") {
    TodoListPreviewHost(destination: .logbook)
        .previewEnvironment()
}

#Preview("Empty") {
    // The empty state, which has its own copy per destination.
    TodoListPreviewHost(destination: .anytime)
        .modelContainer(for: AppSchema.models, inMemory: true)
        .environment(AppSettings.shared)
}
#endif


/// When a calendar page's "viewed" pass should run: on arrival at a list, and
/// again when a page comes to the front. See `markVisibleAsViewed`.
private struct ViewedTrigger: Hashable {
    let destination: ListDestination
    let isVisible: Bool
}

/// What a calendar page's events are read from. See `loadDayEvents`.
private struct DayEventsKey: Hashable {
    let day: Date
    let showsEvents: Bool
    let calendars: [String]?
}

extension View {
    /// Apply `transform` only when `condition` holds.
    ///
    /// For the parts of a list a calendar page goes without — see
    /// `TodoListView.calendarDay`. The condition is fixed for the life of a
    /// view, so the branch it picks is too, and a list that always takes the
    /// first one is exactly the list it was before this existed.
    @ViewBuilder
    fileprivate func applying<Result: View>(
        if condition: Bool,
        _ transform: (Self) -> Result
    ) -> some View {
        if condition { transform(self) } else { self }
    }

    /// Apply one group of modifiers, written as a function taking a view.
    ///
    /// Only so that a long chain split into groups still reads in the order it
    /// runs: `a.modifiedBy(f).modifiedBy(g)` says what `g(f(a))` says, without
    /// asking the reader to unwrap it from the inside out. See
    /// `DestinationTodoList.body` for why that chain is split at all.
    fileprivate func modifiedBy<Result: View>(
        _ group: (Self) -> Result
    ) -> Result {
        group(self)
    }
}

/// Where a list's rows are scrolled to, measured from the list resting at its
/// top, and the furthest they go before bouncing.
private struct ListScrollPosition: Equatable {
    var offset: CGFloat
    var maxOffset: CGFloat

    /// The offset with the bounce at either end taken out: a list pulled
    /// down past its top, or springing back from past its bottom, is settling
    /// rather than being scrolled.
    var settledOffset: CGFloat {
        min(max(offset, 0), max(maxOffset, 0))
    }
}

/// How far a calendar page's events panel is folded away, in points.
///
/// Moves point for point with the list beneath it: scrolling into the to-dos
/// folds the panel by as much as the rows moved, and scrolling back toward
/// the top unfolds it by as much, wherever in the list that happens. From
/// the top of the list the panel's lower edge therefore stays on the first
/// row as both move up together.
@MainActor @Observable
private final class EventsPanelFold {
    /// Points of the panel hidden, from 0 up to its full height.
    var collapse: CGFloat = 0

    /// Where the rows last were, for deciding how to settle.
    @ObservationIgnored private var offset: CGFloat = 0

    func scrolled(from old: ListScrollPosition, to new: ListScrollPosition, fullHeight: CGFloat) {
        offset = new.settledOffset
        let delta = new.settledOffset - old.settledOffset
        let folded = min(max(collapse + delta, 0), fullHeight)
        if folded != collapse { collapse = folded }
    }

    /// Finish a fold the user let go of part-way, to whichever end is nearer,
    /// the way Safari's toolbar does.
    ///
    /// Near the top of the list "folded" can only go as far as the rows have
    /// moved — any further would open a gap between the panel and the first
    /// row — and a panel already folded exactly that far is riding on the
    /// first row, like a large title, and stays where the user left it.
    func settle(fullHeight: CGFloat) {
        let folded = min(fullHeight, offset)
        guard collapse > 0, collapse < folded else { return }
        withAnimation(Theme.Animation.panel) {
            collapse = collapse > folded / 2 ? folded : 0
        }
    }
}

/// The events panel, folded as far as `fold` says, on the page's background
/// so the rows it is laid over scroll out of sight beneath it.
///
/// A view of its own so that only it reads the fold, and a frame of scrolling
/// redraws the panel rather than the whole list.
private struct FoldingEventsPanel: View {
    let events: [CalendarEvent]
    let maxHeight: CGFloat
    let horizontalInset: CGFloat
    @Binding var contentHeight: CGFloat
    let fold: EventsPanelFold

    var body: some View {
        let fullHeight = CalendarEventsPanel.fullHeight(contentHeight: contentHeight, maxHeight: maxHeight)
        VStack(spacing: 0) {
            CalendarEventsPanel(
                events: events,
                maxHeight: maxHeight,
                horizontalInset: horizontalInset,
                collapsedBy: fold.collapse,
                contentHeight: $contentHeight
            )
            // Folded all the way, the page header's own rule is the edge.
            if fold.collapse < fullHeight {
                Divider()
            }
        }
        .background(.background)
    }
}

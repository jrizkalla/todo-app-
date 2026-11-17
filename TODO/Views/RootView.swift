import SwiftUI
import SwiftData

/// The app's top-level tabs.
enum AppTab: String, CaseIterable, Identifiable, Hashable, Codable {
    case inbox, today, lists, calendar, recent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inbox: "Inbox"
        case .today: "Today"
        case .lists: "Lists"
        case .calendar: "Calendar"
        case .recent: "Recent"
        }
    }

    var symbol: String {
        switch self {
        case .inbox: "tray"
        case .today: "sparkles"
        case .lists: "list.bullet"
        case .calendar: "calendar"
        case .recent: "clock"
        }
    }
}

/// The app shell: five tabs, each with its own navigation stack.
///
/// Inbox, Today and Recent are single screens; Lists keeps the sidebar-and-detail
/// arrangement the app has always had, and Calendar owns the day/week grid. The
/// create button lives here rather than inside any one screen, so it is on
/// every tab and creates into whichever one is open.
struct RootView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings

    /// This window's opening state, restored by the scene. Every window keeps
    /// its own copy, which is what lets two of them sit on different lists.
    @Binding var windowState: WindowState

    /// Which tab is showing, projected onto the window's restorable state.
    private var tab: Binding<AppTab> {
        Binding(get: { windowState.tab }, set: { windowState.tab = $0 })
    }

    /// The list the Lists tab is showing, likewise restored per window.
    private var listSelection: Binding<ListDestination?> {
        Binding(get: { windowState.list }, set: { windowState.list = $0 })
    }

    @State private var selectedTodo: Todo?
    /// The to-do open from the Calendar tab, kept apart from `selectedTodo`.
    ///
    /// The calendar presents its editor as a sheet, and a sheet is not
    /// confined to its tab the way a pushed page is: sharing the lists'
    /// binding would raise the calendar's sheet over whichever tab opened a
    /// to-do.
    @State private var calendarSelectedTodo: Todo?
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

    /// The day the Calendar tab is showing, and its scale. macOS only: the
    /// phone and iPad tab is year, month and day — see `calendarNavigator`.
    @State private var calendarAnchor = Date()
    @State private var calendarScale: CalendarView.Scale = .day

    /// Where the Calendar tab is — year, month or day — on iOS. Held here so
    /// Today's schedule card and the floating Today button can move it.
    @State private var calendarNavigator = CalendarNavigator()

    /// Bumped to ask the open screen to create something. Each screen watches
    /// this and does whatever "new" means for it — a row in a list, a block on
    /// the calendar — which is what keeps one button correct everywhere.
    ///
    /// How many times each tab has been asked to create something.
    ///
    /// Per tab rather than one shared counter because every tab's view stays
    /// alive once visited: a single counter changes under all of them at once,
    /// and one tap creates a to-do on each. A tab's own count only ever moves
    /// when that tab is the one asking, so nothing fires on a mere tab switch.
    @State private var createRequests: [AppTab: Int] = [:]

    /// Whether a list is currently in multi-select, which withdraws the create
    /// button from the corner the action bar needs.
    @State private var multiSelect = MultiSelectPresence.shared

    /// The count `tab` watches.
    ///
    /// Keyed by `tab`, never by the tab on screen: reading the current tab
    /// would hand every tab the same number, which then changes under all of
    /// them on a tab switch — and each calendar answers a change by creating a
    /// block.
    private func createCount(for tab: AppTab) -> Binding<Int> {
        Binding(
            get: { createRequests[tab] ?? 0 },
            set: { createRequests[tab] = $0 }
        )
    }

    /// A to-do just captured with Cmd+N, waiting for the Inbox list to put the
    /// caret in its title.
    ///
    /// Passed down rather than acted on here because `RootView` draws no rows:
    /// only the list has the row — and therefore the text field — that focus
    /// has to land in. Cleared by whoever claims it, so a second Cmd+N is not
    /// answered by the surface that handled the first.
    @State private var capturedTodo: UUID?

    /// "Open this to-do" from Siri, Shortcuts, or a Spotlight result — see
    /// `OpenTodoIntent`. Observed so a request arriving while the app is
    /// already in front is answered at once.
    @State private var intentNavigator = IntentNavigator.shared

    @State private var didRunLaunchTasks = false
    @State private var importer = RemindersImporter.shared

    /// Whether the Inbox needs a tab of its own.
    ///
    /// Only where the app cannot open a second window — a phone. Everywhere
    /// else the Inbox is a row in the sidebar like every other list, and can be
    /// pulled into a window of its own when it is wanted beside something; a
    /// tab as well would be a second way to reach one screen, with no way to
    /// tell which one you were on. That is the same rule the sidebar has always
    /// stated, now that it is the sidebar's row rather than the tab that
    /// survives — see `SidebarView.fixedDestinations`.
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows

    private var showsInboxTab: Bool {
        InboxPlacement.forLayout(
            supportsMultipleWindows: supportsMultipleWindows
        ).showsTab
    }

    @Environment(\.scenePhase) private var scenePhase

    /// Shortest gap between foreground rescans, so flicking in and out of the
    /// app does not re-query EventKit repeatedly.
    private let rescanDebounce: TimeInterval = 30

    var body: some View {
        #if DEBUG && DEBUG_UI
        Self._printChanges()
        #endif
        return tabs
            // A window restored onto the Inbox tab — saved by a build that had
            // one, or by a phone whose state reached this device — would select
            // a tab this layout does not draw, leaving the content area blank.
            // Send it to the sidebar's Inbox row, which is where the Inbox
            // lives here.
            .onAppear(perform: rehomeInboxTab)
            .onChange(of: showsInboxTab) { _, _ in rehomeInboxTab() }
            // Tells the menu bar which window it is acting on, so a command
            // fires in the window the user is in rather than in all of them.
            .focusedSceneValue(\.windowID, windowState.id)
            // The undo offer floats above whatever tab is open: the action that
            // raised it has usually just taken a row off the screen the user was
            // looking at, so it cannot belong to the list that lost it.
            .undoToast()
            // Cmd+N on the Today tab, which draws no list of its own to answer
            // it. Every other tab has a surface that creates into itself — see
            // `AppCommands` — and answers the command directly.
            .onReceive(
                NotificationCenter.default.publisher(for: KeyboardCommand.create.notificationName)
            ) { note in
                guard WindowIdentity.isTarget(note, self.windowState.id) else { return }
                guard windowState.tab == .today else { return }
                captureIntoInbox()
            }
            // The Control Center button, which arrives as a URL — see `AppURL`.
            .onOpenURL { url in
                guard AppURL.action(for: url) == .newTodo else { return }
                captureIntoInbox()
            }
            .onChange(of: intentNavigator.pending) { _, pending in
                guard pending != nil else { return }
                claimIntentNavigation()
            }
    }

    /// Show what an `OpenTodoIntent` or `OpenSpaceIntent` asked for.
    ///
    /// A to-do is shown in the list it lives in — see
    /// `IntentNavigation.destination(for:)` — with its detail open, which is
    /// the same place the user would find it by browsing. A project is its
    /// own list, so it opens as one rather than as a detail page.
    private func claimIntentNavigation() {
        switch intentNavigator.take() {
        case .todo(let id):
            guard let todo = TodoQueries.todo(uuid: id, in: context) else { return }
            show(IntentNavigation.destination(for: todo))
            selectedTodo = todo.isProject ? nil : todo
        case .space(let id):
            show(.space(id))
            selectedTodo = nil
        case nil:
            break
        }
    }

    /// Put `destination` on screen in this window, wherever it is reachable.
    private func show(_ destination: ListDestination) {
        if destination == .inbox, showsInboxTab {
            windowState.tab = .inbox
        } else {
            windowState.list = destination
            windowState.tab = .lists
        }
    }

    /// Answer Cmd+N on Today: put a new to-do in the Inbox and show it, ready
    /// to type.
    ///
    /// Only for Today, the one tab with no list to create into — it is a
    /// read-only glance, which is why the + button is absent there too. The
    /// Inbox is the right destination precisely because Today has no opinion of
    /// its own to express: a to-do captured from a screen that is not a list
    /// has not been filed anywhere yet. Showing the Inbox afterwards is not
    /// incidental: a row created onto a screen the user cannot see is a to-do
    /// they have no way to name.
    private func captureIntoInbox() {
        let created = TodoStore(context: context).createTodo()
        showInbox(focusing: created.uuid)
    }

    /// Adopt a row the Control Center button created while the app was closed
    /// or in the background.
    ///
    /// The row already exists — the extension wrote it, because a control's
    /// intent cannot ask the app to do the writing. What is left is the half
    /// that needs a screen: putting the Inbox in front of the user with the
    /// caret in the new row's title, which is the same landing `captureIntoInbox`
    /// arranges for Cmd+N.
    ///
    /// Taking the id clears it, so two open windows cannot both answer one
    /// press, and re-opening the app tomorrow does not re-focus a row the user
    /// has since filled in.
    private func claimPendingCapture() {
        guard let id = PendingCapture.take() else { return }
        showInbox(focusing: id)
    }

    /// Show the Inbox in this window, with `id` ready to be named.
    ///
    /// Wherever the Inbox is reachable in this window. On a phone that is a
    /// tab; everywhere else it is a row in the sidebar, which means showing the
    /// Lists tab and selecting it. Landing on the list either way is not
    /// incidental — a row created onto a screen the user cannot see is a to-do
    /// they have no way to name.
    private func showInbox(focusing id: UUID) {
        if showsInboxTab {
            windowState.tab = .inbox
        } else {
            windowState.list = .inbox
            windowState.tab = .lists
        }

        capturedTodo = id
    }

    /// Move a window off the Inbox tab when this layout has none.
    private func rehomeInboxTab() {
        guard !showsInboxTab, windowState.tab == .inbox else { return }
        windowState.list = .inbox
        windowState.tab = .lists
    }

    private var tabs: some View {
        TabView(selection: tab) {
            if showsInboxTab {
                Tab(AppTab.inbox.title, systemImage: AppTab.inbox.symbol, value: AppTab.inbox) {
                    NavigationStack {
                        TodoListView(
                            destination: .inbox,
                            selectedTodo: $selectedTodo,
                            createRequest: createCount(for: .inbox),
                            capturedTodo: $capturedTodo,
                            windowID: windowState.id,
                            isShowing: windowState.tab == .inbox
                        )
                        .todoDetailDestination(selection: $selectedTodo)
                    }
                }
            }

            Tab(AppTab.today.title, systemImage: AppTab.today.symbol, value: AppTab.today) {
                NavigationStack {
                    AISummaryView(
                        onOpenSchedule: {
                            calendarAnchor = Date()
                            calendarScale = .day
                            // The schedule is the day's grid, so that is what
                            // opens, whichever level the tab was left on.
                            calendarNavigator.show(day: Date(), mode: .calendar)
                            windowState.tab = .calendar
                        },
                        onOpenAnyTime: {
                            windowState.list = .today
                            windowState.tab = .lists
                        }
                    )
                }
            }

            Tab(AppTab.lists.title, systemImage: AppTab.lists.symbol, value: AppTab.lists) {
                listsTab
            }

            Tab(AppTab.calendar.title, systemImage: AppTab.calendar.symbol, value: AppTab.calendar) {
                calendarTab
            }

            // What was added today, wherever it went. A tab rather than a
            // sidebar row, for the reason the Inbox is only ever one of the
            // two: one screen wants one way in.
            Tab(AppTab.recent.title, systemImage: AppTab.recent.symbol, value: AppTab.recent) {
                NavigationStack {
                    TodoListView(
                        destination: .recentlyAdded,
                        selectedTodo: $selectedTodo,
                        createRequest: createCount(for: .recent),
                        windowID: windowState.id,
                        isShowing: windowState.tab == .recent
                    )
                    .todoDetailDestination(selection: $selectedTodo)
                }
            }
        }
        // One create button for the whole app, floating above the tab bar.
        //
        // The Today tab is the exception: it is a read-only glance whose two
        // cards lead somewhere else, so there is nothing there for "new" to
        // mean. Every other tab handles the request itself.
        .overlay(alignment: .bottomTrailing) {
            // Also withdrawn while a list is in multi-select: the button sits
            // in the corner the action bar occupies, and "new to-do" is not an
            // action on a selection. See `MultiSelectPresence`.
            if windowState.tab != .today && !multiSelect.isActive {
                CreateButton {
                    createRequests[windowState.tab, default: 0] += 1
                }
                .padding(.bottom, Theme.Metrics.createButtonTabBarClearance)
                // Scales out of the corner it sits in rather than blinking, so
                // arriving on Today reads as the button leaving.
                .transition(.scale(scale: 0.5, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        #if os(iOS)
        // Calendar's Today, in the corner opposite the create button: back to
        // today at whichever level the tab is on.
        .overlay(alignment: .bottomLeading) {
            if windowState.tab == .calendar && !multiSelect.isActive {
                CalendarTodayButton {
                    withAnimation(Theme.Animation.panel) { calendarNavigator.goToToday() }
                }
                .padding(.bottom, Theme.Metrics.createButtonTabBarClearance)
                .transition(.scale(scale: 0.5, anchor: .bottomLeading).combined(with: .opacity))
            }
        }
        #endif
        .animation(Theme.Animation.panel, value: windowState.tab)
        .animation(Theme.Animation.panel, value: multiSelect.isActive)
        .task {
            guard !didRunLaunchTasks else { return }
            didRunLaunchTasks = true
            // Before the rest: the button that captured it foregrounded the app
            // precisely so the user could name the row, so showing it is the
            // first thing owed to them rather than something to do after the
            // reminder scan.
            claimPendingCapture()
            // Likewise for Siri or Spotlight: an open request that launched
            // the app arrives before any window exists to observe it.
            claimIntentNavigation()
            await runLaunchTasks()
        }
        // Returning to the app re-scans, so reminders added elsewhere while it
        // was backgrounded show up without a relaunch.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, didRunLaunchTasks else { return }

            // The Control Center button usually finds the app already running,
            // so this — not the launch task above — is the path that answers it.
            claimPendingCapture()
            claimIntentNavigation()

            // "Overdue" and "this week" in the search index move with the
            // calendar, not with edits.
            SpotlightIndexer.shared.refreshIfStale()

            // A day can turn over while the app is backgrounded, which is
            // exactly when a daily series falls due. Generation is idempotent,
            // so running it on every foreground costs a fetch and cannot
            // produce a duplicate.
            RecurrenceEngine(context: context).generateDueInstances()

            // And a *week* can turn over while it is backgrounded, which is the
            // only moment week plans need anything done to them. Idempotent for
            // the same reason: the sweep clears the anchor it acted on, so a
            // second run finds nothing.
            //
            // After the import this foreground starts, not before it: a device
            // that slept through the week boundary would otherwise sweep rows
            // another device has already swept and the user has since moved.
            // See `WeekScheduleRollover.runAfterCloudImport`.
            let foregrounded = Date()
            Task { _ = await WeekScheduleRollover.runAfterCloudImport(in: context, since: foregrounded) }

            if let last = importer.lastScanDate,
               Date().timeIntervalSince(last) < rescanDebounce {
                return
            }

            Task { await scanReminders() }
        }
    }

    /// Calendar: year, month and day on iOS, zoomed between like Calendar's;
    /// the day and week grid everywhere else.
    @ViewBuilder
    private var calendarTab: some View {
        NavigationStack {
            #if os(iOS)
            CalendarTabView(
                navigator: calendarNavigator,
                selectedTodo: $calendarSelectedTodo,
                createRequest: createCount(for: .calendar),
                windowID: windowState.id,
                isShowing: windowState.tab == .calendar
            )
            // A sheet over the calendar rather than a pushed page, so it
            // swipes down to dismiss and the day stays where it was behind it
            // — the way Calendar opens an event. The day's list opens its
            // to-dos here too, so the tab has one way of showing one.
            .todoDetailSheet(selection: $calendarSelectedTodo)
            #else
            CalendarView(
                selectedTodo: $calendarSelectedTodo,
                destination: .today,
                anchorDate: $calendarAnchor,
                scaleBinding: $calendarScale,
                createRequest: createCount(for: .calendar),
                windowID: windowState.id,
                isShowing: windowState.tab == .calendar
            )
            .todoDetailSheet(selection: $calendarSelectedTodo)
            #endif
        }
    }

    /// Lists: the sidebar of spaces and projects, with the selected list beside
    /// or pushed from it.
    ///
    /// The Inbox is one of those rows wherever there is no Inbox tab — see
    /// `showsInboxTab` — so this list is what Cmd+N's capture has to reach.
    private var listsTab: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(selection: listSelection, selectedTodo: $selectedTodo)
                .navigationSplitViewColumnWidth(
                    min: 200, ideal: Theme.Metrics.sidebarWidth, max: 320
                )
        } detail: {
            NavigationStack {
                TodoListView(
                    destination: windowState.list ?? .today,
                    selectedTodo: $selectedTodo,
                    createRequest: createCount(for: .lists),
                    // Only while it is actually showing the Inbox: a captured
                    // to-do went there, and no other list should take the caret
                    // for it.
                    capturedTodo: windowState.list == .inbox ? $capturedTodo : nil,
                    windowID: windowState.id,
                    isShowing: windowState.tab == .lists
                )
                .frame(maxWidth: .infinity)
                .todoDetailDestination(selection: $selectedTodo)
            }
        }
    }

    /// Launch work: notification permission, rescheduling reminders, and the
    /// optional Reminders scan.
    private func runLaunchTasks() async {
        // `-skipPermissionPrompts` lets UI verification run without system
        // alerts covering the interface. Never set in normal use.
        let skipsPrompts = ProcessInfo.processInfo.arguments.contains("-skipPermissionPrompts")

        #if DEBUG
        // Spaces, projects, and dated work in the real store, so the app can be
        // driven on a device without hand-entering a fixture first.
        if ProcessInfo.processInfo.arguments.contains("-seedSampleData") {
            PreviewData.seedIfEmpty(into: context)
        }
        if ProcessInfo.processInfo.arguments.contains("-seedCalendarEvents") {
            await DebugCalendarSeeder.seed()
        }
        if ProcessInfo.processInfo.arguments.contains("-seedReminders") {
            await DebugCalendarSeeder.seedReminders()
        }
        // `-startInCalendar` opens straight into the calendar, for UI checks.
        if ProcessInfo.processInfo.arguments.contains("-startInCalendar") {
            windowState.tab = .calendar
        }
        // And onto one of its levels, or the day as a list.
        if ProcessInfo.processInfo.arguments.contains("-calendarListMode") {
            calendarNavigator.dayMode = .list
        }
        // Likewise for Lists, the tab with the sidebar beside the list — the
        // arrangement worth looking at when the shell's chrome changes.
        if ProcessInfo.processInfo.arguments.contains("-startInLists") {
            windowState.tab = .lists
        }
        #endif

        // Materialize whatever the recurring series owe.
        //
        // Before the reminder work below, and before the first list is drawn:
        // an instance due today has to exist by the time Today renders, or the
        // user sees an empty list that fills in a moment later.
        RecurrenceEngine(context: context).generateDueInstances()

        // Then settle up last week's plans — but only once iCloud has been
        // heard from, so not in line with the rest of this. A to-do whose week
        // ran out may already have been swept, and then rescheduled, on
        // another device; sweeping this device's stale copy of it would undo
        // that everywhere. Any import since the process started will do. See
        // `WeekScheduleRollover.runAfterCloudImport`.
        Task { _ = await WeekScheduleRollover.runAfterCloudImport(in: context, since: .distantPast) }

        // Scheduling itself prompts for authorization, so both steps are gated.
        if !skipsPrompts {
            await NotificationScheduler.shared.requestNotificationAuthorization()

            let reminders = (try? context.fetch(FetchDescriptor<Reminder>())) ?? []
            await NotificationScheduler.shared.syncAll(reminders: reminders)
        }

        await scanReminders(skipsPrompts: skipsPrompts)
    }

    /// Refresh the pending-reminder list.
    ///
    /// Read-only — it only populates the Inbox's pending section, and nothing
    /// is copied or deleted until the user taps Import. That is what makes it
    /// safe to run on every foreground.
    private func scanReminders(skipsPrompts: Bool = false) async {
        guard settings.remindersImportEnabled, !skipsPrompts else { return }

        var hasAccess = importer.hasAccess
        if !hasAccess {
            hasAccess = await importer.requestAccess()
        }
        guard hasAccess else { return }

        await importer.scan(
            listIdentifiers: settings.importReminderLists,
            context: context
        )
    }
}

/// The floating "new" button, shared by every tab that can create something.
///
/// Only the appearance lives here; what a tap *means* is the open screen's
/// business, which is why this takes a bare closure.
struct CreateButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: Theme.Metrics.createButtonGlyphSize, weight: .semibold))
                .foregroundStyle(.white)
                .frame(
                    width: Theme.Metrics.createButtonSize,
                    height: Theme.Metrics.createButtonSize
                )
        }
        .buttonBorderShape(.circle)
        .buttonStyle(.glassProminent)
        .padding(.trailing, Theme.Metrics.createButtonInset)
        .padding(.bottom, Theme.Metrics.createButtonInset)
        .accessibilityLabel("New To-Do")
        // No keyboard shortcut of its own. Cmd+N is the Inbox capture command
        // — see `AppCommands` — and a second binding here meant one keystroke
        // both captured to the Inbox *and* created into the open screen.
    }
}

#if os(iOS)
/// The Calendar tab's Today button, floating opposite the create button.
///
/// Sized and inset to match `CreateButton`, so the two sit level with each
/// other either side of the screen, as Calendar's Today and + do.
struct CalendarTodayButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Today")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .frame(height: Theme.Metrics.createButtonSize)
        }
        .buttonBorderShape(.capsule)
        .buttonStyle(.glass)
        .padding(.leading, Theme.Metrics.createButtonInset)
        .padding(.bottom, Theme.Metrics.createButtonInset)
        .accessibilityHint("Shows today")
    }
}
#endif

extension View {
    /// The pushed detail page, on the platforms that use one.
    ///
    /// macOS presents the editor as a popover anchored to the row itself — see
    /// `todoDetailPopover(for:selection:)`, attached in the list. iOS keeps the
    /// pushed page, which is the right shape for a single-screen device.
    @ViewBuilder
    func todoDetailDestination(selection: Binding<Todo?>) -> some View {
        #if os(macOS)
        self
        #else
        self.navigationDestination(item: selection) { todo in
            TodoDetailView(todo: todo)
        }
        #endif
    }
}

#if DEBUG
#Preview("Root") {
    // The whole shell: five tabs, with Today's summary showing first.
    RootView(windowState: .constant(WindowState()))
        .previewEnvironment()
}
#endif

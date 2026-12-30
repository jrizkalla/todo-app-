import SwiftUI
import SwiftData

/// The app's top-level tabs.
enum AppTab: String, CaseIterable, Identifiable, Hashable, Codable {
    case inbox, today, lists, calendar

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inbox: "Inbox"
        case .today: "Today"
        case .lists: "Lists"
        case .calendar: "Calendar"
        }
    }

    var symbol: String {
        switch self {
        case .inbox: "tray"
        case .today: "sparkles"
        case .lists: "list.bullet"
        case .calendar: "calendar"
        }
    }
}

/// A to-do created on behalf of a list, for that list to show with the caret
/// in its title. See `RootView.capturedTodo`.
struct CapturedTodo: Equatable {
    let id: UUID
    let destination: ListDestination
}

/// Whether the Lists sidebar has been covered since it last appeared. See
/// `RootView.sidebarCover` for why this is a class and not view state.
final class SidebarCoverage {
    var wasCovered = false
}

/// The app shell: four tabs, each with its own navigation stack.
///
/// Inbox and Today are single screens; Lists keeps the sidebar-and-detail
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

    /// Where a to-do opened from the sidebar goes: over the sidebar on a
    /// phone, and over the list beside it where there is one.
    private var sidebarSelection: Binding<Todo?> {
        #if os(iOS)
        horizontalSizeClass == .compact ? $sidebarTodo : $selectedTodo
        #else
        $selectedTodo
        #endif
    }

    @State private var selectedTodo: Todo?
    /// The to-do or project whose page is pushed over the Lists sidebar, where
    /// the sidebar is a screen of its own: a search result, a new project, or
    /// Edit Project….
    ///
    /// Kept apart from `selectedTodo` because the list behind the sidebar
    /// presents that one. With both columns presenting one binding, the page
    /// opened and closed again at once.
    @State private var sidebarTodo: Todo?
    /// The to-do open from the Calendar tab, kept apart from `selectedTodo`.
    ///
    /// The calendar presents its editor as a sheet, and a sheet is not
    /// confined to its tab the way a pushed page is: sharing the lists'
    /// binding would raise the calendar's sheet over whichever tab opened a
    /// to-do.
    @State private var calendarSelectedTodo: Todo?
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

    /// The day the Calendar tab is showing. macOS only: the phone and iPad tab
    /// is year, month and day — see `calendarNavigator`.
    @State private var calendarAnchor = Date()
    /// The scale picked for the Calendar tab, or nil to open on whichever suits
    /// its width: a week where there is room, and otherwise a day.
    @State private var calendarScale: CalendarView.Scale?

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

    /// A to-do created here rather than by a list — Cmd+N, the Control Center
    /// button, the create button on a screen that is not a list, or its hold
    /// picker — waiting for the list it belongs to to put the caret in its
    /// title.
    ///
    /// Passed down rather than acted on here because `RootView` draws no rows:
    /// only the list has the row — and therefore the text field — that focus
    /// has to land in. Cleared by whoever claims it, so a second Cmd+N is not
    /// answered by the surface that handled the first.
    @State private var capturedTodo: CapturedTodo?

    /// What a widget last asked the Today summary to show.
    @State private var todayRequest: TodayRequest?

    /// Whether the create button has its hold picker or its menu open.
    @State private var createExpansion: CreateControlExpansion = .none

    /// A space or project the create button's menu asked the sidebar to make.
    @State private var sidebarCreation: SidebarCreation?

    /// The Brain Dump overlay, while open: how it started and what it opened
    /// over. A tap on the create button opens it for typing, the hold
    /// picker's mic for talking. See `BrainDumpView`.
    @State private var brainDump: BrainDumpLaunch?

    /// Whether the Lists sidebar has been covered since it last appeared —
    /// see where it is set, on the sidebar.
    ///
    /// Kept in a box SwiftUI does not watch, rather than as a `@State` Bool:
    /// the sidebar also appears and disappears on every switch to and from
    /// the Lists tab, and writing this view's state in the middle of that
    /// switch redraws the tab view under the tab bar's own animation — which
    /// slid the selection back to the tab just left before settling on Lists.
    /// Nothing on screen reads the flag, so nothing needs redrawing when it
    /// changes.
    @State private var sidebarCover = SidebarCoverage()

    /// Which tab was left and what was tapped to leave it, so the one opening
    /// can animate in from there. See `TabTravel`.
    @State private var tabTravel = TabTravel()

    /// Compact is where the Lists tab's sidebar is a screen of its own rather
    /// than a column beside the list — see `showsListsMenu`.
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// "Open this to-do" from Siri, Shortcuts, or a Spotlight result — see
    /// `OpenTodoIntent`. Observed so a request arriving while the app is
    /// already in front is answered at once.
    @State private var intentNavigator = IntentNavigator.shared

    /// What is pushed on top of each tab. See `ListNavigator`.
    @State private var listNavigators = Dictionary(
        uniqueKeysWithValues: AppTab.allCases.map { ($0, ListNavigator()) }
    )

    private func listNavigator(for tab: AppTab) -> ListNavigator {
        listNavigators[tab]!
    }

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
            .undoToast(onOpen: openCreated)
            .calendarWriteErrorAlert()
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
            // A tap on a widget, which arrives as a URL — see `AppURL`.
            .onOpenURL { url in
                switch AppURL.action(for: url) {
                case .newTodo: captureIntoInbox()
                case .today(let todo): showToday(todo: todo)
                case nil: break
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: PendingBrainDump.didChange)) { _ in
                claimPendingBrainDump()
            }
            .onChange(of: intentNavigator.pending) { _, pending in
                guard pending != nil else { return }
                claimIntentNavigation()
            }
            // Choosing another list in the sidebar replaces the whole column,
            // including anything opened from the list before it.
            .onChange(of: windowState.list) { _, _ in
                listNavigator(for: .lists).popToRoot()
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
            show(IntentNavigation.destination(for: todo), opening: todo.isProject ? nil : todo)
        case .space(let id):
            show(.space(id), opening: nil)
        case nil:
            break
        }
    }

    /// Answer the toast's Open button: go to what was just created.
    private func openCreated(_ ids: [UUID]) {
        guard let landing = IntentNavigation.landing(
            forCreated: ids, in: context, calendar: settings.calendar
        ) else { return }
        createExpansion = .none
        show(landing.list, opening: landing.todo)
    }

    /// Show `destination` with `todo`'s page open over it, or no page at all.
    ///
    /// When the Lists tab has to swap one list for another, the page waits for
    /// the new list to be in place: the swap replaces the whole column, and a
    /// page asked for in the same moment went with the old one.
    private func show(_ destination: ListDestination, opening todo: Todo?) {
        let previousList = windowState.list
        show(destination)
        guard let todo, windowState.tab == .lists, previousList != destination else {
            selectedTodo = todo
            return
        }
        selectedTodo = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(550))
            // Gone elsewhere in the meantime, or deleted.
            guard windowState.tab == .lists, windowState.list == destination,
                  selectedTodo == nil, !todo.isDeleted, todo.modelContext != nil
            else { return }
            selectedTodo = todo
        }
    }

    /// Put `destination` on screen in this window, wherever it is reachable,
    /// closing anything pushed on top of it there.
    private func show(_ destination: ListDestination) {
        sidebarTodo = nil
        if destination == .inbox, showsInboxTab {
            listNavigator(for: .inbox).popToRoot()
            windowState.tab = .inbox
        } else {
            listNavigator(for: .lists).popToRoot()
            windowState.list = destination
            windowState.tab = .lists
        }
    }

    /// Show the Today summary, scrolled to `todo` if there is one.
    private func showToday(todo: UUID?) {
        createExpansion = .none
        // A sheet stays up over whichever tab is showing.
        calendarSelectedTodo = nil
        todayRequest = TodayRequest(todo: todo)
        windowState.tab = .today
    }

    /// Answer Cmd+N on Today: put a new to-do in the Inbox and show it, ready
    /// to type.
    ///
    /// Only for Today, the one tab with no list to create into. The Inbox is the
    /// right destination precisely because Today has no opinion of its own to
    /// express: a to-do captured from a screen that is not a list has not been
    /// filed anywhere yet. Showing the Inbox afterwards is not
    /// incidental: a row created onto a screen the user cannot see is a to-do
    /// they have no way to name.
    private func captureIntoInbox() {
        createAndReveal(in: .inbox)
    }

    /// Create a blank to-do in `destination`, then show it there with the
    /// caret in its title.
    private func createAndReveal(in destination: ListDestination) {
        let created = TodoStore(context: context)
            .createTodo(in: destination, calendar: settings.calendar)
        reveal(created.uuid, in: destination)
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
        reveal(id, in: .inbox)
    }

    /// Show `destination` in this window, with `id` ready to be named.
    ///
    /// Wherever the list is reachable in this window — the Inbox is a tab on a
    /// phone and a sidebar row everywhere else; see `show(_:)`. Landing on the
    /// list is not incidental: a row created onto a screen the user cannot see
    /// is a to-do they have no way to name.
    ///
    /// A detail page open over the list is closed, since the row it would
    /// cover is the point.
    private func reveal(_ id: UUID, in destination: ListDestination) {
        let tab = windowState.tab
        let wasCovered = selectedTodo != nil || sidebarTodo != nil || !listNavigator(for: tab).path.isEmpty
        selectedTodo = nil
        createExpansion = .none
        show(destination)

        let captured = CapturedTodo(id: id, destination: destination)
        guard wasCovered, windowState.tab == tab else {
            capturedTodo = captured
            return
        }
        // Whatever covered the list is still sliding away. A keyboard raised
        // during the slide is one the list never makes room for, and the new
        // row ends up behind it.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(550))
            capturedTodo = captured
        }
    }

    // MARK: The create button

    /// Answer a tap on the create button for whatever screen is open.
    ///
    /// A list creates into itself — it knows its own filing rules, and has the
    /// row to put the caret in. Anything that is not a list has no opinion of
    /// its own about where a to-do belongs, so the to-do goes to the Inbox and
    /// the Inbox is shown: Today's summary, the calendar's month and year, and
    /// a to-do's detail page, which is one to-do rather than a list of them.
    private func handleCreateTap() {
        // Read now rather than when the button was last drawn: what is on
        // screen can change without this view being drawn again — see
        // `sidebarCover`.
        if showsListsMenu {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) { createExpansion = .menu }
            return
        }
        // Brain Dump, ready to type: one to-do or several, placed in the list on
        // screen unless the words say otherwise.
        createExpansion = .none
        brainDump = BrainDumpLaunch(typing: true, placement: listOnScreen)
    }

    /// The list a tap on the create button is made over, which is where a
    /// to-do that names no list or date of its own goes.
    ///
    /// `nil`, the Inbox, wherever no list is in front: a to-do's page, the
    /// Today summary, and the calendar zoomed out past a single day.
    private var listOnScreen: ListDestination? {
        // Whatever is pushed over the tab is what is in front.
        switch listNavigator(for: windowState.tab).path.last?.screen {
        case .list(let destination), .calendar(let destination): return destination
        case .todo: return nil
        case nil: break
        }
        if selectedTodo != nil, windowState.tab == .inbox || windowState.tab == .lists { return nil }
        switch windowState.tab {
        case .inbox:
            return .inbox
        case .today:
            return nil
        case .lists:
            return windowState.list
        case .calendar:
            #if os(iOS)
            guard calendarNavigator.level == .day else { return nil }
            return .forCalendarDay(calendarNavigator.selectedDay, calendar: settings.calendar)
            #else
            return nil
            #endif
        }
    }

    /// Answer the hold picker: a list gets a blank to-do, ready to name;
    /// the mic opens Brain Dump listening.
    private func handlePick(_ target: QuickCreateTarget) {
        if let destination = target.destination {
            createAndReveal(in: destination)
        } else {
            createExpansion = .none
            brainDump = BrainDumpLaunch(typing: false)
        }
    }

    /// Open the Brain Dump the Home Screen widget's + or the Brain Dump control asked
    /// for. Like `claimPendingCapture`, taken so only one window answers it.
    /// One already open is left as it is rather than restarted.
    private func claimPendingBrainDump() {
        guard let mode = PendingBrainDump.take(), brainDump == nil else { return }
        createExpansion = .none
        selectedTodo = nil
        brainDump = BrainDumpLaunch(typing: mode == .typing)
    }

    /// Whether the Lists tab's sidebar is the screen in front, where the
    /// create button offers a space or a project rather than a to-do.
    ///
    /// Only where the sidebar is a screen of its own: in compact width, with
    /// no list chosen, and no project's page pushed over it. Beside a list,
    /// the list is what the button is for.
    private var showsListsMenu: Bool {
        #if os(iOS)
        windowState.tab == .lists
            && windowState.list == nil
            && sidebarTodo == nil
            && horizontalSizeClass == .compact
        #else
        false
        #endif
    }

    private var listsMenuItems: [CreateMenuItem] {
        [
            CreateMenuItem(title: "New Project", systemImage: "list.bullet") {
                createExpansion = .none
                sidebarCreation = SidebarCreation(kind: .project)
            },
            CreateMenuItem(title: "New Space", systemImage: "square.stack") {
                createExpansion = .none
                sidebarCreation = SidebarCreation(kind: .space)
            },
        ]
    }

    /// Dims the app behind the open picker or menu. Tapping it closes the
    /// menu; the picker closes when the finger lifts, so it lets touches by.
    @ViewBuilder
    private var createScrim: some View {
        if createExpansion != .none {
            Color.black.opacity(createExpansion == .picker ? 0.18 : 0.08)
                .ignoresSafeArea()
                .contentShape(.rect)
                .onTapGesture {
                    withAnimation(Theme.Animation.panel) { createExpansion = .none }
                }
                .allowsHitTesting(createExpansion == .menu)
                .transition(.opacity)
                .accessibilityHidden(true)
        }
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
                    ListStack(
                        navigator: listNavigator(for: .inbox),
                        windowID: windowState.id,
                        isShowing: windowState.tab == .inbox
                    ) {
                        TodoListView(
                            destination: .inbox,
                            selectedTodo: $selectedTodo,
                            createRequest: createCount(for: .inbox),
                            capturedTodo: $capturedTodo,
                            windowID: windowState.id,
                            isShowing: windowState.tab == .inbox,
                            isCovered: listNavigator(for: .inbox).topList != nil
                        )
                        .todoDetailDestination(selection: $selectedTodo)
                    }
                    .tabArrival(.inbox, travel: tabTravel)
                }
            }

            Tab(AppTab.today.title, systemImage: AppTab.today.symbol, value: AppTab.today) {
                NavigationStack {
                    AISummaryView(
                        request: todayRequest,
                        onOpenSchedule: { day in
                            let date = day.start(calendar: settings.calendar)
                            calendarAnchor = date
                            calendarScale = .day
                            // The schedule is the day's grid, so that is what
                            // opens, whichever level the tab was left on.
                            calendarNavigator.show(day: date, mode: .calendar)
                            windowState.tab = .calendar
                        },
                        onOpenList: { day in
                            show(day.list)
                        }
                    )
                }
                .environment(\.tabTravel, tabTravel)
                .tabArrival(.today, travel: tabTravel)
            }

            Tab(AppTab.lists.title, systemImage: AppTab.lists.symbol, value: AppTab.lists) {
                listsTab
                    .tabArrival(.lists, travel: tabTravel)
            }

            Tab(AppTab.calendar.title, systemImage: AppTab.calendar.symbol, value: AppTab.calendar) {
                calendarTab
                    .tabArrival(.calendar, travel: tabTravel)
            }
        }
        #if os(iOS)
        // Calendar's Today, in the corner opposite the create button: back to
        // today at whichever level the tab is on.
        .overlay(alignment: .bottomLeading) {
            CornerButton(
                isShown: windowState.tab == .calendar && !isCalendarCovered,
                anchor: .bottomLeading
            ) {
                CalendarTodayButton {
                    withAnimation(Theme.Animation.panel) { calendarNavigator.goToToday() }
                }
                .padding(.bottom, Theme.Metrics.createButtonTabBarClearance)
            }
            // Here and not on the whole tab view, where it also animated the
            // first layout of the tab being opened: Today's headline flew in
            // from the corner. The tabs animate themselves — see `TabTravel`.
            .animation(Theme.Animation.panel, value: windowState.tab)
            .animation(Theme.Animation.panel, value: isCalendarCovered)
        }
        #endif
        .overlay { createScrim }
        // One create button for the whole app, floating above the tab bar.
        // What a tap means depends on the screen — see `handleCreateTap` —
        // and holding it offers Inbox, Today and This Week from anywhere.
        .overlay(alignment: .bottomTrailing) {
            // Withdrawn during a Brain Dump, whose overlay has an Add of its
            // own, and while a list is in multi-select — see `CornerButton`.
            CornerButton(isShown: brainDump == nil, anchor: .bottomTrailing) {
                CreateButton(
                    expansion: $createExpansion,
                    menuItems: listsMenuItems,
                    onTap: handleCreateTap,
                    onPick: handlePick
                )
                .padding(.bottom, Theme.Metrics.createButtonTabBarClearance)
            }
        }
        // Over everything, tab bar included: the staged to-dos are not in any
        // list yet, so the overlay belongs to no tab.
        .overlay {
            if let brainDump {
                BrainDumpView(launch: brainDump) { self.brainDump = nil }
                    .transition(.opacity)
            }
        }
        // Leaving the screen a menu was opened on takes the menu with it.
        .onChange(of: showsListsMenu) { _, shows in
            if !shows, createExpansion == .menu { createExpansion = .none }
        }
        .animation(Theme.Animation.panel, value: createExpansion)
        .task {
            guard !didRunLaunchTasks else { return }
            didRunLaunchTasks = true
            // Before the rest: the button that captured it foregrounded the app
            // precisely so the user could name the row, so showing it is the
            // first thing owed to them rather than something to do after the
            // reminder scan.
            claimPendingCapture()
            claimPendingBrainDump()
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
            claimPendingBrainDump()
            claimIntentNavigation()

            // "Overdue" and "this week" in the search index move with the
            // calendar, not with edits.
            SpotlightIndexer.shared.refreshIfStale()

            // A day can turn over while the app is backgrounded, which is
            // exactly when a daily series falls due. Generation is idempotent,
            // so running it on every foreground costs a fetch and cannot
            // produce a duplicate.
            RecurrenceEngine(context: context).generateDueInstances()

            // The app opened again, as far as the user is concerned.
            PlaceWeatherService.shared.preload(context: context, settings: settings)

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

    /// Whether a project opened from the calendar is on top of it.
    private var isCalendarCovered: Bool { listNavigator(for: .calendar).topList != nil }

    /// Calendar: year, month and day on iOS, zoomed between like Calendar's;
    /// the day and week grid everywhere else.
    @ViewBuilder
    private var calendarTab: some View {
        ListStack(
            navigator: listNavigator(for: .calendar),
            windowID: windowState.id,
            isShowing: windowState.tab == .calendar
        ) {
            #if os(iOS)
            CalendarTabView(
                navigator: calendarNavigator,
                selectedTodo: $calendarSelectedTodo,
                chosenScale: $calendarScale,
                createRequest: createCount(for: .calendar),
                windowID: windowState.id,
                isShowing: windowState.tab == .calendar && !isCalendarCovered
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
                isShowing: windowState.tab == .calendar && !isCalendarCovered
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
            SidebarView(
                selection: listSelection,
                selectedTodo: sidebarSelection,
                pushedTodo: $sidebarTodo,
                creation: $sidebarCreation
            )
                #if os(iOS)
                // Going back to the sidebar on a phone leaves the split
                // view's selection on the list just left until something
                // else updates it — so the create button went on creating
                // into a list nobody could see, and asking to show that same
                // list again changed nothing and so pushed nothing. Clearing
                // it as the sidebar comes back keeps "no list chosen" true
                // while the sidebar is in front.
                //
                // Only once it has been covered: at launch the sidebar
                // appears for a moment before the restored list is pushed
                // over it, and clearing then would undo the restore.
                //
                // And only once the user is really back: clearing it while a
                // finger is still swiping the list away removes the list on
                // the spot. See `ScreenReturn`.
                .onScreenReturn {
                    guard horizontalSizeClass == .compact, sidebarCover.wasCovered else { return }
                    sidebarCover.wasCovered = false
                    if windowState.list != nil { windowState.list = nil }
                }
                .onDisappear { sidebarCover.wasCovered = true }
                #endif
                .navigationSplitViewColumnWidth(
                    min: 200, ideal: Theme.Metrics.sidebarWidth, max: 320
                )
        } detail: {
            ListStack(
                navigator: listNavigator(for: .lists),
                windowID: windowState.id,
                isShowing: windowState.tab == .lists
            ) {
                TodoListView(
                    destination: windowState.list ?? .today,
                    selectedTodo: $selectedTodo,
                    createRequest: createCount(for: .lists),
                    // Claimed only by the list it was created for; see
                    // `DestinationTodoList.claimCapturedTodo`.
                    capturedTodo: $capturedTodo,
                    windowID: windowState.id,
                    isShowing: windowState.tab == .lists,
                    isCovered: listNavigator(for: .lists).topList != nil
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

        // Ready for the Today screen, whichever tab the app opens on.
        PlaceWeatherService.shared.preload(context: context, settings: settings)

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

/// A button floating in a bottom corner of the shell, out of the way while a
/// list is in multi-select: the action bar needs the corner, and neither button
/// is an action on a selection. See `MultiSelectPresence`.
///
/// A view of its own so that it, and not `RootView`, is what watches for the
/// bar. A list with a selection takes its bar with it on every switch away
/// from its tab and back, and redrawing the tab view in the middle of a switch
/// makes the tab bar slide back to the tab just left. See
/// `RootView.sidebarCover`.
private struct CornerButton<Content: View>: View {
    /// Whether the screen in front wants the button at all.
    let isShown: Bool
    let anchor: UnitPoint
    @ViewBuilder let content: Content

    @State private var multiSelect = MultiSelectPresence.shared

    var body: some View {
        ZStack {
            if isShown && !multiSelect.isActive {
                content
                    // Scales out of the corner it sits in rather than blinking.
                    .transition(.scale(scale: 0.5, anchor: anchor).combined(with: .opacity))
            }
        }
        .animation(Theme.Animation.panel, value: multiSelect.isActive)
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
    // The whole shell: four tabs, with Today's summary showing first.
    RootView(windowState: .constant(WindowState()))
        .previewEnvironment()
}
#endif

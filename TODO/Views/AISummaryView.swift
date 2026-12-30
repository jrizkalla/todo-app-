//
//  AISummaryView.swift
//  TODO
//
//  Created by John Rizkalla on 8/8/26.
//
import Combine
import SwiftUI
import SwiftData

/// The Today screen: today and tomorrow, side by side over one wallpaper.
///
/// Opens on today, or on tomorrow once today is over (`SummaryDay.opening`),
/// and swipes between the two.
struct AISummaryView : View {
    
    @Environment(AppSettings.self) private var settings
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @StateObject var weatherService = TodoWeatherService.shared
    @State private var placeWeather = PlaceWeatherService.shared
    @StateObject var aiSummaryService = AISummaryService(userInfo: .default)
    @State var summary: AISummary?
    /// Shared with the calendar for its access and its count of writes. The
    /// events themselves are kept in `events`: the store's own list belongs to
    /// whichever grid loaded it last, and holds that grid's days.
    @State private var eventStore = CalendarEventStore.shared
    /// Today's and tomorrow's events.
    @State private var events: [CalendarEvent] = []
    /// Whether `events` has been filled yet, if only with nothing.
    @State private var hasLoadedEvents = false

    /// The day on screen. Written by the swipe and by `settleArrival`.
    @State private var day: SummaryDay? = .today
    /// The day last on screen, for while a swipe has `day` at neither.
    private var shownDay: SummaryDay { day ?? .today }
    /// Whether the card is up as the page, on either day.
    @State private var isPage = false
    @State private var reveal = SummaryReveal()

    /// Set from arriving at the screen until the day to show is settled, which
    /// waits on the events.
    @State private var isArriving = false
    /// Set once the user swipes to a day themselves. Their choice stands, over
    /// trips to other tabs, until the app is left or the day changes.
    @State private var hasChosenDay = false
    /// The day a swipe set off from, until it comes to rest.
    @State private var dayBeforeSwipe: SummaryDay?
    /// The item a widget asked for, until the app is next left.
    @State private var focus: TodayFocus?
    /// The last request answered, so coming back to the tab does not answer
    /// it again.
    @State private var answeredRequest: UUID?
    /// Whether the app has been in the background since the last arrival.
    @State private var wasInBackground = false

    @Query private var savedSummaries: [SavedAISummary]

    /// Dated, unresolved work — the pool behind every card on this screen.
    ///
    /// The summary asks three questions of it (today, tomorrow, overdue) and
    /// all three are windows on the same set, so one predicate serves them all.
    /// Undated capture and resolved history can never answer any of them, and
    /// are now excluded by SQLite rather than by three separate in-memory
    /// passes over the whole store.
    ///
    /// `TodoQueries.today`/`tomorrow`/`overdue` still run over this, which is
    /// what keeps their exact date and Focus rules — they are just running over
    /// the dated rows instead of every row.
    @Query(TodoQueries.datedUnresolvedDescriptor())
    var todos: [Todo]

    /// Set when a widget has asked for this screen.
    var request: TodayRequest?
    /// Tapping a day's schedule card. The Today tab wires this to the calendar.
    var onOpenSchedule: ((SummaryDay) -> Void)?
    /// Tapping a day's Progress or Any Time card. The Today tab wires this to
    /// the day's list.
    var onOpenList: ((SummaryDay) -> Void)?
    
    var timeOfDay: String {
        TimeOfDay.from(date: .init()).rawValue
    }
    
    var nameGreeting: String {
        settings.userInfo.name.map {
            " \($0)"
        } ?? ""
    }

    var greeting: String { "Good \(timeOfDay)\(nameGreeting)" }

    // MARK: Which day

    /// The screen has come up: decide which day it shows.
    ///
    /// Straight away where today's to-dos settle it, so the usual case never
    /// waits. Otherwise it is down to the events, and `settleArrival` decides
    /// once `loadEvents` has them.
    ///
    /// Only on arriving. Ticking off the last thing of the day leaves the user
    /// on the page they did it on, looking at "All clear".
    private func arrive(forgettingChoice: Bool = false) {
        dayBeforeSwipe = nil
        if forgettingChoice { hasChosenDay = false }
        guard !hasChosenDay else { return }
        isArriving = true
        if openingDay(events: []) == .today || !settings.showCalendarEvents { settleArrival() }
    }

    /// Show what a widget asked for.
    ///
    /// The screen alone opens on whichever day it would have. An item is one
    /// of today's, so for that it is always today.
    private func answer(_ request: TodayRequest?) {
        guard let request, request.id != answeredRequest else { return }
        answeredRequest = request.id
        guard let todo = request.todo else {
            focus = nil
            arrive(forgettingChoice: true)
            return
        }
        isArriving = false
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            day = .today
            focus = TodayFocus(request: request.id, todo: todo)
        }
    }

    private func settleArrival() {
        guard isArriving else { return }
        isArriving = false
        let opening = openingDay(events: events)
        guard opening != day else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { day = opening }
    }

    private func openingDay(events: [CalendarEvent]) -> SummaryDay {
        .opening(at: Date(), todos: todos, events: events, calendar: settings.calendar)
    }

    /// Load both days' events for the cards, and settle the day to show if that
    /// was waiting on them.
    ///
    /// Access is only requested if the user has turned calendar events on, so
    /// the summary never prompts for a permission the feature does not use.
    private func loadEvents() async {
        defer {
            settleArrival()
            if !Task.isCancelled { hasLoadedEvents = true }
        }
        guard settings.showCalendarEvents else {
            events = []
            return
        }
        if !eventStore.hasAccess {
            guard await eventStore.requestAccess() else { return }
        }

        let loaded = await eventStore.fetchSummaryEvents(settings: settings)
        // Replaced by a newer load, which will bring its own.
        guard !Task.isCancelled else { return }
        events = loaded
    }

    /// Everything the weather elsewhere is worked out from. `nil` until the
    /// events are in: without them, the cards loaded at launch would go and
    /// come back.
    private var plans: PlaceWeatherService.Plans? {
        guard hasLoadedEvents else { return nil }
        return .init(todos: todos, events: events, home: weatherService.located, calendar: settings.calendar)
    }

    // MARK: Headline

    @ScaledMetric(relativeTo: .largeTitle) private var headlineSize: CGFloat = 34

    /// The one line on the wallpaper at rest. For today, the model's few words
    /// on the day, greeting and status in one; for tomorrow, what it holds.
    ///
    /// In a `TimelineView` so the stand-in greeting turns from afternoon to
    /// evening, and the count follows midnight, without an unrelated redraw.
    private func headline(for day: SummaryDay) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            switch day {
            case .today:
                TodayHeadline(
                    generated: summary?.headline(words: settings.summaryHeadlineWords),
                    greeting: greeting,
                    day: settings.calendar.startOfDay(for: context.date),
                    calendar: settings.calendar,
                    size: headlineSize
                )
            case .tomorrow:
                SummaryHeadline(
                    text: TomorrowStatus.phrase(
                        todos: todos, events: events, now: context.date, calendar: settings.calendar
                    ),
                    size: headlineSize
                )
            }
        }
    }

    // MARK: Body

    private func page(for day: SummaryDay) -> some View {
        SummaryDayPage(
            day: day,
            todos: todos,
            events: events,
            weather: weatherService.state,
            placeWeather: placeWeather.places[day] ?? [],
            reveal: reveal,
            focus: day == .today ? focus : nil,
            isPage: $isPage,
            onOpenSchedule: onOpenSchedule.map { open in { open(day) } },
            onOpenAnyTime: onOpenList.map { open in { open(day) } },
            onAllowWeather: weatherService.requestAccess,
            onRetryWeather: weatherService.refresh,
            // Busy with this page already, so it is not swapped under them.
            onInteract: { isArriving = false }
        ) {
            headline(for: day)
        }
    }

    var body: some View {
        ZStack {
            SummaryBackdrop(reveal: reveal, day: shownDay, background: settings.summaryBackground)

            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(SummaryDay.allCases) { day in
                        page(for: day)
                            .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition(id: $day)
            .onScrollPhaseChange { _, phase in
                switch phase {
                case .interacting:
                    isArriving = false
                    if dayBeforeSwipe == nil { dayBeforeSwipe = shownDay }
                case .idle:
                    dayBeforeSwipe = nil
                default:
                    break
                }
            }
            // As the swipe crosses over rather than once it rests: a tab
            // tapped while it glides would otherwise lose the choice.
            .onChange(of: day) { _, day in
                if let dayBeforeSwipe, let day, day != dayBeforeSwipe { hasChosenDay = true }
            }
        }
        .onAppear { arrive() }
        .onChange(of: request, initial: true) { _, request in answer(request) }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                wasInBackground = true
                focus = nil
            case .active where wasInBackground:
                wasInBackground = false
                arrive(forgettingChoice: true)
                weatherService.refresh()
                Task { await loadEvents() }
            default:
                break
            }
        }
        // Tomorrow has become today.
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            arrive(forgettingChoice: true)
            Task { await loadEvents() }
        }
        .task(id: [settings.showCalendarEvents ? 1 : 0, eventStore.revision]) { await loadEvents() }
        .task { await refreshSummary() }
        .task {
            // Again every so often for a screen left open, as on a Mac.
            while !Task.isCancelled {
                weatherService.refresh()
                try? await Task.sleep(for: .seconds(TodoWeatherService.refreshInterval))
            }
        }
        .task(id: plans) {
            // Titles change a letter at a time, and events and forecast arrive
            // one after the other.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let plans else { return }
            await placeWeather.load(plans, calendar: settings.calendar)
        }
        .onChange(of: weatherService.forecast) {
            Task { await refreshSummary() }
        }
    }

    /// Show the saved summary if it still describes the current day, otherwise
    /// generate a new one.
    ///
    /// The saved fingerprint is what decides, not the clock: a summary from
    /// earlier today is only still true if the tasks, events, forecast, user
    /// info, and instructions behind it have not moved. `generatedOn` still
    /// gates on the day so a summary never survives midnight, since the
    /// fingerprint deliberately leaves the date out.
    @MainActor
    private func refreshSummary() async {
        let now = Date()
        let filterPast: (Todo) -> Bool = { todo in
            todo.endDate.map { now <= $0 } ?? true
        }
        let memoryStore = MemoryStore(context: context)

        aiSummaryService.userInfo = settings.userInfo
        aiSummaryService.weather = weatherService.forecast
        aiSummaryService.visibleCalendars = settings.visibleCalendars
        // Read before generating, so the facts learned earlier today are in
        // front of the model for the refinements that follow.
        aiSummaryService.memory = settings.memoryEnabled ? memoryStore.promptText() : nil
        aiSummaryService.isRemembering = settings.memoryEnabled
        aiSummaryService.headlineWords = settings.summaryHeadlineWords
        aiSummaryService.reminders = .init(
            scheduled: TodoQueries.today(todos).filter(filterPast).map { $0.toStruct() },
            overdue: TodoQueries.overdue(todos).filter(filterPast).map { $0.toStruct() }
        )
        // Needed once the day winds down, when the summary starts looking ahead
        // rather than listing what is left.
        aiSummaryService.tomorrow = TodoQueries.tomorrow(todos).map { $0.toStruct() }

        let saved = savedSummaries.first { Calendar.current.isDateInToday($0.generatedOn) }
        if let saved, await saved.fingerprint.matches(aiSummaryService.fingerprint(now: now)) {
            summary = saved.summary
            return
        }

        guard let result = await aiSummaryService.generateSummary() else { return }
        summary = result.summary

        var fingerprint = result.fingerprint
        if settings.memoryEnabled, !result.facts.isEmpty {
            memoryStore.remember(result.facts)

            // The saved fingerprint has to describe the memory as the *next*
            // refresh will read it, not as this prompt saw it. Leaving it at
            // the pre-learning value guarantees a mismatch on the very next
            // pass, which regenerates a summary that would say the same thing —
            // and can learn again, so the cycle does not settle.
            //
            // Safe because a fact the model just wrote down was, by
            // construction, already in front of it when it wrote this summary.
            aiSummaryService.memory = memoryStore.promptText()
            fingerprint.user = SummaryFingerprint.user(settings.userInfo)
                + SummaryFingerprint.memory(aiSummaryService.memory)
        }

        TodoStore(context: context).updateAISummary(
            .init(summary: result.summary, fingerprint: fingerprint)
        )

        await compactMemoryIfNeeded(memoryStore)
    }

    /// Consolidate the memory file once it has grown enough.
    ///
    /// After the summary rather than before it: compaction is housekeeping, and
    /// the user is waiting on the text at the top of the screen. It also runs
    /// at most once per generation, which is already rate-limited by the
    /// fingerprint.
    @MainActor
    private func compactMemoryIfNeeded(_ store: MemoryStore) async {
        guard settings.memoryEnabled,
              let memory = store.fetch(),
              memory.needsCompaction
        else { return }

        guard let compacted = await aiSummaryService.compactMemory(memory.text) else { return }
        store.recordCompaction(text: compacted)
    }
}

/// The Today screen's headline: the model's short line on the day, or, until
/// it has written one, the greeting and the count it stands in for.
///
/// Its own query for the same reason as `TodayProgressSection`: the stand-in
/// needs the finished work too, which the summary's unresolved-only fetch
/// leaves out. Built from the same descriptor and segments as that card, so
/// the count here and the bar on the sheet agree.
struct TodayHeadline: View {
    @Query private var fetched: [Todo]
    var generated: String?
    var greeting: String
    var size: CGFloat

    init(generated: String?, greeting: String, day: Date, calendar: Calendar = .current, size: CGFloat) {
        _fetched = Query(TodoQueries.progressDescriptor(calendar: calendar, now: day))
        self.generated = generated
        self.greeting = greeting
        self.size = size
    }

    private var text: String {
        if let generated { return generated }
        let segments = ProgressSegment.segments(for: fetched)
        let done = segments.filter(\.isDone).count
        return "\(greeting). \(TodayStatus.phrase(done: done, total: segments.count))."
    }

    var body: some View {
        SummaryHeadline(text: text, size: size)
    }
}

/// The large line on the Today screen's wallpaper, whichever day it is about.
struct SummaryHeadline: View {
    var text: String
    var size: CGFloat
    /// Set once the line has been on screen a moment. The saved headline
    /// replaces the greeting right after the first layout, and animating that
    /// swap also animated the layout: the greeting drifted in from the corner.
    @State private var hasSettled = false

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .bold))
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .minimumScaleFactor(0.6)
            // Two shadows make the border: a tight dark edge that holds the
            // letters against a bright patch, and a wide soft one that lifts
            // the line off a busy photo without boxing it in.
            .shadow(color: .black.opacity(0.45), radius: 1.5)
            .shadow(color: .black.opacity(0.3), radius: 12)
            .contentTransition(.opacity)
            .animation(hasSettled ? .easeInOut(duration: 0.4) : nil, value: text)
            .task {
                try? await Task.sleep(for: .seconds(0.3))
                hasSettled = true
            }
            .accessibilityAddTraits(.isHeader)
    }
}

#if DEBUG

#Preview {
    AISummaryView(
        summary: .init(
            quickSummary: "Good afternoon John, renew your passport today.",
            detailedSummary: []
        )
    )
        .previewEnvironment()
}

#endif

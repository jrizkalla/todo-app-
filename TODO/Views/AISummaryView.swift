//
//  AISummaryView.swift
//  TODO
//
//  Created by John Rizkalla on 8/8/26.
//
import SwiftUI
import WeatherKit
import SwiftData

struct AISummaryView : View {
    
    @Environment(AppSettings.self) private var settings
    @Environment(\.modelContext) private var context
    @StateObject var weatherService = TodoWeatherService.shared
    @StateObject var aiSummaryService = AISummaryService(userInfo: .default)
    @State var summary: AISummary?
    /// Shared with the calendar so both read the same loaded range.
    @State private var eventStore = CalendarEventStore.shared
    @State private var showAIDebugView = false
    /// Bumped whenever a *newly generated* summary replaces the one on screen.
    ///
    /// What the chat clears its thread on. Deliberately not bumped when a saved
    /// summary is restored unchanged: that is the same day being described by
    /// the same text, so a conversation about it is still valid.
    @State private var summaryGeneration = 0

    /// Whether the cards are up. At rest the screen is the wallpaper, a
    /// greeting, and a word on how the day is going; swiping up brings the
    /// cards over a blurred backdrop.
    @State private var isRevealed = false
    /// How far the finger has dragged the resting screen, in points (negative
    /// is up). Live only while the drag is under way.
    @State private var restingDrag: CGFloat = 0
    /// How far the cards are pulled down past their top, in points. Pulling
    /// far enough and letting go puts them away.
    @State private var pullDown: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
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

    /// Tapping the schedule card. The Today tab wires this to the calendar.
    var onOpenSchedule: (() -> Void)?
    /// Tapping the Progress or Any Time card. The Today tab wires this to the
    /// Today list.
    var onOpenAnyTime: (() -> Void)?
    
    var timeOfDay: String {
        TimeOfDay.from(date: .init()).rawValue
    }
    
    var nameGreeting: String {
        settings.userInfo.name.map {
            " \($0)"
        } ?? ""
    }

    var greeting: String { "Good \(timeOfDay)\(nameGreeting)" }

    // MARK: Reveal

    /// Drag needed to bring the cards fully up.
    private let revealDistance: CGFloat = 260
    /// Pull past the top of the cards that puts them away on release.
    private let dismissThreshold: CGFloat = 90

    /// 0 at rest, 1 with the cards up; in between while a drag is under way.
    ///
    /// Derived from the finger rather than stored, so the backdrop, the cards,
    /// and the resting text all move together and a release animates them all
    /// from wherever the finger let go.
    private var revealProgress: Double {
        if isRevealed {
            // Pulling the cards down eases them back toward rest, so the
            // gesture that puts them away is visible before it commits.
            return 1 - min(max(pullDown / (dismissThreshold * 2.5), 0), 1)
        }
        return min(max(-restingDrag / revealDistance, 0), 1)
    }

    private func setRevealed(_ revealed: Bool) {
        withAnimation(Theme.Animation.panel) {
            isRevealed = revealed
            restingDrag = 0
        }
    }

    /// Swipe up anywhere on the resting screen. The bottom label is where it
    /// is invited, but a swipe that starts a little higher means the same.
    private var revealGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                // Downward drags have nothing to reveal; let them sit still
                // rather than pulling the wallpaper off the screen.
                restingDrag = min(value.translation.height, 0)
            }
            .onEnded { value in
                let flung = -value.predictedEndTranslation.height > revealDistance
                setRevealed(flung || revealProgress > 0.4)
            }
    }

    /// Load today's events for the inline calendar.
    ///
    /// Access is only requested if the user has turned calendar events on, so
    /// the summary never prompts for a permission the feature does not use.
    private func loadEvents() async {
        guard settings.showCalendarEvents else {
            eventStore.clear()
            return
        }
        if !eventStore.hasAccess {
            guard await eventStore.requestAccess() else { return }
        }

        let calendar = settings.calendar
        let start = calendar.startOfDay(for: Date())
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return }

        await eventStore.loadEvents(from: start, to: end, calendarIdentifiers: settings.visibleCalendars)
    }
    
    
    /// Greeting and generated text, on glass.
    ///
    /// One panel rather than a card per bullet: the summary is a single piece
    /// of prose, and slicing it up would make the screen read as a list of
    /// unrelated notes.
    private var summaryPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(greeting)
                    .font(.largeTitle)
                    .fontWeight(.medium)
                Spacer()
                if settings.developerDebugMode || true {
                    Button {
                        showAIDebugView = true
                    } label: {
                        Image(systemName: "gear")
                    }
                }
            }

            if let summary {
                if let quickSummary = summary.quickSummary {
                    Text(
                        (try? AttributedString(markdown: quickSummary)) ??
                        AttributedString(quickSummary)
                    )
                    .font(.headline)
                }
                if summary.detailedSummary.count > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(summary.detailedSummary, id: \.self) { bullet in
                            HStack(alignment: .top, spacing: 6) {
                                Text("•").fontWeight(.bold)
                                Text(
                                    (try? AttributedString(markdown: bullet)) ??
                                    AttributedString(bullet)
                                )
                            }
                        }
                    }
                    .font(.subheadline)
                }
            } else {
                HStack {
                    ProgressView()
                        .tint(.white)
                    Text("Summarizing your day...")
                        .font(.subheadline)
                }
            }

            // Directly under the text it asks about, sharing its session.
            if summary != nil {
                Divider().overlay(.white.opacity(0.25))
                DayChatView(
                    service: aiSummaryService,
                    summaryGeneration: summaryGeneration
                )
            }
        }
        .sheet(isPresented: $showAIDebugView) {
            DebugAISummaryView(aiSummaryService: aiSummaryService)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
        .padding([.top], 10)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        // The panel grows as the generated text replaces the spinner; without
        // this the card snaps to its full height in one frame.
        .animation(Theme.Animation.listChange, value: summary?.quickSummary)
        .animation(Theme.Animation.listChange, value: summary?.detailedSummary)
    }

    /// The schedule and Any Time cards, or a single "All clear" in their place.
    ///
    /// Each card hides itself when it has nothing to show; this decides what to
    /// do when that leaves nothing at all. The emptiness checks come from the
    /// cards themselves (`hasContent`) rather than being reimplemented here, so
    /// the placement and the card can never disagree about whether it is empty.
    ///
    /// Wrapped in a `TimelineView` because whether the schedule card has content
    /// depends on the time of day: the last meeting ending has to make the card
    /// give way to "All clear" on its own, not at the next redraw that happens
    /// for some unrelated reason.
    private var dayCards: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let schedule = InlineCalendarCard(
                todos: todos,
                events: eventStore.events,
                calendar: settings.calendar,
                defaultDuration: settings.defaultEventDuration,
                onOpen: onOpenSchedule
            )
            let hasSchedule = schedule.hasContent(now: context.date)
            let hasAnyTime = TodoListCard.hasContent(todos: todos)

            VStack(spacing: 14) {
                // Leads the day's cards: how far in, before what is left.
                TodayProgressCard(
                    day: settings.calendar.startOfDay(for: context.date),
                    calendar: settings.calendar,
                    onOpen: onOpenAnyTime
                )

                if hasSchedule || hasAnyTime {
                    if hasSchedule { schedule }
                    if hasAnyTime { TodoListCard(todos: todos, onOpen: onOpenAnyTime) }
                } else {
                    AllClearCard()
                }
            }
            // Finishing the last thing swaps the cards for "All clear" rather
            // than making it appear where they were cut.
            .animation(Theme.Animation.listChange, value: hasSchedule)
            .animation(Theme.Animation.listChange, value: hasAnyTime)
        }
    }

    /// The wallpaper at rest: a greeting at the top and, over a blur that
    /// fades in at the bottom, a word on how the day is going.
    ///
    /// In a `TimelineView` so the greeting turns from afternoon to evening, and
    /// the count follows midnight, without waiting for an unrelated redraw.
    private var restingScreen: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let progress = revealProgress

            VStack(spacing: 0) {
                Text(greeting)
                    .font(.largeTitle)
                    .restingTextStyle()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.top, 10)
                    .opacity(1 - progress)
                    .offset(y: reduceMotion ? 0 : -40 * progress)

                Spacer(minLength: 0)

                Button {
                    setRevealed(true)
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "chevron.up")
                        TodayStatusLabel(
                            day: settings.calendar.startOfDay(for: context.date),
                            calendar: settings.calendar
                        )
                    }
                    .font(.title2)
                    .restingTextStyle()
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows today's cards")
                .padding(.bottom, 16)
                // Rides a little way up with the finger, so the label reads as
                // the thing being lifted.
                .offset(y: reduceMotion ? 0 : restingDrag * 0.35)
                .opacity(1 - progress)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(alignment: .bottom) {
                // Fades in from clear so there is no edge where the blur
                // begins; runs under the tab bar to the bottom of the screen.
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .environment(\.colorScheme, .dark)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .black.opacity(0.75), location: 0.55),
                                .init(color: .black, location: 1),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    // Measured from the bottom of the screen, not of the safe
                    // area: the fixed height sits inside a flexible frame that
                    // runs under the tab bar, so the blur reaches the edge.
                    .frame(height: 320)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom)
                    .opacity(1 - progress)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(revealGesture)
        }
    }

    /// The glance at the day — summary, weather, schedule, list — that the
    /// swipe brings up.
    private var cards: some View {
        let progress = revealProgress

        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // The greeting and the generated text are the one thing not
                // on a card of its own, so they get their own glass panel
                // rather than sitting on the photo.
                summaryPanel

                // The cards stand on their own: they render from local data,
                // so the glance at today's weather, schedule, and list is
                // there immediately rather than waiting on the model.
                Spacer().frame(height: 14)

                VStack(spacing: 14) {
                    WeatherSummaryCard(forecast: weatherService.weather)

                    dayCards
                }
            }
            .padding([.leading, .trailing])
            .padding(.bottom, 24)
            .opacity(progress)
            .offset(y: reduceMotion ? 0 : 160 * (1 - progress))
        }
        .scrollContentBackground(.hidden)
        // How far the content is pulled down past its top. Only the overscroll
        // counts: scrolling down through the cards is not a request to leave.
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            -(geometry.contentOffset.y + geometry.contentInsets.top)
        } action: { _, overscroll in
            pullDown = max(overscroll, 0)
        }
        .onScrollPhaseChange { old, new in
            guard isRevealed, old == .interacting, new != .interacting else { return }
            if pullDown > dismissThreshold { setRevealed(false) }
        }
        .allowsHitTesting(isRevealed)
        .accessibilityHidden(!isRevealed)
        .accessibilityAction(.escape) { setRevealed(false) }
    }

    var body: some View {
        ZStack {
            SummaryBackgroundView(
                background: settings.summaryBackground,
                veil: revealProgress
            )
                // Changing the backdrop in Settings crosses over rather than
                // cutting, which is jarring on something filling the screen.
                .id(settings.summaryBackground)
                .transition(.opacity)
                .animation(Theme.Animation.panel, value: settings.summaryBackground)

            cards

            if !isRevealed {
                restingScreen
            }
        }
        .task(id: settings.showCalendarEvents) { await loadEvents() }
        .task { await refreshSummary() }
        .onChange(of: weatherService.weather) {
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
        aiSummaryService.weather = weatherService.weather
        aiSummaryService.visibleCalendars = settings.visibleCalendars
        // Read before generating, so the facts learned earlier today are in
        // front of the model for the refinements that follow.
        aiSummaryService.memory = settings.memoryEnabled ? memoryStore.promptText() : nil
        aiSummaryService.isRemembering = settings.memoryEnabled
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
        summaryGeneration += 1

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

/// The resting screen's word on the day, e.g. "Halfway done" or "2 left".
///
/// Its own query for the same reason as `TodayProgressCard`: it needs the
/// finished work too, which the summary's unresolved-only fetch leaves out.
/// Built from the same descriptor and segments as that card, so the word at
/// rest and the ring one swipe up count the same day.
struct TodayStatusLabel: View {
    @Query private var fetched: [Todo]

    init(day: Date, calendar: Calendar = .current) {
        _fetched = Query(
            TodoQueries.todayDescriptor(calendar: calendar, now: day, includeResolved: true)
        )
    }

    var body: some View {
        let segments = ProgressSegment.segments(for: TodoQueries.finish(fetched, for: .today))
        let done = segments.filter(\.isDone).count

        Text(TodayStatus.phrase(done: done, total: segments.count))
            .contentTransition(.numericText())
            .animation(Theme.Animation.toggle, value: done)
            .animation(Theme.Animation.toggle, value: segments.count)
    }
}

private extension View {
    /// Text set straight on the wallpaper. The photo is shown as chosen, with
    /// no dimming, so a soft shadow is what keeps white text readable on a
    /// bright one.
    func restingTextStyle() -> some View {
        fontWeight(.medium)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
    }
}

struct DebugAISummaryView: View {
    var aiSummaryService: AISummaryService
    /// Built in a `task` rather than in `body`: the fingerprint reads the
    /// user's calendars, which is a cross-process call that must not sit in a
    /// view body.
    @State private var instructions: String?

    var body: some View {
        ScrollView {
            Text(instructions ?? "Loading…")
                .lineLimit(1...)
                .padding()
        }
        .task {
            instructions = await aiSummaryService.fingerprint().instructions.description
        }
    }
}


#if DEBUG

#Preview("AISummary") {
    DebugAISummaryView(aiSummaryService: .init(userInfo: .default))
}

#Preview {
    AISummaryView(
        summary: .init(
            quickSummary: "Busy day ahead with multiple tasks scheduled and **high precipitation expected**.",
            detailedSummary: [
                "Today is a busy day with several tasks scheduled.",
                "You have a pending 'Test' task with notes about cleaning the kitchen—floor, stove, fridge, and microwave—that **has** a state of 'started' and was assigned on 8/7/26.",
                "Additionally, there are two overlapping tasks on 8/8/26: 'Overlap1' from 2:00 PM for 1 hour, and 'Overlap2' from 2:10 PM for 1 hour, both with a state of 'open' and no due date.",
                "The weather in your location is warm and rainy, with high temperatures reaching up to 98.2°F and significant precipitation throughout the week, so you should dress for warm, wet conditions.",
                "Your day includes both indoor cleaning and scheduled tasks, with a commute likely involving weather-related considerations."
                ]
        )
    )
        .padding(.top)
        .previewEnvironment()
}

#endif

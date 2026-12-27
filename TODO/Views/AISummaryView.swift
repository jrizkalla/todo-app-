//
//  AISummaryView.swift
//  TODO
//
//  Created by John Rizkalla on 8/8/26.
//
import SwiftUI
import WeatherKit
import SwiftData
import UniformTypeIdentifiers

struct AISummaryView : View {
    
    @Environment(AppSettings.self) private var settings
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @StateObject var weatherService = TodoWeatherService.shared
    @StateObject var aiSummaryService = AISummaryService(userInfo: .default)
    @State var summary: AISummary?
    /// Shared with the calendar so both read the same loaded range.
    @State private var eventStore = CalendarEventStore.shared

    /// How far the content has scrolled, in points from its top. The resting
    /// screen is the first screenful of the scroll view, so this runs from 0 at
    /// rest to `pageHeight` with the cards at the top of the screen.
    @State private var scrollOffset: CGFloat = 0
    /// The visible height of the scroll view: one resting screen.
    @State private var pageHeight: CGFloat = 0
    /// `scrollOffset` when the finger went down, so a release can tell which
    /// way the user meant to go. See `RestingPageSnap`.
    @State private var scrollStart: CGFloat = 0
    /// Drives the scroll view for the grabber's tap and the escape gesture.
    @State private var scrollPosition = ScrollPosition()
    /// Whether the card has become the page: its glass, rounded top and
    /// grabber faded away and the wallpaper gone to white, leaving a plain
    /// scroll view of the day's cards.
    ///
    /// Set only once the card is at the top *and* the user has let go: fading
    /// the wallpaper while the finger is still moving the card would make the
    /// screen change under them before they have decided where it goes.
    /// Cleared once the card is back down, or caught on its way there. Pulling
    /// the page down past its top brings the card back by degrees in the
    /// meantime; see `cardLook`.
    @State private var isPage = false
    /// Whether a finger is on the scroll view.
    @State private var isDragging = false
    /// Recent scroll offsets, for the card's speed when the finger lifts.
    @State private var velocity = ScrollVelocityTracker()
    /// Drives the card's snap one frame at a time. See `setRevealed`.
    @State private var snapClock = FrameClock()
    /// While a snap runs, so the scroll view's own snapping stands aside.
    @State private var isSnapping = false
    /// The large title's own width and the width of its row, for centring it
    /// as it shrinks into the small one. See `title`.
    @State private var titleWidth: CGFloat = 0
    @State private var titleRowWidth: CGFloat = 0
    /// The card the user is moving by its title, while they are.
    @State private var draggedCard: TodayCard?
    /// Each card's height, for deciding when a dragged card has passed the
    /// middle of the one under it. See `TodayCardDrop`.
    @State private var cardHeights: [TodayCard: CGFloat] = [:]
    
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

    /// How much of the card shows above the tab bar at rest: the grabber and
    /// the top of the first panel, enough to say there is more below.
    private let peekHeight: CGFloat = 96

    /// How far the card travels between its two resting places: the scroll
    /// offset at which its top meets the top of the screen.
    private var travel: CGFloat { max(pageHeight - peekHeight, 0) }

    /// 0 at rest, 1 with the card up, read straight off the scroll position
    /// so the veil and the headline's fade track the finger exactly.
    private var revealProgress: Double {
        guard travel > 0 else { return 0 }
        return min(max(scrollOffset / travel, 0), 1)
    }

    /// Whether the card's top is at the top of the screen (or scrolled past
    /// it, into the card's own content).
    private var isCardAtTop: Bool { travel > 0 && scrollOffset >= travel - 1 }

    /// How far the card is below the top, as a share of `dismissDistance`:
    /// 0 at the top or scrolled into the page, 1 once letting go would put it
    /// away.
    private var pullProgress: Double {
        min(max((travel - scrollOffset) / dismissDistance, 0), 1)
    }

    /// How much the card looks like a card, from 0 as the page to 1.
    ///
    /// A card all the way until it has settled at the top. As the page, it
    /// stays plain while scrolled and comes back bit by bit as the page is
    /// pulled down past its top, whole by the time letting go would dismiss
    /// it: what it looks like says what letting go will do.
    ///
    /// The wallpaper shows through as much as this, so it returns with the
    /// card.
    private var cardLook: Double { isPage ? pullProgress : 1 }

    /// Whether a pull down from the page has gone far enough that letting go
    /// will put the card away.
    private var isPulledOut: Bool {
        isDragging && isPage && pullProgress >= 1
    }

    /// Move the card to the top or the bottom.
    ///
    /// Driven a frame at a time rather than with `withAnimation`. An animated
    /// scroll reports its destination at once, so the card's whiteness, the
    /// headline's fade and the wallpaper's veil, all read off the scroll
    /// position, would jump to their end state while the card was still
    /// travelling. Setting the position each frame keeps them with it.
    ///
    /// - Parameter speed: how fast the card is already moving, in points per
    ///   second of scroll offset (positive is upwards), so a release carries
    ///   on from where the finger left it.
    private func setRevealed(_ revealed: Bool, speed: CGFloat = 0) {
        let target = revealed ? travel : 0
        isSnapping = true

        // Planned on the first frame rather than now. A release reaches the
        // view before the finger's last position does, so `scrollOffset` is a
        // frame behind here; setting off from it would pull the card back by
        // that frame before moving it on.
        var plan: (from: CGFloat, direction: CGFloat, start: TimeInterval, motion: SnapMotion)?

        snapClock.run { time in
            if plan == nil {
                let from = velocity.latest
                let direction: CGFloat = target >= from ? 1 : -1
                let motion = SnapMotion(
                    distance: abs(target - from),
                    initialSpeed: speed * direction,
                    acceleration: snapAcceleration,
                    deceleration: snapDeceleration,
                    maxSpeed: snapMaxSpeed
                )
                // Timed from when the card was at `from`, so this first frame
                // already moves it on. Never more than a frame back, though:
                // a card held still before release was last measured long ago.
                let start = max(velocity.latestTime, time - 1.0 / 60)
                plan = (from, direction, start, motion)
            }
            guard let plan else { return false }

            let elapsed = time - plan.start
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                scrollPosition.scrollTo(
                    y: plan.from + plan.direction * plan.motion.position(at: elapsed)
                )
            }
            return elapsed < plan.motion.duration
        } completion: {
            isSnapping = false
            settle(atTop: revealed)
        }
    }

    /// Turn the card into the page if it came to rest at the top, and back
    /// into a card if it came to rest at the bottom. Called only when nothing
    /// is moving the card any more.
    ///
    /// A snap passes where it was sent rather than leaving this to read the
    /// offset: the scroll view reports the last frame of a programmatic
    /// scroll after the animation's completion, so the offset can still be a
    /// hair short of the top here.
    private func settle(atTop: Bool? = nil) {
        let page = atTop ?? isCardAtTop
        guard page != isPage else { return }
        // Leaving changes nothing on screen: at the bottom the page is pulled
        // all the way out, so it already looks like the card.
        withAnimation(pageFade) { isPage = page }
    }

    private let pageFade: Animation = .easeInOut(duration: 0.32)

    /// Points the page has to be pulled down past its top for letting go to
    /// put the card away. The card's look returns over the same distance.
    private let dismissDistance: CGFloat = 150

    /// Seconds. How much a flick adds to a pull: the distance it would cover
    /// in this long at its release speed. About what a scroll view's fast
    /// deceleration carries on for.
    private let flickReach: CGFloat = 0.1

    // How the card finishes its move once the finger lifts: at fixed rates,
    // not in a fixed time, so a card let go near its destination arrives
    // sooner than one let go far from it. See `SnapMotion`.

    /// Points per second squared.
    private let snapAcceleration: Double = 20_000
    /// Points per second squared.
    private let snapDeceleration: Double = 20_000
    /// Points per second.
    private let snapMaxSpeed: Double = 3_000

    /// Share of the card's travel a drag has to cover to count as a move.
    private let commitFraction: CGFloat = 0.12

    /// Points per second. A release moving faster than this goes the way it
    /// was moving, however short the drag: a flick means "that way".
    private let flickSpeed: CGFloat = 400

    /// Send the card to the top or the bottom the moment the finger lifts.
    ///
    /// Only while the card is below the top, or let go at the top heading
    /// down: scrolling into the page is the scroll view's own.
    ///
    /// Pulled down from the page, the card goes away only if it was pulled
    /// `dismissDistance`, counting a flick from the top for the way it would
    /// carry on. Otherwise it returns to the top. Brought up from the bottom, a flick
    /// goes the way it was flung, and a slower drag is decided by which way
    /// the finger went, so a short, deliberate one is enough. Either way the
    /// card carries on from its release speed, capped so a hard flick lands
    /// no faster than a gentle one.
    private func snapOnRelease() {
        guard travel > 0 else { return }
        let speed = velocity.current()
        // How far below the top the card is; negative into the page.
        let pull = travel - scrollOffset
        let startedInContent = scrollStart > travel + 1
        let startedAtTop = scrollStart >= travel - 1

        if pull <= 1 {
            // In the page, or let go at its top heading into it: the scroll
            // view's to carry on with. So is a fling back up to the top from
            // inside the page, which `RestingPageSnap` stops there.
            guard pull >= -1, speed <= 0, !startedInContent else { return }
        }

        let up = if startedAtTop {
            // A flick counts only from the top. From inside the page it is a
            // fast scroll back up that ran over, not a pull.
            pull - (startedInContent ? 0 : speed * flickReach) < dismissDistance
        } else if abs(speed) > flickSpeed {
            speed > 0
        } else if scrollStart < travel / 2 {
            scrollOffset - scrollStart > travel * commitFraction
        } else {
            pull <= travel * commitFraction
        }
        setRevealed(up, speed: speed)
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

            let shown = settings.todayCardOrder.filter { card in
                switch card {
                case .schedule: hasSchedule
                case .anyTime: hasAnyTime
                case .weather: Self.showsWeatherCard
                }
            }

            VStack(spacing: 14) {
                // Leads the day's cards: how far in, before what is left.
                TodayProgressSection(
                    day: settings.calendar.startOfDay(for: context.date),
                    calendar: settings.calendar,
                    onOpen: onOpenAnyTime
                )

                // In the order the user last dragged them into.
                ForEach(shown, id: \.self) { card in
                    todayCard(card, schedule: schedule)
                        .environment(\.cardReorder, CardReorder(card: card) { draggedCard = card })
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                            cardHeights[card] = $0
                        }
                        .onDrop(of: [.plainText], delegate: TodayCardDrop(
                            target: card,
                            height: cardHeights[card] ?? 0,
                            order: settings.todayCardOrder,
                            dragged: $draggedCard,
                            move: moveCard
                        ))
                }

                if !hasSchedule && !hasAnyTime {
                    AllClearCard()
                }
            }
            .animation(Theme.Animation.listChange, value: settings.todayCardOrder)
            .sensoryFeedback(.selection, trigger: settings.todayCardOrder)
            // Finishing the last thing swaps the cards for "All clear" rather
            // than making it appear where they were cut.
            .animation(Theme.Animation.listChange, value: hasSchedule)
            .animation(Theme.Animation.listChange, value: hasAnyTime)
        }
    }

    @ViewBuilder
    private func todayCard(_ card: TodayCard, schedule: InlineCalendarCard) -> some View {
        switch card {
        case .schedule: schedule
        case .anyTime: TodoListCard(todos: todos, onOpen: onOpenAnyTime)
        case .weather: WeatherSummaryCard(forecast: weatherService.weather)
        }
    }

    /// Put the dragged card where `target` is, and keep the order.
    private func moveCard(_ card: TodayCard, to target: TodayCard) {
        settings.todayCardOrder = TodayCard.moving(card, to: target, in: settings.todayCardOrder)
    }

    @ScaledMetric(relativeTo: .largeTitle) private var headlineSize: CGFloat = 34

    /// The one line on the wallpaper at rest: the model's few words on the
    /// day, greeting and status in one.
    ///
    /// Fixed to the screen rather than scrolled, so it sits dead centre and
    /// stays there while the card rises over it and it fades out.
    ///
    /// In a `TimelineView` so the stand-in greeting turns from afternoon to
    /// evening, and the count follows midnight, without an unrelated redraw.
    private var headline: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            TodayHeadline(
                generated: summary?.headline(words: settings.summaryHeadlineWords),
                greeting: greeting,
                day: settings.calendar.startOfDay(for: context.date),
                calendar: settings.calendar,
                size: headlineSize
            )
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The top of the card: a grabber that also brings the card up or puts it
    /// away when tapped, for anyone who does not think to swipe.
    private var grabber: some View {
        Button {
            setRevealed(!isCardAtTop)
        } label: {
            Capsule()
                // Crosses from white to grey as the card whitens under it,
                // so it never vanishes into the card.
                .fill(Color.white.opacity(0.7 * (1 - revealProgress)))
                .overlay { Capsule().fill(Color.primary.opacity(0.2 * revealProgress)) }
                .frame(width: 40, height: 5)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)
                .padding(.bottom, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Part of the card's look, so gone from the page with the rest of it.
        .opacity(cardLook)
        .allowsHitTesting(cardLook > 0.5)
        .accessibilityLabel(isCardAtTop ? "Hide today's cards" : "Show today's cards")
    }

    /// Whether the weather card is on the sheet. Off for now; the card and
    /// the forecast behind it are kept, and the forecast still informs the
    /// headline.
    static let showsWeatherCard = false

    // MARK: Title

    /// Height of the large title's row, under the grabber.
    private let titleRowHeight: CGFloat = 52
    /// Height of the bar the title shrinks into, below the status bar.
    private let titleBarHeight: CGFloat = 44
    /// Points of scrolling into the page over which the title shrinks.
    private let titleCollapseDistance: CGFloat = 50
    /// The grabber's height: 10 above the capsule, 5 of it, 6 below.
    private let grabberHeight: CGFloat = 21

    /// How far the page has been scrolled past its top: 0 until the card is
    /// at the top, then the scroll into its content.
    private var pageScroll: CGFloat { max(scrollOffset - travel, 0) }

    /// From 0 with the large title in place to 1 once it is the small one,
    /// pinned at the top of the page.
    private var titleCollapse: Double {
        let start = grabberHeight - 12
        return min(max((pageScroll - start) / titleCollapseDistance, 0), 1)
    }

    /// The sheet's large "Today", which shrinks into a small centred title
    /// as the page scrolls past its top, the way a navigation bar's does.
    ///
    /// Scrolled with the sheet until its row reaches the top of the screen,
    /// then held there, over a white bar the cards pass under. The shrink is
    /// read off the scroll position, so it follows the finger both ways.
    ///
    /// White over the wallpaper like the headline, dark on the white sheet,
    /// crossing over as the sheet whitens.
    private var title: some View {
        let collapse = titleCollapse
        let smallScale = 17.0 / 34.0
        let scale = 1 - (1 - smallScale) * collapse
        let leading: CGFloat = 20
        // From the leading edge to centred in the row, at the small size.
        let centreShift = (titleRowWidth - titleWidth * smallScale) / 2 - leading
        // The large title's middle is half the row down; the small one's is
        // half the bar.
        let lift = (titleBarHeight - titleRowHeight) / 2

        return Text("Today")
            .font(.system(size: 34, weight: .bold))
            .foregroundStyle(Color.sheetInk(sheetWhiteness, in: colorScheme))
            .shadow(color: .black.opacity(0.3 * (1 - sheetWhiteness)), radius: 8)
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleWidth = $0 }
            .scaleEffect(scale, anchor: .leading)
            .offset(x: centreShift * collapse, y: lift * collapse)
            .padding(.leading, leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: titleRowHeight)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleRowWidth = $0 }
            .background(alignment: .top) {
                // The bar the small title sits on, reaching up under the
                // status bar so nothing shows through above it.
                VStack(spacing: 0) {
                    Theme.Palette.page
                    Rectangle()
                        .fill(Color.primary.opacity(0.12))
                        .frame(height: 0.5)
                }
                .frame(height: titleBarHeight + 300)
                .offset(y: -300)
                .opacity(collapse)
            }
            // Held at the top of the page once its row gets there.
            .offset(y: max(pageScroll - grabberHeight, 0))
            .zIndex(1)
            .allowsHitTesting(false)
            .accessibilityAddTraits(.isHeader)
    }

    /// The glance at the day — schedule, list — that the swipe brings up.
    ///
    /// The cards render from local data, so they are there immediately
    /// rather than waiting on the model.
    private var cards: some View {
        dayCards
        // Each card whitens with the sheet under it.
        .environment(\.cardWhiteness, sheetWhiteness)
        .padding(.top, 4)
        .padding(.horizontal, 16)
        .padding(.bottom, 24)
    }

    /// One sheet of glass holding every card, over the wallpaper.
    ///
    /// A single card rather than glass per widget at this level: it is what
    /// the swipe moves, and one surface rising reads as one thing coming up.
    private var sheet: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 34,
            topTrailingRadius: 34,
            style: .continuous
        )

        return VStack(spacing: 0) {
            grabber
            title
            cards
        }
        // At least a screen tall. A short day's cards would otherwise leave
        // the scroll view too little content to bring the card to the top: it
        // would stop part-way, with the headline still showing above it.
        .frame(minHeight: pageHeight, alignment: .top)
        .background(alignment: .top) {
            // Runs on past the end of the content, so the bottom of the card
            // never shows as an edge under the tab bar.
            //
            // Clear glass at rest, whitening as it rises until it is opaque
            // white at the top: the wallpaper shows through most where the
            // card is least in the way.
            //
            // As the page, plain white instead, with no glass edge: nothing
            // to say it is anything but the screen. The same rounded shape,
            // whose corners vanish against the white behind it and appear as
            // the wallpaper comes back. A square page would leave a ghost of
            // its edge across the top while the two crossed over.
            ZStack(alignment: .top) {
                shape
                    .fill(Theme.Palette.page.opacity(cardWhiteness))
                    .glassEffect(.clear, in: shape)
                    .opacity(cardLook)
                shape
                    .fill(Theme.Palette.page)
                    .opacity(1 - cardLook)
            }
            .padding(.bottom, -600)
        }
    }

    /// How white the sheet looks overall: its glass's white, given way to
    /// the plain white page as that fades in. What the cards on it follow.
    private var sheetWhiteness: Double {
        1 - cardLook * (1 - cardWhiteness)
    }

    /// The card's white, from a faint wash at rest to opaque at the top.
    private var cardWhiteness: Double {
        let rest = 0.06
        return rest + (1 - rest) * revealProgress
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

            // What the wallpaper becomes once the card has settled at the top,
            // giving way again as the page is pulled down.
            Theme.Palette.page
                .ignoresSafeArea()
                .opacity(1 - cardLook)
                .allowsHitTesting(false)

            headline
                .opacity(1 - revealProgress)
                .allowsHitTesting(false)

            ScrollView {
                VStack(spacing: 0) {
                    // The wallpaper's share of the scroll: the card starts
                    // this far down, peeking above the tab bar.
                    Color.clear
                        .modifier(RestingSpace(height: travel, peek: peekHeight))
                    sheet
                }
            }
            .scrollContentBackground(.hidden)
            // A scroll bar at rest would be a stray line on the wallpaper.
            .scrollIndicators(isPage ? .automatic : .hidden)
            .scrollPosition($scrollPosition)
            .scrollTargetBehavior(RestingPageSnap(
                travel: travel,
                start: scrollStart,
                current: scrollOffset,
                isSnapping: isSnapping
            ))
            .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                ScrollMetrics(
                    offset: geometry.contentOffset.y + geometry.contentInsets.top,
                    // Already the visible height: the container excludes the
                    // status and tab bar insets.
                    page: geometry.containerSize.height
                )
            } action: { _, metrics in
                scrollOffset = metrics.offset
                pageHeight = metrics.page
                velocity.record(metrics.offset)
            }
            .onScrollPhaseChange { old, phase in
                isDragging = phase == .interacting
                if phase == .interacting {
                    // Caught mid-snap: the finger has it now.
                    snapClock.stop()
                    isSnapping = false
                    scrollStart = scrollOffset
                    // Caught on its way down, already all card: a card again,
                    // so bringing it back up waits for the finger to lift
                    // before it turns into the page, as from the bottom.
                    if isPage, pullProgress >= 1 { isPage = false }
                }
                if old == .interacting, phase != .interacting { snapOnRelease() }
                // Only for scrolls the user finished inside the page; a snap
                // settles itself when it lands.
                if phase == .idle, scrollOffset >= travel - 1 { settle() }
            }
            // A tick as the pull passes the point where letting go dismisses.
            .sensoryFeedback(.impact(weight: .light), trigger: isPulledOut) { _, pulledOut in
                pulledOut
            }
            .accessibilityAction(.escape) { setRevealed(false) }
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
    /// Set once the line has been on screen a moment. The saved headline
    /// replaces the greeting right after the first layout, and animating that
    /// swap also animated the layout: the greeting drifted in from the corner.
    @State private var hasSettled = false

    init(generated: String?, greeting: String, day: Date, calendar: Calendar = .current, size: CGFloat) {
        _fetched = Query(
            TodoQueries.todayDescriptor(calendar: calendar, now: day, includeResolved: true)
        )
        self.generated = generated
        self.greeting = greeting
        self.size = size
    }

    private var text: String {
        if let generated { return generated }
        let segments = ProgressSegment.segments(for: TodoQueries.finish(fetched, for: .today))
        let done = segments.filter(\.isDone).count
        return "\(greeting). \(TodayStatus.phrase(done: done, total: segments.count))."
    }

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

/// The space above the card at rest: one screen less the card's peek.
///
/// Until the scroll view has reported its height, `containerRelativeFrame`
/// stands in, which measures the same visible area.
private struct RestingSpace: ViewModifier {
    var height: CGFloat
    var peek: CGFloat

    func body(content: Content) -> some View {
        if height > 0 {
            content.frame(height: height)
        } else {
            content.containerRelativeFrame(.vertical) { length, _ in max(length - peek, 0) }
        }
    }
}

/// The scroll offset's recent history, for how fast it was moving when the
/// finger lifted.
///
/// A class held in `@State`, so recording a sample on every frame does not
/// redraw the view the way a stored value would.
final class ScrollVelocityTracker {
    private var samples: [(time: TimeInterval, offset: CGFloat)] = []

    /// The most recent offset recorded, and when.
    ///
    /// Up to date where view state is not: the scroll view reports the
    /// finger's last position only after the release, and this hears of it as
    /// soon as it arrives.
    private(set) var latest: CGFloat = 0
    private(set) var latestTime: TimeInterval = 0

    /// How far back the speed is measured over. Long enough to smooth out a
    /// frame's jitter, short enough that a finger which slows at the end of a
    /// drag reads as slow.
    private let window: TimeInterval = 0.06

    func record(_ offset: CGFloat, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        latest = offset
        latestTime = time
        samples.append((time, offset))
        samples.removeAll { time - $0.time > window * 2 }
    }

    /// Points per second, positive as the offset grows. Zero when nothing has
    /// moved lately, as when the finger held still before lifting.
    func current(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> CGFloat {
        let recent = samples.filter { time - $0.time <= window }
        guard let first = recent.first, let last = recent.last, last.time > first.time else {
            return 0
        }
        return (last.offset - first.offset) / (last.time - first.time)
    }
}

private struct ScrollMetrics: Equatable {
    var offset: CGFloat
    var page: CGFloat
}

/// Where the Today screen's own scrolling comes to rest.
///
/// Between the card's two places the release snap decides, and drives the
/// card there itself (`AISummaryView.snapOnRelease`). All this keeps is the
/// one rule the snap does not cover: a fling down from inside the card's
/// content stops at the card's top, the way a list stops at its top, rather
/// than carrying the card away. Putting it away is a separate pull.
///
/// Out of the way entirely while a snap runs: the scroll view applies its
/// target behavior to programmatic scrolls too, so any rule here would
/// otherwise catch the snap's first frame and teleport the card to wherever
/// the rule says.
struct RestingPageSnap: ScrollTargetBehavior {
    /// The offset with the card at the top.
    var travel: CGFloat
    /// The offset when the finger went down.
    var start: CGFloat
    /// The offset now: where the finger lifted, when a gesture ends.
    var current: CGFloat
    var isSnapping: Bool

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard !isSnapping, travel > 0 else { return }
        let startedInContent = start > travel + 1
        let isBetween = current < travel - 1
        let isAtTop = !isBetween && current <= travel + 1
        let headingDown = target.rect.minY < current

        if isBetween || (isAtTop && !startedInContent && headingDown) {
            // The release snap's to move, from its first frame; see
            // `AISummaryView.snapOnRelease`. Until then the scroll view's
            // momentum carries the card on at the speed it was let go, which
            // is where the snap picks it up.
            return
        } else if target.rect.minY < travel {
            target.rect.origin.y = travel
        }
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

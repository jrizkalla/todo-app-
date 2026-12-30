//
//  SummaryDayPage.swift
//  TODO
//

import SwiftUI

/// One day of the Today screen: its headline on the wallpaper, and the card
/// that swipes up over it to become the day's page.
///
/// Everything but the wallpaper, which `AISummaryView` keeps still behind both
/// days while they slide over it. What the wallpaper needs to know of the card
/// goes back through `reveal`.
struct SummaryDayPage<Headline: View>: View {
    let day: SummaryDay
    /// Dated, unresolved work, for the cards to pick the day's out of.
    let todos: [Todo]
    /// Events of both days.
    let events: [CalendarEvent]
    var weather: WeatherState = .unavailable
    /// The weather where the day's plans are.
    var placeWeather: [PlaceWeather] = []
    /// Where this day's card is, reported as it moves.
    let reveal: SummaryReveal

    /// The item to scroll to, when a widget asked for one.
    var focus: TodayFocus?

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
    ///
    /// Shared by both days, so a swipe from one opened page lands on another
    /// rather than on a card at the bottom of the wallpaper. See `follow`.
    @Binding var isPage: Bool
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
    /// The cards being moved about by hand.
    @State private var shuffle = CardShuffle()
    /// Scrolls the page while a held card is near its edge.
    @State private var shuffleClock = FrameClock()
    /// How far the page scrolls, and where it is on screen, for that.
    @State private var scrollEnd: CGFloat = 0
    @State private var viewport: CGRect = .zero

    /// The last request for an item scrolled to, and until when the page goes
    /// on following it. See `followFocus`.
    @State private var followedRequest: UUID?
    @State private var followUntil: TimeInterval = 0

    /// Tapping the schedule card.
    var onOpenSchedule: (() -> Void)?
    /// Tapping the Progress or Any Time card.
    var onOpenAnyTime: (() -> Void)?
    /// The weather card asking for the user's location, and to try again.
    var onAllowWeather: () -> Void = {}
    var onRetryWeather: () -> Void = {}
    /// A finger has gone down on the page.
    var onInteract: () -> Void = {}
    /// The one line on the wallpaper at rest.
    @ViewBuilder var headline: Headline

    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var colorScheme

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
        move(to: revealed ? travel : 0, atTop: revealed, speed: speed)
    }

    /// Scroll to `target` the way the card snaps.
    ///
    /// - Parameter atTop: whether that leaves the card up as the page.
    private func move(to target: CGFloat, atTop: Bool, speed: CGFloat = 0) {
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
            settle(atTop: atTop)
        }
    }

    // MARK: Focus

    /// A request, and the scroll offset that answers it as things stand.
    private struct FocusMove: Equatable {
        var request: UUID?
        var target: CGFloat?
    }

    /// With the item not on the page, or not yet, the page still comes up.
    private var focusMove: FocusMove {
        guard let focus, travel > 0 else { return FocusMove() }
        let target = focus.frame.map {
            TodayFocus.offset(
                showing: $0, top: travel, end: scrollEnd,
                pageHeight: pageHeight, titleHeight: titleBarHeight
            )
        }
        return FocusMove(request: focus.request, target: target ?? travel)
    }

    /// Scroll to the item asked for, and again if it moves soon after.
    ///
    /// Which it does when the app was opened by the tap: the events and the
    /// forecast arrive after the first layout, and push the cards down. A
    /// finger on the page ends it, as does a few seconds going by.
    private func followFocus(_ move: FocusMove) {
        guard let request = move.request, let target = move.target else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if request != followedRequest {
            followedRequest = request
            followUntil = now + 4
        }
        guard now < followUntil else { return }
        self.move(to: target, atTop: true, speed: isSnapping ? velocity.current() : 0)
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

    /// Go where the other day's card went, unseen: up if it became the page,
    /// down if it was put away.
    ///
    /// Not while this card is moving or already there, which is how the one
    /// that led ignores its own change.
    private func follow(isPage: Bool) {
        guard travel > 0, !isDragging, !isSnapping, isPage != isCardAtTop else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            scrollPosition.scrollTo(y: isPage ? travel : 0)
        }
    }

    /// The day's cards, with "All clear" in place of the schedule and Any Time
    /// when there is neither.
    ///
    /// Each of those hides itself when it has nothing to show; this decides what to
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
                events: day.events(in: events, now: context.date, calendar: settings.calendar),
                day: day.start(now: context.date, calendar: settings.calendar),
                calendar: settings.calendar,
                defaultDuration: settings.defaultEventDuration,
                including: focus?.todo,
                onOpen: onOpenSchedule
            )
            let hasSchedule = schedule.hasContent(now: context.date)
            let hasAnyTime = TodoListCard.hasContent(todos: todos, day: day, including: focus?.todo)

            let shown = settings.todayCardOrder.filter { card in
                switch card {
                case .schedule: hasSchedule
                case .anyTime: hasAnyTime
                // Always: it says why when it has no forecast.
                case .weather: true
                }
            }

            VStack(spacing: CardShuffle.spacing) {
                // Leads the day's cards: how far in, before what is left. Not
                // for tomorrow, which nobody is part-way through.
                if day == .today {
                    TodayProgressSection(
                        day: settings.calendar.startOfDay(for: context.date),
                        calendar: settings.calendar,
                        onOpen: onOpenAnyTime
                    )
                }

                // In the order the user last moved them into.
                ForEach(shown, id: \.self) { card in
                    todayCard(card, schedule: schedule, now: context.date)
                        .shuffles(
                            card, among: shown, in: shuffle,
                            // Not while the sheet is still a card itself, at
                            // the bottom of the wallpaper.
                            isEnabled: isPage,
                            onPickUp: pickedUpCard,
                            move: moveCard
                        )
                }

                if !hasSchedule && !hasAnyTime {
                    AllClearCard(day: day)
                }
            }
            // A card has come or gone, the last meeting ending say, and the
            // places being shuffled are not there any more.
            .onChange(of: shown) { if shuffle.isHeld { shuffle.finish() } }
            // Finishing the last thing swaps the cards for "All clear" rather
            // than making it appear where they were cut.
            .animation(Theme.Animation.listChange, value: hasSchedule)
            .animation(Theme.Animation.listChange, value: hasAnyTime)
        }
    }

    @ViewBuilder
    private func todayCard(_ card: TodayCard, schedule: InlineCalendarCard, now: Date) -> some View {
        switch card {
        case .schedule: schedule
        case .anyTime: TodoListCard(todos: todos, day: day, including: focus?.todo, onOpen: onOpenAnyTime)
        case .weather:
            // One item to move about, however many places there are.
            VStack(spacing: CardShuffle.spacing) {
                WeatherCard(
                    day: day,
                    state: weather,
                    now: now,
                    calendar: settings.calendar,
                    onAllow: onAllowWeather,
                    onRetry: onRetryWeather
                )
                ForEach(placeWeather) { place in
                    WeatherCard(
                        day: day,
                        state: .ready(place.forecast, place: place.place),
                        now: now,
                        calendar: settings.calendar,
                        plan: place.plan
                    )
                    .transition(.opacity)
                }
            }
            .animation(Theme.Animation.listChange, value: placeWeather.map(\.id))
        }
    }

    /// A card is in hand: scroll for it when it nears the edge.
    ///
    /// The page and the card's offset are set together each frame. Following
    /// the scroll view's own report of where it is would leave the card a
    /// frame behind, shivering under the finger.
    private func pickedUpCard() {
        onInteract()
        let start = scrollOffset
        var position = start
        var last: TimeInterval?
        shuffleClock.run { time in
            defer { last = time }
            // Picked up on the first frame, held until it is let go.
            guard let last else { return true }
            guard shuffle.isHeld else { return false }
            let step = shuffle.scrollSpeed(in: viewport) * min(time - last, 1.0 / 30)
            let next = min(max(position + step, min(start, travel)), max(start, scrollEnd))
            guard next != position else { return true }
            position = next
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                scrollPosition.scrollTo(y: position)
                shuffle.scroll(to: position - start)
            }
            return true
        }
    }

    /// Put the moved card where `target` is, and keep the order.
    private func moveCard(_ card: TodayCard, to target: TodayCard) {
        settings.todayCardOrder = TodayCard.moving(card, to: target, in: settings.todayCardOrder)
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
        .accessibilityLabel(isCardAtTop ? "Hide \(day.title.lowercased())'s cards" : "Show \(day.title.lowercased())'s cards")
    }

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

    /// The sheet's large "Today" or "Tomorrow", which shrinks into a small centred title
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

        return Text(day.title)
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

    /// The glance at the day — weather, schedule, list — that the swipe brings up.
    ///
    /// The cards render from local data, so they are there immediately
    /// rather than waiting on the model.
    private var cards: some View {
        dayCards
        // Each card whitens with the sheet under it.
        .environment(\.cardWhiteness, sheetWhiteness)
        .environment(\.todayFocus, focus)
        .padding(.top, 4)
        .padding(.horizontal, 16)
        // Room to scroll the last card clear of the create button.
        .padding(.bottom, 80)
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
            // Fixed to the screen rather than scrolled, so it sits dead centre
            // and stays there while the card rises over it and it fades out.
            headline
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                .coordinateSpace(TodayFocus.content)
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
                    page: geometry.containerSize.height,
                    end: geometry.contentSize.height - geometry.containerSize.height
                )
            } action: { _, metrics in
                scrollOffset = metrics.offset
                pageHeight = metrics.page
                scrollEnd = metrics.end
                velocity.record(metrics.offset)
            }
            .onScrollPhaseChange { old, phase in
                isDragging = phase == .interacting
                if phase == .interacting {
                    onInteract()
                    followUntil = 0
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
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { viewport = $0 }
            // A knock as a card comes loose, a tick for each place it passes,
            // and a softer knock as it is put down.
            .sensoryFeedback(trigger: shuffle.isHeld) { _, isHeld in
                isHeld ? .impact(weight: .medium) : .impact(weight: .light, intensity: 0.6)
            }
            .sensoryFeedback(.selection, trigger: shuffle.order) { old, new in
                !old.isEmpty && !new.isEmpty
            }
        }
        .onChange(of: isPage) { _, isPage in follow(isPage: isPage) }
        .onChange(of: focusMove, initial: true) { _, move in followFocus(move) }
        .onChange(of: revealProgress, initial: true) { _, progress in
            reveal.progress[day] = progress
        }
        .onChange(of: cardLook, initial: true) { _, look in
            reveal.cardLook[day] = look
        }
    }
}

/// How far up each day's card is, for the wallpaper behind them.
///
/// Its own object rather than state of the screen, so a card on the move
/// redraws the wallpaper and not the other day along with it.
@Observable
final class SummaryReveal {
    /// `SummaryDayPage.revealProgress`, by day.
    var progress: [SummaryDay: Double] = [:]
    /// `SummaryDayPage.cardLook`, by day.
    var cardLook: [SummaryDay: Double] = [:]
}

/// The wallpaper, receding as the card of the day on screen rises, and the
/// white page it gives way to once the card has settled at the top.
struct SummaryBackdrop: View {
    let reveal: SummaryReveal
    /// The day on screen. Which of the two hardly matters: the cards are only
    /// ever in different places while one of them is moving.
    let day: SummaryDay
    let background: SummaryBackground

    var body: some View {
        ZStack {
            SummaryBackgroundView(
                background: background,
                veil: reveal.progress[day] ?? 0
            )
                // Changing the backdrop in Settings crosses over rather than
                // cutting, which is jarring on something filling the screen.
                .id(background)
                .transition(.opacity)
                .animation(Theme.Animation.panel, value: background)

            // What the wallpaper becomes once the card has settled at the top,
            // giving way again as the page is pulled down.
            Theme.Palette.page
                .ignoresSafeArea()
                .opacity(1 - (reveal.cardLook[day] ?? 1))
                .allowsHitTesting(false)
        }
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
    /// The offset with the content scrolled to its end.
    var end: CGFloat
}

/// Where the Today screen's own scrolling comes to rest.
///
/// Between the card's two places the release snap decides, and drives the
/// card there itself (`SummaryDayPage.snapOnRelease`). All this keeps is the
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
            // `SummaryDayPage.snapOnRelease`. Until then the scroll view's
            // momentum carries the card on at the speed it was let go, which
            // is where the snap picks it up.
            return
        } else if target.rect.minY < travel {
            target.rect.origin.y = travel
        }
    }
}

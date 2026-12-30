#if os(iOS)
import SwiftUI

/// The Calendar tab's day level: the week strip, the date, and the day itself
/// — laid out against the hours, or as the list.
///
/// Both readings are the app's existing screens rather than copies of them:
/// the grid is `CalendarView`, and the list is `TodoListView`, the same view
/// the Lists tab shows. Each pages sideways between days, and whichever is
/// showing moves `selectedDay`, which the week strip follows.
struct CalendarDayView: View {
    @Bindable var navigator: CalendarNavigator
    @Binding var selectedTodo: Todo?

    /// The create button's requests, already routed to this level's grid and
    /// to each day's list — see `CalendarTabView.routeCreate`.
    var calendarCreateRequest: Binding<Int>
    var listCreateRequests: Binding<[Date: Int]>

    /// Day or week, as the user picked it, or nil while the width decides.
    @Binding var chosenScale: CalendarView.Scale?

    /// The tab's width; zero until it is measured.
    var width: CGFloat

    var windowID: UUID?

    /// Whether the day level is what the user is looking at.
    var isShowing: Bool

    @Environment(AppSettings.self) private var settings

    /// Whether there is room for a week, and so for the Day/Week switch.
    private var isWide: Bool { CalendarView.Scale.standard(forWidth: width) == .week }

    /// Always the day where a week does not fit: there is no switch there to
    /// leave a week picked while the window was wider.
    private var scale: CalendarView.Scale { isWide ? chosenScale ?? .week : .day }

    /// The week grid names its own days, so the strip and date would repeat it.
    private var showsDayHeader: Bool { navigator.dayMode == .list || scale == .day }

    var body: some View {
        VStack(spacing: 0) {
            if width > 0, showsDayHeader {
                CalendarWeekStrip(selectedDay: $navigator.selectedDay)
                Divider()
                dateLine
                Divider()
            }

            ZStack {
                switch navigator.dayMode {
                case .calendar where width == 0:
                    // Not measured yet, so not known to be a day or a week.
                    Color.clear
                case .calendar:
                    CalendarView(
                        selectedTodo: $selectedTodo,
                        destination: .today,
                        anchorDate: $navigator.selectedDay,
                        scaleBinding: Binding(get: { scale }, set: { chosenScale = $0 }),
                        createRequest: calendarCreateRequest,
                        windowID: windowID,
                        isShowing: isShowing,
                        showsHeader: isWide
                    )
                    .transition(.opacity)
                case .list:
                    CalendarDayListPager(
                        selectedDay: $navigator.selectedDay,
                        selectedTodo: $selectedTodo,
                        createRequests: listCreateRequests,
                        windowID: windowID,
                        isShowing: isShowing
                    )
                    .transition(.opacity)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    /// The week number and the full date of the day being shown.
    private var dateLine: some View {
        let day = navigator.selectedDay
        let week = settings.calendar.component(.weekOfYear, from: day)

        return ZStack {
            Text(day.formatted(.dateTime.weekday(.wide)) + " – " + day.formatted(.dateTime.month(.abbreviated).day().year()))
                .font(.system(size: 17, weight: .semibold))
                .contentTransition(.opacity)
                .frame(maxWidth: .infinity)
            Text("W\(week)")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 14)
                .accessibilityLabel("Week \(week)")
        }
        .frame(height: 36)
        .animation(Theme.Animation.quick, value: day)
    }
}

/// The seven days of the week being shown, with the day itself circled.
///
/// Pages a week at a time on its own, the way Calendar's does: a swipe across
/// the strip moves the selected day to the same weekday in the next or
/// previous week. And it follows the day — paging the day below into another
/// week slides the strip there too.
struct CalendarWeekStrip: View {
    @Binding var selectedDay: Date

    @Environment(AppSettings.self) private var settings

    /// The week page 0 refers to, and the week on screen.
    @State private var origin: Date
    @State private var pageIndex = 0
    @State private var scrolledPage: Int? = 0

    /// The week the scroll last came to rest on. See `PagerWindow`.
    @State private var restingPage = 0

    @Namespace private var selection

    private static let window = 520

    init(selectedDay: Binding<Date>) {
        self._selectedDay = selectedDay
        let calendar = AppSettings.shared.calendar
        let start = calendar.dateInterval(of: .weekOfYear, for: selectedDay.wrappedValue)?.start
            ?? calendar.startOfDay(for: selectedDay.wrappedValue)
        _origin = State(initialValue: start)
    }

    private var calendar: Calendar { settings.calendar }

    var body: some View {
        VStack(spacing: 2) {
            WeekdayInitials(calendar: calendar)
                .frame(height: 18)

            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(-Self.window...Self.window, id: \.self) { offset in
                        Group {
                            if PagerWindow.isBuilt(
                                offset, current: pageIndex, resting: restingPage, scrolled: scrolledPage
                            ) {
                                week(offset)
                            } else {
                                Color.clear
                            }
                        }
                        .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition(id: $scrolledPage)
            .onScrollPhaseChange { _, phase in
                guard phase == .idle, let settled = scrolledPage else { return }
                restingPage = settled
                guard settled != pageIndex else { return }
                // Swiped to another week: the same weekday there.
                let weeks = settled - pageIndex
                pageIndex = settled
                if let moved = calendar.date(byAdding: .day, value: weeks * 7, to: selectedDay) {
                    selectedDay = calendar.startOfDay(for: moved)
                }
            }
        }
        .frame(height: 64)
        .onChange(of: selectedDay) { _, day in follow(day) }
    }

    /// Bring the strip to the week holding `day`, if it is not there already.
    private func follow(_ day: Date) {
        let target = page(for: day)
        guard target != pageIndex else { return }
        if abs(target) > Self.window - 1 {
            origin = calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? day
            pageIndex = 0
            scrolledPage = 0
            restingPage = 0
            return
        }
        pageIndex = target
        withAnimation(Theme.Animation.panel) { scrolledPage = target }
    }

    private func weekStart(_ offset: Int) -> Date {
        calendar.date(byAdding: .weekOfYear, value: offset, to: origin) ?? origin
    }

    private func page(for day: Date) -> Int {
        let start = calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? day
        return calendar.dateComponents([.weekOfYear], from: origin, to: start).weekOfYear ?? 0
    }

    private func week(_ offset: Int) -> some View {
        let start = weekStart(offset)
        let now = Date()
        return HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { column in
                let day = calendar.date(byAdding: .day, value: column, to: start) ?? start
                dayButton(day, now: now)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func dayButton(_ day: Date, now: Date) -> some View {
        let isSelected = calendar.isDate(day, inSameDayAs: selectedDay)
        let isToday = calendar.isDate(day, inSameDayAs: now)
        let weekday = calendar.component(.weekday, from: day)
        let isWeekend = weekday == 1 || weekday == 7

        let color: Color = if isSelected {
            Color(uiColor: .systemBackground)
        } else if isToday {
            .red
        } else if isWeekend {
            .secondary
        } else {
            .primary
        }

        return Button {
            withAnimation(Theme.Animation.quick) { selectedDay = calendar.startOfDay(for: day) }
        } label: {
            Text(day.formatted(.dateTime.day()))
                .font(.system(size: 20, weight: isSelected || isToday ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(color)
                .frame(width: 38, height: 38)
                .background {
                    if isSelected {
                        Circle()
                            .fill(isToday ? Color.red : Color.primary)
                            .matchedGeometryEffect(id: "selected", in: selection)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The day's list, one page per day, swiped between like the grid.
///
/// Each page is a whole `TodoListView` for that day — Today and Tomorrow where
/// those are the day, a plain day list elsewhere — marked as a calendar page so
/// it leaves sideways swipes to the pager and shows the day's events. See
/// `TodoListView.calendarDay`.
///
/// Paged the way the grid is (see `CalendarView.pagedContent`): a horizontal
/// paging scroll view whose position is read back only once it comes to rest,
/// so nothing that follows the day changes under the finger.
struct CalendarDayListPager: View {
    @Binding var selectedDay: Date
    @Binding var selectedTodo: Todo?
    @Binding var createRequests: [Date: Int]
    var windowID: UUID?
    var isShowing: Bool

    @Environment(AppSettings.self) private var settings

    @State private var origin: Date
    @State private var pageIndex = 0
    @State private var scrolledPage: Int? = 0

    /// The page the scroll last came to rest on. See `PagerWindow`.
    @State private var restingPage = 0

    private static let window = 1000

    init(
        selectedDay: Binding<Date>,
        selectedTodo: Binding<Todo?>,
        createRequests: Binding<[Date: Int]>,
        windowID: UUID?,
        isShowing: Bool
    ) {
        self._selectedDay = selectedDay
        self._selectedTodo = selectedTodo
        self._createRequests = createRequests
        self.windowID = windowID
        self.isShowing = isShowing
        _origin = State(initialValue: AppSettings.shared.calendar.startOfDay(for: selectedDay.wrappedValue))
    }

    private var calendar: Calendar { settings.calendar }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(-Self.window...Self.window, id: \.self) { offset in
                    page(offset)
                        .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .scrollPosition(id: $scrolledPage)
        .onScrollPhaseChange { _, phase in
            guard phase == .idle, let settled = scrolledPage else { return }
            restingPage = settled
            guard settled != pageIndex else { return }
            pageIndex = settled
            selectedDay = day(for: settled)
        }
        .onChange(of: selectedDay) { _, day in follow(day) }
    }

    /// Jump to the page for `day` when something other than a swipe moved it
    /// — the week strip, or Today.
    private func follow(_ day: Date) {
        let target = page(for: day)
        guard target != pageIndex else { return }
        if abs(target) > Self.window - 1 {
            origin = calendar.startOfDay(for: day)
            pageIndex = 0
            scrolledPage = 0
            restingPage = 0
            return
        }
        pageIndex = target
        scrolledPage = target
    }

    private func day(for offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: origin) ?? origin
    }

    private func page(for day: Date) -> Int {
        calendar.dateComponents([.day], from: origin, to: calendar.startOfDay(for: day)).day ?? 0
    }

    private func page(_ offset: Int) -> some View {
        let day = day(for: offset)
        return CalendarDayListPage(
            day: day,
            isBuilt: PagerWindow.isBuilt(
                offset, current: pageIndex, resting: restingPage, scrolled: scrolledPage
            ),
            isShowing: isShowing && offset == pageIndex,
            createCount: createRequests[day] ?? 0,
            windowID: windowID,
            selectedTodo: $selectedTodo,
            createRequests: $createRequests
        )
        .equatable()
    }
}

/// One page of `CalendarDayListPager`: the day's list once it is near the
/// screen, and an empty page of the same size before then.
///
/// Equatable on what it shows, so the pager answering a scroll — which it does
/// several times a swipe — leaves every page alone that the scroll did not
/// change. Without that, each answer rebuilt every list the pager had laid
/// out, and the lazy stack lays out every page before the one on screen: a
/// thousand lists, each building its query afresh and fetching from the store,
/// several times a swipe.
///
/// The bindings are left out of the comparison: a page only hands them on, and
/// the list reading through them follows them by itself. The create request
/// for this page's day is compared, as `createCount`, because the binding the
/// list watches is made here.
private struct CalendarDayListPage: View, Equatable {
    let day: Date
    let isBuilt: Bool
    let isShowing: Bool
    let createCount: Int
    let windowID: UUID?
    @Binding var selectedTodo: Todo?
    @Binding var createRequests: [Date: Int]

    @Environment(AppSettings.self) private var settings

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.day == rhs.day
            && lhs.isBuilt == rhs.isBuilt
            && lhs.isShowing == rhs.isShowing
            && lhs.createCount == rhs.createCount
            && lhs.windowID == rhs.windowID
    }

    var body: some View {
        if isBuilt {
            TodoListView(
                destination: .forCalendarDay(day, calendar: settings.calendar),
                selectedTodo: $selectedTodo,
                createRequest: Binding(
                    get: { createRequests[day] ?? 0 },
                    set: { createRequests[day] = $0 }
                ),
                windowID: windowID,
                isShowing: isShowing,
                calendarDay: day
            )
        } else {
            // The list's own background: a plain list on the system one.
            Color.clear
        }
    }
}

/// Which pages of the calendar's long sideways pagers are built.
///
/// The day pagers — the list, the grid and the week strip — page through a
/// window of hundreds of pages either side of the one they open on, so a swipe
/// never runs out. A lazy stack scrolled to the middle of such a window lays
/// out every page before it, though, and keeps them; building the real content
/// of each was what made the day level slow to open and to swipe. Only the
/// pages that can be seen are built:
///
/// - the page on screen and one either side, which a swipe brings in;
/// - the same around the page the scroll last rested on, so a jump animated
///   from there to somewhere else — the week strip, Today — leaves with its
///   page still drawn while the new one is built ahead of it;
/// - the page the scroll position is on, for a second swipe started before
///   the first one settled.
///
/// Every other page is an empty one of the same size, which the lazy stack
/// lays out for almost nothing.
enum PagerWindow {
    static func isBuilt(_ offset: Int, current: Int, resting: Int, scrolled: Int?) -> Bool {
        abs(offset - current) <= 1 || abs(offset - resting) <= 1 || offset == scrolled
    }
}
#endif

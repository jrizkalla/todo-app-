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

    var windowID: UUID?

    /// Whether the day level is what the user is looking at.
    var isShowing: Bool

    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 0) {
            CalendarWeekStrip(selectedDay: $navigator.selectedDay)
            Divider()
            dateLine
            Divider()

            ZStack {
                switch navigator.dayMode {
                case .calendar:
                    CalendarView(
                        selectedTodo: $selectedTodo,
                        destination: .today,
                        anchorDate: $navigator.selectedDay,
                        createRequest: calendarCreateRequest,
                        windowID: windowID,
                        isShowing: isShowing,
                        showsHeader: false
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
                        week(offset)
                            .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition(id: $scrolledPage)
            .onScrollPhaseChange { _, phase in
                guard phase == .idle, let settled = scrolledPage, settled != pageIndex else { return }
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
            guard phase == .idle, let settled = scrolledPage, settled != pageIndex else { return }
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
        return TodoListView(
            destination: .forCalendarDay(day, calendar: calendar),
            selectedTodo: $selectedTodo,
            createRequest: Binding(
                get: { createRequests[day] ?? 0 },
                set: { createRequests[day] = $0 }
            ),
            windowID: windowID,
            isShowing: isShowing && offset == pageIndex,
            calendarDay: day
        )
    }
}
#endif

#if os(iOS)
import SwiftUI
import SwiftData

/// The Calendar tab's month level: months one after another in one long
/// scroll, each day carrying its events and to-dos as chips.
///
/// Laid out like Calendar's month view on a phone. The month at the top names
/// itself in large type above the weekday initials; each week opens with a
/// rule and its week number; an event running over several days is one chip
/// across them; and a day with more than fits says how many more. Tapping a
/// day zooms into it.
///
/// Wrapped, like `CalendarView`, so the row query can follow the scroll: the
/// wrapper owns which month is at the top and rebuilds the inner view's query
/// for the months around it, without rebuilding the scroll view itself.
struct CalendarMonthView: View {
    let navigator: CalendarNavigator

    /// A day was tapped, at this point in the zoom space — see
    /// `CalendarZoomSpace`.
    let onPickDay: (Date, CGPoint) -> Void

    @Environment(AppSettings.self) private var settings

    /// The month offset 0 stands for. Fixed at whatever month the level opened
    /// on, so offsets stay stable ids for the scroll position.
    @State private var origin: Date

    /// The month at the top of the scroll, as an offset from `origin`.
    @State private var topMonth: Int? = 0

    @State private var events: [CalendarEvent] = []

    init(navigator: CalendarNavigator, onPickDay: @escaping (Date, CGPoint) -> Void) {
        self.navigator = navigator
        self.onPickDay = onPickDay
        _origin = State(initialValue: navigator.focusedMonth)
    }

    private var calendar: Calendar { settings.calendar }

    /// How many months either side of the origin can be scrolled to.
    static let monthWindow = 240

    // MARK: Layout

    /// Large month title, and the weekday initials under it.
    static let titleHeight: CGFloat = 50
    static let weekdayHeight: CGFloat = 24
    /// The rule each week opens with, carrying its number.
    static let weekRuleHeight: CGFloat = 14
    static let dayNumberHeight: CGFloat = 30
    static let laneHeight: CGFloat = 17
    static let laneSpacing: CGFloat = 2
    static let visibleLanes = 3
    static let moreHeight: CGFloat = 14

    static var weekHeight: CGFloat {
        weekRuleHeight + dayNumberHeight
            + CGFloat(visibleLanes) * (laneHeight + laneSpacing) + moreHeight + 3
    }

    /// Where `day` sits when its month is at the top of this level, in unit
    /// space over a container of `size` — what zooming out of a day centres on.
    ///
    /// Worked out from the layout constants rather than measured, because the
    /// month level does not exist yet when the zoom out begins: it is the
    /// level that is about to appear, opened with the day's month at the top.
    static func anchor(for day: Date, in size: CGSize, calendar: Calendar) -> UnitPoint {
        guard size.width > 0, size.height > 0 else { return .center }
        let month = CalendarNavigator.startOfMonth(day, calendar: calendar)
        let lead = leadingBlanks(month, calendar: calendar)
        let index = lead + calendar.component(.day, from: day) - 1
        let column = index % 7
        let row = index / 7
        let x = (CGFloat(column) + 0.5) * size.width / 7
        let y = titleHeight + weekdayHeight + (CGFloat(row) + 0.5) * weekHeight
        return UnitPoint(x: x / size.width, y: min(y / size.height, 1))
    }

    /// How many columns of the first week come before the 1st.
    static func leadingBlanks(_ month: Date, calendar: Calendar) -> Int {
        (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
    }

    // MARK: Body

    private func month(for offset: Int) -> Date {
        calendar.date(byAdding: .month, value: offset, to: origin) ?? origin
    }

    private func offset(for month: Date) -> Int {
        calendar.dateComponents([.month], from: origin, to: month).month ?? 0
    }

    /// The months a scroll can show, give or take: the one at the top, the
    /// one before it for a little upward drag, and the next few below.
    private var fetchRange: (start: Date, end: Date) {
        let top = topMonth ?? 0
        return (month(for: top - 1), month(for: top + 4))
    }

    var body: some View {
        let range = fetchRange
        MonthGrid(
            origin: origin,
            rangeStart: range.start,
            rangeEnd: range.end,
            events: events,
            topMonth: $topMonth,
            onPickDay: onPickDay
        )
        .task(id: EventsKey(
            start: range.start,
            end: range.end,
            showsEvents: settings.showCalendarEvents,
            calendars: settings.visibleCalendars,
            revision: CalendarEventStore.shared.revision
        )) {
            await loadEvents(from: range.start, to: range.end)
        }
        .onChange(of: topMonth) { _, top in
            guard let top else { return }
            navigator.focusedMonth = month(for: top)
        }
        // Today, from the floating button: back to the month it moved to.
        .onChange(of: navigator.scrollRequests) { _, _ in
            let target = offset(for: navigator.focusedMonth)
            if abs(target) > Self.monthWindow - 1 {
                origin = navigator.focusedMonth
                topMonth = 0
            } else {
                withAnimation(Theme.Animation.panel) { topMonth = target }
            }
        }
    }

    private func loadEvents(from start: Date, to end: Date) async {
        guard settings.showCalendarEvents else {
            events = []
            return
        }
        let store = CalendarEventStore.shared
        if !store.hasAccess {
            guard await store.requestAccess() else { return }
        }
        // Left as they were until the new range arrives, so a scroll that
        // moves the range does not blank the chips the user is looking at.
        events = await store.fetchEvents(
            from: start, to: end, calendarIdentifiers: settings.visibleCalendars
        )
    }

    private struct EventsKey: Hashable {
        let start: Date
        let end: Date
        let showsEvents: Bool
        let calendars: [String]?
        let revision: Int
    }
}

/// The month level's header and scroll, with the to-do query for the months
/// around the one at the top.
private struct MonthGrid: View {
    let origin: Date
    let events: [CalendarEvent]
    @Binding var topMonth: Int?
    let onPickDay: (Date, CGPoint) -> Void

    @Environment(AppSettings.self) private var settings

    /// Dated, unresolved, Focus-visible work in the fetched months — the same
    /// rows the day grid lays out.
    @Query private var todos: [Todo]

    init(
        origin: Date,
        rangeStart: Date,
        rangeEnd: Date,
        events: [CalendarEvent],
        topMonth: Binding<Int?>,
        onPickDay: @escaping (Date, CGPoint) -> Void
    ) {
        self.origin = origin
        self.events = events
        self._topMonth = topMonth
        self.onPickDay = onPickDay
        _todos = Query(TodoQueries.scheduledDescriptor(from: rangeStart, to: rangeEnd))
    }

    private var calendar: Calendar { settings.calendar }

    private func month(for offset: Int) -> Date {
        calendar.date(byAdding: .month, value: offset, to: origin) ?? origin
    }

    var body: some View {
        // Bucketed once per redraw rather than filtered per day: every week
        // row on screen reads from it.
        let todosByDay = Dictionary(grouping: todos) { todo in
            calendar.startOfDay(for: todo.assignedDate ?? .distantPast)
        }

        VStack(spacing: 0) {
            header
            Divider()
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(-CalendarMonthView.monthWindow...CalendarMonthView.monthWindow, id: \.self) { offset in
                        MonthSection(
                            month: month(for: offset),
                            todosByDay: todosByDay,
                            events: events,
                            onPickDay: onPickDay
                        )
                    }
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: $topMonth, anchor: .top)
            .scrollIndicators(.hidden)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(month(for: topMonth ?? 0).formatted(.dateTime.month(.wide)))
                .font(.system(size: 34, weight: .bold))
                .contentTransition(.opacity)
                .animation(Theme.Animation.quick, value: topMonth)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: CalendarMonthView.titleHeight, alignment: .bottomLeading)
                .padding(.horizontal, 16)

            WeekdayInitials(calendar: calendar)
                .frame(height: CalendarMonthView.weekdayHeight)
        }
    }
}

/// The single-letter weekday names, one per column, in the user's week order.
struct WeekdayInitials: View {
    let calendar: Calendar

    var body: some View {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let start = calendar.firstWeekday - 1
        HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { column in
                let weekday = (start + column) % 7
                Text(symbols[weekday])
                    .font(.system(size: 13, weight: .semibold))
                    // Sunday and Saturday, wherever the week starts.
                    .foregroundStyle(weekday == 0 || weekday == 6 ? .secondary : .primary)
                    .frame(maxWidth: .infinity)
            }
        }
        .accessibilityHidden(true)
    }
}

/// One month: its weeks, each holding only this month's days.
private struct MonthSection: View {
    let month: Date
    let todosByDay: [Date: [Todo]]
    let events: [CalendarEvent]
    let onPickDay: (Date, CGPoint) -> Void

    @Environment(AppSettings.self) private var settings

    private var calendar: Calendar { settings.calendar }

    var body: some View {
        let weeks = self.weeks
        VStack(spacing: 0) {
            ForEach(weeks.indices, id: \.self) { index in
                MonthWeekRow(
                    days: weeks[index],
                    monthLabel: index == 0 ? monthLabel : nil,
                    todosByDay: todosByDay,
                    events: events,
                    onPickDay: onPickDay
                )
            }
        }
        // An exact height, so the lazy stack's estimate of a month it has not
        // built yet is close to what it will measure.
        .frame(height: CGFloat(weeks.count) * CalendarMonthView.weekHeight)
    }

    /// The month's name, over its first day.
    private var monthLabel: MonthLabel {
        MonthLabel(
            text: month.formatted(.dateTime.month(.abbreviated)),
            isCurrent: calendar.isDate(month, equalTo: Date(), toGranularity: .month)
        )
    }

    /// The month's days in rows of seven, `nil` where a column belongs to the
    /// month before or after.
    private var weeks: [[Date?]] {
        guard let count = calendar.range(of: .day, in: .month, for: month)?.count else { return [] }
        let lead = CalendarMonthView.leadingBlanks(month, calendar: calendar)
        var cells: [Date?] = Array(repeating: nil, count: lead)
        for day in 0..<count {
            cells.append(calendar.date(byAdding: .day, value: day, to: month))
        }
        while cells.count % 7 != 0 { cells.append(nil) }
        return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
    }
}

private struct MonthLabel {
    let text: String
    let isCurrent: Bool
}

/// One week of the month grid: the rule with the week number, the day
/// numbers, and the chips laid out in lanes beneath them.
private struct MonthWeekRow: View {
    let days: [Date?]
    let monthLabel: MonthLabel?
    let todosByDay: [Date: [Todo]]
    let events: [CalendarEvent]
    let onPickDay: (Date, CGPoint) -> Void

    @Environment(AppSettings.self) private var settings

    private var calendar: Calendar { settings.calendar }

    var body: some View {
        let layout = MonthWeekLayout.make(
            days: days,
            todosByDay: todosByDay,
            events: events,
            calendar: calendar,
            visibleLanes: CalendarMonthView.visibleLanes
        )
        let now = Date()

        GeometryReader { proxy in
            let columnWidth = proxy.size.width / 7

            ZStack(alignment: .topLeading) {
                rule(columnWidth: columnWidth, now: now)

                // Day numbers.
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { column in
                        dayNumber(days[column], now: now)
                            .frame(width: columnWidth, height: CalendarMonthView.dayNumberHeight)
                    }
                }
                .offset(y: CalendarMonthView.weekRuleHeight)

                // Chips.
                ForEach(layout.chips) { chip in
                    CalendarMonthChip(title: chip.title, style: chip.style)
                        .frame(
                            width: max(columnWidth * CGFloat(chip.span) - 4, 1),
                            height: CalendarMonthView.laneHeight
                        )
                        .offset(
                            x: columnWidth * CGFloat(chip.column) + 2,
                            y: chipsTop + CGFloat(chip.lane)
                                * (CalendarMonthView.laneHeight + CalendarMonthView.laneSpacing)
                        )
                }

                // How many more than fit, per day.
                ForEach(layout.hidden.keys.sorted(), id: \.self) { column in
                    Text("+\(layout.hidden[column] ?? 0)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: columnWidth, height: CalendarMonthView.moreHeight)
                        .offset(
                            x: columnWidth * CGFloat(column),
                            y: chipsTop + CGFloat(CalendarMonthView.visibleLanes)
                                * (CalendarMonthView.laneHeight + CalendarMonthView.laneSpacing)
                        )
                }

                // Tap targets, one per day, over everything: the chips are
                // a picture of the day, and tapping anywhere on it opens it.
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { column in
                        if let day = days[column] {
                            Rectangle()
                                .fill(.black.opacity(0.0001))
                                .contentShape(Rectangle())
                                .onTapGesture(coordinateSpace: .named(CalendarZoomSpace.name)) { location in
                                    onPickDay(day, location)
                                }
                                .accessibilityElement()
                                .accessibilityLabel(accessibilityLabel(for: day, layout: layout, column: column))
                                .accessibilityAddTraits(.isButton)
                        } else {
                            Color.clear
                        }
                    }
                    .frame(width: columnWidth)
                }
            }
        }
        .frame(height: CalendarMonthView.weekHeight)
    }

    private var chipsTop: CGFloat {
        CalendarMonthView.weekRuleHeight + CalendarMonthView.dayNumberHeight + 2
    }

    /// The rule a week opens with: the week number at the leading edge, and
    /// the month's name over its first day.
    private func rule(columnWidth: CGFloat, now: Date) -> some View {
        let firstDay = days.compactMap { $0 }.first
        let week = firstDay.map { calendar.component(.weekOfYear, from: $0) }
        let isCurrentWeek = firstDay.map {
            calendar.isDate($0, equalTo: now, toGranularity: .weekOfYear)
        } ?? false
        let firstColumn = days.firstIndex { $0 != nil } ?? 0

        return ZStack(alignment: .leading) {
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(height: 0.5)
                .padding(.leading, 26)

            if let week {
                Text("\(week)")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(isCurrentWeek ? Color.red : Color.secondary)
                    .frame(width: 24)
            }

            if let monthLabel {
                Text(monthLabel.text)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(monthLabel.isCurrent ? Color.red : Color.primary)
                    .padding(.horizontal, 4)
                    .background(Color(uiColor: .systemBackground))
                    .frame(width: columnWidth)
                    // Clear of the week number when the month starts the week.
                    .offset(x: max(columnWidth * CGFloat(firstColumn), 26))
            }
        }
        .frame(height: CalendarMonthView.weekRuleHeight)
    }

    @ViewBuilder
    private func dayNumber(_ day: Date?, now: Date) -> some View {
        if let day {
            let isToday = calendar.isDate(day, inSameDayAs: now)
            let weekday = calendar.component(.weekday, from: day)
            let isWeekend = weekday == 1 || weekday == 7

            Text(day.formatted(.dateTime.day()))
                .font(.system(size: 18, weight: isToday ? .bold : .medium))
                .monospacedDigit()
                .foregroundStyle(isToday ? Color.white : (isWeekend ? Color.secondary : Color.primary))
                .frame(width: 30, height: 30)
                .background {
                    if isToday { Circle().fill(Color.red) }
                }
        }
    }

    private func accessibilityLabel(for day: Date, layout: MonthWeekLayout, column: Int) -> String {
        let date = day.formatted(.dateTime.weekday(.wide).month(.wide).day())
        let count = layout.count(at: column)
        return count == 0 ? date : "\(date), \(count) item\(count == 1 ? "" : "s")"
    }
}

/// Where each chip of one week goes: which column it starts in, how many it
/// spans, and which lane down the week it takes.
///
/// The usual month-view packing. Events running over several days go first,
/// so they take the top lanes and read as one bar across their days; then each
/// day's own items fill the lowest lane free in that column — all-day events,
/// untimed to-dos, then timed events and to-dos by start. Anything landing
/// below the last visible lane is counted rather than drawn.
struct MonthWeekLayout {
    struct Chip: Identifiable {
        let id: String
        let column: Int
        let span: Int
        let lane: Int
        let title: String
        let style: CalendarMonthChip.Style
    }

    var chips: [Chip] = []
    /// Per column, how many items did not fit.
    var hidden: [Int: Int] = [:]
    private var totals: [Int: Int] = [:]

    func count(at column: Int) -> Int { totals[column] ?? 0 }

    private struct Item {
        let id: String
        let column: Int
        let span: Int
        /// Spans, then all-day events, then untimed to-dos, then timed.
        let tier: Int
        let start: Date
        let order: Int
        let title: String
        let style: CalendarMonthChip.Style
    }

    static func make(
        days: [Date?],
        todosByDay: [Date: [Todo]],
        events: [CalendarEvent],
        calendar: Calendar,
        visibleLanes: Int
    ) -> MonthWeekLayout {
        var items: [Item] = []

        // Events: whichever of this row's days each one overlaps.
        for event in events {
            var columns: [Int] = []
            for (column, day) in days.enumerated() {
                guard let day else { continue }
                let start = calendar.startOfDay(for: day)
                guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { continue }
                if event.start < end && event.end > start { columns.append(column) }
            }
            guard let first = columns.first, let last = columns.last else { continue }
            let span = last - first + 1
            items.append(Item(
                id: "event-\(event.id)",
                column: first,
                span: span,
                tier: span > 1 ? 0 : (event.isAllDay ? 1 : 3),
                start: event.start,
                order: 0,
                title: event.title,
                style: .event(colorHex: event.colorHex)
            ))
        }

        // To-dos: the day each is scheduled on.
        for (column, day) in days.enumerated() {
            guard let day else { continue }
            for todo in todosByDay[calendar.startOfDay(for: day)] ?? [] {
                guard !todo.isProject else { continue }
                let tint = todo.resolvedColorHex.map { Color(hex: $0) } ?? .accentColor
                items.append(Item(
                    id: "todo-\(todo.uuid.uuidString)",
                    column: column,
                    span: 1,
                    tier: todo.assignedHasTime ? 3 : 2,
                    start: todo.assignedDate ?? day,
                    order: todo.sortIndex,
                    title: todo.title,
                    style: .todo(tint: tint, isDone: todo.state.isResolved)
                ))
            }
        }

        items.sort { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            if a.tier == 0 {
                if a.column != b.column { return a.column < b.column }
                if a.span != b.span { return a.span > b.span }
            }
            if a.tier == 2, a.order != b.order { return a.order < b.order }
            if a.start != b.start { return a.start < b.start }
            return a.id < b.id
        }

        var layout = MonthWeekLayout()
        // lanes[lane][column] is true once something occupies it.
        var lanes: [[Bool]] = []
        for item in items {
            let columns = item.column..<(item.column + item.span)
            var lane = 0
            while lane < lanes.count, columns.contains(where: { lanes[lane][$0] }) {
                lane += 1
            }
            if lane == lanes.count { lanes.append(Array(repeating: false, count: 7)) }
            for column in columns {
                lanes[lane][column] = true
                layout.totals[column, default: 0] += 1
            }

            if lane < visibleLanes {
                layout.chips.append(Chip(
                    id: item.id,
                    column: item.column,
                    span: item.span,
                    lane: lane,
                    title: item.title,
                    style: item.style
                ))
            } else {
                for column in columns { layout.hidden[column, default: 0] += 1 }
            }
        }
        return layout
    }
}
#endif

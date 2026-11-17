#if os(iOS)
import SwiftUI
import SwiftData

/// The coordinate space taps are reported in, so a zoom can be centred on
/// what was tapped. Declared on `CalendarTabView`'s level container, which
/// never scales itself — only the levels inside it do.
enum CalendarZoomSpace {
    static let name = "calendarZoom"
}

/// The Calendar tab: a year, a month, or a day, zoomed between the way
/// Calendar does it on a phone.
///
/// One screen whose content changes level, rather than a navigation stack of
/// three. The levels are not places the user goes *to* so much as distances
/// they view the same calendar from, and each move zooms about a point on the
/// screen — into what was tapped, back out to where the day sits on the month
/// — which a push and pop cannot express. The back button is this view's own
/// for the same reason; see `CalendarNavigator` for the state behind it.
struct CalendarTabView: View {
    @Bindable var navigator: CalendarNavigator
    @Binding var selectedTodo: Todo?

    /// The app-wide create button's count for this tab. Answered here and
    /// passed on to whichever surface is on screen — see `routeCreate`.
    var createRequest: Binding<Int>

    var windowID: UUID?

    /// Whether the Calendar tab is the one on screen.
    var isShowing: Bool

    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings

    /// The level container's size, for working out where a zoom out lands.
    @State private var size: CGSize = .zero

    /// The container's safe area, handed to each level directly — see
    /// `calendarLevel(safeArea:zoom:)`.
    @State private var safeArea = EdgeInsets()

    /// The create button's requests, split by who answers them. Separate
    /// counters for the same reason `RootView` keeps one per tab: every
    /// surface that watches a counter answers *any* change to it, and only the
    /// one on screen should.
    @State private var calendarCreateRequest = 0
    @State private var listCreateRequests: [Date: Int] = [:]

    private var calendar: Calendar { settings.calendar }

    var body: some View {
        ZStack {
            switch navigator.level {
            case .year:
                CalendarYearView(navigator: navigator) { month, location in
                    navigator.zoomIn(toMonth: month, anchor: unitPoint(location))
                }
                .calendarLevel(safeArea: safeArea, zoom: navigator.zoom)
                .zIndex(0)

            case .month:
                CalendarMonthView(navigator: navigator) { day, location in
                    navigator.zoomIn(toDay: day, anchor: unitPoint(location))
                }
                .calendarLevel(safeArea: safeArea, zoom: navigator.zoom)
                .zIndex(1)

            case .day:
                CalendarDayView(
                    navigator: navigator,
                    selectedTodo: $selectedTodo,
                    calendarCreateRequest: $calendarCreateRequest,
                    listCreateRequests: $listCreateRequests,
                    windowID: windowID,
                    isShowing: isShowing
                )
                .calendarLevel(safeArea: safeArea, zoom: navigator.zoom)
                .zIndex(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A level swelling past the screen on its way out stays inside it.
        .clipped()
        .coordinateSpace(.named(CalendarZoomSpace.name))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { safeArea = $0 }
        .toolbar { toolbar }
        // Each level names itself in its own content — the year and month in
        // large type, the day under its week — so the bar holds only buttons,
        // as Calendar's does.
        .toolbar(removing: .title)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: createRequest.wrappedValue) { _, _ in routeCreate() }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if navigator.level != .year {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: zoomOut) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .fontWeight(.semibold)
                        Text(backTitle)
                            .contentTransition(.opacity)
                    }
                }
                .accessibilityLabel("Back to \(backTitle)")
            }
        }

        if navigator.level == .day {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    withAnimation(Theme.Animation.panel) {
                        navigator.dayMode = navigator.dayMode == .calendar ? .list : .calendar
                    }
                } label: {
                    Label(
                        navigator.dayMode == .calendar ? "Show as List" : "Show as Calendar",
                        systemImage: navigator.dayMode == .calendar
                            ? "list.bullet"
                            : "calendar.day.timeline.left"
                    )
                    .contentTransition(.symbolEffect(.replace))
                }
                .help(navigator.dayMode == .calendar ? "Show the day as a list" : "Show the day on the calendar")
            }
        }
    }

    /// What the back button says: the level it returns to.
    private var backTitle: String {
        switch navigator.level {
        case .day: navigator.selectedDay.formatted(.dateTime.month(.wide))
        case .month: navigator.focusedMonth.formatted(.dateTime.year())
        case .year: ""
        }
    }

    /// Not drawn — see `toolbar(removing:)` above — but still what the
    /// screen is called to VoiceOver and the app switcher.
    private var title: String {
        switch navigator.level {
        case .day: navigator.selectedDay.formatted(.dateTime.weekday(.wide).month(.wide).day())
        case .month: navigator.focusedMonth.formatted(.dateTime.month(.wide).year())
        case .year: navigator.focusedYear.formatted(.dateTime.year())
        }
    }

    // MARK: Moving

    private func unitPoint(_ location: CGPoint) -> UnitPoint {
        guard size.width > 0, size.height > 0 else { return .center }
        return UnitPoint(x: location.x / size.width, y: location.y / size.height)
    }

    /// Back up a level, zooming out to where the day or month being left sits
    /// on the level that replaces it.
    private func zoomOut() {
        let anchor: UnitPoint = switch navigator.level {
        case .day: CalendarMonthView.anchor(for: navigator.selectedDay, in: size, calendar: calendar)
        case .month: CalendarYearView.anchor(for: navigator.focusedMonth, in: size, calendar: calendar)
        case .year: .center
        }
        navigator.zoomOut(anchor: anchor)
    }

    // MARK: Creating

    /// Pass the create button on to whatever is showing.
    ///
    /// On a day, that is the grid — which blocks out the next quarter hour —
    /// or the day's list, which adds a row. The month and year have nothing of
    /// their own to create into, so a to-do is made on the day the calendar is
    /// on and opened for editing, the way Calendar's + opens a new event.
    private func routeCreate() {
        switch navigator.level {
        case .day:
            switch navigator.dayMode {
            case .calendar: calendarCreateRequest += 1
            case .list: listCreateRequests[navigator.selectedDay, default: 0] += 1
            }
        case .month, .year:
            let todo = TodoStore(context: context).createTodo(assignedDate: creationDay)
            selectedTodo = todo
        }
    }

    /// The day a to-do made from the month or year lands on: the selected day
    /// when the month on screen holds it, and that month's first otherwise.
    private var creationDay: Date {
        if navigator.level == .month,
           !calendar.isDate(navigator.selectedDay, equalTo: navigator.focusedMonth, toGranularity: .month) {
            return navigator.focusedMonth
        }
        return navigator.selectedDay
    }
}

private extension View {
    /// One level in the zoom: its transition, and the safe area it lays out in.
    ///
    /// The horizontal safe area is handed down from the container rather than
    /// inherited. A level is scaled while it zooms, and what it inherits
    /// through that scale comes out as a fraction of a point at each side
    /// until the zoom settles. The day's pagers size every page to the safe
    /// width and place hundreds of them end to end, so a tenth of a point per
    /// page put them most of a page out — and they jumped back the moment the
    /// zoom finished. Ignoring the inherited insets and adding the container's
    /// own back inside the scale keeps them whole numbers throughout.
    func calendarLevel(safeArea: EdgeInsets, zoom: CalendarNavigator.Zoom) -> some View {
        self
            .safeAreaPadding(.leading, safeArea.leading)
            .safeAreaPadding(.trailing, safeArea.trailing)
            .ignoresSafeArea(.container, edges: .horizontal)
            .transition(.calendarZoom(zoom))
    }
}
#endif

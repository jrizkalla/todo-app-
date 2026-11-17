import SwiftUI

/// Where the Calendar tab is, and how it gets between its three levels.
///
/// The tab reads the way Calendar does on a phone: a year of small months, a
/// month of days, and one day. Each level is reached by tapping into the one
/// above it and left by its back button, and both moves zoom — into the thing
/// that was tapped, and back out to where the day being shown sits on the level
/// above.
///
/// Owned by `RootView` rather than by the calendar itself so the things outside
/// the tab that open it — Today's schedule card, the floating Today button —
/// can say where it should land.
@MainActor
@Observable
final class CalendarNavigator {
    /// The three levels, most zoomed-out first.
    enum Level: Int, Comparable {
        case year, month, day

        static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// How the day level reads: laid out against the hours, or as the list.
    enum DayMode: String {
        case calendar, list
    }

    /// Which way the last move between levels went, and where it zoomed about.
    ///
    /// Read by every level's transition — see `AnyTransition.calendarZoom`.
    struct Zoom: Equatable {
        /// True going down a level (year to month, month to day).
        var isIn: Bool
        /// The point the zoom is centred on, in the container's unit space:
        /// what was tapped going in, and where the day or month being left
        /// sits on the level above going out.
        var anchor: UnitPoint
    }

    private(set) var level: Level = .day

    /// The day the day level shows, as the start of that day.
    ///
    /// Bound straight into the day grid and the list pager, which page it as
    /// the user swipes. It is also where the month level zooms back out to.
    var selectedDay: Date

    /// The month at the top of the month level, as its first day. Kept up to
    /// date by the month level as it scrolls.
    var focusedMonth: Date

    /// The year at the top of the year level, as its first day.
    var focusedYear: Date

    var dayMode: DayMode {
        didSet {
            guard dayMode != oldValue else { return }
            UserDefaults.standard.set(dayMode.rawValue, forKey: Self.dayModeKey)
        }
    }

    private(set) var zoom = Zoom(isIn: true, anchor: .center)

    /// Bumped to ask the month and year levels to scroll back to
    /// `focusedMonth` and `focusedYear` — after Today moves them, say. A
    /// counter so asking twice in a row still registers.
    private(set) var scrollRequests = 0

    /// Set while a move between levels is under way, so a second tap during
    /// the zoom does not start another from a level that is leaving.
    private var isMoving = false

    private static let dayModeKey = "calendarDayMode"

    /// One zoom for every move: long enough to read as a zoom rather than a
    /// cut, and critically damped so nothing overshoots its own frame.
    static let zoomAnimation: Animation = .spring(response: 0.42, dampingFraction: 1)

    init(now: Date = Date()) {
        let calendar = AppSettings.shared.calendar
        let today = calendar.startOfDay(for: now)
        selectedDay = today
        focusedMonth = Self.startOfMonth(today, calendar: calendar)
        focusedYear = Self.startOfYear(today, calendar: calendar)
        dayMode = UserDefaults.standard.string(forKey: Self.dayModeKey)
            .flatMap(DayMode.init(rawValue:)) ?? .calendar
    }

    private var calendar: Calendar { AppSettings.shared.calendar }

    // MARK: Moving between levels

    /// Zoom from the year into `month`, centred on where it was tapped.
    func zoomIn(toMonth month: Date, anchor: UnitPoint) {
        guard level == .year, !isMoving else { return }
        focusedMonth = Self.startOfMonth(month, calendar: calendar)
        move(to: .month, isIn: true, anchor: anchor)
    }

    /// Zoom from the month into `day`, centred on where it was tapped.
    func zoomIn(toDay day: Date, anchor: UnitPoint) {
        guard level == .month, !isMoving else { return }
        selectedDay = calendar.startOfDay(for: day)
        move(to: .day, isIn: true, anchor: anchor)
    }

    /// Back up one level, zooming out about `anchor` — where the day or month
    /// being left sits on the level that is coming back.
    func zoomOut(anchor: UnitPoint) {
        guard !isMoving else { return }
        switch level {
        case .day:
            // The month that comes back is the one the day is in, whichever
            // month the user zoomed in from before paging away.
            focusedMonth = Self.startOfMonth(selectedDay, calendar: calendar)
            move(to: .month, isIn: false, anchor: anchor)
        case .month:
            focusedYear = Self.startOfYear(focusedMonth, calendar: calendar)
            move(to: .year, isIn: false, anchor: anchor)
        case .year:
            break
        }
    }

    /// Put today on screen at whatever level is showing.
    func goToToday(now: Date = Date()) {
        let today = calendar.startOfDay(for: now)
        selectedDay = today
        focusedMonth = Self.startOfMonth(today, calendar: calendar)
        focusedYear = Self.startOfYear(today, calendar: calendar)
        scrollRequests += 1
    }

    /// Open straight onto `day`, unanimated — for arriving from another tab,
    /// where there is no level on screen to zoom from.
    func show(day: Date, mode: DayMode? = nil) {
        selectedDay = calendar.startOfDay(for: day)
        focusedMonth = Self.startOfMonth(selectedDay, calendar: calendar)
        focusedYear = Self.startOfYear(selectedDay, calendar: calendar)
        if let mode { dayMode = mode }
        level = .day
    }

    /// Set the transition first, and switch level on the next turn of the run
    /// loop.
    ///
    /// The two have to land in that order. A view leaving the hierarchy takes
    /// the transition it was last drawn with, so changing the direction and
    /// the level together would send the outgoing level off with the previous
    /// move's zoom — out the wrong way, about the wrong point. One render in
    /// between gives it the new one first.
    private func move(to next: Level, isIn: Bool, anchor: UnitPoint) {
        isMoving = true
        zoom = Zoom(isIn: isIn, anchor: anchor)
        DispatchQueue.main.async {
            withAnimation(Self.zoomAnimation) {
                self.level = next
            } completion: {
                self.isMoving = false
            }
        }
    }

    // MARK: Dates

    static func startOfMonth(_ date: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    static func startOfYear(_ date: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .year, for: date)?.start ?? calendar.startOfDay(for: date)
    }
}

extension AnyTransition {
    /// A level of the Calendar tab arriving or leaving.
    ///
    /// Going in, the level being left swells past the screen about the point
    /// that was tapped while the new one grows out of that same point; going
    /// out is the reverse. Both fade, so the two are never read at once.
    /// Insertion and removal are the same for every level — only the direction
    /// decides which is the small end and which the large.
    static func calendarZoom(_ zoom: CalendarNavigator.Zoom) -> AnyTransition {
        let small: CGFloat = 0.3
        let large: CGFloat = 2.8
        return .asymmetric(
            insertion: .scale(scale: zoom.isIn ? small : large, anchor: zoom.anchor)
                .combined(with: .opacity),
            removal: .scale(scale: zoom.isIn ? large : small, anchor: zoom.anchor)
                .combined(with: .opacity)
        )
    }
}

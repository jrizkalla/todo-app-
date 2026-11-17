#if os(iOS)
import SwiftUI

/// The Calendar tab's year level: years one after another, each a grid of
/// twelve small months. Tapping a month zooms into it.
///
/// Laid out like Calendar's year view on a phone — the year large above three
/// columns of months, the current year and month in red, today circled.
struct CalendarYearView: View {
    let navigator: CalendarNavigator

    /// A month was tapped, at this point in the zoom space — see
    /// `CalendarZoomSpace`.
    let onPickMonth: (Date, CGPoint) -> Void

    @Environment(AppSettings.self) private var settings

    /// The year offset 0 stands for, fixed at the year the level opened on.
    @State private var origin: Date

    /// The year at the top of the scroll, as an offset from `origin`.
    @State private var topYear: Int? = 0

    init(navigator: CalendarNavigator, onPickMonth: @escaping (Date, CGPoint) -> Void) {
        self.navigator = navigator
        self.onPickMonth = onPickMonth
        _origin = State(initialValue: navigator.focusedYear)
    }

    private var calendar: Calendar { settings.calendar }

    static let yearWindow = 100

    // MARK: Layout

    static let titleHeight: CGFloat = 62
    /// One small month, with the gap below it.
    static let monthHeight: CGFloat = 116
    static let monthLabelHeight: CGFloat = 28
    static let dayRowHeight: CGFloat = 13.5
    static let horizontalPadding: CGFloat = 14
    static let columnSpacing: CGFloat = 14

    static var yearHeight: CGFloat { titleHeight + 4 * monthHeight + 10 }

    /// Where `month` sits when its year is at the top of this level, in unit
    /// space — what zooming out of a month centres on. See
    /// `CalendarMonthView.anchor(for:in:calendar:)` for why it is computed.
    static func anchor(for month: Date, in size: CGSize, calendar: Calendar) -> UnitPoint {
        guard size.width > 0, size.height > 0 else { return .center }
        let index = calendar.component(.month, from: month) - 1
        let row = index / 3
        let column = index % 3
        let width = (size.width - 2 * horizontalPadding - 2 * columnSpacing) / 3
        let x = horizontalPadding + CGFloat(column) * (width + columnSpacing) + width / 2
        let y = titleHeight + (CGFloat(row) + 0.5) * monthHeight
        return UnitPoint(x: x / size.width, y: min(y / size.height, 1))
    }

    private func year(for offset: Int) -> Date {
        calendar.date(byAdding: .year, value: offset, to: origin) ?? origin
    }

    private func offset(for year: Date) -> Int {
        calendar.dateComponents([.year], from: origin, to: year).year ?? 0
    }

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(-Self.yearWindow...Self.yearWindow, id: \.self) { offset in
                    YearSection(year: year(for: offset), onPickMonth: onPickMonth)
                        .frame(height: Self.yearHeight)
                }
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: $topYear, anchor: .top)
        .scrollIndicators(.hidden)
        .onChange(of: topYear) { _, top in
            guard let top else { return }
            navigator.focusedYear = year(for: top)
        }
        .onChange(of: navigator.scrollRequests) { _, _ in
            let target = offset(for: navigator.focusedYear)
            if abs(target) > Self.yearWindow - 1 {
                origin = navigator.focusedYear
                topYear = 0
            } else {
                withAnimation(Theme.Animation.panel) { topYear = target }
            }
        }
    }
}

private struct YearSection: View {
    let year: Date
    let onPickMonth: (Date, CGPoint) -> Void

    @Environment(AppSettings.self) private var settings

    private var calendar: Calendar { settings.calendar }

    var body: some View {
        let now = Date()
        let isCurrentYear = calendar.isDate(year, equalTo: now, toGranularity: .year)

        VStack(spacing: 0) {
            Text(year.formatted(.dateTime.year()))
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(isCurrentYear ? Color.red : Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: CalendarYearView.titleHeight, alignment: .bottom)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)

            Grid(horizontalSpacing: CalendarYearView.columnSpacing, verticalSpacing: 0) {
                ForEach(0..<4, id: \.self) { row in
                    GridRow {
                        ForEach(0..<3, id: \.self) { column in
                            let month = calendar.date(byAdding: .month, value: row * 3 + column, to: year) ?? year
                            MiniMonth(month: month, now: now)
                                .frame(height: CalendarYearView.monthHeight, alignment: .top)
                                .contentShape(Rectangle())
                                .onTapGesture(coordinateSpace: .named(CalendarZoomSpace.name)) { location in
                                    onPickMonth(month, location)
                                }
                        }
                    }
                }
            }
            .padding(.horizontal, CalendarYearView.horizontalPadding)

            Spacer(minLength: 0)
        }
    }
}

/// One small month: its name, and its days drawn in a single canvas.
///
/// A canvas rather than a text view per day: a year is twelve of these at
/// around forty days each, and several years are built at once while
/// scrolling.
private struct MiniMonth: View {
    let month: Date
    let now: Date

    @Environment(AppSettings.self) private var settings

    private var calendar: Calendar { settings.calendar }

    var body: some View {
        let isCurrentMonth = calendar.isDate(month, equalTo: now, toGranularity: .month)
        let lead = CalendarMonthView.leadingBlanks(month, calendar: calendar)
        let count = calendar.range(of: .day, in: .month, for: month)?.count ?? 30
        let todayIndex: Int? = isCurrentMonth ? calendar.component(.day, from: now) - 1 : nil

        VStack(alignment: .leading, spacing: 0) {
            Text(month.formatted(.dateTime.month(.abbreviated)))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(isCurrentMonth ? Color.red : Color.primary)
                .padding(.leading, 2)
                .frame(height: CalendarYearView.monthLabelHeight, alignment: .leading)

            Canvas { context, size in
                let columnWidth = size.width / 7
                let rowHeight = CalendarYearView.dayRowHeight
                for day in 0..<count {
                    let index = lead + day
                    let center = CGPoint(
                        x: (CGFloat(index % 7) + 0.5) * columnWidth,
                        y: (CGFloat(index / 7) + 0.5) * rowHeight
                    )
                    let isToday = day == todayIndex
                    if isToday {
                        let radius = rowHeight / 2 + 0.5
                        context.fill(
                            Path(ellipseIn: CGRect(
                                x: center.x - radius, y: center.y - radius,
                                width: radius * 2, height: radius * 2
                            )),
                            with: .color(.red)
                        )
                    }
                    let text = Text("\(day + 1)")
                        .font(.system(size: 10.5, weight: isToday ? .bold : .semibold))
                        .foregroundColor(isToday ? .white : .primary)
                    context.draw(text, at: center)
                }
            }
            .frame(height: CalendarYearView.dayRowHeight * 6)
        }
        .accessibilityElement()
        .accessibilityLabel(month.formatted(.dateTime.month(.wide).year()))
        .accessibilityAddTraits(.isButton)
    }
}
#endif

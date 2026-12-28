import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Compact cards on the Today sheet.
///
/// These are glances, not editors: the summary screen answers "what does today
/// look like", and anything that needs changing is a tap away in the list or
/// calendar. That is why they reuse the shared layout and query code rather
/// than the full `TodoRow`, whose focus handling and inline editing would be
/// dead weight here.
///
/// Each is a card drawn like the to-do list: dark text, rows with their
/// space's checkbox colour and the list's badge line. Its white follows the
/// sheet's, nearly clear over the wallpaper and opaque at the top, where its
/// shadows lift it off the white page. See `cardWhiteness`.

// MARK: Shared chrome

/// The raised card every Today card sits in, with its titled header.
struct SummaryCard<Content: View>: View {
    let title: String
    let symbol: String
    /// Set when tapping the card goes somewhere, which adds a chevron and the
    /// button treatment.
    var action: (() -> Void)?
    /// Whether the card stretches over any height left to it. It is never
    /// shorter than its content either way.
    var fillsHeight = false
    @ViewBuilder var content: Content
    /// Set when the card can be moved: holding its title lifts it.
    @Environment(\.cardReorder) private var reorder
    /// For the lifted copy, which is drawn on its own at the card's width.
    @State private var width: CGFloat = 0
    /// Told where this card is when it opens a tab, which grows out of it.
    @Environment(\.tabTravel) private var tabTravel
    @State private var place = CardPlace()

    var body: some View {
        if let action {
            Button {
                tabTravel?.open(from: place.frame)
                action()
            } label: {
                panel
            }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    place.frame = $0
                }
                .buttonStyle(PressableCardStyle())
                .accessibilityAddTraits(.isButton)
        } else {
            panel
        }
    }

    private var panel: some View {
        card(
            titleRow.modifier(TitleDrag(reorder: reorder) {
                // The copy under the finger: the card's title on a card of
                // its width. Not the whole card, which the system would
                // shrink to the size of the title row it was lifted from.
                titleRow
                    .padding(16)
                    .frame(width: width, alignment: .leading)
                    .raisedCard()
                    .environment(\.cardWhiteness, 1)
            })
        )
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func card<Title: View>(_ title: Title) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            title
            content
        }
        // Its full height even when offered less, so a long list makes the
        // page scroll instead of squeezing its rows.
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(
            maxWidth: .infinity,
            maxHeight: fillsHeight ? .infinity : nil,
            alignment: .topLeading
        )
        .raisedCard()
    }

    private var titleRow: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            Text(title)
                .font(.subheadline.weight(.semibold))

            Spacer(minLength: 0)

            if action != nil {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        // The whole row lifts the card, not only the words in it.
        .contentShape(Rectangle())
    }
}

/// Where a card is on screen. In a box SwiftUI does not watch, since it
/// changes on every frame of a scroll and only a tap reads it.
private final class CardPlace {
    var frame: CGRect = .zero
}

/// Which card this is and what to do when the user picks it up, handed to a
/// `SummaryCard` by the sheet that arranges them.
struct CardReorder {
    let card: TodayCard
    let begin: () -> Void
}

extension EnvironmentValues {
    /// Set on a card the user can move by holding its title.
    @Entry var cardReorder: CardReorder?
}

/// Holding the title row picks the card up, with the whole card as the copy
/// under the finger.
///
/// The system's drag and drop rather than a hand-made gesture: it gives the
/// hold, the lift and the haptic, and it works inside the sheet's scroll
/// view without fighting it for the finger.
private struct TitleDrag<Preview: View>: ViewModifier {
    let reorder: CardReorder?
    @ViewBuilder let preview: () -> Preview

    func body(content: Content) -> some View {
        if let reorder {
            content.onDrag {
                reorder.begin()
                return TodayCardDrag.itemProvider(for: reorder.card)
            } preview: {
                preview()
            }
        } else {
            content
        }
    }
}

/// What a moving card carries.
enum TodayCardDrag {
    /// The card's name, as plain text only this app can see: it means
    /// nothing anywhere else, so another app must not be offered it.
    static func itemProvider(for card: TodayCard) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(for: .plainText, visibility: .ownProcess) { completion in
            completion(Data(card.rawValue.utf8), nil)
            return nil
        }
        return provider
    }
}

/// Moves the card being dragged as it passes over another.
///
/// The cards rearrange while the finger moves, not when it lifts, so the
/// user sees where the card will land; each move is saved as it happens.
/// A card moves only once the finger is past the middle of the one it is
/// over, in the direction it is heading. Otherwise a short card swapped
/// with a tall one would leave the finger over the tall one again, and the
/// two would trade places back and forth.
struct TodayCardDrop: DropDelegate {
    let target: TodayCard
    /// The height of the target card.
    let height: CGFloat
    let order: [TodayCard]
    @Binding var dragged: TodayCard?
    let move: (TodayCard, TodayCard) -> Void

    func validateDrop(info: DropInfo) -> Bool { dragged != nil }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if let dragged, dragged != target,
           let from = order.firstIndex(of: dragged),
           let to = order.firstIndex(of: target) {
            let pastMiddle = to > from
                ? info.location.y > height / 2
                : info.location.y < height / 2
            if pastMiddle { move(dragged, target) }
        }
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragged = nil
        return true
    }
}

/// The press response every tappable card and the create button share.
///
/// A plain `Button` on a custom label gives no feedback at all, which on a
/// large glass panel leaves the user unsure the tap registered. A small, fast
/// scale is enough — and having one style rather than a per-site `scaleEffect`
/// is what keeps the feedback identical everywhere.
struct PressableCardStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(Theme.Animation.quick, value: configuration.isPressed)
    }
}

extension EnvironmentValues {
    /// How opaque the Today cards' white is, from 0 (clear) to 1.
    ///
    /// Set by the Today sheet so its cards whiten along with it: nearly clear
    /// over the wallpaper at rest, opaque white once the sheet is at the top.
    /// Read only by the cards' surface, so a change redraws that alone and
    /// not what is on the cards.
    @Entry var cardWhiteness: Double = 1
}

extension View {
    /// A white card lifted off whatever is behind it. See `RaisedCard`.
    func raisedCard(cornerRadius: CGFloat = 22) -> some View {
        modifier(RaisedCard(cornerRadius: cornerRadius))
    }
}

/// A card's surface: white as opaque as `cardWhiteness`, raised by shadows.
///
/// Two shadows rather than one: a tight, darker one where the card meets the
/// surface, and a wide, faint one below for the lift. One shadow has to choose
/// between looking stuck down and looking blurry. Both follow the white, since
/// a clear card has nothing to cast them; the edge does the work instead,
/// crossing from a light glassy line at rest to a dark hairline on white.
///
/// The surface is the system's card color, so in dark mode it is the raised
/// grey of a grouped list on the black page, with the text and badges on it
/// in their dark-mode colors.
private struct RaisedCard: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.cardWhiteness) private var whiteness

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape
                        .fill(Theme.Palette.card.opacity(whiteness))
                        .shadow(color: .black.opacity(0.10 * whiteness), radius: 20, y: 12)
                    shape
                        .fill(Theme.Palette.card.opacity(whiteness))
                        .shadow(color: .black.opacity(0.07 * whiteness), radius: 2.5, y: 1.5)
                }
            }
            .overlay {
                ZStack {
                    shape.strokeBorder(.white.opacity(0.45 * (1 - whiteness)), lineWidth: 1)
                    shape.strokeBorder(Color.primary.opacity(0.06 * whiteness), lineWidth: 0.5)
                }
            }
            .foregroundStyle(.primary)
    }
}

extension View {
    /// Liquid glass, with a material fallback for platforms without it.
    @ViewBuilder
    func glassCard(cornerRadius: CGFloat = 20) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        if #available(iOS 26.0, macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background {
                shape
                    .fill(.ultraThinMaterial)
                    .overlay {
                        shape.strokeBorder(.white.opacity(0.25), lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
            }
            .clipShape(shape)
        }
    }
}

// MARK: Weather

/// Today's high, low, and chance of rain, with the rest of the week beneath.
///
/// Driven by the same `WeatherForecast` the summary prompt is built from, so
/// the card and the generated text can never disagree.
struct WeatherSummaryCard: View {
    let forecast: WeatherForecast?

    var body: some View {
        SummaryCard(title: "Weather", symbol: symbol) {
            if let forecast, !forecast.daily.time.isEmpty {
                content(for: forecast.daily)
            } else {
                Text("Weather unavailable")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func content(for daily: WeatherForecast.DailyForecast) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(temperature(daily.temperatureMax[0]))
                    .font(.system(size: 34, weight: .medium, design: .rounded))

                VStack(alignment: .leading, spacing: 1) {
                    Text("Low \(temperature(daily.temperatureMin[0]))")
                    if let chance = daily.precipitationProbabilityMax.first ?? nil, chance > 0 {
                        Label("\(chance)%", systemImage: "drop.fill")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            // The next few days, so "should I plan around the weather" is
            // answerable without leaving the summary.
            HStack(spacing: 0) {
                ForEach(upcoming(daily), id: \.offset) { day in
                    VStack(spacing: 3) {
                        Text(day.label)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Image(systemName: day.symbol)
                            .font(.caption)
                            .foregroundStyle(day.chance > 40 ? Color.blue : .secondary)
                        Text(temperature(day.high))
                            .font(.caption2.weight(.medium))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    /// Days after today, labelled by weekday.
    private func upcoming(_ daily: WeatherForecast.DailyForecast) -> [UpcomingDay] {
        let parser = Date.ISO8601FormatStyle(dateSeparator: .dash, dateTimeSeparator: .space)
            .year().month().day()

        return (1..<min(daily.time.count, 6)).map { index in
            let chance = daily.precipitationProbabilityMax[index] ?? 0
            let date = try? Date(daily.time[index], strategy: parser)

            return UpcomingDay(
                offset: index,
                label: date?.formatted(.dateTime.weekday(.abbreviated)) ?? daily.time[index],
                high: daily.temperatureMax[index],
                chance: chance,
                symbol: chance > 40 ? "cloud.rain.fill" : (chance > 15 ? "cloud.sun.fill" : "sun.max.fill")
            )
        }
    }

    private struct UpcomingDay {
        let offset: Int
        let label: String
        let high: Double
        let chance: Int
        let symbol: String
    }

    /// Today's chance of rain picks the icon, so the card reads at a glance.
    private var symbol: String {
        guard let chance = forecast?.daily.precipitationProbabilityMax.first ?? nil else {
            return "cloud.sun"
        }
        return chance > 40 ? "cloud.rain" : "cloud.sun"
    }

    private func temperature(_ value: Double) -> String {
        "\(Int(value.rounded()))°"
    }
}

// MARK: Progress

extension Color {
    /// Text drawn straight on the Today sheet rather than on a card: white
    /// over the clear sheet at rest, near-black once the sheet is white,
    /// crossing over as it whitens. In dark mode the page is black, so it
    /// stays light the whole way.
    static func sheetInk(_ whiteness: Double, in scheme: ColorScheme) -> Color {
        Color(white: scheme == .dark ? 1 - 0.05 * whiteness : 1 - 0.92 * whiteness)
    }
}

/// How much of today is done: a count over one thick glass bar, sitting on
/// the sheet itself rather than in a card.
///
/// Runs its own query rather than taking the summary's: the summary fetches
/// only unresolved work, and a fraction built from a list with the finished
/// work taken out can only ever read zero done. The query is
/// `TodoQueries.progressDescriptor`, the one the progress widget uses, so the
/// bar and the home screen ring count the same day.
struct TodayProgressSection: View {
    @Query private var fetched: [Todo]
    /// Tapping the bar opens the Today list.
    var onOpen: (() -> Void)?
    @Environment(\.cardWhiteness) private var whiteness
    @Environment(\.colorScheme) private var colorScheme
    /// Whose color the bar wears. Kept rather than recomputed so a tie,
    /// settled at random, stays settled until the leaders change.
    @State private var tintSource: ColorSource?

    /// `day` picks the Today the bar measures. The caller passes the start of
    /// the current day, so the query is rebuilt at midnight and not every time
    /// the clock ticks.
    init(day: Date, calendar: Calendar = .current, onOpen: (() -> Void)? = nil) {
        _fetched = Query(TodoQueries.progressDescriptor(calendar: calendar, now: day))
        self.onOpen = onOpen
    }

    @ViewBuilder
    var body: some View {
        let segments = ProgressSegment.segments(for: fetched)
        let done = segments.filter(\.isDone).count
        let leaders = ProgressTint.leaders(
            TodoQueries.progressCounted(fetched)
                .filter { $0.state.isResolved }
                .compactMap(\.colorSource)
        )

        // A day with nothing on it has no progress to measure. The schedule and
        // Any Time cards make the same call, and "All clear" covers the screen.
        if !segments.isEmpty {
            Button { onOpen?() } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(done) of \(segments.count) done")
                            .font(.headline)
                            .contentTransition(.numericText())
                        Spacer(minLength: 8)
                        Text(caption(done: done, total: segments.count))
                            .font(.subheadline)
                            .opacity(0.7)
                    }
                    .foregroundStyle(Color.sheetInk(whiteness, in: colorScheme))
                    // Holds white letters off a bright wallpaper; gone by the
                    // time they are dark on white.
                    .shadow(color: .black.opacity(0.3 * (1 - whiteness)), radius: 6)

                    GlassProgressBar(
                        fraction: Double(done) / Double(segments.count),
                        tint: tintSource.map { Color(hex: $0.hex) } ?? Theme.Palette.accent
                    )
                }
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableCardStyle())
            .disabled(onOpen == nil)
            .animation(Theme.Animation.toggle, value: segments)
            .animation(Theme.Animation.toggle, value: tintSource)
            .onChange(of: leaders, initial: true) { _, leaders in
                if let tintSource, leaders.contains(tintSource) { return }
                tintSource = leaders.randomElement()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Today's progress")
            .accessibilityValue("\(done) of \(segments.count) done")
            .accessibilityAddTraits(onOpen == nil ? [] : .isButton)
        }
    }

    private func caption(done: Int, total: Int) -> String {
        done == total ? "Everything's done" : "\(total - done) to go"
    }
}

/// A project or space a to-do takes its color from.
struct ColorSource: Hashable {
    var id: AnyHashable
    var hex: String
}

extension Todo {
    /// Where `resolvedColorHex` comes from, followed the same way: the
    /// project itself, its parent project, or its space. Nil for a to-do in
    /// the app's accent.
    var colorSource: ColorSource? {
        if isProject, let colorHex { return ColorSource(id: persistentModelID, hex: colorHex) }
        if let parent, let hex = parent.colorHex { return ColorSource(id: parent.persistentModelID, hex: hex) }
        if let space { return ColorSource(id: space.persistentModelID, hex: space.colorHex) }
        return nil
    }
}

/// The progress bar's color: the project or space with the most finished
/// work today.
enum ProgressTint {
    /// The sources with the most finished to-dos, one entry per finished
    /// to-do. Several when they tie, for the caller to choose between; empty
    /// when nothing finished belongs to a project or space, which leaves the
    /// bar in the accent.
    static func leaders(_ finished: [ColorSource]) -> [ColorSource] {
        var counts: [ColorSource: Int] = [:]
        for source in finished { counts[source, default: 0] += 1 }
        guard let most = counts.values.max() else { return [] }
        return counts.filter { $0.value == most }.keys
            // Dictionary order changes from run to run; a fixed order keeps
            // `onChange` from seeing a new tie where there is none.
            .sorted { ($0.hex, "\($0.id)") < ($1.hex, "\($1.id)") }
    }
}

/// A thick capsule filled to `fraction` in one flat color.
///
/// Flat like the rest of the app: no glow, bevel or inset shadow. The track
/// follows the sheet like the cards do: clear glass over the wallpaper at
/// rest, a plain light grey once the sheet is white. The fill follows it
/// too: white over the wallpaper, where the text beside it is white, and
/// its full color by the time the sheet is. The color comes in late, on a
/// cubic curve: still mostly white halfway up, most of it in the last
/// stretch before the top. It is never less than a circle, so a day just started still shows a bead of progress
/// rather than a sliver.
struct GlassProgressBar: View {
    var fraction: Double
    var tint: Color = .accentColor
    var height: CGFloat = 28
    @Environment(\.cardWhiteness) private var whiteness

    /// How much of `tint` the fill shows: an eighth of it halfway up, half
    /// of it four fifths of the way.
    private var colorAmount: Double { pow(whiteness, 3) }

    var body: some View {
        let track = Capsule()
        track
            .fill(.white.opacity(0.18 * (1 - whiteness)))
            .overlay { track.fill(Color.primary.opacity(0.08 * whiteness)) }
            .glassEffect(.clear, in: track)
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    let filled = fraction > 0 ? max(height, width * min(fraction, 1)) : 0
                    Capsule()
                        .fill(Color.white.mix(with: tint, by: colorAmount))
                        .frame(width: filled)
                        .opacity(fraction > 0 ? 1 : 0)
                }
            }
            .frame(height: height)
    }
}

// MARK: Inline calendar

/// The next couple of hours, drawn as a miniature calendar.
///
/// Scoped to a short window rather than the whole day on purpose: this card
/// answers "what is coming up", so an empty morning or a finished evening is
/// wasted height. When nothing falls in the next two hours the window skips
/// ahead to the first stretch that has something in it, and when nothing is left
/// today the card draws nothing at all and lets the summary drop it.
///
/// A day still to come has no "next couple of hours", so for one the card draws
/// everything timed on it, from the first thing to the last.
///
/// Untimed work is left out entirely — the Any Time card below is where that
/// belongs — and what remains is the same block layout `CalendarView` draws,
/// sharing `CalendarLayout` so overlapping work cascades here exactly as it does
/// there.
struct InlineCalendarCard: View {
    let todos: [Todo]
    let events: [CalendarEvent]
    var day: Date = Date()
    var calendar: Calendar = .current
    var defaultDuration: TimeInterval
    /// Tapping the card opens the full calendar on this day.
    var onOpen: (() -> Void)?

    /// Height of one hour. Much taller than the old whole-day version, since
    /// only a short window is on screen.
    private let hourHeight: CGFloat = 46

    /// How far ahead the window looks.
    private let lookahead: TimeInterval = 2 * 3600
    /// How much of the recent past stays visible, so something that started a
    /// few minutes ago is still in view.
    private let lookbehind: TimeInterval = 30 * 60

    /// "Now", redrawn every minute so the window and its marker creep forward
    /// rather than freezing wherever they were when the card first appeared.
    ///
    /// A `TimelineView` rather than a `Timer` publisher: it schedules itself
    /// against the run loop, and stops while the view is off screen.
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            content(now: context.date)
        }
    }

    /// Whether this card would draw anything at `now`, for callers deciding
    /// whether to place it at all. Runs the same `Window` the card draws from,
    /// so a caller cannot disagree with the card about whether it is empty.
    ///
    /// `now` is required rather than defaulted: the caller is already inside a
    /// `TimelineView` and must ask about the same instant it is drawing, not
    /// about whenever this happens to be evaluated.
    func hasContent(now: Date) -> Bool {
        !Window(card: self, now: now).blocks.isEmpty
    }

    /// Everything the card draws, worked out once per redraw.
    ///
    /// `TodoQueries.timed` walks every to-do, so the window, its hours, and its
    /// blocks are resolved together and passed down rather than recomputed by
    /// each part of the view that happens to need them.
    @ViewBuilder
    private func content(now: Date) -> some View {
        let window = Window(card: self, now: now)

        // Nothing timed left today means no grid worth drawing — an empty card
        // is just a labelled void taking up a screenful of height. The summary
        // drops the card entirely instead. See `AISummaryView`.
        if !window.blocks.isEmpty {
            SummaryCard(title: "Schedule", symbol: "calendar.day.timeline.left", action: onOpen) {
                VStack(alignment: .leading, spacing: 8) {
                    // A window that skipped ahead looks exactly like the live
                    // one, so say which it is rather than making the user read
                    // the hour gutter to find out.
                    if window.isAhead, let first = window.blocks.map(\.start).min() {
                        Text("\(window.isWholeDay ? "First up" : "Next up") · \(first.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    grid(window: window, now: now)
                }
            }
        }
    }

    /// The hour grid for the window, with the current-time marker on top.
    private func grid(window: Window, now: Date) -> some View {
        let hours = window.hours
        let height = CGFloat(hours.count) * hourHeight
        let windowStart = window.start

        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(hours, id: \.self) { hour in
                    Text(hourLabel(hour))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(height: hourHeight, alignment: .top)
                }
            }
            .frame(width: 46)

            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 0) {
                        ForEach(hours, id: \.self) { _ in
                            Rectangle()
                                .fill(Color.primary.opacity(0.08))
                                .frame(height: 0.5)
                                .frame(height: hourHeight, alignment: .top)
                        }
                    }

                    ForEach(window.blocks, id: \.id) { block in
                        block.view(
                            columnWidth: proxy.size.width,
                            hourHeight: hourHeight,
                            windowStart: windowStart
                        )
                    }

                    // Only when now is actually on this grid. On a jumped-ahead
                    // window the line would sit above the first hour — reading
                    // as "this is starting now" for something hours away.
                    if !window.isAhead {
                        currentTimeIndicator(now: now, windowStart: windowStart)
                    }
                }
            }
            .frame(height: height)
        }.clipped()
        .frame(height: height)
    }

    /// The same red line and dot the full calendar draws, so the two surfaces
    /// read as one calendar at two sizes.
    @ViewBuilder
    private func currentTimeIndicator(now: Date, windowStart: Date) -> some View {
        let offset = CGFloat(now.timeIntervalSince(windowStart) / 3600) * hourHeight

        Rectangle()
            .fill(Color.red)
            .frame(height: 1.5)
            .overlay(alignment: .leading) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 7, height: 7)
                    .offset(x: -3.5)
            }
            .offset(y: offset)
            .zIndex(10)
    }

    // MARK: Window

    /// The card's contents for one moment: where the window starts, which hours
    /// it covers, and the blocks laid out inside it.
    ///
    /// Resolved once per redraw and handed down. Working these out separately
    /// meant `TodoQueries.timed` — which walks every to-do in the store — ran
    /// three or four times for a single frame.
    struct Window {
        let start: Date
        let hours: [Date]
        let blocks: [PositionedBlock]
        /// True when the window had to skip ahead past an empty stretch to find
        /// something. The card uses this to label itself and to drop the "now"
        /// marker, which no longer falls inside the hours on screen.
        let isAhead: Bool
        /// True for a day still to come, which is drawn from its first block to
        /// its last rather than a couple of hours at a time.
        let isWholeDay: Bool

        init(card: InlineCalendarCard, now: Date) {
            let calendar = card.calendar
            let day = calendar.startOfDay(for: card.day)
            let isWholeDay = day > now
            self.isWholeDay = isWholeDay
            let live = calendar.startOfHour(for: now.addingTimeInterval(-card.lookbehind))

            // Every timed item on the day, not just the ones near now: an empty
            // live window has to look further out for the next thing scheduled.
            // Untimed work is deliberately absent — it has no place on an hour
            // grid, and the Any Time card already lists it.
            var all: [(id: String, title: String, start: Date, duration: TimeInterval, color: Color)] = []

            for todo in TodoQueries.timed(card.todos, on: card.day, calendar: calendar) {
                guard let todoStart = todo.assignedDate else { continue }
                let duration = todo.effectiveDuration(defaultDuration: card.defaultDuration)

                all.append((
                    id: "todo-\(todo.uuid.uuidString)",
                    title: todo.title.isEmpty ? "Untitled" : todo.title,
                    start: todoStart,
                    duration: duration,
                    color: todo.color
                ))
            }

            for event in card.events where !event.isAllDay {
                // One running over midnight into a day to come is drawn from
                // that day's start; the evening before is not on its grid.
                let start = isWholeDay ? max(event.start, day) : event.start
                all.append((
                    id: "event-\(event.id)",
                    title: event.title,
                    start: start,
                    duration: event.end.timeIntervalSince(start),
                    color: Color(hex: event.colorHex)
                ))
            }

            // The window the card would draw if something is coming up right
            // now; otherwise the first two-hour stretch that has anything in it.
            let span = Double(max(Int(card.lookahead / 3600) + 2, 3)) * 3600
            func overlapping(_ windowStart: Date) -> [(id: String, title: String, start: Date, duration: TimeInterval, color: Color)] {
                let end = windowStart.addingTimeInterval(span)
                return all.filter { $0.start < end && $0.start.addingTimeInterval($0.duration) > windowStart }
            }

            var candidates = isWholeDay ? all : overlapping(live)
            if isWholeDay {
                self.start = calendar.startOfHour(for: all.map(\.start).min() ?? day)
                self.isAhead = true
            } else if candidates.isEmpty,
               // Only work still ahead of us: something that ended this morning
               // is not "next up".
               let next = all
                   .filter({ $0.start.addingTimeInterval($0.duration) > now })
                   .min(by: { $0.start < $1.start }) {
                // Anchor on the hour containing the next block so it sits near
                // the top of the grid rather than wherever the clock happens to
                // fall, and so the hour labels stay whole hours.
                let anchor = calendar.startOfHour(for: next.start)
                candidates = overlapping(anchor)
                self.start = anchor
                self.isAhead = true
            } else {
                self.start = live
                self.isAhead = false
            }

            let start = self.start
            let slots = CalendarLayout.slots(
                for: candidates.map {
                    .init(id: $0.id, start: $0.start, end: $0.start.addingTimeInterval($0.duration))
                }
            )
            self.blocks = candidates.map { candidate in
                PositionedBlock(
                    id: candidate.id,
                    title: candidate.title,
                    start: candidate.start,
                    duration: candidate.duration,
                    color: candidate.color,
                    slot: slots[candidate.id] ?? CalendarSlot(offset: 0, width: 1)
                )
            }

            // Hours the grid draws: the default window, stretched to cover a
            // block running past it so a long meeting is not silently clipped,
            // and never past midnight. At least three, so the card keeps a
            // stable shape whether or not anything is scheduled.
            //
            // Measured from the window's own start rather than from `now` — a
            // jumped-ahead window that still sized itself against the clock
            // would grow an hour taller for every hour of empty day it skipped.
            let minimumEnd = calendar
                .startOfHour(for: start.addingTimeInterval(card.lookahead))
                .addingTimeInterval(3600)
            let latest = self.blocks
                .map { $0.start.addingTimeInterval($0.duration) }
                .max() ?? minimumEnd
            let gridEnd = min(
                max(minimumEnd, calendar.startOfHour(for: latest).addingTimeInterval(3600)),
                (isWholeDay ? day : calendar.startOfDay(for: now)).addingTimeInterval(24 * 3600)
            )

            let count = max(Int(gridEnd.timeIntervalSince(start) / 3600), 3)
            self.hours = (0..<count).compactMap {
                calendar.date(byAdding: .hour, value: $0, to: start)
            }
        }
    }

    /// Hour labels carry am/pm, since a window that straddles noon or midnight
    /// is ambiguous without it.
    private func hourLabel(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.defaultDigits(amPM: .abbreviated)))
    }

    /// One laid-out block, ready to draw.
    struct PositionedBlock: Identifiable {
        let id: String
        let title: String
        let start: Date
        let duration: TimeInterval
        let color: Color
        let slot: CalendarSlot

        func view(columnWidth: CGFloat, hourHeight: CGFloat, windowStart: Date) -> some View {
            let offset = CGFloat(start.timeIntervalSince(windowStart) / 3600) * hourHeight
            let height = max(CGFloat(duration / 3600) * hourHeight, 16)

            return VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(height > 30 ? 2 : 1)
                if height > 34 {
                    Text(start.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(.primary)
            .padding(.leading, 7)
            .padding(.trailing, 5)
            .padding(.vertical, 2)
            .frame(
                width: max(columnWidth * slot.width - 2, 1),
                height: height,
                alignment: .topLeading
            )
            .background {
                // The full calendar's look: a pale wash of the colour with a
                // solid bar down the side.
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(color.opacity(0.14))
                    .overlay(alignment: .leading) {
                        Rectangle().fill(color).frame(width: 3)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .offset(x: columnWidth * slot.offset, y: offset)
            .zIndex(Double(slot.depth))
        }
    }
}

private extension Calendar {
    /// Top of the hour containing `date`.
    func startOfHour(for date: Date) -> Date {
        self.date(from: dateComponents([.year, .month, .day, .hour], from: date)) ?? date
    }
}

// MARK: Any Time

/// A day's unfinished work that has no time attached.
///
/// Timed work is the schedule card's job, so listing it again here would show
/// the same to-do twice on one screen. What is left is precisely the work the
/// user can slot in whenever — hence "Any Time".
///
/// Interactive on purpose: ticking something off is the one action worth having
/// here, and it is the same `TodoCheckbox` and `TodoStore.toggle` the real list
/// uses, so behavior cannot drift.
///
/// Every row is shown, and the card takes whatever height the page has left:
/// a short list still reaches the bottom of the screen, and a long one runs
/// on past it for the page to scroll.
struct TodoListCard: View {
    let todos: [Todo]
    var day: SummaryDay = .today
    /// Tapping the card opens the day's list.
    var onOpen: (() -> Void)?

    @Environment(\.modelContext) private var context

    private var store: TodoStore { TodoStore(context: context) }

    /// Whether this card would draw anything, for callers deciding whether to
    /// place it at all. Same query the card itself runs, so a caller cannot end
    /// up disagreeing with the card about whether it is empty.
    static func hasContent(todos: [Todo], day: SummaryDay = .today) -> Bool {
        !items(todos, on: day).isEmpty
    }

    /// The day's work with no time of day. See `TodoQueries.untimedToday`.
    private static func items(_ todos: [Todo], on day: SummaryDay) -> [Todo] {
        switch day {
        case .today: TodoQueries.untimedToday(todos)
        case .tomorrow: TodoQueries.untimedTomorrow(todos)
        }
    }

    @ViewBuilder
    var body: some View {
        let items = Self.items(todos, on: day)
        // An empty list means no card: "Nothing to do" on its own panel is a
        // whole card spent saying there is nothing to show. The summary drops it
        // and, if the schedule went too, says so once. See `AISummaryView`.
        if !items.isEmpty {
            SummaryCard(title: "Any Time", symbol: "checklist", action: onOpen, fillsHeight: true) {
                VStack(alignment: .leading, spacing: scale.rowGap) {
                    ForEach(items) { todo in
                        row(for: todo)
                    }
                }
            }
            // Ticking something off here removes its row and shrinks the card;
            // the same curve the real list uses for the same change. Ticking the
            // last one removes the card itself, which the summary animates.
            .animation(Theme.Animation.listChange, value: items.map(\.uuid))
        }
    }

    /// Sizes and fonts for this surface. See `Theme.RowScale`.
    private let scale = Theme.RowScale.compact

    /// The list's row, tightened: the checkbox in the to-do's colour, the
    /// title, and the list's badge line under it.
    private func row(for todo: Todo) -> some View {
        HStack(alignment: .top, spacing: scale.horizontalSpacing) {
            TodoCheckbox(
                state: todo.state,
                tint: todo.color,
                onToggle: { withAnimation(Theme.Animation.toggle) { _ = store.toggle(todo) } },
                onSelect: { _ = store.setState(todo, to: $0) },
                scale: scale
            )
            // Level with the title's first line.
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: Theme.Metrics.rowLineSpacing) {
                InlineMarkdownText(
                    markdown: todo.title.isEmpty ? "Untitled" : todo.title,
                    strikethrough: todo.state == .completed,
                    lineLimit: nil
                )
                .font(scale.titleFont)
                .foregroundStyle(todo.state.isResolved ? .secondary : .primary)

                // Every row here is the day's, so the date would only repeat.
                TodoStatusLine(todo: todo, showsSpace: true, showsAssignedDate: false)
                    .font(.footnote)
            }

            Spacer(minLength: 0)
        }
        // The checkbox is the only control here; a tap anywhere else should
        // fall through to the card's own "open the list" action.
        .contentShape(Rectangle())
    }
}

// MARK: All clear

/// Shown in place of the schedule and Any Time cards when the day holds neither.
///
/// One card rather than two empty ones: two panels each saying "nothing" reads
/// as a broken screen, while a single deliberate one reads as an answer. It is
/// not tappable — there is nothing on the other side of it.
struct AllClearCard: View {
    var day: SummaryDay = .today

    private var message: String {
        switch day {
        case .today: "Nothing scheduled, nothing waiting."
        case .tomorrow: "Nothing planned for tomorrow yet."
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            graphic

            Text("All clear")
                .font(.title3.weight(.semibold))

            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .padding(.horizontal, 14)
        .raisedCard()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("All clear. \(message)")
    }

    /// A checkmark inside two haloes.
    ///
    /// Drawn from shapes rather than shipped as an asset so it stays crisp at
    /// any size. The haloes are what keep it from reading as one more checkbox
    /// on a screen already full of them.
    private var graphic: some View {
        ZStack {
            Circle()
                .fill(Color.green.opacity(0.10))
                .frame(width: 74, height: 74)

            Circle()
                .stroke(Color.green.opacity(0.35), lineWidth: 1)
                .frame(width: 56, height: 56)

            Image(systemName: "checkmark")
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .foregroundStyle(.green)
        }
        // Decorative: the text below already carries the meaning.
        .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview("Summary cards") {
    ZStack {
        SummaryBackgroundView(background: .dawn)

        ScrollView {
            VStack(spacing: 14) {
                WeatherSummaryCard(forecast: nil)
                TodayProgressSection(day: Calendar.current.startOfDay(for: .now))
                InlineCalendarCard(todos: [], events: [], defaultDuration: 15 * 60)
                TodoListCard(todos: [])
                AllClearCard()
            }
            .padding()
        }
    }
    .previewEnvironment()
}
#endif

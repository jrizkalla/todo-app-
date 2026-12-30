//
//  WeatherCard.swift
//  TODO
//

import SwiftUI

/// A day's weather, laid out like the system's Weather widget, with the
/// temperature large and the hours along the middle, and the day's rain, UV and
/// wind under them, which the widget has no room for.
///
/// A raised card like the ones around it, with only a breath of the sky's
/// colour at the top: the symbols carry the rest.
struct WeatherCard: View {
    let day: SummaryDay
    let state: WeatherState
    var now = Date()
    var calendar: Calendar = .current
    /// What the user has planned there, on a card for somewhere they are not.
    var plan: String?
    /// Tapping the button that asks for the user's location.
    var onAllow: () -> Void = {}
    /// Tapping the button to try again.
    var onRetry: () -> Void = {}

    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if let shown {
                if !shown.hours.isEmpty {
                    divider
                    hourRow(shown.hours)
                }
                divider
                WeatherDetails(day: shown.day)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Held anywhere on it, gaps included.
        .contentShape(Rectangle())
        .weatherCard(sky)
        // Six hours and three figures have to share a phone's width.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    // MARK: What to show

    private struct Shown {
        let day: WeatherForecast.Day
        /// The weather now, on today's card only.
        let current: WeatherForecast.Moment?
        let hours: [WeatherForecast.Moment]
        let place: String?
    }

    private var shown: Shown? {
        guard case .ready(let forecast, let place) = state,
              let forecastDay = forecast.day(startingAt: day.start(now: now, calendar: calendar))
        else { return nil }
        return Shown(
            day: forecastDay,
            current: day == .today ? forecast.moment(at: now) : nil,
            hours: forecast.outlook(for: day, now: now, calendar: calendar),
            place: place
        )
    }

    private var sky: Color {
        guard let shown else { return WeatherPalette.cloud }
        return WeatherPalette.sky(
            shown.current?.condition ?? shown.day.condition,
            isDaylight: shown.current?.isDaylight ?? true
        )
    }

    // MARK: Header

    @ViewBuilder
    private var header: some View {
        if let shown {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 0) {
                    // As the other cards' titles are.
                    HStack(spacing: 7) {
                        Image(systemName: plan == nil ? "location.fill" : "mappin.and.ellipse")
                            .foregroundStyle(Color.accentColor)
                        Text(shown.place ?? "Weather")
                            .lineLimit(1)
                    }
                    .font(.subheadline.weight(.semibold))
                    if let plan {
                        Text(plan)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.top, 2)
                    }
                    temperature(shown)
                }

                Spacer(minLength: 12)

                VStack(alignment: .trailing, spacing: 3) {
                    let condition = shown.current?.condition ?? shown.day.condition
                    let isDaylight = shown.current?.isDaylight ?? true
                    WeatherSymbol(condition: condition, isDaylight: isDaylight)
                        .font(.title2)
                        .frame(height: 26)
                    Text(condition.title(isDaylight: isDaylight))
                        .font(.subheadline.weight(.semibold))
                    // Tomorrow's are the large figures already.
                    if shown.current != nil {
                        Text("H:\(WeatherFormat.degrees(shown.day.high)) L:\(WeatherFormat.degrees(shown.day.low))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenSummary(shown))
        } else {
            placeholder
        }
    }

    /// The temperature now or, for a day that has not come, its high with the
    /// low beside it.
    private func temperature(_ shown: Shown) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(WeatherFormat.degrees(shown.current?.temperature ?? shown.day.high))
            if shown.current == nil {
                Text(WeatherFormat.degrees(shown.day.low))
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 48, weight: .medium))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .contentTransition(.numericText())
    }

    private func spokenSummary(_ shown: Shown) -> String {
        let condition = (shown.current?.condition ?? shown.day.condition)
            .title(isDaylight: shown.current?.isDaylight ?? true)
        let range = "High \(WeatherFormat.degrees(shown.day.high)), low \(WeatherFormat.degrees(shown.day.low))"
        let place = (shown.place.map { " in \($0)" } ?? "") + (plan.map { ", for \($0)" } ?? "")
        if let current = shown.current {
            return "Weather\(place). \(WeatherFormat.degrees(current.temperature)), \(condition). \(range)."
        }
        return "Weather \(day.title.lowercased())\(place). \(condition). \(range)."
    }

    // MARK: Hours

    private func hourRow(_ hours: [WeatherForecast.Moment]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(hours, id: \.date) { hour in
                VStack(spacing: 6) {
                    Text(hour.date.formatted(hourFormat))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    VStack(spacing: 1) {
                        WeatherSymbol(condition: hour.condition, isDaylight: hour.isDaylight)
                            .font(.body)
                            .frame(height: 22)
                        // On every hour if on any, so a dry hour's temperature
                        // lines up with a wet one's.
                        if hours.contains(where: showsChance) {
                            Text("\(hour.precipitationChance ?? 0)%")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(WeatherPalette.rain)
                                .opacity(showsChance(hour) ? 1 : 0)
                        }
                    }
                    Text(WeatherFormat.degrees(hour.temperature))
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(hour.date.formatted(hourFormat))
                .accessibilityValue(
                    "\(WeatherFormat.degrees(hour.temperature)), \(hour.condition.title(isDaylight: hour.isDaylight))"
                        + (showsChance(hour) ? ", \(hour.precipitationChance ?? 0)% chance of rain" : "")
                )
            }
        }
    }

    /// By the clocks where the weather is. For `formatted` only: `Text` puts
    /// the device's time zone in place of the format's.
    private var hourFormat: Date.FormatStyle {
        var zone: TimeZone?
        if case .ready(let forecast, _) = state { zone = forecast.timeZone }
        return Date.FormatStyle(timeZone: zone ?? calendar.timeZone).hour()
    }

    /// A slim chance on every hour is noise.
    private func showsChance(_ hour: WeatherForecast.Moment) -> Bool {
        (hour.precipitationChance ?? 0) >= 20
    }

    private var divider: some View {
        Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5)
    }

    // MARK: Nothing to show

    private var placeholder: some View {
        HStack(alignment: .top, spacing: 12) {
            WeatherSymbol(condition: .partlyCloudy, isDaylight: true)
                .font(.title)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Weather").font(.subheadline.weight(.semibold))
                Text(message).font(.subheadline).foregroundStyle(.secondary)
                // Under the words rather than at the trailing edge, where the
                // create button floats over the last card on the page.
                action.padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
    }

    private var message: String {
        switch state {
        case .needsPermission: "See the forecast for where you are."
        case .denied: "Turn on location to see the forecast."
        case .loading: "Getting the forecast…"
        // A saved forecast that no longer reaches this day.
        case .unavailable, .ready: "The forecast isn't available right now."
        }
    }

    @ViewBuilder
    private var action: some View {
        switch state {
        case .needsPermission: button("Allow", action: onAllow)
        case .denied: button("Settings") { Self.locationSettings.map { openURL($0) } }
        case .loading: ProgressView()
        case .unavailable, .ready: button("Try Again", action: onRetry)
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .foregroundStyle(Color.accentColor)
                .background(Color.accentColor.opacity(0.12), in: .capsule)
                .fixedSize()
        }
        .buttonStyle(PressableCardStyle())
    }

    private static var locationSettings: URL? {
        #if os(macOS)
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
        #else
        URL(string: UIApplication.openSettingsURLString)
        #endif
    }
}

// MARK: Rain, UV, wind

/// The day's rain, UV and wind, side by side.
private struct WeatherDetails: View {
    let day: WeatherForecast.Day

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            figure(
                "Precipitation", symbol: "drop.fill",
                value: day.precipitationChance.map { "\($0)%" },
                detail: day.precipitation.map { $0 < 0.1 ? "None expected" : WeatherFormat.rainfall($0) }
            )
            figure(
                "UV Index", symbol: "sun.max.fill",
                value: day.uvIndex.map { "\(Int($0.rounded()))" },
                detail: day.uvIndex.map(WeatherFormat.uvLevel)
            )
            figure(
                day.windDirection.map { "Wind \(WeatherFormat.compass($0))" } ?? "Wind", symbol: "wind",
                value: day.windSpeed.map { WeatherFormat.speed($0) },
                detail: day.windGusts.map { "Gusts \(WeatherFormat.speed($0))" }
            )
        }
    }

    private func figure(_ title: String, symbol: String, value: String?, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: symbol).imageScale(.small)
                Text(title)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            Text(value ?? "–")
                .font(.title3.weight(.semibold))
                .monospacedDigit()
            Text(detail ?? " ")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue([value, detail].compactMap(\.self).joined(separator: ", "))
    }
}

/// A condition's symbol in its own colours. Not the system's multicolour ones,
/// whose clouds are white, and lost on a white card.
private struct WeatherSymbol: View {
    let condition: WeatherCondition
    let isDaylight: Bool

    var body: some View {
        let image = Image(systemName: condition.symbol(isDaylight: isDaylight))
            .symbolRenderingMode(.palette)
        let light = isDaylight ? WeatherPalette.sun : WeatherPalette.moon
        switch condition {
        case .clear:
            image.foregroundStyle(light, light)
        case .mostlyClear, .partlyCloudy:
            image.foregroundStyle(WeatherPalette.cloud, light)
        case .cloudy, .fog:
            image.foregroundStyle(WeatherPalette.cloud, WeatherPalette.cloud.opacity(0.6))
        case .snow, .heavySnow, .snowShowers:
            image.foregroundStyle(WeatherPalette.cloud, WeatherPalette.snow)
        case .drizzle, .rain, .heavyRain, .freezingRain, .showers, .thunderstorms:
            image.foregroundStyle(WeatherPalette.cloud, WeatherPalette.rain)
        }
    }
}

/// The weather's colours, the system's own so that they follow dark mode.
private enum WeatherPalette {
    static let sun = Color.orange
    static let moon = Color.indigo
    static let cloud = Color.gray.opacity(0.7)
    static let rain = Color.blue
    static let snow = Color.cyan

    /// The colour the card is washed with.
    static func sky(_ condition: WeatherCondition, isDaylight: Bool) -> Color {
        guard isDaylight else { return moon }
        return switch condition {
        case .clear, .mostlyClear, .partlyCloudy: rain
        case .snow, .heavySnow, .snowShowers: snow
        case .thunderstorms: moon
        case .cloudy, .fog, .drizzle, .rain, .heavyRain, .freezingRain, .showers: cloud
        }
    }
}

private extension View {
    /// The Today cards' surface, washed with the sky's colour at the top.
    func weatherCard(_ sky: Color) -> some View {
        background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(
                    colors: [sky.opacity(0.11), sky.opacity(0.01)],
                    startPoint: .top, endPoint: .bottom
                ))
        }
        .raisedCard()
    }
}

#if DEBUG
#Preview("Weather") {
    ScrollView {
        VStack(spacing: 14) {
            WeatherCard(day: .today, state: .ready(.sample(.clear), place: "Toronto"))
            WeatherCard(day: .today, state: .ready(.sample(.rain, isDaylight: false), place: "Vancouver"))
            WeatherCard(day: .tomorrow, state: .ready(.sample(.snow), place: "Montréal"))
            WeatherCard(day: .today, state: .needsPermission)
            WeatherCard(day: .today, state: .denied)
            WeatherCard(day: .today, state: .loading)
            WeatherCard(day: .today, state: .unavailable)
        }
        .padding()
    }
}

extension WeatherForecast {
    /// Three days of one kind of weather, starting today.
    static func sample(_ condition: WeatherCondition, isDaylight: Bool = true) -> WeatherForecast {
        let start = Calendar.current.startOfDay(for: Date())
        let isWet = condition.symbol().contains("rain") || condition.symbol().contains("snow")
        return WeatherForecast(
            current: .init(date: Date(), temperature: 14, condition: condition, isDaylight: isDaylight),
            hours: (0..<72).map { index in
                let hour = Double(index % 24)
                return .init(
                    date: start.addingTimeInterval(Double(index) * 3600),
                    temperature: 14 - abs(15 - hour) * 0.6,
                    condition: condition,
                    isDaylight: isDaylight && (7..<19).contains(hour),
                    precipitationChance: isWet && (12..<18).contains(hour) ? 80 : 5
                )
            },
            days: (0..<3).map { index in
                .init(
                    date: start.addingTimeInterval(Double(index) * 86400),
                    condition: condition, high: 17, low: 6,
                    precipitationChance: isWet ? 80 : 5, precipitation: isWet ? 6.4 : 0,
                    uvIndex: 6, windSpeed: 22, windGusts: 44, windDirection: 310
                )
            }
        )
    }
}
#endif

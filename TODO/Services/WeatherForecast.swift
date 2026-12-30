//
//  WeatherForecast.swift
//  TODO
//

import Foundation

/// The weather for one place: now, by the hour, and for the next few days.
///
/// Kept in metric, as it arrives. Views and the prompt convert to what the
/// user's region uses when they write a number out.
struct WeatherForecast: Codable, Equatable {
    var current: Moment?
    var hours: [Moment]
    var days: [Day]
    /// The clocks where the weather is, which its hours are shown by.
    var timeZone: TimeZone?

    /// The weather at one time: now, or one hour of the forecast.
    struct Moment: Codable, Equatable {
        var date: Date
        /// Celsius.
        var temperature: Double
        var condition: WeatherCondition
        /// Whether the sun is up, which picks the symbol and the sky.
        var isDaylight: Bool
        /// Percent.
        var precipitationChance: Int?
    }

    struct Day: Codable, Equatable {
        /// Midnight at the start of the day, where the weather is.
        var date: Date
        var condition: WeatherCondition
        /// Celsius.
        var high: Double
        var low: Double
        /// Percent.
        var precipitationChance: Int?
        /// Millimetres, rain and melted snow together.
        var precipitation: Double?
        var uvIndex: Double?
        /// Kilometres per hour: the strongest of the day.
        var windSpeed: Double?
        var windGusts: Double?
        /// Degrees the wind blows *from*, clockwise from north.
        var windDirection: Double?
    }
}

// MARK: Picking out a time

extension WeatherForecast {
    /// The forecast for the day starting at `start`, or `nil` when it does not
    /// reach that far, as one saved days ago does not.
    ///
    /// Matched on midday, which falls inside the right day even when the
    /// device's idea of midnight is an hour or two off the forecast's.
    func day(startingAt start: Date) -> Day? {
        let midday = start.addingTimeInterval(12 * 3600)
        return days.last { $0.date <= midday && midday < $0.date.addingTimeInterval(25 * 3600) }
    }

    /// The weather now: the reading while it is fresh, then the forecast for
    /// the hour, so a forecast fetched this morning does not show this
    /// morning's temperature all day.
    func moment(at now: Date) -> Moment? {
        if let current, abs(now.timeIntervalSince(current.date)) < 3600 { return current }
        return hours.last { $0.date <= now && now < $0.date.addingTimeInterval(3600) }
    }

    /// The hours the card shows for a day.
    ///
    /// Today's run on from the hour after now, past midnight if they have to,
    /// so they are always still ahead. Tomorrow's are spread from morning to
    /// night, since nobody asks about its small hours.
    func outlook(
        for day: SummaryDay, now: Date, count: Int = 6, calendar: Calendar = .current
    ) -> [Moment] {
        switch day {
        case .today:
            return Array(hours.filter { $0.date > now }.prefix(count))
        case .tomorrow:
            var calendar = calendar
            let dayStart = day.start(now: now, calendar: calendar)
            // Seven in the morning there, not here.
            if let timeZone { calendar.timeZone = timeZone }
            let start = self.day(startingAt: dayStart)?.date ?? dayStart
            return (0..<count).compactMap { index in
                guard let time = calendar.date(bySettingHour: 7 + index * 3, minute: 0, second: 0, of: start)
                else { return nil }
                return hours.last { $0.date <= time && time < $0.date.addingTimeInterval(3600) }
            }
        }
    }

    /// The first stretch of the day when rain or snow is more likely than not.
    func wetSpell(on day: Day) -> DateInterval? {
        let end = day.date.addingTimeInterval(24 * 3600)
        let hours = hours.filter { $0.date >= day.date && $0.date < end }
        let wet = hours.drop { ($0.precipitationChance ?? 0) < 50 }
            .prefix { ($0.precipitationChance ?? 0) >= 50 }
        guard let first = wet.first, let last = wet.last else { return nil }
        return DateInterval(start: first.date, end: last.date.addingTimeInterval(3600))
    }
}

// MARK: Condition

/// What the sky is doing, in as many words as the card and the prompt need.
enum WeatherCondition: String, Codable, CaseIterable {
    case clear, mostlyClear, partlyCloudy, cloudy, fog
    case drizzle, rain, heavyRain, freezingRain, showers
    case snow, heavySnow, snowShowers
    case thunderstorms

    /// From a WMO weather code, which is how Open-Meteo reports conditions.
    init(wmoCode: Int) {
        self = switch wmoCode {
        case 0: .clear
        case 1: .mostlyClear
        case 2: .partlyCloudy
        case 45, 48: .fog
        case 51, 53, 55: .drizzle
        case 56, 57, 66, 67: .freezingRain
        case 61, 63: .rain
        case 65, 82: .heavyRain
        case 80, 81: .showers
        case 71, 73, 77: .snow
        case 75, 86: .heavySnow
        case 85: .snowShowers
        case 95...99: .thunderstorms
        default: .cloudy
        }
    }

    /// - Parameter isDaylight: a clear night is "Clear", not "Sunny".
    func title(isDaylight: Bool = true) -> String {
        switch self {
        case .clear: isDaylight ? "Sunny" : "Clear"
        case .mostlyClear: isDaylight ? "Mostly Sunny" : "Mostly Clear"
        case .partlyCloudy: "Partly Cloudy"
        case .cloudy: "Cloudy"
        case .fog: "Fog"
        case .drizzle: "Drizzle"
        case .rain: "Rain"
        case .heavyRain: "Heavy Rain"
        case .freezingRain: "Freezing Rain"
        case .showers: "Showers"
        case .snow: "Snow"
        case .heavySnow: "Heavy Snow"
        case .snowShowers: "Snow Showers"
        case .thunderstorms: "Thunderstorms"
        }
    }

    func symbol(isDaylight: Bool = true) -> String {
        switch self {
        case .clear: isDaylight ? "sun.max.fill" : "moon.stars.fill"
        case .mostlyClear, .partlyCloudy: isDaylight ? "cloud.sun.fill" : "cloud.moon.fill"
        case .cloudy: "cloud.fill"
        case .fog: "cloud.fog.fill"
        case .drizzle: "cloud.drizzle.fill"
        case .rain, .showers: "cloud.rain.fill"
        case .heavyRain: "cloud.heavyrain.fill"
        case .freezingRain: "cloud.sleet.fill"
        case .snow, .heavySnow, .snowShowers: "cloud.snow.fill"
        case .thunderstorms: "cloud.bolt.rain.fill"
        }
    }
}

// MARK: Writing it out

/// Weather values in the user's units.
nonisolated enum WeatherFormat {
    /// "8°", without the unit, as weather apps write it.
    static func degrees(_ celsius: Double, locale: Locale = .current) -> String {
        Measurement(value: celsius, unit: UnitTemperature.celsius).formatted(
            .measurement(
                width: .narrow, usage: .weather, hidesScaleName: true,
                numberFormatStyle: .number.precision(.fractionLength(0))
            ).locale(locale)
        )
        // Just under zero rounds to a minus sign on nothing.
        .replacing(/^[-−]0(?=\D|$)/, with: "0")
    }

    /// "8°C": the model is told which scale it is reading.
    static func temperature(_ celsius: Double, locale: Locale = .current) -> String {
        Measurement(value: celsius, unit: UnitTemperature.celsius).formatted(
            .measurement(
                width: .abbreviated, usage: .weather,
                numberFormatStyle: .number.precision(.fractionLength(0))
            ).locale(locale)
        )
        .replacing(/^[-−]0(?=\D|$)/, with: "0")
    }

    static func speed(_ kilometresPerHour: Double, locale: Locale = .current) -> String {
        Measurement(value: kilometresPerHour, unit: UnitSpeed.kilometersPerHour).formatted(
            .measurement(
                width: .abbreviated, usage: .wind,
                numberFormatStyle: .number.precision(.fractionLength(0))
            ).locale(locale)
        )
    }

    static func rainfall(_ millimetres: Double, locale: Locale = .current) -> String {
        // A light shower is hundredths of an inch, which one decimal calls none.
        let decimals = locale.measurementSystem == .us ? 2 : 1
        return Measurement(value: millimetres, unit: UnitLength.millimeters).formatted(
            .measurement(
                width: .abbreviated, usage: .rainfall,
                numberFormatStyle: .number.precision(.fractionLength(0...decimals))
            ).locale(locale)
        )
    }

    /// The World Health Organization's bands.
    static func uvLevel(_ index: Double) -> String {
        switch Int(index.rounded()) {
        case ..<3: "Low"
        case 3...5: "Moderate"
        case 6...7: "High"
        case 8...10: "Very High"
        default: "Extreme"
        }
    }

    /// "NW", for the direction the wind comes from.
    static func compass(_ degrees: Double) -> String {
        let points = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let index = Int((degrees / 45).rounded()) % points.count
        return points[index < 0 ? index + points.count : index]
    }
}

// MARK: Telling the model

extension WeatherForecast {
    /// The day's weather in one line, for the prompts and the fingerprint.
    ///
    /// Written out rather than handed over as numbers, which the on-device
    /// model reads badly. Rounded, chances to the nearest ten and wind to the
    /// nearest five: the summary is written again whenever this line changes,
    /// and a forecast that moved by a hair is not worth new words. The
    /// temperature now is left out for the same reason.
    func promptLine(
        for day: SummaryDay,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String? {
        guard let forecast = self.day(startingAt: day.start(now: now, calendar: calendar)) else { return nil }

        var parts = [
            forecast.condition.title().lowercased(),
            "high \(WeatherFormat.temperature(forecast.high, locale: locale))",
            "low \(WeatherFormat.temperature(forecast.low, locale: locale))",
        ]
        if let chance = forecast.precipitationChance {
            var rain = "\(Self.rounded(Double(chance), to: 10))% chance of rain or snow"
            if let spell = wetSpell(on: forecast) {
                var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                style = style.hour()
                rain += ", most likely from \(spell.start.formatted(style)) to \(spell.end.formatted(style))"
            }
            parts.append(rain)
        }
        if let wind = forecast.windSpeed {
            var line = "wind up to \(WeatherFormat.speed(Double(Self.rounded(wind, to: 5)), locale: locale))"
            if let gusts = forecast.windGusts, gusts >= 40 {
                line += " with gusts of \(WeatherFormat.speed(Double(Self.rounded(gusts, to: 5)), locale: locale))"
            }
            parts.append(line)
        }
        if let uv = forecast.uvIndex {
            parts.append("UV index \(Int(uv.rounded())) (\(WeatherFormat.uvLevel(uv).lowercased()))")
        }
        return "Weather \(day.title.lowercased()): \(parts.joined(separator: "; "))"
    }

    /// Both days' lines: the summary looks ahead to tomorrow as today runs out.
    func promptLines(
        now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
    ) -> [String] {
        SummaryDay.allCases.compactMap {
            promptLine(for: $0, now: now, calendar: calendar, locale: locale)
        }
    }

    private static func rounded(_ value: Double, to step: Double) -> Int {
        Int((value / step).rounded() * step)
    }
}

import Foundation
import Testing
@testable import TODO

/// Reading the forecast, picking a day and its hours out of it, and writing it
/// out for the model.
@MainActor
struct WeatherTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto")!
        return calendar
    }
    private let metric = Locale(identifier: "en_CA")

    /// Midnight in Toronto on 28 December 2026.
    private let midnight = Date(timeIntervalSince1970: 1_798_434_000)
    private func at(_ hour: Double) -> Date { midnight.addingTimeInterval(hour * 3600) }

    /// - Parameter wet: hours from midnight with an 80% chance of rain.
    private func forecast(
        wet: Range<Int> = 0..<0, gusts: Double = 20, current: WeatherForecast.Moment? = nil
    ) -> WeatherForecast {
        WeatherForecast(
            current: current,
            hours: (0..<72).map {
                .init(
                    date: at(Double($0)), temperature: Double($0), condition: .cloudy,
                    isDaylight: true, precipitationChance: wet.contains($0) ? 80 : 5
                )
            },
            days: (0..<3).map {
                .init(
                    date: at(Double($0) * 24), condition: .rain, high: 8.4 + Double($0), low: 2.6,
                    precipitationChance: 78, precipitation: 6.4, uvIndex: 6.2,
                    windSpeed: 18.4, windGusts: gusts, windDirection: 310
                )
            }
        )
    }

    // MARK: Reading the reply

    @Test func readsAReply() throws {
        let json = """
        {
          "current": {"time": 1798479000, "temperature_2m": 4.8, "weather_code": 3, "is_day": 1},
          "hourly": {
            "time": [1798434000, 1798437600, 1798441200],
            "temperature_2m": [1.6, null, 1.5],
            "precipitation_probability": [6, 7, null],
            "weather_code": [3, 3, 61],
            "is_day": [0, 0, 0]
          },
          "daily": {
            "time": [1798434000, 1798520400],
            "weather_code": [71, 0],
            "temperature_2m_max": [5.4, 2.8],
            "temperature_2m_min": [-0.2, -3],
            "precipitation_probability_max": [70, null],
            "precipitation_sum": [4.2, 0],
            "uv_index_max": [1.75],
            "wind_speed_10m_max": [17.3, 22.4],
            "wind_gusts_10m_max": [43.9, 54.7],
            "wind_direction_10m_dominant": [8, 356]
          }
        }
        """
        let forecast = try OpenMeteo.decode(Data(json.utf8))

        #expect(forecast.current?.condition == .cloudy)
        // The hour without a temperature is left out, not shown as zero.
        #expect(forecast.hours.map(\.temperature) == [1.6, 1.5])
        #expect(forecast.hours.last?.precipitationChance == nil)
        #expect(forecast.days.map(\.condition) == [.snow, .clear])
        #expect(forecast.days.first?.uvIndex == 1.75)
        // The list came up a day short.
        #expect(forecast.days.last?.uvIndex == nil)
        #expect(forecast.days.last?.windGusts == 54.7)
    }

    @Test func survivesBeingSaved() throws {
        let original = forecast(wet: 14..<17)
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(WeatherForecast.self, from: data) == original)
    }

    // MARK: Picking a time

    @Test func findsEachDay() {
        let forecast = forecast()
        #expect(forecast.day(startingAt: SummaryDay.today.start(now: at(15), calendar: calendar))?.high == 8.4)
        #expect(forecast.day(startingAt: SummaryDay.tomorrow.start(now: at(15), calendar: calendar))?.high == 9.4)
    }

    @Test func aSavedForecastThatHasRunOutHasNoDay() {
        #expect(forecast().day(startingAt: at(24 * 5)) == nil)
    }

    /// A reading from this morning is not the temperature this evening.
    @Test func anOldReadingGivesWayToTheHour() {
        let forecast = forecast(current: .init(
            date: at(9), temperature: 50, condition: .clear, isDaylight: true
        ))
        #expect(forecast.moment(at: at(9.5))?.temperature == 50)
        #expect(forecast.moment(at: at(18.5))?.temperature == 18)
    }

    @Test func todaysHoursAreStillAheadAndRunPastMidnight() {
        let hours = forecast().outlook(for: .today, now: at(22.5), calendar: calendar)
        #expect(hours.map(\.temperature) == [23, 24, 25, 26, 27, 28])
    }

    @Test func tomorrowsHoursSpanItsDay() {
        let hours = forecast().outlook(for: .tomorrow, now: at(22.5), calendar: calendar)
        #expect(hours.map(\.date) == [31, 34, 37, 40, 43, 46].map { at($0) })
    }

    @Test func findsWhenItIsWet() throws {
        let forecast = forecast(wet: 14..<17)
        let day = try #require(forecast.days.first)
        #expect(forecast.wetSpell(on: day) == DateInterval(start: at(14), end: at(17)))
        #expect(forecast.wetSpell(on: forecast.days[1]) == nil)
    }

    // MARK: Writing it out

    @Test func writesDegreesWithoutAMinusZero() {
        #expect(WeatherFormat.degrees(-0.3, locale: metric) == "0°")
        #expect(WeatherFormat.degrees(-10.2, locale: metric).hasSuffix("10°"))
        #expect(WeatherFormat.degrees(-10.2, locale: metric) != "10°")
    }

    @Test func usesTheRegionsUnits() {
        let american = Locale(identifier: "en_US")
        #expect(WeatherFormat.degrees(20, locale: american) == "68°")
        // Most regions name the scale here unless told not to.
        #expect(WeatherFormat.degrees(20, locale: Locale(identifier: "fr_FR")) == "20°")
        #expect(WeatherFormat.rainfall(0.5, locale: american) == "0.02 in")
        #expect(WeatherFormat.speed(16.09, locale: american) == "10 mph")
        #expect(WeatherFormat.speed(16, locale: metric) == "16 km/h")
    }

    @Test(arguments: [(0.0, "N"), (310, "NW"), (350, "N"), (180, "S"), (360, "N")])
    func namesTheWind(degrees: Double, name: String) {
        #expect(WeatherFormat.compass(degrees) == name)
    }

    @Test(arguments: [(0.0, "Low"), (2.6, "Moderate"), (7, "High"), (8, "Very High"), (11, "Extreme")])
    func namesTheUVLevel(index: Double, name: String) {
        #expect(WeatherFormat.uvLevel(index) == name)
    }

    /// Everything the card shows reaches the model, in the user's units.
    @Test func tellsTheModelEverything() throws {
        let line = try #require(forecast(wet: 14..<17, gusts: 52).promptLine(
            for: .today, now: at(8), calendar: calendar, locale: metric
        ))
        for part in ["Weather today", "rain", "high 8\u{A0}°C", "low 3\u{A0}°C", "80% chance",
                     "wind up to 20 km/h", "gusts of 50 km/h", "UV index 6 (high)"] {
            #expect(line.contains(part), "\(part) is missing from: \(line)")
        }
        #expect(line.contains("most likely from 2"))
    }

    @Test func thePromptCarriesBothDays() {
        let lines = forecast().promptLines(now: at(8), calendar: calendar, locale: metric)
        #expect(lines.count == 2)
        #expect(lines.last?.hasPrefix("Weather tomorrow") == true)
        #expect(lines.last?.contains("high 9\u{A0}°C") == true)
    }

    @Test func theHeadlineIsGivenTheWeather() {
        let prompt = AISummaryService.headlinePrompt(
            name: nil, now: at(8), bullets: ["Two meetings"], weather: "Weather today: snow", words: 8
        )
        #expect(prompt.contains("Weather today: snow."))
    }
}

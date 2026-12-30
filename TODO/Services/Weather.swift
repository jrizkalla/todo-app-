//
//  Weather.swift
//  TODO
//
//  Created by John Rizkalla on 8/8/26.
//

import Combine
import CoreLocation
import MapKit
import OSLog

/// What there is to say about the weather, for the card that shows it.
enum WeatherState: Equatable {
    /// The user has not been asked for their location yet.
    case needsPermission
    /// The user said no, or the device does not allow it.
    case denied
    case loading
    /// No forecast, and none on its way: offline, most likely.
    case unavailable
    case ready(WeatherForecast, place: String?)
}

/// The forecast for where the user is.
///
/// The last one is kept on disk. Opening the app shows it at once, and the
/// summary, which is written from it, is not thrown away at every launch for
/// want of a forecast that is about to arrive.
@MainActor
final class TodoWeatherService: NSObject, ObservableObject {

    static let shared = TodoWeatherService()

    @Published private(set) var forecast: WeatherForecast?
    /// The town the forecast is for.
    @Published private(set) var place: String?
    @Published private var access: Access
    @Published private var isLoading = false

    /// How old a forecast gets before it is worth fetching another.
    static let refreshInterval: TimeInterval = 30 * 60

    private enum Access { case notAsked, allowed, denied }

    private let locationManager = CLLocationManager()
    private var coordinate: Coordinate?
    private var fetchedAt: Date?

    /// The forecast with where and when it is from.
    var located: LocatedForecast? {
        guard access == .allowed, let forecast, let coordinate, let fetchedAt else { return nil }
        return LocatedForecast(forecast: forecast, place: place, coordinate: coordinate, fetchedAt: fetchedAt)
    }

    override init() {
        access = Self.access(for: locationManager.authorizationStatus)
        super.init()
        locationManager.desiredAccuracy = kCLLocationAccuracyKilometer
        if access == .allowed, let saved = SavedForecast.load() {
            forecast = saved.forecast
            place = saved.place
            coordinate = saved.coordinate
            fetchedAt = saved.fetchedAt
        }
        locationManager.delegate = self
    }

    var state: WeatherState {
        switch access {
        case .notAsked: .needsPermission
        case .denied: .denied
        case .allowed:
            if let forecast {
                .ready(forecast, place: place)
            } else {
                isLoading ? .loading : .unavailable
            }
        }
    }

    /// Ask for the location the forecast needs. Only ever from a tap on the
    /// card, so the prompt has its reason next to it.
    func requestAccess() {
        locationManager.requestWhenInUseAuthorization()
    }

    /// Find where the user is and fetch the forecast there, unless the one in
    /// hand is recent and for the same place.
    func refresh() {
        guard access == .allowed, !isLoading else { return }
        isLoading = true
        locationManager.requestLocation()
    }

    private func load(at new: Coordinate?) async {
        defer { isLoading = false }
        guard let new else { return }
        let isSamePlace = new == coordinate
        if isSamePlace, forecast != nil, let fetchedAt,
           Date().timeIntervalSince(fetchedAt) < Self.refreshInterval { return }

        do {
            let fetched = try await OpenMeteo.forecast(at: new)
            // Access can be taken away while the request is out.
            guard access == .allowed else { return }
            if !isSamePlace || place == nil { place = await Self.placeName(at: new) }
            forecast = fetched
            coordinate = new
            fetchedAt = Date()
            SavedForecast(forecast: fetched, place: place, coordinate: new, fetchedAt: Date()).save()
        } catch {
            // What is on screen stays: an hour-old forecast beats none.
            AppLog.location.error("Weather fetch failed: \(error, privacy: .public)")
        }
    }

    static func placeName(at coordinate: Coordinate) async -> String? {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let item = try? await MKReverseGeocodingRequest(location: location)?.mapItems.first
        return item?.addressRepresentations?.cityName
    }

    private static func access(for status: CLAuthorizationStatus) -> Access {
        switch status {
        case .notDetermined: .notAsked
        case .denied, .restricted: .denied
        default: .allowed
        }
    }
}

extension TodoWeatherService: CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let access = Self.access(for: manager.authorizationStatus)
        guard access != self.access else { return }
        self.access = access
        if access == .allowed {
            refresh()
        } else {
            // Where the user was is not ours to keep any more.
            forecast = nil
            place = nil
            coordinate = nil
            fetchedAt = nil
            isLoading = false
            SavedForecast.clear()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let new = locations.last.map(Coordinate.init)
        Task { await load(at: new) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        AppLog.location.error("Location for the weather failed: \(error, privacy: .public)")
        // The forecast for where they last were is most likely still theirs.
        let last = coordinate
        Task { await load(at: last) }
    }
}

/// A forecast, where it is for, and when it was fetched.
struct LocatedForecast: Equatable {
    var forecast: WeatherForecast
    /// The town, when it is known.
    var place: String?
    var coordinate: Coordinate
    var fetchedAt: Date
}

/// A place to within about a kilometre.
///
/// Rounded because that is all a forecast needs, and it is sent to a service
/// that has no business knowing which house the user is in. It also keeps a
/// walk down the street from counting as a new place.
nonisolated struct Coordinate: Codable, Hashable, Sendable {
    let latitude: Double
    let longitude: Double

    init(latitude: Double, longitude: Double) {
        self.latitude = (latitude * 100).rounded() / 100
        self.longitude = (longitude * 100).rounded() / 100
    }

    init(_ location: CLLocation) {
        self.init(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    }

    /// In metres.
    func distance(to other: Coordinate) -> CLLocationDistance {
        CLLocation(latitude: latitude, longitude: longitude)
            .distance(from: CLLocation(latitude: other.latitude, longitude: other.longitude))
    }
}

/// The last forecast, in the caches folder: the system may delete it, and the
/// next refresh brings it back.
private struct SavedForecast: Codable {
    var forecast: WeatherForecast
    var place: String?
    var coordinate: Coordinate
    var fetchedAt: Date

    private static let url = URL.cachesDirectory.appending(path: "Weather.json")

    static func load() -> SavedForecast? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SavedForecast.self, from: data)
    }

    func save() {
        do {
            try JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
        } catch {
            AppLog.location.error("Saving the forecast failed: \(error, privacy: .public)")
        }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: Open-Meteo

/// The forecast service: free for non-commercial use, with no key, and asks to
/// be credited, which Settings does.
enum OpenMeteo {
    static let website = URL(string: "https://open-meteo.com")!

    static func forecast(at coordinate: Coordinate) async throws -> WeatherForecast {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            .init(name: "latitude", value: "\(coordinate.latitude)"),
            .init(name: "longitude", value: "\(coordinate.longitude)"),
            .init(name: "current", value: "temperature_2m,weather_code,is_day"),
            .init(name: "hourly", value: "temperature_2m,precipitation_probability,weather_code,is_day"),
            .init(name: "daily", value: [
                "weather_code", "temperature_2m_max", "temperature_2m_min",
                "precipitation_probability_max", "precipitation_sum", "uv_index_max",
                "wind_speed_10m_max", "wind_gusts_10m_max", "wind_direction_10m_dominant",
            ].joined(separator: ",")),
            .init(name: "timeformat", value: "unixtime"),
            .init(name: "timezone", value: "auto"),
            // Tomorrow's evening, and today's hours running past midnight,
            // whichever side of midnight the device is on.
            .init(name: "forecast_days", value: "3"),
        ]

        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
            throw URLError(.badServerResponse)
        }
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> WeatherForecast {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(Response.self, from: data).forecast
    }

    /// The reply: a list per quantity, matched up by position. Any value can
    /// be missing, and a list can come up short.
    private struct Response: Decodable {
        let timezone: String?
        let current: Current?
        let hourly: Hourly
        let daily: Daily

        struct Current: Decodable {
            let time: Date
            let temperature_2m: Double
            let weather_code: Int
            let is_day: Int
        }

        struct Hourly: Decodable {
            let time: [Date]
            let temperature_2m: [Double?]
            let precipitation_probability: [Int?]?
            let weather_code: [Int?]
            let is_day: [Int?]
        }

        struct Daily: Decodable {
            let time: [Date]
            let weather_code: [Int?]
            let temperature_2m_max: [Double?]
            let temperature_2m_min: [Double?]
            let precipitation_probability_max: [Int?]?
            let precipitation_sum: [Double?]?
            let uv_index_max: [Double?]?
            let wind_speed_10m_max: [Double?]?
            let wind_gusts_10m_max: [Double?]?
            let wind_direction_10m_dominant: [Double?]?
        }

        /// An hour or day missing its temperature or condition is left out;
        /// anything else missing is just not shown.
        var forecast: WeatherForecast {
            WeatherForecast(
                current: current.map {
                    .init(
                        date: $0.time, temperature: $0.temperature_2m,
                        condition: .init(wmoCode: $0.weather_code), isDaylight: $0.is_day != 0
                    )
                },
                hours: hourly.time.enumerated().compactMap { index, time in
                    guard let temperature = hourly.temperature_2m.value(at: index),
                          let code = hourly.weather_code.value(at: index) else { return nil }
                    return .init(
                        date: time,
                        temperature: temperature,
                        condition: .init(wmoCode: code),
                        isDaylight: hourly.is_day.value(at: index) != 0,
                        precipitationChance: hourly.precipitation_probability?.value(at: index)
                    )
                },
                days: daily.time.enumerated().compactMap { index, time in
                    guard let high = daily.temperature_2m_max.value(at: index),
                          let low = daily.temperature_2m_min.value(at: index),
                          let code = daily.weather_code.value(at: index) else { return nil }
                    return .init(
                        date: time,
                        condition: .init(wmoCode: code),
                        high: high,
                        low: low,
                        precipitationChance: daily.precipitation_probability_max?.value(at: index),
                        precipitation: daily.precipitation_sum?.value(at: index),
                        uvIndex: daily.uv_index_max?.value(at: index),
                        windSpeed: daily.wind_speed_10m_max?.value(at: index),
                        windGusts: daily.wind_gusts_10m_max?.value(at: index),
                        windDirection: daily.wind_direction_10m_dominant?.value(at: index)
                    )
                },
                timeZone: timezone.flatMap(TimeZone.init(identifier:))
            )
        }
    }
}

private extension Array {
    /// The value at `index`, or `nil` when it is null or the list is shorter.
    func value<Wrapped>(at index: Int) -> Wrapped? where Element == Wrapped? {
        indices.contains(index) ? self[index] : nil
    }
}

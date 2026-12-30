//
//  PlaceWeather.swift
//  TODO
//

import Combine
import CoreLocation
import MapKit
import OSLog
import SwiftData

/// The weather somewhere the user has plans, for a card of its own.
struct PlaceWeather: Identifiable, Equatable {
    var place: String
    var coordinate: Coordinate
    var forecast: WeatherForecast
    /// The first thing planned there, and how many more there are.
    var item: PlannedItem
    var others = 0

    var id: Coordinate { coordinate }

    /// "Flight to Vancouver, 3 PM and 1 more", for the card.
    var plan: String {
        var plan = (try? AttributedString(markdown: item.title)).map { String($0.characters) } ?? item.title
        if let start = item.start { plan += ", \(start.formatted(date: .omitted, time: .shortened))" }
        if others > 0 { plan += " and \(others) more" }
        return plan
    }
}

/// Finds the places in the day's events and to-dos, and the weather there.
///
/// Starts in the background as the app opens (`preload`), so the cards are
/// there by the time the Today screen is, and again from that screen whenever
/// the plans change. Places looked up and forecasts fetched are kept while the
/// app runs, so only what is new costs anything.
@MainActor
@Observable
final class PlaceWeatherService {
    static let shared = PlaceWeatherService()

    /// What to work from. The screen loads again whenever this changes.
    struct Plans: Equatable {
        var items: [SummaryDay: [PlannedItem]]
        var home: LocatedForecast?
    }

    /// A place the map knows.
    struct Found: Equatable {
        /// `nil` when only the coordinates are known.
        var name: String?
        var city: String?
        var coordinate: Coordinate

        /// Whether one card does for both: next door, or in the same town. A
        /// town's airport can be a long way out, but not as far as the other
        /// Portland.
        func isSamePlace(as other: Found) -> Bool {
            let distance = coordinate.distance(to: other.coordinate)
            if distance <= 10_000 { return true }
            guard let city, let otherCity = other.city, distance <= 60_000 else { return false }
            return PlaceMentions.tokens(city) == PlaceMentions.tokens(otherCity)
        }
    }

    private(set) var places: [SummaryDay: [PlaceWeather]] = [:]

    /// Cards on one day.
    static let maxPlaces = 5
    /// Names looked up in one pass, and at once. The map turns an app away
    /// that asks for more than fifty in a minute.
    static let maxLookups = 36
    static let lookupsAtOnce = 12
    /// How old a forecast gets before it is due again. Under the interval the
    /// user's own goes by, whose arrival is what brings a load here.
    static let maxForecastAge = TodoWeatherService.refreshInterval - 5 * 60

    @ObservationIgnored private var found: [PlaceMention: Found?] = [:]
    @ObservationIgnored private var forecasts: [Coordinate: LocatedForecast] = [:]
    @ObservationIgnored private var names: [Coordinate: String] = [:]
    /// What is being asked for now. The launch and the Today screen load at
    /// about the same time, and share these rather than each asking.
    @ObservationIgnored private var lookups: [PlaceMention: Task<Void, Never>] = [:]
    @ObservationIgnored private var fetches: [Coordinate: Task<Void, Never>] = [:]
    @ObservationIgnored private var naming: [Coordinate: Task<Void, Never>] = [:]
    /// Counts loads, so one that is overtaken does not have the last word.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var preloading: Task<Void, Never>?
    /// Where names were looked up from: nearby results come first.
    @ObservationIgnored private var searchCentre: Coordinate?

    private let search: (PlaceMention, Coordinate) async throws -> Found?
    private let fetch: (Coordinate) async throws -> WeatherForecast
    private let nameOf: (Coordinate) async -> String?

    init(
        search: @escaping (PlaceMention, Coordinate) async throws -> Found? = PlaceSearch.find,
        fetch: @escaping (Coordinate) async throws -> WeatherForecast = OpenMeteo.forecast,
        nameOf: @escaping (Coordinate) async -> String? = TodoWeatherService.placeName
    ) {
        self.search = search
        self.fetch = fetch
        self.nameOf = nameOf
    }

    /// Load in the background, for the app being opened.
    ///
    /// Reads the plans itself, since the Today screen may not be the one on
    /// show. Never asks for a permission: without the calendar it goes by the
    /// to-dos, and without the location there is nothing to do.
    func preload(context: ModelContext, settings: AppSettings) {
        preloading?.cancel()
        preloading = Task(priority: .utility) {
            let weather = TodoWeatherService.shared
            weather.refresh()
            // At once from the last forecast, or when the first one arrives.
            if weather.located == nil {
                for await _ in weather.$forecast.values where weather.located != nil { break }
            }
            guard !Task.isCancelled else { return }

            let events = await CalendarEventStore.shared.fetchSummaryEvents(settings: settings)
            guard !Task.isCancelled,
                  let todos = try? context.fetch(TodoQueries.datedUnresolvedDescriptor())
            else { return }
            let calendar = settings.calendar
            await load(
                Plans(todos: todos, events: events, home: weather.located, calendar: calendar),
                calendar: calendar
            )
        }
    }

    func load(_ plans: Plans, now: Date = Date(), calendar: Calendar = .current) async {
        generation += 1
        let generation = generation
        guard let home = plans.home else {
            // Names are looked up around where the user is.
            places = [:]
            return
        }
        let clock = ContinuousClock()
        let start = clock.now

        // Off the main actor: a long backlog is a lot of titles.
        let items = plans.items
        let mentions = await Task.detached(priority: .userInitiated) {
            items.mapValues { $0.map { ($0, $0.mentions) } }
        }.value
        let read = clock.now

        if let searchCentre, searchCentre.distance(to: home.coordinate) > 50_000 {
            found = [:]
            lookups = [:]
        }
        searchCentre = home.coordinate
        // Today's first, so that a long tomorrow does not use up the lookups.
        let planned = SummaryDay.allCases.flatMap { mentions[$0] ?? [] }
        await lookUp(planned.flatMap(\.1), near: home.coordinate)
        await findNames(of: planned.compactMap(\.0.coordinate))
        guard !Task.isCancelled else { return }
        let looked = clock.now

        let here = Found(name: home.place, city: home.place, coordinate: home.coordinate)
        let stops = mentions.mapValues { stops(for: $0, home: here).prefix(Self.maxPlaces) }
        await fetchForecasts(at: stops.values.flatMap { $0 }.map(\.found.coordinate))
        guard !Task.isCancelled, generation == self.generation else { return }

        var places: [SummaryDay: [PlaceWeather]] = [:]
        for (day, stops) in stops {
            let dayStart = day.start(now: now, calendar: calendar)
            places[day] = stops.compactMap { stop in
                let coordinate = stop.found.coordinate
                guard let forecast = forecasts[coordinate]?.forecast, forecast.day(startingAt: dayStart) != nil
                else { return nil }
                return PlaceWeather(
                    place: stop.found.name ?? "Weather",
                    coordinate: coordinate, forecast: forecast,
                    item: stop.item, others: stop.others
                )
            }
        }
        if places != self.places { self.places = places }

        let count = items.values.map(\.count).reduce(0, +)
        AppLog.location.info("""
            Weather for \(count) planned items took \(clock.now - start, privacy: .public): \
            reading \(read - start, privacy: .public), \
            places \(looked - read, privacy: .public), \
            forecasts \(clock.now - looked, privacy: .public)
            """)
    }

    // MARK: Places

    private func lookUp(_ mentions: [PlaceMention], near home: Coordinate) async {
        var new: [PlaceMention] = []
        for mention in mentions where found[mention] == nil && !new.contains(mention) { new.append(mention) }
        new = Array(new.prefix(Self.maxLookups))

        while !new.isEmpty, !Task.isCancelled {
            let tasks = new.prefix(Self.lookupsAtOnce).map { mention in
                lookups[mention] ?? startLookup(of: mention, near: home)
            }
            new.removeFirst(tasks.count)
            for task in tasks { await task.value }
        }
    }

    private func startLookup(of mention: PlaceMention, near home: Coordinate) -> Task<Void, Never> {
        let task = Task {
            let result: Result<Found?, any Error>
            do { result = .success(try await search(mention, home)) } catch { result = .failure(error) }
            // The user has gone far away since: this is the wrong place now.
            if let searchCentre, searchCentre.distance(to: home) > 50_000 { return }
            lookups[mention] = nil
            switch result {
            // No such place is an answer too, and not one to ask for again.
            case .success(let place): found.updateValue(place, forKey: mention)
            case .failure(let error):
                AppLog.location.error("Looking up a place failed: \(error, privacy: .public)")
            }
        }
        lookups[mention] = task
        return task
    }

    private struct Stop {
        var found: Found
        var item: PlannedItem
        var others = 0
    }

    /// The day's places, each once, in the order of the plans. Not the one the
    /// user is in: the main card has that.
    private func stops(for planned: [(PlannedItem, [PlaceMention])], home: Found) -> [Stop] {
        var stops: [Stop] = []
        for (item, mentions) in planned {
            let known = item.coordinate.map { Found(name: names[$0], city: names[$0], coordinate: $0) }
            let places = [known].compactMap(\.self) + mentions.compactMap { found[$0] ?? nil }
            var counted = Set<Int>()
            for place in places where !place.isSamePlace(as: home) {
                if let index = stops.firstIndex(where: { $0.found.isSamePlace(as: place) }) {
                    // Named twice in one item, title and location, is once.
                    if stops[index].item != item, counted.insert(index).inserted { stops[index].others += 1 }
                    if stops[index].found.name == nil { stops[index].found.name = place.name }
                } else {
                    counted.insert(stops.count)
                    stops.append(Stop(found: place, item: item))
                }
            }
        }
        return stops
    }

    /// The towns of places known only by their coordinates.
    private func findNames(of coordinates: [Coordinate]) async {
        let new = Set(coordinates).filter { names[$0] == nil }.prefix(Self.lookupsAtOnce)
        let tasks = new.map { coordinate in
            if let task = naming[coordinate] { return task }
            let task = Task {
                names[coordinate] = await nameOf(coordinate)
                naming[coordinate] = nil
            }
            naming[coordinate] = task
            return task
        }
        for task in tasks { await task.value }
    }

    // MARK: Forecasts

    private func fetchForecasts(at coordinates: [Coordinate]) async {
        let due = Set(coordinates).filter { coordinate in
            forecasts[coordinate].map { Date().timeIntervalSince($0.fetchedAt) > Self.maxForecastAge } ?? true
        }
        let tasks = due.map { coordinate in
            if let task = fetches[coordinate] { return task }
            let task = Task {
                do {
                    forecasts[coordinate] = LocatedForecast(
                        forecast: try await fetch(coordinate), coordinate: coordinate, fetchedAt: Date()
                    )
                } catch {
                    AppLog.location.error("Weather fetch for a place failed: \(error, privacy: .public)")
                }
                fetches[coordinate] = nil
            }
            fetches[coordinate] = task
            return task
        }
        for task in tasks { await task.value }
    }
}

extension PlaceWeatherService.Plans {
    init(todos: [Todo], events: [CalendarEvent], home: LocatedForecast?, calendar: Calendar) {
        self.init(
            items: Dictionary(uniqueKeysWithValues: SummaryDay.allCases.map {
                ($0, PlannedItem.items(on: $0, todos: todos, events: events, calendar: calendar))
            }),
            home: home
        )
    }
}

// MARK: The map

/// Looks a mention up in Apple's maps.
enum PlaceSearch {
    /// Nearby results come first, which is what makes junk harmless: "Room 4B"
    /// finds a bar round the corner, where the weather is the same.
    static func find(_ mention: PlaceMention, near home: Coordinate) async throws -> PlaceWeatherService.Found? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = mention.text
        request.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: home.latitude, longitude: home.longitude),
            latitudinalMeters: 100_000, longitudinalMeters: 100_000
        )
        request.resultTypes = [.address, .pointOfInterest, .physicalFeature]

        let item: MKMapItem
        do {
            guard let first = try await MKLocalSearch(request: request).start().mapItems.first else { return nil }
            item = first
        } catch let error as MKError where error.code == .placemarkNotFound {
            return nil
        }

        let address = item.addressRepresentations
        let city = address?.cityName.flatMap { $0.isEmpty ? nil : $0 }
        // A whole country has no weather.
        guard item.name != address?.regionName,
              PlaceMentions.matches(
                  mention, name: item.name, city: city,
                  isAirport: item.pointOfInterestCategory == .airport
              )
        else { return nil }

        // A title's own word for it, but the town for an address.
        let isWhole = PlaceMentions.tokens(item.name ?? "") == PlaceMentions.tokens(mention.text)
        let name = mention.kind != .address || isWhole ? item.name : city ?? item.name
        return .init(name: name, city: city, coordinate: Coordinate(item.location))
    }
}

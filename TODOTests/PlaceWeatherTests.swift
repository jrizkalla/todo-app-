import Foundation
import Testing
@testable import TODO

/// Reading places out of titles and location fields.
struct PlaceMentionTests {
    private func names(_ title: String) -> [String] { PlaceMentions.inTitle(title).map(\.text) }

    @Test(arguments: [
        ("Flight to Vancouver", "Vancouver"),
        ("Dinner in Montreal with Sam", "Montreal"),
        ("Conference in San Francisco", "San Francisco"),
        ("Book hotel in New York City", "New York City"),
        ("Pack for London", "London"),
        ("Drive to Lake Tahoe", "Lake Tahoe"),
        ("Visit grandma in Santa Fe, NM", "Santa Fe, NM"),
        ("Fly home from Miami", "Miami"),
        ("Hike in Yosemite National Park", "Yosemite National Park"),
        ("Trip to banff", "banff"),
        ("weekend in lake placid with sam", "lake placid"),
        ("Dinner in NYC", "New York City"),
        ("Visit Chicago", "Chicago"),
        ("Paris trip", "Paris"),
        ("Boston offsite", "Boston"),
        ("Dinner In Montreal", "Montreal"),
        ("Holiday in Rio de Janeiro with Ana", "Rio de Janeiro"),
        ("Train from Québec", "Québec"),
        ("Reunion in St. John's", "St. John's"),
        ("**Flight** to Vancouver", "Vancouver"),
    ])
    func findsThePlace(title: String, place: String) {
        #expect(names(title) == [place])
    }

    @Test(arguments: [
        "Call mom", "Water the plants", "Review `parseDate()` pull request", "Email Charlotte",
        "Meet Austin for coffee", "Lunch with Paris", "Call Jordan about the lease",
        "Pick up Georgia from school", "Order china plates", "Buy turkey for Christmas",
        "Columbus Day", "Standup", "Untitled", "Finish the budget report", "Drive to work",
        "Move the API to AWS", "Dinner at Charlotte's", "Reply to Charlotte", "Taxes in April",
        "Family trip", "Export PDF to CSV", "",
    ])
    func leavesOtherTitlesAlone(title: String) {
        #expect(names(title).isEmpty)
    }

    @Test func readsAirportCodes() {
        #expect(PlaceMentions.inTitle("AC123 YYZ-YVR") == [
            .init(text: "YYZ", kind: .airport), .init(text: "YVR", kind: .airport),
        ])
        #expect(PlaceMentions.inTitle("Flight to YVR") == [.init(text: "YVR", kind: .airport)])
        #expect(PlaceMentions.inTitle("Fly YYZ → YVR").map(\.text) == ["YYZ", "YVR"])
        // Not about a journey.
        #expect(PlaceMentions.inTitle("Upload to CMS").isEmpty)
    }

    @Test func aLocationFieldIsReadUnlessItIsACall() {
        #expect(PlaceMentions.address("Blue Bottle\n66 Mint St\nSan Francisco")?.text
            == "Blue Bottle, 66 Mint St, San Francisco")
        for call in ["https://us02web.zoom.us/j/123", "Zoom", "Microsoft Teams Meeting", "Phone", "+1 555 0100", " "] {
            #expect(PlaceMentions.address(call) == nil, "\(call)")
        }
    }

    @Test func onlyWhatWasWrittenCounts() {
        func matches(_ text: String, _ kind: PlaceMention.Kind = .name, name: String, city: String? = nil) -> Bool {
            PlaceMentions.matches(.init(text: text, kind: kind), name: name, city: city, isAirport: false)
        }
        #expect(matches("Montreal", name: "Montréal"))
        #expect(matches("New York City", name: "New York"))
        #expect(matches("Pearson Airport", name: "Toronto Pearson International Airport"))
        #expect(matches("66 Mint St, San Francisco, CA", .address, name: "Blue Bottle", city: "San Francisco"))
        #expect(!matches("Building 5, 3rd floor", .address, name: "Burok 1", city: "Calamba City"))
        #expect(!matches("banff", name: "Calgary", city: "Calgary"))
        #expect(!matches("YVR", .airport, name: "YVR Restaurant"))
    }
}

/// Which places get a card, with the map and the forecasts made up.
@MainActor
struct PlaceWeatherTests {
    private let home = Coordinate(latitude: 43.65, longitude: -79.38)
    private let vancouver = Coordinate(latitude: 49.28, longitude: -123.12)
    private let miami = Coordinate(latitude: 25.76, longitude: -80.19)
    private let airport = Coordinate(latitude: 43.68, longitude: -79.63)
    private let hamilton = Coordinate(latitude: 43.26, longitude: -79.87)
    private let calendar = Calendar.current
    private let now = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!

    private func forecast(high: Double) -> WeatherForecast {
        let start = calendar.startOfDay(for: now)
        return WeatherForecast(current: nil, hours: [], days: (0..<3).map {
            .init(date: calendar.date(byAdding: .day, value: $0, to: start)!, condition: .cloudy, high: high, low: high - 5)
        })
    }

    private final class Calls { var searches: [String] = [], fetches = 0, names = 0 }

    private func service(_ calls: Calls = Calls()) -> PlaceWeatherService {
        PlaceWeatherService(
            search: { [vancouver, miami, hamilton, airport] mention, _ in
                calls.searches.append(mention.text)
                return switch mention.text {
                case "Vancouver": .init(name: "Vancouver", coordinate: vancouver)
                case "Miami": .init(name: "Miami", coordinate: miami)
                case "Hamilton": .init(name: "Hamilton", coordinate: hamilton)
                case "Pearson": .init(name: "Pearson Airport", city: "Toronto", coordinate: airport)
                default: nil
                }
            },
            fetch: { [vancouver, miami, forecast] coordinate in
                calls.fetches += 1
                return forecast(coordinate == vancouver ? 9 : coordinate == miami ? 27 : 2)
            },
            nameOf: { _ in
                calls.names += 1
                return "Somewhere"
            }
        )
    }

    private func plans(_ today: [PlannedItem], tomorrow: [PlannedItem] = [], fetchedAt: Date = .distantPast)
        -> PlaceWeatherService.Plans {
        .init(
            items: [.today: today, .tomorrow: tomorrow],
            home: .init(forecast: forecast(high: 1), place: "Toronto", coordinate: home, fetchedAt: fetchedAt)
        )
    }

    @Test func everyPlaceGetsACardOnItsDay() async {
        let service = service()
        // Hamilton's is much like home's, and gets one all the same.
        await service.load(plans(
            [.init(title: "Flight to Vancouver"), .init(title: "Dinner in Hamilton")],
            tomorrow: [.init(title: "Dinner in Miami")]
        ), now: now)
        #expect(service.places[.today]?.map(\.place) == ["Vancouver", "Hamilton"])
        #expect(service.places[.tomorrow]?.map(\.place) == ["Miami"])
    }

    @Test func onePlaceIsOneCard() async {
        let service = service()
        let flight = PlannedItem(title: "Flight to Vancouver", location: "Vancouver")
        await service.load(plans([flight, .init(title: "Dinner in Vancouver")]), now: now)
        let places = service.places[.today] ?? []
        #expect(places.map(\.item) == [flight])
        #expect(places.first?.others == 1)
        #expect(places.first?.plan == "Flight to Vancouver and 1 more")
    }

    @Test func aKnownCoordinateNeedsNoLookup() async {
        let calls = Calls()
        let service = service(calls)
        await service.load(plans([.init(title: "Lunch", location: "Joe's", coordinate: miami)]), now: now)
        #expect(calls.searches.isEmpty)
        #expect(service.places[.today]?.map(\.place) == ["Somewhere"])
    }

    @Test func nothingIsAskedForTwice() async {
        let calls = Calls()
        let service = service(calls)
        let items = [PlannedItem(title: "Flight to Vancouver"), .init(title: "Dinner in Atlantis")]
        await service.load(plans(items), now: now)
        await service.load(plans(items), now: now)
        #expect(calls.searches.sorted() == ["Atlantis", "Vancouver"])
        #expect(calls.fetches == 1)

        // Home's forecast arriving is no reason to fetch a new one again.
        await service.load(plans(items, fetchedAt: .distantFuture), now: now)
        #expect(calls.searches.count == 2)
        #expect(calls.fetches == 1)
    }

    @Test func withoutTheUsersOwnForecastThereAreNoCards() async {
        let service = service()
        let items: [SummaryDay: [PlannedItem]] = [.today: [.init(title: "Flight to Vancouver")]]
        await service.load(plans(items[.today]!), now: now)
        #expect(service.places[.today]?.count == 1)
        await service.load(.init(items: items, home: nil), now: now)
        #expect(service.places.isEmpty)
    }

    /// The launch and the Today screen both load, moments apart.
    @Test func loadsAtTheSameTimeShareTheirRequests() async {
        let calls = Calls()
        let service = service(calls)
        let plans = plans([.init(title: "Flight to Vancouver"), .init(title: "Lunch", coordinate: miami)])
        async let first: Void = service.load(plans, now: now)
        async let second: Void = service.load(plans, now: now)
        _ = await (first, second)
        #expect(calls.searches == ["Vancouver"])
        #expect(calls.fetches == 2)
        #expect(calls.names == 1)
        #expect(service.places[.today]?.map(\.place) == ["Vancouver", "Somewhere"])
    }

    @Test func whereTheUserIsGetsNoSecondCard() async {
        let service = service()
        // Downtown and the airport, which is out of town but still its own.
        let nearby = Coordinate(latitude: home.latitude + 0.03, longitude: home.longitude)
        await service.load(plans([
            .init(title: "Dentist", coordinate: nearby), .init(title: "Flight to Pearson"),
        ]), now: now)
        #expect(service.places[.today] == [])
    }

    @Test func townsOfOneNameAreToldApart() {
        typealias Found = PlaceWeatherService.Found
        let oregon = Found(city: "Portland", coordinate: .init(latitude: 45.52, longitude: -122.68))
        let maine = Found(city: "Portland", coordinate: .init(latitude: 43.66, longitude: -70.26))
        #expect(!oregon.isSamePlace(as: maine))
    }

    @Test func overEventsAreLeftOutAndTimesComeFirst() {
        func event(_ title: String, _ from: Double, _ to: Double, allDay: Bool = false) -> CalendarEvent {
            CalendarEvent(
                id: title, title: title, start: now.addingTimeInterval(from * 3600),
                end: now.addingTimeInterval(to * 3600), isAllDay: allDay,
                calendarTitle: "Home", colorHex: "#000000", location: nil
            )
        }
        let items = PlannedItem.items(on: .today, todos: [], events: [
            event("Trip", -9, 15, allDay: true), event("Late", 5, 6), event("Over", -2, -1), event("Soon", 1, 2),
        ], now: now)
        #expect(items.map(\.title) == ["Soon", "Late", "Trip"])
    }

    /// Tomorrow's hours start at seven where the weather is.
    @Test func hoursGoByTheClocksThere() throws {
        var toronto = Calendar(identifier: .gregorian)
        toronto.timeZone = try #require(TimeZone(identifier: "America/Toronto"))
        let zone = try #require(TimeZone(identifier: "America/Vancouver"))
        var there = toronto
        there.timeZone = zone
        let start = there.startOfDay(for: now)
        let forecast = WeatherForecast(
            current: nil,
            hours: (0..<72).map {
                .init(date: start.addingTimeInterval(Double($0) * 3600), temperature: 5, condition: .rain, isDaylight: true)
            },
            days: (0..<3).map {
                .init(date: start.addingTimeInterval(Double($0) * 86400), condition: .rain, high: 8, low: 3)
            },
            timeZone: zone
        )
        let hours = forecast.outlook(for: .tomorrow, now: start.addingTimeInterval(9 * 3600), calendar: toronto)
        #expect(hours.map { there.component(.hour, from: $0.date) } == [7, 10, 13, 16, 19, 22])
        #expect(hours.first.map { there.dateComponents([.day], from: start, to: $0.date).day } == 1)
    }
}

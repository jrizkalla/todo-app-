//
//  PlaceMentions.swift
//  TODO
//

import Foundation

/// A place written down somewhere, before it has been looked up.
nonisolated struct PlaceMention: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        /// An event's location field: an address, a venue, or whatever else
        /// people put there.
        case address
        /// A name picked out of a title.
        case name
        /// An airport's three-letter code.
        case airport
    }

    var text: String
    var kind: Kind
}

/// An event or a to-do, as far as finding out where it is goes.
nonisolated struct PlannedItem: Hashable, Sendable {
    var title: String
    /// `nil` for one with no time of day.
    var start: Date?
    /// An event's location field.
    var location: String?
    /// Where it is, when that is already known: a place picked from the map in
    /// Calendar, or a to-do's location reminder.
    var coordinate: Coordinate?

    /// The places it names, besides `coordinate`.
    ///
    /// The title is read even when there is a location. A flight's is the
    /// airport it leaves from.
    var mentions: [PlaceMention] {
        var mentions = PlaceMentions.inTitle(title)
        if coordinate == nil, let address = location.flatMap(PlaceMentions.address) {
            mentions.insert(address, at: 0)
        }
        return mentions
    }
}

extension PlannedItem {
    /// What is planned on `day`: events not over yet and open to-dos, those
    /// with a time first and in order.
    @MainActor
    static func items(
        on day: SummaryDay, todos: [Todo], events: [CalendarEvent],
        now: Date = Date(), calendar: Calendar = .current
    ) -> [PlannedItem] {
        let dayStart = day.start(now: now, calendar: calendar)
        let events = day.events(in: events, now: now, calendar: calendar)
            .filter { $0.isAllDay || $0.end > now }
            .map {
                PlannedItem(
                    title: $0.title, start: $0.isAllDay ? nil : $0.start,
                    location: $0.location, coordinate: $0.coordinate
                )
            }

        let due = switch day {
        case .today: TodoQueries.today(todos, calendar: calendar, now: now)
        case .tomorrow: TodoQueries.tomorrow(todos, calendar: calendar, now: now)
        }
        let items = events + due.map { todo in
            let start = todo.assignedHasTime ? todo.assignedDate : todo.dueHasTime ? todo.dueDate : nil
            let place = todo.reminderList.first { $0.kind == .location && $0.hasCoordinates }
            return PlannedItem(
                title: todo.title,
                // One carried over has a time, but not today.
                start: start.flatMap { $0 >= dayStart ? $0 : nil },
                coordinate: place.flatMap { place in
                    guard let latitude = place.latitude, let longitude = place.longitude else { return nil }
                    return Coordinate(latitude: latitude, longitude: longitude)
                }
            )
        }
        return items.filter { $0.start != nil }.sorted { $0.start! < $1.start! }
            + items.filter { $0.start == nil }
    }
}

/// Finds the places in titles and location fields.
///
/// A guess, on purpose a careful one for titles: whatever comes out is looked
/// up on the map, and a wrong guess is a card about a city the user has nothing
/// to do with.
nonisolated enum PlaceMentions {

    // MARK: Location fields

    /// The location field as something to look up, or `nil` when it is a link
    /// or a call rather than somewhere to be.
    static func address(_ location: String) -> PlaceMention? {
        let text = location
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        guard text.contains(where: \.isLetter) else { return nil }

        let lower = text.lowercased()
        let calls = ["://", "www.", "zoom", "microsoft teams", "google meet", "webex", "facetime", "skype"]
        let notPlaces: Set = ["online", "virtual", "remote", "phone", "phone call", "call", "tbd", "tba", "home", "office"]
        guard !calls.contains(where: lower.contains), !notPlaces.contains(lower) else { return nil }
        return PlaceMention(text: text, kind: .address)
    }

    // MARK: Titles

    /// The places a title names, in order.
    ///
    /// Goes by the words around a name and its capitals. Not by `NLTagger`,
    /// which in text this short calls Vancouver a company and San Francisco a
    /// person, and finds no names at all where its model is missing.
    static func inTitle(_ title: String) -> [PlaceMention] {
        let text = (try? AttributedString(markdown: title)).map { String($0.characters) } ?? title
        let words = tokens(text)
        let isTravel = !travelWords.isDisjoint(with: words)
        let isFlight = !flightWords.isDisjoint(with: words) || text.contains(flightNumber)

        var found = isFlight ? airports(in: text) : []
        for (short, name) in abbreviations where text.contains(short) {
            found.append(.init(text: name, kind: .name))
        }
        found += names(in: text, isTravel: isTravel).map { .init(text: $0, kind: .name) }
        // Quick notes do without capitals.
        if found.isEmpty, isTravel, let name = uncapitalizedName(in: text) {
            found.append(.init(text: name, kind: .name))
        }

        var seen = Set<PlaceMention>()
        return found.filter { seen.insert($0).inserted }
    }

    /// Words that make "to" and "from" about going somewhere, which they
    /// mostly are not: "Reply to Charlotte".
    private static let travelWords: Set = [
        "trip", "flight", "flights", "fly", "flying", "drive", "driving", "train", "bus", "ferry", "travel",
        "traveling", "travelling", "weekend", "vacation", "holiday", "hotel", "airbnb", "pack", "visit",
        "visiting", "conference", "offsite", "retreat", "tour", "ski", "skiing", "hike", "hiking", "camping",
        "leave", "arrive", "land", "airport", "move", "moving", "go", "going", "head", "heading", "return",
    ]

    /// Without one of these, or a flight's number, three capitals are not an
    /// airport: "Move the API to AWS".
    private static let flightWords: Set = [
        "flight", "flights", "fly", "flying", "airport", "land", "landing", "arrive", "layover",
    ]
    private static var flightNumber: Regex<Substring> { /\b[A-Z][A-Z0-9]\s?\d{2,4}\b/ }

    private static var abbreviations: [(Regex<Substring>, String)] {
        [(/\bNYC\b/, "New York City"), (/\bLA\b/, "Los Angeles"), (/\bSF\b/, "San Francisco")]
    }

    /// The codes in "YYZ-YVR", or the one in "Flight to YVR".
    private static func airports(in text: String) -> [PlaceMention] {
        if let pair = text.firstMatch(of: /\b([A-Z]{3})\s*(?:-|–|—|→|>|\/|to)\s*([A-Z]{3})\b/) {
            return [pair.1, pair.2].map { .init(text: String($0), kind: .airport) }
        }
        guard let code = text.firstMatch(of: /\b(?:to|from|at|in)\s+([A-Z]{3})\b/)?.1, code != "NYC"
        else { return [] }
        return [.init(text: String(code), kind: .airport)]
    }

    /// One or more capitalized words, with the small ones inside a name
    /// ("Rio de Janeiro") and a state after it: "Portland, ME" is not the
    /// other Portland.
    private static var name: Regex<Substring> {
        /\p{Lu}[\p{L}.'’-]*(?:\s+(?:(?:de|del|of|la|the)\s+){0,2}\p{Lu}[\p{L}.'’-]*)*(?:,\s*[A-Z]{2}\b)?/
    }

    private static func names(in text: String, isTravel: Bool) -> [String] {
        text.matches(of: name).compactMap { match in
            var before = tokens(String(text[..<match.range.lowerBound])).last
            let after = tokens(String(text[match.range.upperBound...])).first

            // A title in capitals throughout, or "Visit Chicago", matches from
            // before the small word. The name is what follows it.
            var words = match.output.split(whereSeparator: \.isWhitespace).map(String.init)
            if let index = words.dropLast().lastIndex(where: { introductions.contains($0.lowercased()) }) {
                before = words[index].lowercased()
                words.removeSubrange(...index)
            }

            let isPlace = switch before {
            case "in", "near", "at", "visit", "visiting": true
            case "to", "from", "for": isTravel
            // "Paris trip".
            default: after.map(tripWords.contains) ?? false
            }
            let name = words.joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " .-'’"))
            return isPlace && isName(name) ? name : nil
        }
    }

    /// Words a place comes after.
    private static let introductions: Set = ["in", "near", "at", "visit", "visiting", "to", "from", "for"]
    /// Words a place comes straight before.
    private static let tripWords: Set = ["trip", "flight", "weekend", "vacation", "conference", "offsite", "retreat", "hotel"]

    /// Whether a capitalized word could be a place at all.
    private static func isName(_ name: String) -> Bool {
        // Initials are a company or a project far more often.
        guard name.contains(where: \.isLowercase) else { return false }
        // "Dinner at Charlotte's" is at a person's. St. John's is a city.
        let isPossessive = name.hasSuffix("'s") || name.hasSuffix("’s")
        if isPossessive, !name.contains(" ") { return false }
        return !notPlaces.contains(tokens(name).first ?? "")
    }

    /// Capitalized for other reasons, and found after "in", "at" or "to", or
    /// before "trip".
    private static let notPlaces: Set = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
        "november", "december", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "spring", "summer", "fall", "autumn", "winter", "christmas", "easter", "thanksgiving", "noon",
        "midnight", "progress", "english", "french", "spanish", "work", "home", "school", "office", "family",
        "business", "ski", "road", "long", "day", "field", "book", "plan", "pack", "team", "company",
    ]

    /// "banff", from "trip to banff with sam": the words after "to" or "in",
    /// up to the next small word.
    private static func uncapitalizedName(in text: String) -> String? {
        let ends: Set = [
            "with", "for", "on", "at", "from", "and", "by", "in", "to", "the", "a", "an", "my", "our", "his",
            "her", "their", "this", "next", "today", "tomorrow", "tonight", "before", "after",
        ]
        // As written: a capital here is one `names` has turned down.
        let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard let start = words.firstIndex(where: { ["to", "in"].contains($0.lowercased()) }) else { return nil }
        let name = words[(start + 1)...].prefix { word in
            !ends.contains(word) && word.allSatisfy { $0.isLetter && !$0.isUppercase }
        }
        guard (1...3).contains(name.count), !notPlaces.contains(name[name.startIndex]) else { return nil }
        return name.joined(separator: " ")
    }

    // MARK: Checking what the map found

    /// Whether a result is what was written, rather than the closest thing the
    /// map could think of.
    ///
    /// Either has every word of the other, "New York" for "New York City" or
    /// the airport's full name for "Pearson Airport", or the address has the
    /// result's city in it.
    static func matches(_ mention: PlaceMention, name: String?, city: String?, isAirport: Bool) -> Bool {
        if mention.kind == .airport { return isAirport }
        let written = Set(tokens(mention.text))
        let name = Set(tokens(name ?? "")), city = Set(tokens(city ?? ""))
        guard !written.isEmpty else { return false }
        if !name.isEmpty, name.isSubset(of: written) || written.isSubset(of: name) { return true }
        return mention.kind == .address && !city.isEmpty && city.isSubset(of: written)
    }

    /// The words, without case or accents.
    static func tokens(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }
}

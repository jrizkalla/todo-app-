import Foundation

// MARK: - What the model proposed

/// One to-do as the language model read it out of the brain dump, before any of
/// it is checked against the calendar or the user's lists.
///
/// Plain strings for the dates and the list on purpose. The on-device model
/// is good at noticing that "by Friday" is a deadline and poor at working out
/// which date Friday is, so it copies the phrase and `BrainDumpResolver` does the
/// arithmetic with the same parser the title chips use. Kept free of
/// `FoundationModels` so the resolving and staging can be tested on their own.
struct BrainDumpProposal: Equatable, Sendable {
    var title: String
    /// The model's copy of everything said about this to-do, corrections
    /// included. What its other fields are checked against: a list or a date
    /// that appears nowhere in it was made up, not heard.
    var said: String?
    var when: String?
    var deadline: String?
    var list: String?
    var notes: String?
    var minutes: Int?
    var remindAt: String?
    var repeats: Repeat?

    struct Repeat: Equatable, Sendable {
        var frequency: RecurrenceFrequency
        var interval: Int = 1
        /// `Calendar` weekday numbers, 1 = Sunday.
        var weekdays: Set<Int> = []
    }

    init(
        title: String,
        said: String? = nil,
        when: String? = nil,
        deadline: String? = nil,
        list: String? = nil,
        notes: String? = nil,
        minutes: Int? = nil,
        remindAt: String? = nil,
        repeats: Repeat? = nil
    ) {
        self.title = title
        self.said = said
        self.when = when
        self.deadline = deadline
        self.list = list
        self.notes = notes
        self.minutes = minutes
        self.remindAt = remindAt
        self.repeats = repeats
    }
}

// MARK: - What the overlay shows

/// A to-do waiting in the Brain Dump overlay for the user to confirm.
///
/// Fully resolved — real dates, a real project — so what the row shows is
/// exactly what confirming will create.
struct StagedTodo: Identifiable, Equatable {
    enum Schedule: Equatable {
        /// Not planned: the Inbox, unless it has a home.
        case none
        case day(Date, hasTime: Bool)
        case week(WeekSchedule)
        /// "Someday": planned for no particular time, but no longer unsorted.
        case anytime
    }

    struct Moment: Equatable {
        var date: Date
        var hasTime: Bool
    }

    enum Home: Equatable {
        case project(UUID, name: String)
        case space(UUID, name: String)

        var name: String {
            switch self {
            case .project(_, let name), .space(_, let name): name
            }
        }
    }

    let id: UUID
    var title: String
    var notes: String = ""
    var schedule: Schedule = .none
    var deadline: Moment?
    var home: Home?
    var duration: TimeInterval?
    var alert: Date?
    var recurrence: RecurrenceRule?
    /// Still being written by the model: its title may yet grow.
    var isDraft = false
}

// MARK: - Resolving

/// Turns what the model proposed into something the store can hold: phrases
/// into dates, a list name into one of the user's projects or spaces.
struct BrainDumpResolver {
    struct Container: Equatable {
        let id: UUID
        let name: String
    }

    var projects: [Container] = []
    var spaces: [Container] = []
    var now: Date = Date()
    var calendar: Calendar = .current
    /// The brain dump the proposals were read from, for the words leading up to
    /// each to-do.
    var transcript = ""
    /// Where a to-do goes when it names no list or date of its own.
    var placement: Placement?

    /// The list Brain Dump was opened over, as a home and a schedule — what
    /// `TodoStore.createTodo(in:)` gives a new to-do there.
    struct Placement: Equatable {
        var home: StagedTodo.Home?
        var schedule: StagedTodo.Schedule = .none

        /// `nil` for a list that places nothing: the Inbox, the Logbook,
        /// Recently Added, and a project or space that is gone.
        init?(
            _ destination: ListDestination,
            calendar: Calendar,
            now: Date = Date(),
            projectName: (UUID) -> String?,
            spaceName: (UUID) -> String?
        ) {
            let today = calendar.startOfDay(for: now)
            switch destination {
            case .project(let id):
                guard let name = projectName(id) else { return nil }
                home = .project(id, name: name)
            case .space(let id):
                guard let name = spaceName(id) else { return nil }
                home = .space(id, name: name)
            case .today:
                schedule = .day(today, hasTime: false)
            case .tomorrow:
                schedule = .day(calendar.date(byAdding: .day, value: 1, to: today) ?? today, hasTime: false)
            case .day(let day):
                schedule = .day(calendar.startOfDay(for: day), hasTime: false)
            case .thisWeek:
                schedule = .week(.thisWeek)
            case .nextWeek:
                schedule = .week(.nextWeek)
            case .anytime:
                schedule = .anytime
            case .inbox, .logbook, .recentlyAdded:
                return nil
            }
        }

        init(home: StagedTodo.Home? = nil, schedule: StagedTodo.Schedule = .none) {
            self.home = home
            self.schedule = schedule
        }
    }

    /// Whether a proposal came from the brain dump at all.
    ///
    /// The model can copy to-dos out of its instructions' example — most
    /// readily when the brain dump begins the way the example does. One whose
    /// title names nothing that was said, and whose "said" is not in the
    /// brain dump either, is the model's and not the user's. Either is enough:
    /// a title can rephrase ("Buy groceries" for "pick up food") when its
    /// "said" is a faithful copy.
    func isHeard(_ proposal: BrainDumpProposal) -> Bool {
        let heard = BrainDumpText.normalize(transcript)
        guard !heard.isEmpty else { return true }

        let names = BrainDumpText.normalize(proposal.title).split(separator: " ").map(String.init)
            .filter { $0.count >= 3 && !Self.taskVerbs.contains($0) && !BrainDumpText.isFiller($0) }
        if names.isEmpty || names.contains(where: { BrainDumpText.mentions($0, in: heard) }) { return true }

        guard let said = Self.meaningful(proposal.said) else { return false }
        return BrainDumpText.covers(said, in: heard)
    }

    static func isTaskVerb(_ word: String) -> Bool { taskVerbs.contains(word) }

    /// Verbs that open a to-do's title, which say nothing about which to-do
    /// it is: "Finish" matches any brain dump about finishing anything.
    private static let taskVerbs: Set<String> = [
        "add", "ask", "book", "bring", "buy", "call", "cancel", "change", "check", "clean", "do", "draft",
        "email", "finish", "fix", "follow", "get", "give", "make", "meet", "order", "organize", "pay", "pick",
        "plan", "prepare", "put", "read", "remember", "remind", "renew", "reply", "review", "schedule", "send",
        "set", "sign", "sort", "start", "submit", "take", "talk", "tell", "text", "update", "visit", "write",
    ]

    func resolve(_ proposal: BrainDumpProposal, id: UUID = UUID(), isDraft: Bool = false) -> StagedTodo {
        // The small model fills in fields it was not given — a list for a
        // to-do nobody filed, "tomorrow" for one nobody dated. Each field is
        // kept only if the words it came from are in what was said about it.
        // The words around it in its sentence count as said about it too:
        // "so for home, I need to fix the faucet" files the faucet under Home,
        // though the model copies only "fix the faucet".
        let heard = proposal.said.map {
            BrainDumpText.normalize(BrainDumpText.surroundings(of: $0, in: transcript) + " " + $0)
        }
        func grounded(_ phrase: String?) -> String? {
            guard let phrase = Self.meaningful(phrase) else { return nil }
            guard let heard, !heard.isEmpty else { return phrase }
            // "Someday" is the model's word for a dozen ways of saying it, so
            // any of them will do — but one of them has to have been said.
            if Self.anytimeWords.contains(where: phrase.lowercased().contains) {
                return Self.anytimeWords.contains(where: heard.contains) ? phrase : nil
            }
            return BrainDumpText.mentions(phrase, in: heard) ? phrase : nil
        }

        var when = grounded(proposal.when)
        var due = grounded(proposal.deadline)
        // "By the 20th" is a deadline, whichever field the model put it in.
        if let phrase = when, Self.isDeadlinePhrase(phrase) {
            if due == nil { due = phrase }
            when = nil
        }

        var todo = StagedTodo(id: id, title: Self.cleanTitle(proposal.title))
        // Notes too: the model pins a neighbour's details onto a to-do.
        if let notes = Self.meaningful(proposal.notes),
           heard.map({ $0.isEmpty || BrainDumpText.covers(notes, in: $0) }) ?? true {
            todo.notes = notes
        }
        todo.schedule = schedule(from: when)
        todo.deadline = deadline(from: due)
        todo.home = home(named: grounded(proposal.list))
        // A Brain Dump over Work files into Work, and over Today plans for today,
        // unless the words say otherwise — as + did before it opened Brain Dump.
        if let placement {
            if todo.home == nil { todo.home = placement.home }
            if todo.schedule == .none { todo.schedule = placement.schedule }
        }
        if let minutes = proposal.minutes, (1...(24 * 60)).contains(minutes) {
            todo.duration = TimeInterval(minutes * 60)
        }
        // A reminder only when they asked for one; the model sets one for
        // any to-do with a time.
        let askedToRemind = heard.map { $0.isEmpty || Self.reminderWords.contains(where: $0.contains) } ?? true
        if askedToRemind {
            todo.alert = alert(from: grounded(proposal.remindAt), schedule: todo.schedule)
        }

        // A repeat the model wrote into "when" — "every other Friday" — is
        // read from the words themselves. One it filled in separately has to
        // have been said: the model hands one out to a neighbour of the
        // to-do that repeats.
        var repeats = when.flatMap(repeats(in:))
        if repeats == nil, var proposed = proposal.repeats {
            let wasSaid = heard.map { $0.isEmpty || Self.mentionsRepeat(in: $0) } ?? true
            // The model reads "every Monday and Wednesday" as every 2 weeks.
            if proposed.interval > 1, let heard, !heard.isEmpty,
               !BrainDumpText.mentionsInterval(proposed.interval, in: heard) {
                proposed.interval = 1
            }
            if wasSaid { repeats = proposed }
        }
        if let repeats {
            todo.recurrence = recurrence(repeats, schedule: todo.schedule)
            // A series carries no deadline of its own — `setRecurrence` drops
            // it — so showing one here would promise something confirming
            // will not do.
            if todo.recurrence != nil { todo.deadline = nil }
        }
        todo.isDraft = isDraft
        return todo
    }

    // MARK: Dates

    func schedule(from phrase: String?) -> StagedTodo.Schedule {
        guard let phrase = Self.meaningful(phrase) else { return .none }
        let lowered = phrase.lowercased()
        if Self.anytimeWords.contains(where: lowered.contains) { return .anytime }
        if let saturday = weekend(in: phrase) {
            return .day(max(saturday, calendar.startOfDay(for: now)), hasTime: false)
        }
        guard let match = parse(phrase) else { return .none }
        if let week = match.weekSchedule { return .week(week) }
        return .day(match.date, hasTime: match.hasTime)
    }

    /// A deadline is a day, never a week: "due next week" is read as the last
    /// day of that week, which is the latest the phrase allows.
    func deadline(from phrase: String?) -> StagedTodo.Moment? {
        guard let phrase = Self.meaningful(phrase) else { return nil }
        if let saturday = weekend(in: phrase) {
            let sunday = calendar.date(byAdding: .day, value: 1, to: saturday) ?? saturday
            return StagedTodo.Moment(date: sunday, hasTime: false)
        }
        guard let match = parse(phrase) else { return nil }
        if match.weekSchedule != nil {
            let start = calendar.startOfDay(for: match.date)
            let end = calendar.date(byAdding: .day, value: 6, to: start) ?? start
            return StagedTodo.Moment(date: end, hasTime: false)
        }
        return StagedTodo.Moment(date: match.date, hasTime: match.hasTime)
    }

    /// A date phrase as the model copied it, which may come with words the
    /// parser does not expect: "by the 20th", "on the 3rd".
    private func parse(_ phrase: String) -> DatePhraseMatch? {
        if let match = parser.parseWhole(phrase) { return match }
        var words = phrase.lowercased().split(separator: " ").map(String.init)
        while let first = words.first, Self.leadWords.contains(first) { words.removeFirst() }
        guard !words.isEmpty else { return nil }
        var rest = words.joined(separator: " ")
        // "20th" is a day of the month; the parser wants the number.
        for suffix in ["st", "nd", "rd", "th"] where rest.hasSuffix(suffix) {
            let number = rest.dropLast(suffix.count)
            if !number.isEmpty, number.allSatisfy(\.isNumber) { rest = String(number) }
        }
        return parser.parseWhole(rest)
    }

    private static let reminderWords = ["remind", "alert", "notify", "notification", "ping", "nudge", "alarm"]

    private static let leadWords: Set<String> = [
        "by", "before", "due", "until", "till", "on", "the", "at", "in", "for", "every", "other", "each",
    ]

    static func isDeadlinePhrase(_ phrase: String) -> Bool {
        let first = phrase.lowercased().split(separator: " ").first.map(String.init) ?? ""
        return ["by", "before", "due", "until", "till"].contains(first)
    }

    // MARK: Repeats

    /// A repeat in so many words: "every day", "every other Friday", "every
    /// 3 months", "on Mondays and Thursdays", "weekly".
    func repeats(in phrase: String) -> BrainDumpProposal.Repeat? {
        let words = BrainDumpText.normalize(phrase).split(separator: " ").map(String.init)
        let named = Set(words.compactMap(Self.weekday(named:)))
        let plural = Set(words.compactMap { $0.hasSuffix("s") ? Self.weekday(named: String($0.dropLast())) : nil })

        guard let every = words.firstIndex(where: { $0 == "every" || $0 == "each" }) else {
            if words.contains("daily") { return .init(frequency: .daily) }
            if words.contains("weekly") { return .init(frequency: .weekly) }
            if words.contains("monthly") { return .init(frequency: .monthly) }
            if words.contains("yearly") || words.contains("annually") { return .init(frequency: .yearly) }
            if words.contains("weekdays") { return .init(frequency: .weekly, weekdays: [2, 3, 4, 5, 6]) }
            return plural.isEmpty ? nil : .init(frequency: .weekly, weekdays: plural)
        }

        var rest = words[(every + 1)...]
        var interval = 1
        if rest.first == "other" {
            interval = 2
            rest = rest.dropFirst()
        } else if let first = rest.first, let number = Int(first) ?? Self.numberWords.firstIndex(of: first), number > 0 {
            interval = number
            rest = rest.dropFirst()
        }
        guard let unit = rest.first else { return nil }
        switch unit.hasSuffix("s") ? String(unit.dropLast()) : unit {
        case "day": return .init(frequency: .daily, interval: interval)
        case "week": return .init(frequency: .weekly, interval: interval)
        case "month": return .init(frequency: .monthly, interval: interval)
        case "year": return .init(frequency: .yearly, interval: interval)
        case "weekday": return .init(frequency: .weekly, interval: interval, weekdays: [2, 3, 4, 5, 6])
        default:
            let days = named.union(plural)
            return days.isEmpty ? nil : .init(frequency: .weekly, interval: interval, weekdays: days)
        }
    }

    /// Whether anything in `heard` says a to-do repeats.
    static func mentionsRepeat(in heard: String) -> Bool {
        let words = heard.split(separator: " ").map(String.init)
        return words.contains { word in
            repeatWords.contains(word)
                || (word.hasSuffix("s") && weekday(named: String(word.dropLast())) != nil)
        }
    }

    private static let repeatWords: Set<String> = [
        "every", "each", "daily", "weekly", "monthly", "yearly", "annually",
        "weekdays", "weeknights", "fortnightly", "biweekly",
    ]

    private static let numberWords = [
        "", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
    ]

    /// `Calendar`'s number for a weekday name, 1 = Sunday.
    private static func weekday(named word: String) -> Int? {
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        return names.firstIndex(of: word).map { $0 + 1 }
    }

    /// The Saturday of "this weekend" or "next weekend", which the date
    /// parser does not know. On a Sunday, this weekend began yesterday.
    func weekend(in phrase: String) -> Date? {
        let words = BrainDumpText.normalize(phrase)
        guard words.split(separator: " ").contains("weekend") else { return nil }
        let today = calendar.startOfDay(for: now)
        let weekday = calendar.component(.weekday, from: today)
        var days = weekday == 1 ? -1 : 7 - weekday
        if words.contains("next weekend") { days += 7 }
        return calendar.date(byAdding: .day, value: days, to: today)
    }

    /// When to notify. A bare time ("remind me at 5") belongs to the day the
    /// to-do is planned for, not to today; a bare day gets 9 AM.
    func alert(from phrase: String?, schedule: StagedTodo.Schedule) -> Date? {
        guard let phrase = Self.meaningful(phrase), let match = parse(phrase) else { return nil }
        var date = match.date
        if !match.hasTime {
            date = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: date) ?? date
        }
        let namesADay = Self.dayWords.contains { phrase.lowercased().contains($0) }
        if !namesADay, case .day(let day, _) = schedule, !calendar.isDate(day, inSameDayAs: date) {
            let time = calendar.dateComponents([.hour, .minute], from: date)
            date = calendar.date(
                bySettingHour: time.hour ?? 9, minute: time.minute ?? 0, second: 0, of: day
            ) ?? date
        }
        return date
    }

    func recurrence(_ repeats: BrainDumpProposal.Repeat, schedule: StagedTodo.Schedule) -> RecurrenceRule? {
        var rule = RecurrenceRule()
        rule.mode = .onSchedule
        rule.frequency = repeats.frequency
        rule.interval = min(max(repeats.interval, 1), 99)
        rule.weekdays = repeats.weekdays
        if case .day(let date, true) = schedule {
            let time = calendar.dateComponents([.hour, .minute], from: date)
            rule.timeOfDayMinutes = (time.hour ?? 0) * 60 + (time.minute ?? 0)
        }
        return rule.normalized()
    }

    private var parser: DatePhraseParser {
        DatePhraseParser(referenceDate: now, calendar: calendar)
    }

    // MARK: Lists

    /// The project or space the model named, matched loosely: the model
    /// hears "my groceries list" where the user has "Groceries".
    ///
    /// Exact matches win over loose ones, and a project over a space at the
    /// same strength, since a project is the more specific place.
    func home(named phrase: String?) -> StagedTodo.Home? {
        guard let phrase = Self.meaningful(phrase) else { return nil }
        let wanted = Self.containerKey(phrase)
        guard !wanted.isEmpty else { return nil }

        let candidates: [(StagedTodo.Home, String)] =
            projects.map { (.project($0.id, name: $0.name), Self.containerKey($0.name)) }
            + spaces.map { (.space($0.id, name: $0.name), Self.containerKey($0.name)) }

        if let exact = candidates.first(where: { $0.1 == wanted }) { return exact.0 }

        var best: (home: StagedTodo.Home, score: Double)?
        for (home, key) in candidates where !key.isEmpty {
            var score = BrainDumpText.similarity(wanted, key)
            if key.count >= 3, wanted.count >= 3,
               wanted.hasPrefix(key) || key.hasPrefix(wanted) {
                score = max(score, 0.85)
            }
            if score > (best?.score ?? 0) { best = (home, score) }
        }
        guard let best, best.score >= 0.75 else { return nil }
        return best.home
    }

    // MARK: Text

    /// What the model writes when it means "nothing".
    private static let emptyWords: Set<String> = [
        "", "none", "null", "nil", "n/a", "na", "no", "not specified", "unspecified",
        "unknown", "no date", "no deadline", "no list", "inbox",
    ]

    private static let anytimeWords = [
        "someday", "some day", "sometime", "anytime", "any time", "whenever", "eventually", "at some point",
    ]

    private static let dayWords = [
        "today", "tonight", "tomorrow", "monday", "tuesday", "wednesday", "thursday",
        "friday", "saturday", "sunday", "week", "month", "jan", "feb", "mar", "apr",
        "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec", "/",
    ]

    static func meaningful(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let lowered = trimmed.lowercased().trimmingCharacters(in: .punctuationCharacters)
        return emptyWords.contains(lowered) ? nil : trimmed
    }

    static func cleanTitle(_ title: String) -> String {
        var cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = cleaned.last, ".,;:".contains(last) { cleaned.removeLast() }
        guard let first = cleaned.first else { return cleaned }
        return first.uppercased() + cleaned.dropFirst()
    }

    /// A list name with the words people wrap around it taken off: "my
    /// Groceries list" and "the groceries project" both read "groceries".
    static func containerKey(_ name: String) -> String {
        var words = BrainDumpText.normalize(name).split(separator: " ").map(String.init)
        while let first = words.first, ["my", "the", "a", "our"].contains(first) { words.removeFirst() }
        while let last = words.last, ["list", "project", "area", "space", "folder"].contains(last), words.count > 1 {
            words.removeLast()
        }
        return words.joined(separator: " ")
    }
}

// MARK: - Staging

/// The overlay's list of staged to-dos, kept steady while the model rewrites
/// it.
///
/// The model re-reads the whole brain dump every time it grows, because that is
/// how a correction — "actually, make that Thursday" — reaches a to-do said
/// a minute earlier. Each reading produces the whole list again from
/// scratch, so this type's job is to make that look like one list being
/// edited rather than a new list each time:
///
/// - **Identity.** A proposal that matches a staged row by title keeps that
///   row's id, so the row updates in place instead of being replaced.
/// - **Streaming.** While a reading is still arriving, rows it has not got to
///   yet stay where they are, and the row being written keeps its old fields
///   until the new ones arrive — so nothing blinks out and back.
/// - **Removal.** A row the user deleted stays deleted: every later reading
///   will propose it again, since the words are still in the brain dump.
struct BrainDumpStage: Equatable {
    private(set) var items: [StagedTodo] = []
    /// Normalized titles of rows the user removed.
    private(set) var removed: [String] = []

    /// How alike two titles must be to count as the same to-do.
    private static let sameTodo = 0.6

    var isEmpty: Bool { items.isEmpty }

    /// Take in one reading of the brain dump.
    ///
    /// - Parameters:
    ///   - proposals: the reading so far, in order.
    ///   - isComplete: whether the model has finished it. Until then, the
    ///     last proposal may be half written and rows past it not yet reached.
    mutating func absorb(
        _ proposals: [BrainDumpProposal],
        isComplete: Bool,
        resolver: BrainDumpResolver
    ) {
        absorb(
            proposals,
            settled: isComplete ? proposals.count : proposals.count - 1,
            titlesComplete: isComplete,
            resolver: resolver
        )
    }

    /// Take in one reading of the brain dump, which the model writes as every
    /// title first and then each title's details.
    ///
    /// - Parameters:
    ///   - proposals: the reading so far, in order.
    ///   - settled: how many proposals, from the front, have all their
    ///     details. The rest keep their old row's details until theirs
    ///     arrive, so a date does not blink out while the model re-reads.
    ///   - titlesComplete: whether every title is in. Until then the last
    ///     title may be cut off mid-word, and rows past it not yet reached.
    mutating func absorb(
        _ proposals: [BrainDumpProposal],
        settled: Int,
        titlesComplete: Bool,
        resolver: BrainDumpResolver
    ) {
        var unmatched = Array(items.enumerated())
        var next: [StagedTodo] = []
        let lastIndex = proposals.indices.last

        for (index, proposal) in proposals.enumerated() {
            let titleIsPartial = !titlesComplete && index == lastIndex
            let detailsPending = index >= settled
            let key = BrainDumpText.normalize(proposal.title)
            guard !key.isEmpty, !isRemoved(key, partial: titleIsPartial), resolver.isHeard(proposal) else { continue }

            if let match = bestMatch(for: key, partial: titleIsPartial, in: unmatched) {
                let old = unmatched.remove(at: match).element
                let resolved = resolver.resolve(proposal, id: old.id)
                next.append(detailsPending ? Self.merge(resolved, over: old) : resolved)
            } else {
                next.append(resolver.resolve(proposal, isDraft: detailsPending))
            }
        }

        if !titlesComplete {
            // Rows this reading has not reached yet. Rows it has passed
            // without matching were dropped by it, and go now rather than
            // when it finishes.
            let reached = max(proposals.count - 1, 0)
            next += unmatched.filter { $0.offset >= reached }.map(\.element)
        }

        items = next
    }

    /// Delete a staged row, and keep it deleted through later readings.
    mutating func remove(_ id: StagedTodo.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let key = BrainDumpText.normalize(items[index].title)
        if !key.isEmpty { removed.append(key) }
        items.remove(at: index)
    }

    mutating func removeAll() {
        items = []
        removed = []
    }

    // MARK: Matching

    /// Whether a proposal is a row the user removed, said again.
    ///
    /// Stricter than matching a row to itself, so removing "Call Mom" does
    /// not hide "Call Tom" — but word for word rather than letter for letter
    /// as well, because a re-reading can rephrase: "Buy some milk" is still
    /// the milk the user threw out.
    private func isRemoved(_ key: String, partial: Bool) -> Bool {
        removed.contains { gone in
            if partial, key.count >= 3, gone.hasPrefix(key) { return true }
            return BrainDumpText.similarity(gone, key) >= 0.9
                || BrainDumpText.wordContainment(gone, key) == 1
        }
    }

    private func bestMatch(
        for key: String,
        partial: Bool,
        in candidates: [(offset: Int, element: StagedTodo)]
    ) -> Int? {
        var best: (index: Int, score: Double)?
        for (index, candidate) in candidates.enumerated() {
            let existing = BrainDumpText.normalize(candidate.element.title)
            var score = max(BrainDumpText.similarity(key, existing), BrainDumpText.wordDice(key, existing))
            if partial, key.count >= 3, existing.hasPrefix(key) { score = max(score, 0.9) }
            if score > (best?.score ?? 0) { best = (index, score) }
        }
        guard let best, best.score >= Self.sameTodo else { return nil }
        return best.index
    }
}

extension BrainDumpStage {
    /// A half-written row laid over the row it is rewriting.
    ///
    /// The model writes a to-do's fields in order, so while it is still on
    /// the title the date it has not reached yet is missing, not cleared, and
    /// the row should not lose its date while it waits. Likewise a title that
    /// the old one already starts with is the same title arriving again.
    static func merge(_ new: StagedTodo, over old: StagedTodo) -> StagedTodo {
        var merged = new
        if BrainDumpText.normalize(old.title).hasPrefix(BrainDumpText.normalize(new.title)) {
            merged.title = old.title
        }
        if merged.notes.isEmpty { merged.notes = old.notes }
        if merged.schedule == .none { merged.schedule = old.schedule }
        if merged.deadline == nil { merged.deadline = old.deadline }
        if merged.home == nil { merged.home = old.home }
        if merged.duration == nil { merged.duration = old.duration }
        if merged.alert == nil { merged.alert = old.alert }
        if merged.recurrence == nil { merged.recurrence = old.recurrence }
        return merged
    }
}

// MARK: - Text comparison

enum BrainDumpText {
    /// Lowercased, punctuation dropped, spaces collapsed.
    static func normalize(_ text: String) -> String {
        let scalars = text.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(scalars).split(separator: " ").joined(separator: " ")
    }

    /// 1 for the same text, 0 for nothing in common: one minus the edit
    /// distance over the longer length.
    static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        let longest = max(a.count, b.count)
        guard longest > 0 else { return 1 }
        return 1 - Double(editDistance(Array(a), Array(b))) / Double(longest)
    }

    /// Whether `phrase` was heard in `heard` (already normalized): some word
    /// of it that carries meaning — not "at", "the", "by" — is there, or a
    /// close spelling of one. Lenient on purpose, since the model tidies
    /// what it copies: "3 PM" comes back as "3pm", "groceries" as "Grocery".
    static func mentions(_ phrase: String, in heard: String) -> Bool {
        let heardWords = heard.split(separator: " ").map(String.init)
        let squashed = heard.replacingOccurrences(of: " ", with: "")
        let words = normalize(phrase).split(separator: " ").map(String.init)
            .filter { !fillerWords.contains($0) }
        guard !words.isEmpty else { return true }
        return words.contains { word in
            if word.count >= 3, squashed.contains(word) { return true }
            return heardWords.contains { similarity($0, word) >= 0.8 }
        }
    }

    /// Whether most of `text` was heard: at least `share` of its words, each
    /// as `mentions` would find it. Stricter than `mentions`, for a whole
    /// note rather than a date phrase where one word is enough.
    static func covers(_ text: String, in heard: String, share: Double = 0.6) -> Bool {
        let words = normalize(text).split(separator: " ").map(String.init)
            .filter { !fillerWords.contains($0) }
        guard !words.isEmpty else { return true }
        let found = words.filter { mentions($0, in: heard) }.count
        return Double(found) / Double(words.count) >= share
    }

    /// Whether "every other week" or "every 3 days" was said, for an
    /// interval of 2 or 3.
    static func mentionsInterval(_ interval: Int, in heard: String) -> Bool {
        let words = Set(heard.split(separator: " ").map(String.init))
        if interval == 2, words.contains("other") || words.contains("second") { return true }
        let names = ["", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
        if words.contains(String(interval)) { return true }
        return names.indices.contains(interval) && words.contains(names[interval])
    }

    /// The words around a to-do in its sentence: up to `before` of them
    /// leading up to it ("so for home I need to") and up to `after` past the
    /// end of what the model copied ("on Friday"). The model's copy of what
    /// was said is not always the whole of it. A transcript without full
    /// stops is one long sentence, and the limits keep a whole brain dump — and
    /// its other to-dos — from counting.
    static func surroundings(of said: String, in transcript: String, before: Int = 8, after: Int = 5) -> String {
        let first = said.components(separatedBy: "...").first?
            .components(separatedBy: "…").first ?? said
        let copied = normalize(first).split(separator: " ").map(String.init)
        let start = Array(copied.prefix(3))
        guard !start.isEmpty else { return "" }

        for sentence in transcript.split(whereSeparator: { ".!?;\n".contains($0) }) {
            let words = normalize(String(sentence)).split(separator: " ").map(String.init)
            guard words.count >= start.count else { continue }
            let found = (0...(words.count - start.count)).first { index in
                start.indices.allSatisfy { offset in
                    let word = words[index + offset]
                    // The last word may be cut off mid-stream.
                    return offset == start.count - 1 ? word.hasPrefix(start[offset]) : word == start[offset]
                }
            }
            guard let index = found else { continue }
            let leading = words[..<index].suffix(before)
            let trailing = words.dropFirst(min(index + copied.count, words.count)).prefix(after)
            return (leading + trailing).joined(separator: " ")
        }
        return ""
    }

    /// Which title each details entry belongs to, as indexes into `titles`.
    ///
    /// The model writes every title and then the details for each, and is
    /// meant to keep the two in step — but it folds "eggs and bread" into one
    /// entry, or skips one, and from there every later to-do would get its
    /// neighbour's date. So an entry goes to the first title, from the one
    /// after the last entry's on, that shares the most words with what the
    /// entry says was said; to the next title in line if none shares any;
    /// and nowhere once the titles run out.
    static func align(saids: [String?], to titles: [String]) -> [Int?] {
        let names = titles.map { title in
            normalize(title).split(separator: " ").map(String.init)
                .filter { $0.count >= 3 && !fillerWords.contains($0) && !BrainDumpResolver.isTaskVerb($0) }
        }
        var next = 0
        return saids.map { said in
            guard next < titles.count else { return nil }
            let heard = normalize(said ?? "")
            var best: (index: Int, score: Int)?
            if !heard.isEmpty {
                for index in next..<titles.count {
                    let score = names[index].filter { mentions($0, in: heard) }.count
                    if score > (best?.score ?? 0) { best = (index, score) }
                }
            }
            let index = best?.index ?? next
            next = index + 1
            return index
        }
    }

    static func isFiller(_ word: String) -> Bool { fillerWords.contains(word) }

    private static let fillerWords: Set<String> = [
        "at", "on", "in", "by", "the", "a", "an", "of", "for", "to", "my", "our",
        "this", "next", "list", "project", "area", "due", "before", "until",
    ]

    /// The share of the shorter title's words that the longer one also has:
    /// 1 when one is the other with words added.
    static func wordContainment(_ a: String, _ b: String) -> Double {
        let left = Set(a.split(separator: " ")), right = Set(b.split(separator: " "))
        let smaller = min(left.count, right.count)
        guard smaller > 0 else { return 0 }
        return Double(left.intersection(right).count) / Double(smaller)
    }

    /// Words in common over words in all, counted twice: 1 for the same
    /// words, in any order.
    static func wordDice(_ a: String, _ b: String) -> Double {
        let left = Set(a.split(separator: " ")), right = Set(b.split(separator: " "))
        guard !left.isEmpty || !right.isEmpty else { return 1 }
        return 2 * Double(left.intersection(right).count) / Double(left.count + right.count)
    }

    private static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}

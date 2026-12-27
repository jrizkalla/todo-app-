import Foundation
import SwiftUI

struct UserInfo: Codable {
    var name: String?
    var generalInfomation: String?
    var memory: String?
}

extension UserInfo {
    static var `default`: Self {
        return .init()
    }
}

/// User preferences, backed by `UserDefaults` in the app group so a future
/// widget and CLI observe the same values.
@Observable
final class AppSettings {
    #if DEBUG
    static let shared = {
        var shared = AppSettings()
        shared.userInfo = .init(name: "John")
        return shared
    }()
    #else
    static let shared = AppSettings()
    #endif

    private let defaults: UserDefaults

    /// Every preference is a *stored* property loaded here, not a computed one
    /// reading `UserDefaults` on each access.
    ///
    /// `@Observable` only instruments stored properties: a computed preference
    /// backed by defaults notifies nobody, so changing it left every view still
    /// showing the old value until something unrelated forced a redraw. Each
    /// `didSet` writes back, so values still survive a relaunch.
    init(defaults: UserDefaults? = nil) {
        let resolved = defaults
            ?? UserDefaults(suiteName: AppSchema.appGroupIdentifier)
            ?? .standard
        self.defaults = resolved

        self.summaryBackground = Self.loadSummaryBackground(from: resolved)

        // `object(forKey:) as? Bool` rather than `bool(forKey:)` wherever the
        // default is `true`, since the latter cannot tell "never set" from
        // "set to false".
        self.showCalendarEvents = resolved.object(forKey: Key.showCalendarEvents) as? Bool ?? false
        self.visibleCalendars = resolved.stringArray(forKey: Key.visibleCalendars)
        let duration = resolved.double(forKey: Key.defaultEventDuration)
        self.defaultEventDuration = duration > 0 ? duration : 15 * 60
        let nudge = resolved.double(forKey: Key.calendarNudgeMinutes)
        self.calendarNudgeMinutes = nudge > 0 ? Int(nudge) : 30
        let fineNudge = resolved.double(forKey: Key.calendarFineNudgeMinutes)
        self.calendarFineNudgeMinutes = fineNudge > 0 ? Int(fineNudge) : 15
        self.importReminderLists = resolved.stringArray(forKey: Key.importReminderLists)
        self.remindersImportEnabled = resolved.object(forKey: Key.remindersImportEnabled) as? Bool ?? false
        self.vimBindingsEnabled = resolved.bool(forKey: Key.vimBindingsEnabled)
        self.weekStartsOnMonday = resolved.bool(forKey: Key.weekStartsOnMonday)
        self.showResolved = resolved.object(forKey: Key.showResolved) as? Bool ?? true
        // Defaults to true: overdue work is the most important thing a to-do
        // list can surface, so it has to be visible unless the user has said
        // otherwise. `object(forKey:)` rather than `bool(forKey:)` is what
        // makes that default hold — `bool` reads an absent key as false.
        self.showOverdue = resolved.object(forKey: Key.showOverdue) as? Bool ?? true
        self.memoryEnabled = resolved.object(forKey: Key.memoryEnabled) as? Bool ?? true
        let headlineWords = resolved.integer(forKey: Key.summaryHeadlineWords)
        self.summaryHeadlineWords = headlineWords > 0
            ? headlineWords
            : Self.defaultSummaryHeadlineWords

        self.todayCardOrder = TodayCard.order(
            saved: resolved.stringArray(forKey: Key.todayCardOrder) ?? []
        )

        if let data = resolved.data(forKey: Key.userInfo),
           let decoded = try? JSONDecoder().decode(UserInfo.self, from: data) {
            self.userInfo = decoded
        } else {
            self.userInfo = .default
        }
    }

    private enum Key {
        static let defaultEventDuration = "defaultEventDuration"
        static let calendarNudgeMinutes = "calendarNudgeMinutes"
        static let calendarFineNudgeMinutes = "calendarFineNudgeMinutes"
        static let importReminderLists = "importReminderLists"
        static let remindersImportEnabled = "remindersImportEnabled"
        static let vimBindingsEnabled = "vimBindingsEnabled"
        static let weekStartsOnMonday = "weekStartsOnMonday"
        static let showCalendarEvents = "showCalendarEvents"
        static let visibleCalendars = "visibleCalendars"
        static let showResolved = "showResolved"
        static let showOverdue = "showOverdue"
        static let userInfo = "userInfo"
        static let summaryBackground = "summaryBackground"
        static let developerDebugMode = "developerDebugMode"
        static let memoryEnabled = "memoryEnabled"
        static let summaryHeadlineWords = "summaryHeadlineWords"
        static let todayCardOrder = "todayCardOrder"
    }

    /// Backdrop behind the AI summary.
    ///
    /// Unlike the other settings here this one is *stored*, not computed
    /// straight off `UserDefaults`. `@Observable` only instruments stored
    /// properties, so a computed one backed by defaults notifies nobody: the
    /// value changes and every view showing it keeps rendering the old one.
    /// The stored property is what SwiftUI observes; `didSet` keeps defaults in
    /// step so the value still survives a relaunch.
    ///
    /// Falls back to a built-in gradient when the user has selected their own
    /// photo but the file is gone — a deleted image should change how the
    /// screen looks, not leave it blank.
    var summaryBackground: SummaryBackground {
        didSet {
            guard summaryBackground != oldValue else { return }
            defaults.set(summaryBackground.rawValue, forKey: Key.summaryBackground)
        }
    }

    /// The stored background as it was last written, resolved for a missing
    /// custom photo.
    private static func loadSummaryBackground(from defaults: UserDefaults) -> SummaryBackground {
        guard let raw = defaults.string(forKey: Key.summaryBackground),
              let background = SummaryBackground(rawValue: raw)
        else { return .dawn }

        if background == .custom && !SummaryBackgroundStore.hasImage { return .dawn }
        return background
    }

    /// Whether system calendar events appear in the calendar view.
    var showCalendarEvents: Bool {
        didSet { write(showCalendarEvents, forKey: Key.showCalendarEvents, was: oldValue) }
    }

    /// Identifiers of the calendars to display.
    ///
    /// `nil` means the user has never chosen, which falls back to the system's
    /// default calendar rather than every calendar — the old behavior pulled in
    /// birthdays, holidays, and shared calendars nobody asked for. An empty
    /// array is a real choice ("show none") and is preserved as such.
    var visibleCalendars: [String]? {
        didSet { writeOptional(visibleCalendars, forKey: Key.visibleCalendars, was: oldValue) }
    }

    /// Calendar length for a timed todo with no explicit duration. The spec
    /// calls for 15 minutes by default, configurable here.
    var defaultEventDuration: TimeInterval {
        didSet { write(defaultEventDuration, forKey: Key.defaultEventDuration, was: oldValue) }
    }

    /// How far an arrow key moves or resizes a calendar block, in minutes.
    ///
    /// Stored as minutes rather than as a `TimeInterval` because that is the
    /// unit the grid actually works in — every other snap in the calendar is
    /// expressed in minutes, and going through seconds only invited rounding
    /// between the two.
    var calendarNudgeMinutes: Int {
        didSet { write(calendarNudgeMinutes, forKey: Key.calendarNudgeMinutes, was: oldValue) }
    }

    /// The same, with Shift held: the finer step for lining a block up exactly.
    var calendarFineNudgeMinutes: Int {
        didSet { write(calendarFineNudgeMinutes, forKey: Key.calendarFineNudgeMinutes, was: oldValue) }
    }

    /// Identifiers of the Reminders lists to scan.
    ///
    /// `nil` means never chosen, which falls back to the system's default list.
    /// See `visibleCalendars` for why that beats scanning everything.
    var importReminderLists: [String]? {
        didSet { writeOptional(importReminderLists, forKey: Key.importReminderLists, was: oldValue) }
    }

    /// Master switch for the launch-time Reminders scan.
    var remindersImportEnabled: Bool {
        didSet { write(remindersImportEnabled, forKey: Key.remindersImportEnabled, was: oldValue) }
    }

    /// Vim keybindings in text fields. macOS only.
    var vimBindingsEnabled: Bool {
        didSet { write(vimBindingsEnabled, forKey: Key.vimBindingsEnabled, was: oldValue) }
    }

    var weekStartsOnMonday: Bool {
        didSet { write(weekStartsOnMonday, forKey: Key.weekStartsOnMonday, was: oldValue) }
    }

    /// Calendar honoring the week-start preference, used by every week view.
    ///
    /// Built here from the live property rather than delegating to
    /// `WeekMath.appCalendar`, which reads the same preference straight out of
    /// `UserDefaults`: this one has to reflect a toggle the user just flipped,
    /// before `didSet` has written it through. The two agree by construction —
    /// same key, same mapping — and `WeekScheduleTests` pins that they do.
    var calendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = weekStartsOnMonday ? 2 : 1
        return calendar
    }

    var showResolved: Bool {
        didSet { write(showResolved, forKey: Key.showResolved, was: oldValue) }
    }

    /// Whether the date lists carry work from before today.
    ///
    /// On by default. Turning it off narrows Today to the day itself, for
    /// someone who plans a day at a time and treats a long overdue tail as
    /// noise — but the default has to be *shown*, because a missed deadline the
    /// list quietly hides is the one failure a to-do app cannot afford.
    var showOverdue: Bool {
        didSet { write(showOverdue, forKey: Key.showOverdue, was: oldValue) }
    }

    var userInfo: UserInfo {
        didSet {
            guard let data = try? JSONEncoder().encode(userInfo) else { return }
            defaults.set(data, forKey: Key.userInfo)
        }
    }
    
    /// Whether the assistant remembers anything between days.
    ///
    /// On by default: the memory is what makes the summary get better with use
    /// rather than starting cold every morning. Turning it off stops both
    /// halves at once — nothing new is written, and what is already there is
    /// left out of the prompt — so the switch is honest about what it does.
    /// The file itself is kept, not deleted, so turning it back on resumes
    /// rather than starting over; Settings offers a separate Clear for that.
    var memoryEnabled: Bool {
        didSet { write(memoryEnabled, forKey: Key.memoryEnabled, was: oldValue) }
    }

    /// How many words the Today screen's one-line headline is asked for.
    /// A generated headline more than `AISummary.headlineWordTolerance` words
    /// either side of it is not used.
    ///
    /// A developer setting: it is a tuning knob for the prompt, not something
    /// a user should need. It is part of the instructions, so changing it
    /// changes the fingerprint and the next visit writes a fresh headline.
    var summaryHeadlineWords: Int {
        didSet {
            write(summaryHeadlineWords, forKey: Key.summaryHeadlineWords, was: oldValue)
        }
    }

    static let defaultSummaryHeadlineWords = 8

    /// The order of the cards on the Today sheet, top to bottom, as the user
    /// last arranged them by dragging their titles.
    var todayCardOrder: [TodayCard] {
        didSet {
            write(todayCardOrder.map(\.rawValue), forKey: Key.todayCardOrder,
                  was: oldValue.map(\.rawValue))
        }
    }

    var developerDebugMode: Bool = false {
        didSet {
            write(developerDebugMode, forKey: Key.developerDebugMode, was: oldValue)
        }
    }

    // MARK: Persistence

    /// Mirror a changed value into `UserDefaults`.
    private func write<Value: Equatable>(_ value: Value, forKey key: String, was oldValue: Value) {
        guard value != oldValue else { return }
        defaults.set(value, forKey: key)
    }

    /// As `write`, but `nil` removes the key so "never chosen" stays
    /// distinguishable from an explicit empty selection.
    private func writeOptional<Value: Equatable>(
        _ value: Value?, forKey key: String, was oldValue: Value?
    ) {
        guard value != oldValue else { return }
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    } 
}

/// A card on the Today sheet that the user can move.
///
/// The progress bar is not one: it leads the sheet as its title. Neither is
/// "All clear", which stands in for the cards rather than sitting among them.
enum TodayCard: String, CaseIterable {
    case schedule
    case anyTime
    case weather

    /// A saved order made whole: the cards it names, each once, in its
    /// order, then any it leaves out (a card added in a later version, say)
    /// in their default places at the end. Names it does not know are
    /// dropped, so an order saved by a newer build still loads.
    static func order(saved: [String]) -> [TodayCard] {
        var order: [TodayCard] = []
        for card in saved.compactMap(TodayCard.init(rawValue:)) where !order.contains(card) {
            order.append(card)
        }
        return order + allCases.filter { !order.contains($0) }
    }

    /// `order` with `card` moved to where `target` is now, the cards between
    /// them shifting over by one: dragged onto a card below, it goes under
    /// it; onto one above, it goes over it.
    static func moving(_ card: TodayCard, to target: TodayCard, in order: [TodayCard]) -> [TodayCard] {
        guard card != target,
              let from = order.firstIndex(of: card),
              let to = order.firstIndex(of: target)
        else { return order }
        var moved = order
        moved.remove(at: from)
        moved.insert(card, at: to)
        return moved
    }
}

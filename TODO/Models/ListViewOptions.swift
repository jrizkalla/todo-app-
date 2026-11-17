import Foundation
import SwiftData

/// How a list orders its rows.
///
/// Resolved work sorts to the bottom under every option; these only decide the
/// order of what is still open, and of the resolved rows among themselves.
enum ListSort: String, Codable, CaseIterable, Sendable {
    /// The order the user added or arranged the rows in: `sortIndex`, then
    /// creation time.
    case manual
    /// By the day and time each row is scheduled for, unscheduled rows after
    /// scheduled ones, ties broken by `manual`.
    case timed

    var label: String {
        switch self {
        case .manual: "Manual"
        case .timed: "Scheduled Time"
        }
    }

    var symbolName: String {
        switch self {
        case .manual: "line.3.horizontal"
        case .timed: "clock"
        }
    }
}

/// How a list splits its rows into sections.
enum ListGrouping: String, Codable, CaseIterable, Sendable {
    case none
    /// By the project a row belongs to, or the space when it is in no project.
    case place
    /// Scheduled rows, then the rest. What "scheduled" means depends on the
    /// list — a time in Today, a specific day in This Week, any day or week
    /// elsewhere. See `ListDateScope`.
    case schedule

    var label: String {
        switch self {
        case .none: "None"
        case .place: "Project or Space"
        case .schedule: "Scheduled"
        }
    }

    var symbolName: String {
        switch self {
        case .none: "list.bullet"
        case .place: "folder"
        case .schedule: "calendar"
        }
    }
}

/// One list's sort and grouping choice.
///
/// A model rather than a `UserDefaults` entry so the choice follows the user
/// to their other devices through the same CloudKit mirroring as their to-dos.
/// Keyed by `ListDestination.optionsKey` rather than related to a `Space` or
/// `Todo`, because most lists — Today, Inbox, the week lists — have no row of
/// their own to hang it on.
///
/// CloudKit forbids unique constraints, so two devices that each set an option
/// for the same list before syncing will both have created a row. Readers take
/// the most recently modified one, and `ListViewOptionsStore` folds the rest
/// away on the next write.
@Model
final class ListViewOptions {
    var uuid: UUID = UUID()
    /// Which list this describes. See `ListDestination.optionsKey`.
    var listKey: String = ""
    var sortRaw: String = ListSort.manual.rawValue
    var groupingRaw: String = ListGrouping.none.rawValue
    /// Which of several rows for one list wins; see the type's note.
    var modifiedAt: Date = Date()

    init(listKey: String) {
        self.uuid = UUID()
        self.listKey = listKey
        self.modifiedAt = Date()
    }

    /// Unknown raw values — a newer build's option, synced down — read as the
    /// default rather than failing.
    var sort: ListSort {
        get { ListSort(rawValue: sortRaw) ?? .manual }
        set { sortRaw = newValue.rawValue }
    }

    var grouping: ListGrouping {
        get { ListGrouping(rawValue: groupingRaw) ?? .none }
        set { groupingRaw = newValue.rawValue }
    }
}

extension ListDestination {
    /// The stable string a list's `ListViewOptions` are filed under.
    ///
    /// Written out by hand rather than derived from `Codable`, because this is
    /// stored and synced: an encoder's output is free to change shape between
    /// releases, and a changed key would silently reset every list.
    var optionsKey: String {
        switch self {
        case .inbox: "inbox"
        case .today: "today"
        case .tomorrow: "tomorrow"
        case .thisWeek: "thisWeek"
        case .nextWeek: "nextWeek"
        case .anytime: "anytime"
        case .logbook: "logbook"
        case .recentlyAdded: "recentlyAdded"
        // Every day the calendar pages through shares one arrangement: they
        // are one list seen a day at a time, not a list per date.
        case .day: "day"
        case .space(let id): "space:\(id.uuidString)"
        case .project(let id): "project:\(id.uuidString)"
        }
    }
}

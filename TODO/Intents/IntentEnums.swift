import AppIntents
import Foundation

/// `CompletionState` as Siri and Shortcuts see it.
///
/// A separate type rather than an `AppEnum` conformance on `CompletionState`
/// itself: that enum is compiled into the widget extension too, and the
/// synonyms here — "done", "in progress" — are about how people *say* a state,
/// which is the intent layer's business rather than the model's.
enum TodoStatus: String, AppEnum {
    case open
    case started
    case completed
    case cancelled

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Status"

    // Symbols are spelled out rather than read from `CompletionState`,
    // `WeekSchedule`, and `ListDestination` throughout this file: the App
    // Intents metadata is extracted at build time from constant expressions,
    // and a property read is not one.

    static let caseDisplayRepresentations: [TodoStatus: DisplayRepresentation] = [
        .open: DisplayRepresentation(
            title: "Open",
            image: .init(systemName: "square"),
            synonyms: ["Not Done", "To Do", "Reopened"]
        ),
        .started: DisplayRepresentation(
            title: "Started",
            image: .init(systemName: "square.lefthalf.filled"),
            synonyms: ["In Progress", "Doing"]
        ),
        .completed: DisplayRepresentation(
            title: "Completed",
            image: .init(systemName: "checkmark.square.fill"),
            synonyms: ["Done", "Complete", "Finished"]
        ),
        .cancelled: DisplayRepresentation(
            title: "Cancelled",
            image: .init(systemName: "xmark.square"),
            synonyms: ["Canceled", "Dropped", "Won't Do"]
        ),
    ]

    init(_ state: CompletionState) {
        switch state {
        case .open: self = .open
        case .started: self = .started
        case .completed: self = .completed
        case .cancelled: self = .cancelled
        }
    }

    var state: CompletionState {
        switch self {
        case .open: .open
        case .started: .started
        case .completed: .completed
        case .cancelled: .cancelled
        }
    }
}

/// `WeekSchedule` as Siri and Shortcuts see it.
enum TodoWeek: String, AppEnum {
    case thisWeek
    case nextWeek

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Week"

    static let caseDisplayRepresentations: [TodoWeek: DisplayRepresentation] = [
        .thisWeek: DisplayRepresentation(
            title: "This Week",
            image: .init(systemName: "calendar")
        ),
        .nextWeek: DisplayRepresentation(
            title: "Next Week",
            image: .init(systemName: "calendar.badge.clock")
        ),
    ]

    init(_ schedule: WeekSchedule) {
        switch schedule {
        case .thisWeek: self = .thisWeek
        case .nextWeek: self = .nextWeek
        }
    }

    var schedule: WeekSchedule {
        switch self {
        case .thisWeek: .thisWeek
        case .nextWeek: .nextWeek
        }
    }
}

/// The sidebar's fixed lists, plus Overdue, for "what's on my …" questions.
///
/// Spaces and projects are not cases: they are user data, so they arrive as
/// entities on their own parameters instead.
enum TodoList: String, AppEnum {
    case inbox
    case today
    case tomorrow
    case thisWeek
    case nextWeek
    case anytime
    case overdue
    case logbook

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "List"

    static let caseDisplayRepresentations: [TodoList: DisplayRepresentation] = [
        .inbox: DisplayRepresentation(
            title: "Inbox",
            image: .init(systemName: "tray")
        ),
        .today: DisplayRepresentation(
            title: "Today",
            image: .init(systemName: "star")
        ),
        .tomorrow: DisplayRepresentation(
            title: "Tomorrow",
            image: .init(systemName: "sunrise")
        ),
        .thisWeek: DisplayRepresentation(
            title: "This Week",
            image: .init(systemName: "calendar")
        ),
        .nextWeek: DisplayRepresentation(
            title: "Next Week",
            image: .init(systemName: "calendar.badge.clock")
        ),
        .anytime: DisplayRepresentation(
            title: "Anytime",
            image: .init(systemName: "square.stack")
        ),
        .overdue: DisplayRepresentation(
            title: "Overdue",
            image: .init(systemName: "exclamationmark.circle"),
            synonyms: ["Late", "Past Due"]
        ),
        .logbook: DisplayRepresentation(
            title: "Logbook",
            image: .init(systemName: "checkmark.circle"),
            synonyms: ["Completed", "Done", "History"]
        ),
    ]

    /// The sidebar list this names, or nil for Overdue, which is not a list of
    /// its own in the app — it is the late part of Today.
    var destination: ListDestination? {
        switch self {
        case .inbox: .inbox
        case .today: .today
        case .tomorrow: .tomorrow
        case .thisWeek: .thisWeek
        case .nextWeek: .nextWeek
        case .anytime: .anytime
        case .logbook: .logbook
        case .overdue: nil
        }
    }

    var label: String {
        switch self {
        case .overdue: "Overdue"
        default: destination?.title ?? rawValue
        }
    }
}

import AppIntents
import Foundation
import SwiftData

/// Where intents, entity queries, and the Spotlight indexer find the store.
///
/// The app's own container rather than a second one opened per call. Siri runs
/// these in the app's process — launching it in the background when it is not
/// already running — so the windows and the intent are looking at one
/// `ModelContext`: a to-do added by voice appears in an open list immediately,
/// and the undo toast can offer to take it back.
@MainActor
enum IntentStore {
    static var context: ModelContext { TODOApp.sharedContainer.mainContext }

    static var store: TodoStore { TodoStore(context: context) }

    /// The live to-do behind an entity, or an error Siri can read out.
    ///
    /// Entities are snapshots, so the row may have been deleted — on this
    /// device or by sync — between Siri resolving the parameter and the intent
    /// running.
    static func todo(_ id: UUID) throws -> Todo {
        guard let todo = TodoQueries.todo(uuid: id, in: context) else {
            throw TodoIntentError.todoNotFound
        }
        return todo
    }

    static func space(_ id: UUID) throws -> Space {
        var descriptor = FetchDescriptor<Space>(predicate: #Predicate { $0.uuid == id })
        descriptor.fetchLimit = 1
        guard let space = try context.fetch(descriptor).first else {
            throw TodoIntentError.spaceNotFound
        }
        return space
    }

    static func project(_ id: UUID) throws -> Todo {
        guard let project = TodoQueries.todo(uuid: id, in: context), project.isProject else {
            throw TodoIntentError.projectNotFound
        }
        return project
    }
}

/// Failures an intent reports back to the user, worded to be spoken.
enum TodoIntentError: Error, CustomLocalizedStringResourceConvertible {
    case todoNotFound
    case spaceNotFound
    case projectNotFound
    case emptyTitle
    /// The to-do is a recurring series' template, which carries a schedule
    /// rather than a date — see `Todo.clearScheduleForTemplate`.
    case repeatingSeries(title: String)
    /// Moving the to-do there would put a project inside a project, or make
    /// the tree circular — see `Todo.canAdopt`.
    case cannotMove(title: String, into: String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .todoNotFound:
            "That to-do no longer exists."
        case .spaceNotFound:
            "That space no longer exists."
        case .projectNotFound:
            "That project no longer exists."
        case .emptyTitle:
            "A to-do needs a title."
        case .repeatingSeries(let title):
            "“\(title)” is a repeating series. Change its schedule in the app."
        case .cannotMove(let title, let into):
            "“\(title)” can’t be moved into “\(into)”."
        }
    }
}

/// Whether a date handed over by Siri or Shortcuts names a time of day.
///
/// The app tells "Tuesday" apart from "Tuesday at 3pm" with a flag beside the
/// date — see `Todo.assignedHasTime` — but an intent receives a bare `Date`.
/// An explicit answer from the caller wins; otherwise a date at exactly
/// midnight is read as a whole day, since that is what a date picker set to
/// "date only" and Siri's "tomorrow" both produce, and nobody schedules work
/// for 12:00 AM on purpose.
enum IntentDates {
    static func hasTime(
        _ date: Date,
        explicit: Bool?,
        calendar: Calendar = .current
    ) -> Bool {
        if let explicit { return explicit }
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        return (parts.hour ?? 0) != 0 || (parts.minute ?? 0) != 0 || (parts.second ?? 0) != 0
    }

    /// The date as stored: start of day when it carries no time.
    static func normalized(_ date: Date, hasTime: Bool, calendar: Calendar = .current) -> Date {
        hasTime ? date : calendar.startOfDay(for: date)
    }

    /// "today", "tomorrow at 3 PM", "Friday, October 23" — the phrasing the
    /// title parser's chips already use, so Siri and the app describe a date
    /// the same way.
    static func spoken(_ date: Date, hasTime: Bool) -> String {
        ParsedSuggestion.describe(date, hasTime: hasTime)
    }
}

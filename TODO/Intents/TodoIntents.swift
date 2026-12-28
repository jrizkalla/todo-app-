import AppIntents
import Foundation
import SwiftData

// The actions Siri and Shortcuts can take. Each one changes a *single* to-do —
// there is deliberately no bulk edit and no delete here — and each goes
// through `TodoStore`, so a change made by voice follows the same completion,
// filing, recurrence, and undo rules as one made by hand.
//
// Every action returns the to-do it touched, so a Shortcut can chain them:
// add, then schedule, then open.

// MARK: - Add

/// "Add a to-do in TODO."
struct AddTodoIntent: AppIntent {
    static let title: LocalizedStringResource = "Add To-Do"
    static let description = IntentDescription(
        "Adds a to-do. With no date, space, or project it goes to the Inbox.",
        categoryName: "Editing",
        searchKeywords: ["task", "new", "create", "capture", "remind"]
    )

    @Parameter(title: "Title", requestValueDialog: "What’s the to-do?")
    var title: String

    @Parameter(title: "Notes", inputOptions: String.IntentInputOptions(multiline: true))
    var notes: String?

    @Parameter(title: "Scheduled Date", kind: .dateTime)
    var scheduledDate: Date?

    @Parameter(title: "Week")
    var week: TodoWeek?

    @Parameter(title: "Due Date", kind: .dateTime)
    var dueDate: Date?

    @Parameter(title: "Project")
    var project: ProjectEntity?

    @Parameter(title: "Space")
    var space: SpaceEntity?

    /// Whether "call the plumber tomorrow" schedules for tomorrow.
    ///
    /// On by default because Siri has no other way to hear a date: an App
    /// Shortcut phrase cannot carry a free-text title, so Siri asks for the
    /// title on its own and the date arrives inside it. The same parser the
    /// title field's chips use reads it, so it resolves exactly as typing it
    /// in the app would. Off is for a Shortcut that wants the text verbatim.
    @Parameter(title: "Read Date from Title", default: true)
    var readsDateFromTitle: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$title)") {
            \.$notes
            \.$scheduledDate
            \.$week
            \.$dueDate
            \.$project
            \.$space
            \.$readsDateFromTitle
        }
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<TodoEntity> & ProvidesDialog {
        var title = self.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw $title.needsValueError("What’s the to-do?")
        }

        var scheduled = scheduledDate.map {
            (date: $0, hasTime: IntentDates.hasTime($0, explicit: nil))
        }
        var weekSchedule = scheduledDate == nil ? week?.schedule : nil

        if readsDateFromTitle, scheduled == nil, weekSchedule == nil, dueDate == nil,
           let spoken = SpokenSchedule(parsing: title) {
            title = spoken.title
            scheduled = spoken.date
            weekSchedule = spoken.week
        }

        // A project decides its own space: a to-do inside it lives where it
        // does, which is the rule `Todo.move(toParent:)` applies in the app.
        let parent = try project.map { try IntentStore.project($0.id) }
        let home = try parent?.space ?? space.map { try IntentStore.space($0.id) }

        let due = dueDate.map { (date: $0, hasTime: IntentDates.hasTime($0, explicit: nil)) }

        let store = IntentStore.store
        let todo = store.createTodo(
            title: title,
            notes: notes ?? "",
            space: home,
            parent: parent,
            assignedDate: scheduled.map { IntentDates.normalized($0.date, hasTime: $0.hasTime) },
            dueDate: due.map { IntentDates.normalized($0.date, hasTime: $0.hasTime) },
            weekSchedule: weekSchedule
        )
        if scheduled?.hasTime == true || due?.hasTime == true {
            store.update(todo) {
                $0.assignedHasTime = scheduled?.hasTime ?? false
                $0.dueHasTime = due?.hasTime ?? false
            }
        }

        let entity = TodoEntity(todo)
        let place = parent?.title ?? home?.name ?? todo.bucket.label
        var sentence = "Added “\(entity.spokenTitle)” to \(place)"
        if let scheduled {
            sentence += ", scheduled \(IntentDates.spoken(scheduled.date, hasTime: scheduled.hasTime))"
        } else if let weekSchedule {
            sentence += ", planned for \(weekSchedule.label.lowercased())"
        }
        if let due {
            sentence += ", due \(IntentDates.spoken(due.date, hasTime: due.hasTime))"
        }
        return .result(value: entity, dialog: "\(sentence).")
    }
}

/// A date said inside a title — "call the plumber tomorrow at 3" — pulled out
/// of it.
///
/// Only *scheduling* is taken. The parser offers a deadline chip for the same
/// phrase because typing alone cannot say which was meant; the in-app user
/// picks one, and "do it tomorrow" is by far the likelier reading of a spoken
/// to-do. Durations and project names are left in the title, since a number or
/// a word that happens to match is a much more likely false positive in speech
/// than a date.
struct SpokenSchedule {
    var title: String
    var date: (date: Date, hasTime: Bool)?
    var week: WeekSchedule?

    init?(parsing title: String, parser: TitleParser = TitleParser()) {
        for suggestion in parser.suggestions(for: title) {
            let remaining = TitleParser.removing(suggestion, from: title)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // A title that was nothing *but* a date is not a to-do about that
            // date; keep it as said.
            guard !remaining.isEmpty else { continue }

            switch suggestion.kind {
            case .schedule(let date, let hasTime):
                self.title = remaining
                self.date = (date, hasTime)
                return
            case .scheduleWeek(let week):
                self.title = remaining
                self.week = week
                return
            default:
                continue
            }
        }
        return nil
    }
}

// MARK: - Status

/// "Complete *the dentist* in TODO." Also reopens, starts, and cancels.
struct SetTodoStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Set To-Do Status"
    static let description = IntentDescription(
        "Completes, cancels, starts, or reopens a to-do.",
        categoryName: "Editing",
        searchKeywords: ["complete", "done", "finish", "check off", "cancel", "reopen", "start"]
    )

    @Parameter(title: "To-Do", requestValueDialog: "Which to-do?")
    var todo: TodoEntity

    /// Defaults to Completed, which is what "mark it" means nine times in ten
    /// — and what lets the App Shortcut phrase name only the to-do.
    @Parameter(title: "Status", default: .completed)
    var status: TodoStatus

    static var parameterSummary: some ParameterSummary {
        Summary("Mark \(\.$todo) as \(\.$status)")
    }

    init() {}

    init(todo: TodoEntity, status: TodoStatus) {
        self.todo = todo
        self.status = status
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<TodoEntity> & ProvidesDialog {
        let live = try IntentStore.todo(todo.id)
        let store = IntentStore.store
        let target = status.state

        switch store.setState(live, to: target) {
        case .applied:
            break
        case .needsSubtaskConfirmation(let count):
            // The app asks before resolving work the user did not touch, and
            // so does Siri. Saying no throws, which leaves everything as it was.
            let noun = count == 1 ? "subtask" : "subtasks"
            let verb = target == .completed ? "Complete" : "Cancel"
            try await requestConfirmation(
                actionName: .continue,
                dialog: "“\(TodoEntity(live).spokenTitle)” has \(count) unfinished \(noun). \(verb) \(count == 1 ? "it" : "them") too?"
            )
            store.setStateCascading(live, to: target)
        }

        let entity = TodoEntity(live)
        return .result(
            value: entity,
            dialog: "Marked “\(entity.spokenTitle)” as \(target.label.lowercased())."
        )
    }
}

// MARK: - Edit

/// Rename a to-do, or change its notes or duration.
struct EditTodoIntent: AppIntent {
    static let title: LocalizedStringResource = "Edit To-Do"
    static let description = IntentDescription(
        "Renames a to-do, or changes its notes or duration. Anything left empty stays as it is.",
        categoryName: "Editing",
        searchKeywords: ["rename", "notes", "change", "update", "duration"]
    )

    @Parameter(title: "To-Do", requestValueDialog: "Which to-do?")
    var todo: TodoEntity

    @Parameter(title: "New Title")
    var newTitle: String?

    @Parameter(title: "Notes", inputOptions: String.IntentInputOptions(multiline: true))
    var notes: String?

    /// Add to the notes rather than replace them — "add 'bring the receipt' to
    /// the returns to-do" should not erase what was already written.
    @Parameter(title: "Add to Existing Notes", default: true)
    var appendsNotes: Bool

    @Parameter(title: "Duration")
    var duration: Measurement<UnitDuration>?

    static var parameterSummary: some ParameterSummary {
        Summary("Edit \(\.$todo)") {
            \.$newTitle
            \.$notes
            \.$appendsNotes
            \.$duration
        }
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<TodoEntity> & ProvidesDialog {
        let trimmedTitle = newTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)

        guard trimmedTitle?.isEmpty == false || trimmedNotes?.isEmpty == false || duration != nil else {
            throw $newTitle.needsValueError("What should it be called?")
        }

        let live = try IntentStore.todo(todo.id)
        IntentStore.store.update(live) { todo in
            if let trimmedTitle, !trimmedTitle.isEmpty {
                todo.title = trimmedTitle
            }
            if let trimmedNotes, !trimmedNotes.isEmpty {
                let existing = todo.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                todo.notes = appendsNotes && !existing.isEmpty
                    ? existing + "\n\n" + trimmedNotes
                    : trimmedNotes
            }
            if let duration {
                let seconds = duration.converted(to: .seconds).value
                todo.duration = seconds > 0 ? seconds : nil
            }
        }

        let entity = TodoEntity(live)
        return .result(value: entity, dialog: "Updated “\(entity.spokenTitle)”.")
    }
}

// MARK: - Schedule

/// Put a to-do on a day or into a week, or take it off the calendar.
struct ScheduleTodoIntent: AppIntent {
    static let title: LocalizedStringResource = "Schedule To-Do"
    static let description = IntentDescription(
        "Schedules a to-do for a day or a week, or clears its schedule.",
        categoryName: "Editing",
        searchKeywords: ["plan", "date", "reschedule", "postpone", "move", "defer", "unschedule"]
    )

    @Parameter(title: "To-Do", requestValueDialog: "Which to-do?")
    var todo: TodoEntity

    @Parameter(title: "Date", kind: .dateTime, requestValueDialog: "When should it be scheduled?")
    var date: Date?

    /// Whether the date's time of day matters. Left empty, a date at midnight
    /// is a whole day and any other is a time — see `IntentDates.hasTime`.
    @Parameter(title: "Include Time")
    var includesTime: Bool?

    @Parameter(title: "Week")
    var week: TodoWeek?

    /// Clearing has to be asked for. Otherwise a date Siri failed to catch
    /// would quietly unschedule the to-do instead of asking when.
    @Parameter(title: "Clear Schedule", default: false)
    var clears: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Schedule \(\.$todo) for \(\.$date)") {
            \.$includesTime
            \.$week
            \.$clears
        }
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<TodoEntity> & ProvidesDialog {
        let live = try IntentStore.todo(todo.id)
        guard !live.isRecurrenceTemplate else {
            throw TodoIntentError.repeatingSeries(title: TodoEntity(live).spokenTitle)
        }
        let store = IntentStore.store
        let sentence: String

        if let date {
            let hasTime = IntentDates.hasTime(date, explicit: includesTime)
            store.schedule(live, to: IntentDates.normalized(date, hasTime: hasTime), hasTime: hasTime)
            sentence = "Scheduled “\(TodoEntity(live).spokenTitle)” \(IntentDates.spoken(date, hasTime: hasTime))."
        } else if let week {
            store.schedule(live, forWeek: week.schedule)
            sentence = "Planned “\(TodoEntity(live).spokenTitle)” for \(week.schedule.label.lowercased())."
        } else if clears {
            store.unschedule(live)
            sentence = "Cleared the schedule for “\(TodoEntity(live).spokenTitle)”."
        } else {
            throw $date.needsValueError("When should it be scheduled?")
        }

        return .result(value: TodoEntity(live), dialog: "\(sentence)")
    }
}

/// Set or clear a to-do's deadline.
///
/// Separate from scheduling because the app keeps them separate: when the work
/// is planned and when it is owed are two different facts.
struct SetTodoDueDateIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Due Date"
    static let description = IntentDescription(
        "Sets or clears a to-do’s deadline.",
        categoryName: "Editing",
        searchKeywords: ["deadline", "due", "by"]
    )

    @Parameter(title: "To-Do", requestValueDialog: "Which to-do?")
    var todo: TodoEntity

    @Parameter(title: "Due Date", kind: .dateTime, requestValueDialog: "When is it due?")
    var dueDate: Date?

    @Parameter(title: "Include Time")
    var includesTime: Bool?

    @Parameter(title: "Clear Due Date", default: false)
    var clears: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Set the due date of \(\.$todo) to \(\.$dueDate)") {
            \.$includesTime
            \.$clears
        }
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<TodoEntity> & ProvidesDialog {
        let live = try IntentStore.todo(todo.id)
        guard !live.isRecurrenceTemplate else {
            throw TodoIntentError.repeatingSeries(title: TodoEntity(live).spokenTitle)
        }

        let sentence: String
        // First, so an explicit clear wins over a date still filled in on the
        // shortcut rather than setting the deadline it was asked to remove.
        if clears {
            IntentStore.store.update(live) {
                $0.dueDate = nil
                $0.dueHasTime = false
            }
            sentence = "Cleared the due date for “\(TodoEntity(live).spokenTitle)”."
        } else if let dueDate {
            let hasTime = IntentDates.hasTime(dueDate, explicit: includesTime)
            IntentStore.store.update(live) {
                $0.dueDate = IntentDates.normalized(dueDate, hasTime: hasTime)
                $0.dueHasTime = hasTime
            }
            sentence = "“\(TodoEntity(live).spokenTitle)” is due \(IntentDates.spoken(dueDate, hasTime: hasTime))."
        } else {
            throw $dueDate.needsValueError("When is it due?")
        }

        return .result(value: TodoEntity(live), dialog: "\(sentence)")
    }
}

// MARK: - Move

/// File a to-do into a project or space, or back out to the top level.
struct MoveTodoIntent: AppIntent {
    static let title: LocalizedStringResource = "Move To-Do"
    static let description = IntentDescription(
        "Moves a to-do into a project or space, or out to the Inbox.",
        categoryName: "Editing",
        searchKeywords: ["file", "project", "space", "inbox", "organize"]
    )

    @Parameter(title: "To-Do", requestValueDialog: "Which to-do?")
    var todo: TodoEntity

    @Parameter(title: "Project")
    var project: ProjectEntity?

    @Parameter(title: "Space")
    var space: SpaceEntity?

    /// Out of any project or space. It lands in the Inbox, or in Anytime when
    /// it already has a date — the same refiling the app does.
    @Parameter(title: "Move to Inbox", default: false)
    var toInbox: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Move \(\.$todo)") {
            \.$project
            \.$space
            \.$toInbox
        }
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<TodoEntity> & ProvidesDialog {
        let live = try IntentStore.todo(todo.id)
        let store = IntentStore.store
        let name = TodoEntity(live).spokenTitle
        let place: String

        if let project {
            let destination = try IntentStore.project(project.id)
            if live.parent?.uuid != destination.uuid {
                guard destination.canAdopt(live) else {
                    throw TodoIntentError.cannotMove(title: name, into: destination.title)
                }
                store.move(live, toParent: destination)
            }
            place = destination.title
        } else if let space {
            let destination = try IntentStore.space(space.id)
            store.move(live, toSpace: destination)
            place = destination.name
        } else if toInbox {
            if live.parent != nil {
                store.move(live, toParent: nil)
            }
            store.move(live, toSpace: nil)
            place = live.bucket.label
        } else {
            throw $project.needsValueError("Which project or space?")
        }

        return .result(value: TodoEntity(live), dialog: "Moved “\(name)” to \(place).")
    }
}

// MARK: - Read

/// "What's on my Today list in TODO?"
///
/// The same rows the app's list shows — same Focus filtering, same rules for
/// overdue work and finished items — so Siri and the screen agree.
struct GetTodosIntent: AppIntent {
    static let title: LocalizedStringResource = "Get To-Dos"
    static let description = IntentDescription(
        "Gets the to-dos in a list, space, or project.",
        categoryName: "Lists",
        searchKeywords: ["today", "inbox", "list", "show", "what", "overdue", "agenda"]
    )

    /// Ignored when a project or space is given. Empty means Today.
    @Parameter(title: "List")
    var list: TodoList?

    @Parameter(title: "Space")
    var space: SpaceEntity?

    @Parameter(title: "Project")
    var project: ProjectEntity?

    /// Narrows to to-dos whose title or notes contain this.
    @Parameter(title: "Containing")
    var search: String?

    @Parameter(title: "Include Completed", default: false)
    var includesResolved: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Get to-dos in \(\.$list)") {
            \.$space
            \.$project
            \.$search
            \.$includesResolved
        }
    }

    init() {}

    init(list: TodoList) {
        self.list = list
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[TodoEntity]> & ProvidesDialog {
        let context = IntentStore.context
        var todos: [Todo]
        let place: String

        if let project {
            let live = try IntentStore.project(project.id)
            todos = TodoQueries.todos(for: .project(live.uuid), in: context, includeResolved: includesResolved)
            place = live.title
        } else if let space {
            let live = try IntentStore.space(space.id)
            todos = TodoQueries.todos(for: .space(live.uuid), in: context, includeResolved: includesResolved)
            place = live.name
        } else {
            let list = self.list ?? .today
            if let destination = list.destination {
                todos = TodoQueries.todos(for: destination, in: context, includeResolved: includesResolved)
            } else {
                todos = TodoQueries.overdue(in: context)
            }
            place = list.label
        }

        if let search = search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            todos = todos.filter {
                $0.title.localizedStandardContains(search) || $0.notes.localizedStandardContains(search)
            }
        }

        let now = Date()
        let entities = todos.map { TodoEntity($0, now: now) }
        return .result(value: entities, dialog: "\(Self.summary(of: entities, in: place))")
    }

    /// "3 to-dos in Today: Call the bank, Buy milk, and Pay rent."
    ///
    /// Names the first few rather than all: Siri reads this aloud, and the
    /// full list is in the result for anything that wants it.
    static func summary(of entities: [TodoEntity], in place: String, spokenLimit: Int = 5) -> String {
        guard !entities.isEmpty else { return "Nothing in \(place)." }

        let count = entities.count == 1 ? "1 to-do" : "\(entities.count) to-dos"
        var names = entities.prefix(spokenLimit).map(\.spokenTitle)
        if entities.count > spokenLimit {
            names.append("\(entities.count - spokenLimit) more")
        }
        return "\(count) in \(place): \(names.formatted(.list(type: .and)))."
    }
}

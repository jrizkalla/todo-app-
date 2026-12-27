import Foundation

/// One run of rows under a shared header, or the whole list when ungrouped.
struct ListSection: Identifiable {
    /// Stable across redraws, so SwiftUI animates rows between sections
    /// rather than rebuilding them.
    let id: String
    /// `nil` for the single section of an ungrouped list, which draws no
    /// header.
    let title: String?
    var symbolName: String?
    var colorHex: String?
    /// The list the header names, for a section that stands for a project or
    /// a space. `nil` for headers that are not a place, such as "Scheduled".
    var destination: ListDestination?
    var todos: [Todo]
}

/// Orders a list's rows and splits them into sections, per its
/// `ListViewOptions`.
///
/// Runs over the rows a destination has already filtered, so it decides only
/// *where* rows go, never *whether* they show. Kept out of the view so the
/// rules are testable.
///
/// Two rules hold under every option:
///
/// - Resolved rows go to the bottom of the list. Grouped, they are pulled out
///   of their groups into one trailing "Completed" section, rather than
///   sinking to the bottom of each group — otherwise finished work would sit
///   between one group's open rows and the next's.
/// - Ties fall back to manual order, so rows the chosen sort cannot tell apart
///   keep the order the user put them in.
@MainActor
enum ListArrangement {

    static let completedSectionID = "completed"

    /// Arrange `todos` into the sections to draw, in order.
    ///
    /// Concatenating the sections' rows gives the list's row order, which is
    /// what the cursor and the selection walk — so callers must derive the
    /// flat order from this rather than sorting separately.
    static func sections(
        _ todos: [Todo],
        sort: ListSort,
        grouping: ListGrouping,
        dateScope: ListDateScope = .undated,
        calendar: Calendar = .current
    ) -> [ListSection] {
        let ordered = sorted(todos, by: sort, calendar: calendar)

        guard grouping != .none else {
            return ordered.isEmpty ? [] : [ListSection(id: "all", title: nil, todos: ordered)]
        }

        let open = ordered.filter { !$0.state.isResolved }
        let resolved = ordered.filter { $0.state.isResolved }

        var result: [ListSection]
        switch grouping {
        case .none: result = []
        case .place: result = placeSections(open)
        case .schedule: result = scheduleSections(open, dateScope: dateScope)
        }

        if !resolved.isEmpty {
            result.append(ListSection(
                id: completedSectionID,
                title: "Completed",
                symbolName: "checkmark.circle",
                todos: resolved
            ))
        }
        return result
    }

    // MARK: Sorting

    static func sorted(_ todos: [Todo], by sort: ListSort, calendar: Calendar = .current) -> [Todo] {
        switch sort {
        case .manual: todos.sorted(by: manualOrder)
        case .timed: todos.sorted { timedOrder($0, $1, calendar: calendar) }
        }
    }

    /// Open before resolved, then the user's arrangement, then creation.
    static func manualOrder(_ a: Todo, _ b: Todo) -> Bool {
        if a.state.isResolved != b.state.isResolved { return !a.state.isResolved }
        if a.sortIndex != b.sortIndex { return a.sortIndex < b.sortIndex }
        return a.createdAt < b.createdAt
    }

    /// Open before resolved, then scheduled before unscheduled, then by when.
    ///
    /// "Scheduled" means assigned a day — the field the day lists and the
    /// calendar place work by. A due date is a deadline rather than a time to
    /// act, and a week is not a time at all, so neither counts.
    ///
    /// A row with a day but no time sits at the start of that day, ahead of
    /// that day's timed rows, the way a calendar puts all-day events above the
    /// hours.
    static func timedOrder(_ a: Todo, _ b: Todo, calendar: Calendar = .current) -> Bool {
        if a.state.isResolved != b.state.isResolved { return !a.state.isResolved }

        switch (scheduledInstant(of: a, calendar: calendar), scheduledInstant(of: b, calendar: calendar)) {
        case let (x?, y?):
            if x != y { return x < y }
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): break
        }
        return manualOrder(a, b)
    }

    private static func scheduledInstant(of todo: Todo, calendar: Calendar) -> Date? {
        guard let date = todo.assignedDate else { return nil }
        return todo.assignedHasTime ? date : calendar.startOfDay(for: date)
    }

    // MARK: Grouping

    /// One section per project, and per space for rows in no project.
    ///
    /// Sections follow the sidebar: rows in no space first, then each space
    /// in its order, its loose rows ahead of its projects. A project row is
    /// grouped with its *space*: it is an item in that space, not part of its
    /// own contents.
    private static func placeSections(_ todos: [Todo]) -> [ListSection] {
        var sections: [String: ListSection] = [:]
        var rank: [String: (Int, Int, Int)] = [:]

        for todo in todos {
            let project = owningProject(of: todo)
            let space = project?.space ?? todo.space
            let spaceRank = space.map { $0.sortIndex } ?? Int.min

            let id: String
            let make: () -> ListSection
            let order: (Int, Int, Int)

            if let project {
                id = "project:\(project.uuid.uuidString)"
                order = (spaceRank, 1, project.sortIndex)
                make = {
                    ListSection(
                        id: id,
                        title: project.title.isEmpty ? "Untitled Project" : project.title,
                        symbolName: "list.bullet",
                        colorHex: project.resolvedColorHex,
                        destination: .project(project.uuid),
                        todos: []
                    )
                }
            } else if let space {
                id = "space:\(space.uuid.uuidString)"
                order = (spaceRank, 0, 0)
                make = {
                    ListSection(
                        id: id,
                        title: space.name.isEmpty ? "Untitled Space" : space.name,
                        symbolName: space.symbolName,
                        colorHex: space.colorHex,
                        destination: .space(space.uuid),
                        todos: []
                    )
                }
            } else {
                id = "nospace"
                order = (Int.min, 0, 0)
                make = { ListSection(id: id, title: "No Space", symbolName: "tray", todos: []) }
            }

            if sections[id] == nil {
                sections[id] = make()
                rank[id] = order
            }
            sections[id]?.todos.append(todo)
        }

        // Ties — two spaces or projects sharing a sort index — fall back to
        // the id so the order is at least stable between redraws.
        return sections.values.sorted { a, b in
            let ra = rank[a.id]!, rb = rank[b.id]!
            if ra != rb { return ra < rb }
            return a.id < b.id
        }
    }

    /// The nearest project above `todo`, if any. A project is never its own
    /// owner — see `placeSections`.
    static func owningProject(of todo: Todo) -> Todo? {
        todo.ancestors.first { $0.isProject }
    }

    /// Scheduled rows, then unscheduled ones, where "scheduled" depends on
    /// the kind of list — see `ListDateScope`.
    private static func scheduleSections(
        _ todos: [Todo],
        dateScope: ListDateScope
    ) -> [ListSection] {
        let scheduled = todos.filter { dateScope.isScheduled($0) }
        let unscheduled = todos.filter { !dateScope.isScheduled($0) }

        var result: [ListSection] = []
        if !scheduled.isEmpty {
            result.append(ListSection(
                id: "scheduled", title: "Scheduled", symbolName: "calendar", todos: scheduled
            ))
        }
        if !unscheduled.isEmpty {
            result.append(ListSection(
                id: "unscheduled", title: "Unscheduled", symbolName: "tray", todos: unscheduled
            ))
        }
        return result
    }
}

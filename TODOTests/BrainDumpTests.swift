import Testing
import Foundation
import SwiftData
@testable import TODO

/// The parts of Brain Dump that do not need a microphone or the language model:
/// turning the model's phrases into dates and lists, keeping the staged list
/// steady while the model re-reads the brain dump, and adding what was staged.
@MainActor
struct BrainDumpTests {

    // Wednesday 16 December 2026, 10:00.
    private let now = Calendar.current.date(
        from: DateComponents(year: 2026, month: 12, day: 16, hour: 10)
    )!
    private var calendar: Calendar { Calendar.current }

    private let work = UUID()
    private let groceries = UUID()
    private let home = UUID()

    private var resolver: BrainDumpResolver {
        BrainDumpResolver(
            projects: [.init(id: work, name: "Work"), .init(id: groceries, name: "Groceries")],
            spaces: [.init(id: home, name: "Home")],
            now: now,
            calendar: calendar
        )
    }

    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
    }

    // MARK: Resolving

    @Test func copiesTheTitleTidied() {
        let todo = resolver.resolve(BrainDumpProposal(title: "  buy milk. "))
        #expect(todo.title == "Buy milk")
    }

    @Test func readsWhenAsASchedule() {
        #expect(resolver.resolve(BrainDumpProposal(title: "a", when: "tomorrow")).schedule == .day(day(1), hasTime: false))
        #expect(resolver.resolve(BrainDumpProposal(title: "a", when: "next week")).schedule == .week(.nextWeek))
        #expect(resolver.resolve(BrainDumpProposal(title: "a", when: "someday")).schedule == .anytime)
        #expect(resolver.resolve(BrainDumpProposal(title: "a", when: "this weekend")).schedule == .day(day(3), hasTime: false))
        #expect(resolver.resolve(BrainDumpProposal(title: "a", when: "next weekend")).schedule == .day(day(10), hasTime: false))
        #expect(resolver.resolve(BrainDumpProposal(title: "a", deadline: "by the weekend")).deadline == .init(date: day(4), hasTime: false))
        #expect(resolver.resolve(BrainDumpProposal(title: "a", when: "none")).schedule == .none)
        #expect(resolver.resolve(BrainDumpProposal(title: "a")).schedule == .none)
    }

    @Test func keepsATimeOfDay() throws {
        let schedule = resolver.resolve(BrainDumpProposal(title: "a", when: "tomorrow at 3pm")).schedule
        guard case .day(let date, let hasTime) = schedule else {
            Issue.record("Expected a day, got \(schedule)")
            return
        }
        #expect(hasTime)
        #expect(calendar.component(.hour, from: date) == 15)
        #expect(calendar.isDate(date, inSameDayAs: day(1)))
    }

    @Test func readsDeadlineSeparately() {
        let todo = resolver.resolve(BrainDumpProposal(title: "a", when: "today", deadline: "tomorrow"))
        #expect(todo.schedule == .day(day(0), hasTime: false))
        #expect(todo.deadline == StagedTodo.Moment(date: day(1), hasTime: false))
    }

    /// "Due next week" is as late as the phrase allows: the week's last day.
    @Test func aWeekDeadlineIsTheWeeksLastDay() throws {
        let deadline = try #require(resolver.deadline(from: "next week"))
        let start = WeekMath.anchor(for: .nextWeek, now: now, calendar: calendar)
        #expect(deadline.date == calendar.date(byAdding: .day, value: 6, to: start))
    }

    @Test func matchesListsLoosely() {
        #expect(resolver.home(named: "Work") == .project(work, name: "Work"))
        #expect(resolver.home(named: "my groceries list") == .project(groceries, name: "Groceries"))
        #expect(resolver.home(named: "the home area") == .space(home, name: "Home"))
        #expect(resolver.home(named: "Groceris") == .project(groceries, name: "Groceries"))
        #expect(resolver.home(named: "Gym") == nil)
        #expect(resolver.home(named: "none") == nil)
    }

    /// "Remind me at 5" about something planned for tomorrow means tomorrow
    /// at 5, not today.
    @Test func aBareAlertTimeLandsOnThePlannedDay() throws {
        let todo = resolver.resolve(BrainDumpProposal(title: "a", when: "tomorrow", remindAt: "5pm"))
        let alert = try #require(todo.alert)
        #expect(calendar.isDate(alert, inSameDayAs: day(1)))
        #expect(calendar.component(.hour, from: alert) == 17)
    }

    @Test func readsDurationAndRepeat() {
        let todo = resolver.resolve(BrainDumpProposal(
            title: "Run",
            when: "tomorrow",
            deadline: "friday",
            minutes: 45,
            repeats: .init(frequency: .weekly, interval: 1, weekdays: [2, 4])
        ))
        #expect(todo.duration == TimeInterval(45 * 60))
        #expect(todo.recurrence?.frequency == .weekly)
        #expect(todo.recurrence?.weekdays == [2, 4])
        // A series has no deadline of its own, so none is promised.
        #expect(todo.deadline == nil)
    }

    /// The model copied "Finish the slides" and "Buy dog food" out of its
    /// instructions' example into a brain dump that began like the example.
    @Test func aToDoNobodySaidIsDropped() {
        var resolver = resolver
        resolver.transcript = "Email Sam about the offsite. Book a haircut on Friday."
        var stage = BrainDumpStage()
        stage.absorb(
            [
                BrainDumpProposal(title: "Email Sam about the offsite", said: "Email Sam about the offsite"),
                BrainDumpProposal(title: "Book a haircut", said: "Book a haircut on Friday", when: "Friday"),
                BrainDumpProposal(title: "Finish the slides", said: "the slides for work are due Monday", deadline: "Monday"),
                BrainDumpProposal(title: "Buy dog food", said: "and dog food"),
            ],
            isComplete: true,
            resolver: resolver
        )
        #expect(stage.items.map(\.title) == ["Email Sam about the offsite", "Book a haircut"])
    }

    /// A reworded title is kept when what it copied was said.
    @Test func aRewordedToDoIsKept() {
        var resolver = resolver
        resolver.transcript = "oh and I need to pick up some food for the party"
        #expect(resolver.isHeard(BrainDumpProposal(title: "Buy groceries", said: "pick up some food for the party")))
        #expect(resolver.isHeard(BrainDumpProposal(title: "Buy groceries for the party")))
        #expect(!resolver.isHeard(BrainDumpProposal(title: "Buy groceries")))
    }

    /// "Eggs and bread" written as one entry must not hand every later to-do
    /// its neighbour's details.
    @Test func detailsFollowWhatTheySay() {
        let titles = ["Pay the electricity bill", "Take out the recycling", "Buy eggs", "Buy bread", "Text Alex about dinner"]
        let saids: [String?] = ["pay the electricity bill by the 20th", "take out the recycling", "eggs and bread", "text Alex about dinner tomorrow night"]
        #expect(BrainDumpText.align(saids: saids, to: titles) == [0, 1, 2, 4])
        // With nothing to go on, in order.
        #expect(BrainDumpText.align(saids: [nil, "", "zzz"], to: ["A thing", "B thing"]) == [0, 1, nil])
    }

    @Test func theRestOfTheSentenceCounts() {
        var resolver = resolver
        resolver.transcript = "Email Sam about the offsite. Book a haircut on Friday."
        let haircut = resolver.resolve(BrainDumpProposal(title: "Book a haircut", said: "Book a haircut", when: "Friday"))
        #expect(haircut.schedule == .day(day(2), hasTime: false))
        let email = resolver.resolve(BrainDumpProposal(title: "Email Sam", said: "Email Sam about the offsite", when: "Friday"))
        #expect(email.schedule == .none)
    }

    // MARK: Placement

    /// Opened over a list, a to-do that names none of its own goes there —
    /// what tapping + in that list used to create.
    @Test func aToDoWithoutAListTakesTheListOnScreen() {
        var resolver = resolver
        resolver.placement = .init(home: .project(work, name: "Work"))
        #expect(resolver.resolve(BrainDumpProposal(title: "Draft the memo")).home == .project(work, name: "Work"))
        // The words win.
        let named = resolver.resolve(BrainDumpProposal(title: "Fix the faucet", list: "home"))
        #expect(named.home == .space(home, name: "Home"))
    }

    @Test func aToDoWithoutADateTakesTheDayOnScreen() {
        var resolver = resolver
        resolver.placement = BrainDumpResolver.Placement(.today, calendar: calendar, now: now) { _ in nil } spaceName: { _ in nil }
        #expect(resolver.resolve(BrainDumpProposal(title: "a")).schedule == .day(day(0), hasTime: false))
        #expect(resolver.resolve(BrainDumpProposal(title: "a", when: "tomorrow")).schedule == .day(day(1), hasTime: false))
    }

    @Test func placementFollowsTheList() {
        func placement(_ destination: ListDestination) -> BrainDumpResolver.Placement? {
            BrainDumpResolver.Placement(destination, calendar: calendar, now: now) { _ in "Work" } spaceName: { _ in "Home" }
        }
        #expect(placement(.inbox) == nil)
        #expect(placement(.recentlyAdded) == nil)
        #expect(placement(.thisWeek)?.schedule == .week(.thisWeek))
        #expect(placement(.anytime)?.schedule == .anytime)
        #expect(placement(.day(day(5)))?.schedule == .day(day(5), hasTime: false))
        #expect(placement(.space(home))?.home == .space(home, name: "Home"))
        // A project that is gone places nothing.
        let gone = BrainDumpResolver.Placement(.project(UUID()), calendar: calendar) { _ in nil } spaceName: { _ in nil }
        #expect(gone == nil)
    }

    // MARK: Opening from outside the app

    @Test func aBrainDumpRequestIsTakenOnce() throws {
        let defaults = try #require(UserDefaults(suiteName: "BrainDumpTests.\(UUID())"))
        PendingBrainDump.set(.typing, now: now, in: defaults)
        #expect(PendingBrainDump.take(now: now.addingTimeInterval(5), from: defaults) == .typing)
        #expect(PendingBrainDump.take(now: now.addingTimeInterval(6), from: defaults) == nil)
    }

    /// A press from the Lock Screen that was never unlocked should not open
    /// Brain Dump the next time the app is opened for something else.
    @Test func aStaleBrainDumpRequestIsDropped() throws {
        let defaults = try #require(UserDefaults(suiteName: "BrainDumpTests.\(UUID())"))
        PendingBrainDump.set(.listening, now: now, in: defaults)
        #expect(PendingBrainDump.take(now: now.addingTimeInterval(60 * 60), from: defaults) == nil)
        #expect(defaults.object(forKey: PendingBrainDump.key) == nil)
    }

    // MARK: Staging

    private func staged(_ titles: [String], complete: Bool = true, into stage: inout BrainDumpStage) {
        stage.absorb(titles.map { BrainDumpProposal(title: $0) }, isComplete: complete, resolver: resolver)
    }

    @Test func aRereadingKeepsRowIdentity() {
        var stage = BrainDumpStage()
        staged(["Call the dentist", "Buy milk"], into: &stage)
        let ids = stage.items.map(\.id)

        stage.absorb(
            [BrainDumpProposal(title: "Call the dentist", when: "thursday"), BrainDumpProposal(title: "Buy milk")],
            isComplete: true,
            resolver: resolver
        )

        #expect(stage.items.map(\.id) == ids)
        #expect(stage.items[0].schedule != .none)
    }

    /// While a reading streams in, rows it has not reached stay put, and the
    /// row being written keeps the fields it has not reached.
    @Test func aStreamingReadingDoesNotBlink() {
        var stage = BrainDumpStage()
        stage.absorb(
            [BrainDumpProposal(title: "Call the dentist", when: "thursday"), BrainDumpProposal(title: "Buy milk")],
            isComplete: true,
            resolver: resolver
        )
        let before = stage.items

        // The new reading has only got as far as "Call th".
        staged(["Call th"], complete: false, into: &stage)

        #expect(stage.items.map(\.id) == before.map(\.id))
        #expect(stage.items[0].title == "Call the dentist")
        #expect(stage.items[0].schedule == before[0].schedule)
    }

    @Test func aNewRowAppearsAsADraftWhileWritten() {
        var stage = BrainDumpStage()
        staged(["Buy milk", "Walk the d"], complete: false, into: &stage)
        #expect(stage.items.map(\.title) == ["Buy milk", "Walk the d"])
        #expect(stage.items.last?.isDraft == true)

        staged(["Buy milk", "Walk the dog"], into: &stage)
        #expect(stage.items.last?.isDraft == false)
        #expect(stage.items.last?.title == "Walk the dog")
    }

    /// The model writes every title before any details, so for most of a
    /// reading the rows have titles and nothing else. They keep the details
    /// the last reading gave them until this one gets to theirs.
    @Test func rowsKeepTheirDetailsUntilTheNewOnesArrive() {
        var stage = BrainDumpStage()
        stage.absorb(
            [BrainDumpProposal(title: "Call the dentist", when: "thursday"), BrainDumpProposal(title: "Buy milk", list: "groceries")],
            isComplete: true,
            resolver: resolver
        )
        let before = stage.items

        // Every title is in, and the first to-do's details are done.
        stage.absorb(
            [BrainDumpProposal(title: "Call the dentist", when: "friday"), BrainDumpProposal(title: "Buy milk"), BrainDumpProposal(title: "Walk the dog")],
            settled: 1,
            titlesComplete: true,
            resolver: resolver
        )

        #expect(Array(stage.items.map(\.id).prefix(2)) == before.map(\.id))
        #expect(stage.items[0].schedule == .day(day(2), hasTime: false))
        #expect(stage.items[1].home == before[1].home)
        #expect(stage.items[2].isDraft)
    }

    /// Words before the to-do in its sentence count as said about it.
    @Test func theSentenceLeadInCounts() {
        var resolver = resolver
        resolver.transcript = "Call mom. So for home I need to fix the faucet, and then the gutters."
        let faucet = resolver.resolve(BrainDumpProposal(title: "Fix the faucet", said: "fix the faucet", list: "Home"))
        #expect(faucet.home == .space(home, name: "Home"))
        let mom = resolver.resolve(BrainDumpProposal(title: "Call mom", said: "Call mom", list: "Home"))
        #expect(mom.home == nil)
    }

    /// "Every Monday and Wednesday" is not every 2 weeks unless they said so.
    @Test func anIntervalNeedsToHaveBeenSaid() {
        let weekly = resolver.resolve(BrainDumpProposal(
            title: "Run", said: "run every monday and wednesday",
            repeats: .init(frequency: .weekly, interval: 2, weekdays: [2, 4])
        ))
        #expect(weekly.recurrence?.interval == 1)
        let fortnightly = resolver.resolve(BrainDumpProposal(
            title: "Recycling", said: "every other friday take out the recycling",
            repeats: .init(frequency: .weekly, interval: 2, weekdays: [6])
        ))
        #expect(fortnightly.recurrence?.interval == 2)
    }

    @Test func readsDeadlinesWithTheirLeadingWords() {
        // The 20th of this month, four days on.
        #expect(resolver.resolve(BrainDumpProposal(title: "a", deadline: "by the 20th")).deadline == .init(date: day(4), hasTime: false))
        // A "when" that is really a deadline is moved over.
        let bill = resolver.resolve(BrainDumpProposal(title: "a", when: "by Friday"))
        #expect(bill.schedule == .none)
        #expect(bill.deadline == .init(date: day(2), hasTime: false))
    }

    @Test func readsRepeatsFromTheWords() {
        #expect(resolver.repeats(in: "every other Friday") == .init(frequency: .weekly, interval: 2, weekdays: [6]))
        #expect(resolver.repeats(in: "every Monday and Wednesday") == .init(frequency: .weekly, weekdays: [2, 4]))
        #expect(resolver.repeats(in: "on Tuesdays") == .init(frequency: .weekly, weekdays: [3]))
        #expect(resolver.repeats(in: "every 3 months") == .init(frequency: .monthly, interval: 3))
        #expect(resolver.repeats(in: "every day") == .init(frequency: .daily))
        #expect(resolver.repeats(in: "Friday") == nil)

        let recycling = resolver.resolve(BrainDumpProposal(title: "Recycling", said: "every other Friday take out the recycling", when: "every other Friday"))
        #expect(recycling.recurrence?.interval == 2)
        #expect(recycling.recurrence?.weekdays == [6])
    }

    /// The model sets a reminder on anything with a time; one is only kept
    /// when they asked to be reminded.
    @Test func aReminderNeedsToHaveBeenAskedFor() {
        let dinner = resolver.resolve(BrainDumpProposal(
            title: "Text Alex", said: "text Alex about dinner tomorrow night", when: "tomorrow", remindAt: "tomorrow night"
        ))
        #expect(dinner.alert == nil)
        let trash = resolver.resolve(BrainDumpProposal(
            title: "Take out the trash", said: "remind me at 6pm to take out the trash", when: "today", remindAt: "6pm"
        ))
        #expect(trash.alert != nil)
    }

    /// The model pins one to-do's details onto the next.
    @Test func notesNeedToHaveBeenSaid() {
        let milk = resolver.resolve(BrainDumpProposal(title: "Pick up milk", said: "pick up milk", notes: "about 30 minutes"))
        #expect(milk.notes.isEmpty)
        let faucet = resolver.resolve(BrainDumpProposal(
            title: "Fix the faucet", said: "fix the faucet, the one in the upstairs bathroom", notes: "The one in the upstairs bathroom"
        ))
        #expect(faucet.notes == "The one in the upstairs bathroom")
    }

    /// The model hands a repeat to the to-do next to the one that repeats.
    @Test func aRepeatNeedsToHaveBeenSaid() {
        let dentist = resolver.resolve(BrainDumpProposal(
            title: "Call the dentist", said: "call the dentist on thursday", when: "thursday",
            repeats: .init(frequency: .weekly, weekdays: [2, 4])
        ))
        #expect(dentist.recurrence == nil)
    }

    /// The model reaches for "someday" when nobody said when; the row is
    /// only filed to Anytime if they said something like it.
    @Test func anytimeNeedsToHaveBeenSaid() {
        let unsaid = resolver.resolve(BrainDumpProposal(title: "Water the plants", said: "water the plants", when: "someday"))
        #expect(unsaid.schedule == .none)
        let said = resolver.resolve(BrainDumpProposal(title: "Learn piano", said: "learn the piano at some point", when: "someday"))
        #expect(said.schedule == .anytime)
    }

    /// A correction that drops a to-do takes the row away once the reading
    /// that dropped it finishes.
    @Test func aCancelledTodoLeavesWhenTheReadingFinishes() {
        var stage = BrainDumpStage()
        staged(["Buy milk", "Email Sam", "Walk the dog"], into: &stage)
        staged(["Buy milk", "Walk the dog"], into: &stage)
        #expect(stage.items.map(\.title) == ["Buy milk", "Walk the dog"])
    }

    /// The words are still in the brain dump, so every later reading proposes a
    /// removed row again; it has to stay removed.
    @Test func aRemovedRowStaysRemoved() throws {
        var stage = BrainDumpStage()
        staged(["Buy milk", "Walk the dog"], into: &stage)
        let milk = try #require(stage.items.first)

        stage.remove(milk.id)
        staged(["Buy milk.", "Walk the dog", "Call Mom"], into: &stage)
        staged(["Buy mi"], complete: false, into: &stage)

        #expect(!stage.items.contains { $0.title.hasPrefix("Buy") })
    }

    /// A re-reading can word a removed to-do differently.
    @Test func aRemovedRowStaysRemovedWhenReworded() throws {
        var stage = BrainDumpStage()
        staged(["Buy milk", "Walk the dog"], into: &stage)
        stage.remove(try #require(stage.items.first).id)

        staged(["Buy some milk", "Walk the dog"], into: &stage)
        #expect(stage.items.map(\.title) == ["Walk the dog"])
    }

    @Test func removingOneTodoDoesNotHideALookalike() throws {
        var stage = BrainDumpStage()
        staged(["Call Mom"], into: &stage)
        stage.remove(try #require(stage.items.first).id)

        staged(["Call Mom", "Call Tom"], into: &stage)
        #expect(stage.items.map(\.title) == ["Call Tom"])
    }

    // MARK: Adding

    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer.appContainer(inMemory: true)
        return ModelContext(container)
    }

    @Test func addsEveryStagedTodoWhereItBelongs() throws {
        let context = try makeContext()
        let store = TodoStore(context: context)
        let project = store.createTodo(title: "Work", isProject: true)

        let items = [
            StagedTodo(id: UUID(), title: "Buy milk"),
            StagedTodo(
                id: UUID(), title: "Report", schedule: .day(day(1), hasTime: true),
                deadline: .init(date: day(2), hasTime: false),
                home: .project(project.uuid, name: "Work"), duration: 1800
            ),
            StagedTodo(id: UUID(), title: "Learn piano", schedule: .anytime),
            StagedTodo(id: UUID(), title: "Plan trip", schedule: .week(.nextWeek)),
        ]
        let created = store.create(staged: items)

        #expect(created.map(\.title) == ["Buy milk", "Report", "Learn piano", "Plan trip"])
        #expect(created[0].bucket == .inbox)
        #expect(created[1].parent?.uuid == project.uuid)
        #expect(created[1].assignedDate == day(1))
        #expect(created[1].assignedHasTime)
        #expect(created[1].dueDate == day(2))
        #expect(created[1].duration == 1800)
        #expect(created[2].bucket == .anytime)
        #expect(created[2].assignedDate == nil)
        #expect(created[3].weekAnchor != nil)
    }

    @Test func oneUndoTakesBackEverythingAdded() throws {
        UndoStack.shared.reset()
        defer { UndoStack.shared.reset() }
        let context = try makeContext()
        let store = TodoStore(context: context)

        let created = store.create(staged: [
            StagedTodo(id: UUID(), title: "One"),
            StagedTodo(id: UUID(), title: "Two"),
        ])
        #expect(UndoStack.shared.undoActionName == "Add 2 To-Dos")
        #expect(UndoStack.shared.toast?.created == created.map(\.uuid))

        UndoStack.shared.undo(in: context)
        for todo in created {
            #expect(TodoQueries.todo(uuid: todo.uuid, in: context) == nil)
        }

        UndoStack.shared.redo(in: context)
        let titles = try context.fetch(FetchDescriptor<Todo>()).map(\.title).sorted()
        #expect(titles == ["One", "Two"])
    }
}

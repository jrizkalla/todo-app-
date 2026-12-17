import Foundation
import FoundationModels
import OSLog

/// Reads a brain dump with the on-device language model and proposes the to-dos
/// in it.
///
/// Every reading starts from the whole transcript in a fresh session. That
/// costs more than feeding the model only the new words, but it is the only
/// way a small model reliably applies "actually, make that Thursday" to a
/// to-do it proposed a minute ago: it never has to edit its own earlier
/// answer, only answer again. `BrainDumpStage` makes the repeated answers look
/// like one list being edited.
///
/// Greedy sampling, so the same words read the same way twice and rows do
/// not reshuffle between readings for no reason.
@MainActor
final class BrainDumpInterpreter {
    enum Readiness: Equatable {
        case ready
        case unavailable(String)
    }

    private let model = SystemLanguageModel.default

    var readiness: Readiness {
        switch model.availability {
        case .available:
            return .ready
        case .unavailable(.deviceNotEligible):
            return .unavailable("Brain Dump needs Apple Intelligence, which this device doesn't support. You can still see what you said.")
        case .unavailable(.appleIntelligenceNotEnabled):
            return .unavailable("Turn on Apple Intelligence in Settings to turn your brain dump into to-dos.")
        case .unavailable(.modelNotReady):
            return .unavailable("Apple Intelligence is still getting ready. Try again in a little while.")
        @unknown default:
            return .unavailable("Apple Intelligence isn't available right now.")
        }
    }

    /// Load the model before the first words arrive, so the first reading is
    /// not also the one that waits for it.
    func prewarm() {
        guard readiness == .ready else { return }
        LanguageModelSession(model: model, instructions: Self.instructions).prewarm()
    }

    /// How far a reading has got.
    struct Progress: Equatable {
        var proposals: [BrainDumpProposal] = []
        /// How many of `proposals`, from the front, have all their fields.
        var settled = 0
        /// Whether every title has been written. Until then the last title
        /// may be cut off mid-word, and there may be more to come.
        var titlesComplete = false

        var isComplete: Bool { titlesComplete && settled >= proposals.count }
    }

    /// Read `transcript`, reporting the to-dos as the model writes them.
    ///
    /// - Parameters:
    ///   - lists: the names of the user's projects and spaces, for the model
    ///     to file into.
    ///   - onUpdate: called with the reading so far, and once more, complete,
    ///     when the model is done.
    func read(
        _ transcript: String,
        lists: [String],
        onUpdate: (Progress) -> Void
    ) async throws {
        let session = LanguageModelSession(model: model, instructions: Self.instructions)
        // A cap on the answer, so a reading that loses its way — the model
        // can get stuck inside one field — ends in seconds rather than
        // filling the context window. A real answer is about the length of
        // the transcript, since "said" copies it, plus a line per to-do.
        let words = transcript.split(whereSeparator: \.isWhitespace).count
        let stream = session.streamResponse(
            to: Self.prompt(for: transcript, lists: lists),
            generating: BrainDumpReading.self,
            options: GenerationOptions(
                samplingMode: .greedy,
                maximumResponseTokens: min(600 + words * 4, 3000)
            )
        )
        var latest = Progress()
        for try await snapshot in stream {
            try Task.checkCancellation()
            latest = Self.progress(from: snapshot.content)
            onUpdate(latest)
        }
        latest.settled = latest.proposals.count
        latest.titlesComplete = true
        onUpdate(latest)
    }

    /// What to tell the user when a reading fails.
    static func message(for error: Error) -> String {
        if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize:
                return "That's more than Brain Dump can hold at once. Add these, then start another."
            case .guardrailViolation:
                return "Apple Intelligence couldn't read that. Try saying it another way."
            case .unsupportedLanguageOrLocale:
                return "Apple Intelligence doesn't support this language yet."
            default:
                break
            }
        }
        return "Couldn't turn that into to-dos. Keep talking to try again."
    }

    // MARK: The prompt

    static let instructions = Instructions {
        """
        You read a transcript of someone thinking out loud, and list the to-dos in it \
        for their to-do app.

        Rules:
        - First list the title of EVERY task they mention, then give the details of \
        each one.
        - Something that is due or needs doing is a task, even when it is not phrased \
        as one: "the report is due Friday" means "Finish the report". So are short \
        mentions ("oh, and milk" means "Buy milk") and wishes ("learn Spanish someday"). \
        Never invent tasks, and ignore small talk.
        - A title is the task itself: "Take out the trash", never "Remind me to take \
        out the trash".
        - People correct themselves. When they change their mind ("actually, make that \
        Thursday", "scratch the milk"), use the LATEST version and leave out what they \
        cancelled.
        - "said" holds only the words about that one task. Fill in its other fields \
        ONLY from its "said".
        - Copy dates and times as they were said. Do not work out calendar dates.
        - "when" is when they plan to do it ("tomorrow", "on Friday", "next week"). \
        "deadline" is when it must be done by ("by Friday", "due Monday").

        The example below only shows the format. Its to-dos are not the user's: \
        never copy them.

        Example transcript: "um so I have to email Priya about the offsite, and the \
        car needs an oil change next week. The slides for work are due Monday. Oh, \
        and dog food. Wait, not Priya, email Sam."
        Titles: "Email Sam about the offsite", "Get an oil change", "Finish the slides", \
        "Buy dog food"
        Details:
        1. said "email Priya about the offsite ... not Priya, email Sam"
        2. said "the car needs an oil change next week", when "next week"
        3. said "the slides for work are due Monday", deadline "Monday", list "Work"
        4. said "and dog food"
        """
    }

    static func prompt(for transcript: String, lists: [String]) -> Prompt {
        Prompt {
            if lists.isEmpty {
                "They have no projects or areas."
            } else {
                "Their projects and areas: \(lists.joined(separator: ", "))."
            }
            "Transcript:"
            transcript
        }
    }

    // MARK: Reading the answer

    /// The titles come first and the details after, one per title. Which
    /// details belong to which title is worked out from what they say rather
    /// than taken from their order — see `BrainDumpText.align`.
    private static func progress(from reading: BrainDumpReading.PartiallyGenerated) -> Progress {
        let titles = reading.titles ?? []
        let details = reading.details ?? []
        let owners = BrainDumpText.align(saids: details.map { $0.said ?? nil }, to: titles)

        var detailFor: [Int: BrainDumpReadingTodo.PartiallyGenerated] = [:]
        for (detail, owner) in zip(details, owners) {
            if let owner { detailFor[owner] = detail }
        }
        let proposals = titles.enumerated().map { index, title in
            let detail = detailFor[index]
            return BrainDumpProposal(
                title: title,
                said: detail?.said ?? nil,
                when: detail?.when ?? nil,
                deadline: detail?.deadline ?? nil,
                list: detail?.list ?? nil,
                notes: detail?.notes ?? nil,
                minutes: detail?.minutes ?? nil,
                remindAt: detail?.remindAt ?? nil,
                repeats: (detail?.repeats ?? nil).flatMap(repeats(from:))
            )
        }
        // Details being written means the titles are done. The last entry is
        // the one still being written, so its title and those after it are
        // not settled; titles it skipped over got no details and never will.
        let writing = owners.last.flatMap { $0 } ?? (details.isEmpty ? 0 : titles.count)
        return Progress(
            proposals: proposals,
            settled: min(writing, proposals.count),
            titlesComplete: reading.details != nil
        )
    }

    private static func repeats(from partial: BrainDumpReadingRepeat.PartiallyGenerated) -> BrainDumpProposal.Repeat? {
        guard let unit = partial.every else { return nil }
        let frequency: RecurrenceFrequency = switch unit {
        case .day: .daily
        case .week: .weekly
        case .month: .monthly
        case .year: .yearly
        }
        return BrainDumpProposal.Repeat(
            frequency: frequency,
            interval: partial.interval ?? 1,
            weekdays: Set((partial.weekdays ?? []).map(\.calendarWeekday))
        )
    }
}

// MARK: - The schema

/// The model's answer. Property order is generation order: every title
/// first, then the details for each. Listing the tasks before describing any
/// of them is what keeps a small model from stopping after the first two —
/// and it puts every row on screen before the first date is written.
@Generable(description: "The to-dos in a spoken ramble")
nonisolated struct BrainDumpReading {
    @Guide(description: "EVERY task they mention, in the order they said them, as short imperative titles like \"Call the dentist\". No dates, times or list names. Leave out tasks they cancelled. Check the whole transcript: the last sentence counts too.")
    var titles: [String]

    @Guide(description: "Details for each title above, one entry per title, in the same order")
    var details: [BrainDumpReadingTodo]
}

@Generable
nonisolated struct BrainDumpReadingTodo {
    @Guide(description: "Only the words about this one task, copied from the transcript, later corrections included, joined with ...")
    var said: String

    @Guide(description: "When they plan to do it, copied from their words, like \"tomorrow\", \"friday at 3pm\", \"next week\" or \"someday\". Omit if not said.")
    var when: String?

    @Guide(description: "When it must be done by, copied from their words. Only if they said due, deadline or by. Omit otherwise.")
    var deadline: String?

    @Guide(description: "One of their projects or areas, only if they named it for this task. Omit otherwise.")
    var list: String?

    @Guide(description: "Extra details they gave about this task. Omit if none.")
    var notes: String?

    @Guide(description: "How many minutes it takes, only if they said.")
    var minutes: Int?

    @Guide(description: "When to send a reminder notification, copied from their words. Only if they asked to be reminded or alerted.")
    var remindAt: String?

    @Guide(description: "Only if they said it repeats, like every day or every Monday.")
    var repeats: BrainDumpReadingRepeat?
}

@Generable
nonisolated struct BrainDumpReadingRepeat {
    var every: BrainDumpReadingUnit

    @Guide(description: "1 for every week, 2 for every other week", .range(1...12))
    var interval: Int

    @Guide(description: "The days of the week, for repeats on particular days. Empty otherwise.")
    var weekdays: [BrainDumpReadingWeekday]
}

@Generable
nonisolated enum BrainDumpReadingUnit {
    case day, week, month, year
}

@Generable
nonisolated enum BrainDumpReadingWeekday {
    case sunday, monday, tuesday, wednesday, thursday, friday, saturday

    /// `Calendar`'s numbering, 1 = Sunday.
    var calendarWeekday: Int {
        switch self {
        case .sunday: 1
        case .monday: 2
        case .tuesday: 3
        case .wednesday: 4
        case .thursday: 5
        case .friday: 6
        case .saturday: 7
        }
    }
}

//
//  AISummary.swift
//  TODO
//
//  Created by John Rizkalla on 8/8/26.
//

import CoreLocation
import FoundationModels
import Combine
import OSLog

struct RelevantTodoList : PromptRepresentable {
    let scheduled: [TodoStruct]
    let overdue: [TodoStruct]
    
    var promptRepresentation: Prompt {
        "Scheduled TODOs:"
        scheduled
        
        "Overdue TODOs"
        overdue
    }
}

enum TimeOfDay: String {
    case morning, afternoon, evening, night

    static func from(date: Date) -> Self {
        switch Calendar.current.component(.hour, from: date) {
        case 4..<12:
            .morning
        case 12..<(12+5):
            .afternoon
        case (12+5)..<(12+9):
            .evening
        default:
            .night
        }
    }
}

/// Which set of instructions the model is given.
///
/// Distinct from `TimeOfDay`, which is the clock and drives the greeting. Only
/// the morning brief is really about the hour; past that, what the user wants
/// to hear depends on how much of the day is left to do. Someone who has
/// cleared everything by 2pm wants to hear about tomorrow, not a nudge about
/// remaining tasks — so the last three are chosen by what is left, not when.
enum SummaryPhase: String, CaseIterable {
    /// Starting the day: what to expect and how to prepare for it.
    case morning
    /// Work still to do: encouragement and what is left.
    case midday
    /// Down to the last thing or two: name them, then look ahead.
    case evening
    /// Nothing left: talk about tomorrow.
    case night

    /// The count at or below which the day counts as nearly done.
    ///
    /// "Only 1 or 2 tasks/calendar events left" from the spec.
    static let windingDownThreshold = 2

    /// - Parameters:
    ///   - date: used only to decide whether this is the morning brief.
    ///   - remaining: to-dos and upcoming events still outstanding.
    static func from(date: Date, remaining: Int) -> Self {
        // Nothing left outranks the hour: there is no point running the
        // morning "how to prepare" brief for a day with nothing in it.
        if remaining == 0 { return .night }
        if TimeOfDay.from(date: date) == .morning { return .morning }
        if remaining <= windingDownThreshold { return .evening }
        return .midday
    }
}



final class AISummaryService: ObservableObject {
//    let location: CLLocation?
    var weather: WeatherForecast?
    var reminders: RelevantTodoList?
    /// Tomorrow's to-dos, which the evening and night instructions look ahead to.
    var tomorrow: [TodoStruct] = []
    var userInfo: UserInfo
    /// `nil` means every calendar, matching `CalendarEventStore.loadEvents`.
    var visibleCalendars: [String]?

    /// What the assistant has learned about the user, or `nil` when memory is
    /// off or empty. Part of every prompt.
    var memory: String?

    /// Whether the model is asked to write new facts down.
    ///
    /// Separate from `memory` being non-nil, because the two are genuinely
    /// independent: the first day with memory on has nothing to recall but
    /// everything to learn. Off means the instructions never mention memory at
    /// all, rather than asking for facts the caller then throws away — which
    /// spends tokens on every summary and invites a stray tag in the output.
    var isRemembering = true

    /// How many words `quickSummary` is asked for. It is the only text on the
    /// Today screen at rest, standing in for the greeting and the status line.
    var headlineWords = AppSettings.defaultSummaryHeadlineWords

    init(userInfo: UserInfo) {
        self.weather = nil
        self.reminders = nil
        self.userInfo = userInfo
    }

    /// The upcoming events the prompt is built from.
    ///
    /// Loaded through here rather than inline so the fingerprint and the prompt
    /// are guaranteed to describe the same set of events.
    private func upcomingEvents(now: Date) async -> [CalendarEvent] {
        let calEventStore = CalendarEventStore()
        await calEventStore.loadEvents(
            from: now,
            to: Calendar.current.startOfDay(for: now).addingTimeInterval(24 * 60 * 60 - 1),
            calendarIdentifiers: visibleCalendars
        )
        return calEventStore.events
    }

    /// How much of the day is still outstanding: what the phase is chosen from.
    ///
    /// Unresolved to-dos plus events still ahead. Overdue items count — they are
    /// work the user still has to do, so a day with three of them left is not a
    /// day to talk about tomorrow.
    private func remainingCount(now: Date, events: [CalendarEvent]) -> Int {
        let todos = reminders.map { list in
            (list.scheduled + list.overdue).filter { $0.state?.isResolved != true }.count
        } ?? 0
        return todos + events.filter { $0.end > now }.count
    }

    /// The phase, and the instructions that go with it, for the current state.
    ///
    /// Derived in one place so the fingerprint and the prompt can never pick
    /// different instructions for the same moment.
    func phase(now: Date, events: [CalendarEvent]) -> SummaryPhase {
        .from(date: now, remaining: remainingCount(now: now, events: events))
    }

    /// A flat description of everything that would go into the prompt right now.
    ///
    /// Cheap by comparison with running the model, so the view calls this first
    /// and only generates when it does not match what was saved.
    func fingerprint(now: Date = Date()) async -> SummaryFingerprint {
        let events = await upcomingEvents(now: now)
        return SummaryFingerprint(
            instructions: Self.getInstructions(
                for: phase(now: now, events: events),
                remembering: isRemembering
            ) + Self.headlineInstructions(words: headlineWords),
            user: SummaryFingerprint.user(userInfo) + SummaryFingerprint.memory(memory),
            weather: SummaryFingerprint.weather(weather, now: now),
            todos: SummaryFingerprint.todos(reminders) + SummaryFingerprint.tomorrow(tomorrow),
            events: SummaryFingerprint.events(events)
        )
    }

    /// Everything the model is told about the day, short of the instructions.
    func dayPrompt(now: Date, events: [CalendarEvent]) -> Prompt {
        Prompt {
            "Current date/time: \(now.description(with: .current))"

            "Information about the user:"
            "name: \(userInfo.name ?? "none")"
            "User provided description: \(userInfo.generalInfomation ?? "none")"

            if let memory, !memory.isEmpty {
                "What you remember about this user from previous days:"
                memory
            }

            if let weather {
                weather.promptLines(now: now).joined(separator: "\n")
            }
            if let reminders {
                reminders
            }

            "Calendar events:"
            events

            if !tomorrow.isEmpty {
                "Scheduled for tomorrow:"
                tomorrow
            }
        }
    }

    /// The generated summary, the fingerprint of the prompt that produced it,
    /// and anything the model asked to remember.
    func generateSummary()
    async -> (summary: AISummary, fingerprint: SummaryFingerprint, facts: [String])? {
        guard SystemLanguageModel.default.isAvailable else {
            AppLog.data.warning("The system language model is not available")
            return nil
        }

        let now = Date()
        let events = await upcomingEvents(now: now)
        let phase = phase(now: now, events: events)
        let instructions = Self.getInstructions(for: phase, remembering: isRemembering)
        let prompt = dayPrompt(now: now, events: events)

        // Built from the same values the prompt just consumed rather than by
        // re-reading them, so the two can never describe different days.
        //
        // The headline's instructions are in it too, so changing its length
        // writes a new one.
        let fingerprint = SummaryFingerprint(
            instructions: instructions + Self.headlineInstructions(words: headlineWords),
            user: SummaryFingerprint.user(userInfo) + SummaryFingerprint.memory(memory),
            weather: SummaryFingerprint.weather(weather, now: now),
            todos: SummaryFingerprint.todos(reminders) + SummaryFingerprint.tomorrow(tomorrow),
            events: SummaryFingerprint.events(events)
        )

        // A fresh session per summary: the day's facts are all in the prompt,
        // so an earlier summary's transcript has nothing the new one needs.
        let session = LanguageModelSession(instructions: instructions)

        do {
            let content = try await session.respond(
                to: prompt,
                schema: Self.summarySchema(remembering: isRemembering)
            ).content
            let bullets = try content.value([String].self, forProperty: "detailedSummary")
            let facts = isRemembering
                ? try content.value([String].self, forProperty: "memory")
                : []
            let summary = AISummary(
                quickSummary: await headline(now: now, phase: phase, bullets: bullets),
                detailedSummary: bullets
            )
            return (summary, fingerprint, facts)
        } catch {
            AppLog.data.error("Summary generation failed: \(error, privacy: .public)")
            return nil
        }
    }

    /// The headline, written on its own once the summary is.
    ///
    /// Not part of the summary: written among the bullets it ran long nearly
    /// every time (11 to 14 words for 8), and asking again in that session
    /// only made it longer. A small fresh session that sees just the finished
    /// bullets lands it almost every time, and takes about a second.
    ///
    /// - Returns: `nil` when no attempt lands, and the screen then says the
    ///   greeting and status itself.
    private func headline(now: Date, phase: SummaryPhase, bullets: [String]) async -> String? {
        let prompt = Self.headlinePrompt(
            name: userInfo.name,
            now: now,
            bullets: bullets,
            // The day the headline is about, and only that one: given both,
            // the model mixes them up.
            weather: weather?.promptLine(for: phase == .night ? .tomorrow : .today, now: now),
            words: headlineWords
        )
        for _ in 1...Self.headlineAttempts {
            do {
                let text = try await LanguageModelSession(
                    instructions: Self.headlineInstructions(words: headlineWords)
                ).respond(
                    to: prompt,
                    schema: Self.headlineSchema(headlineWords: headlineWords)
                ).content.value(String.self, forProperty: "quickSummary")
                if AISummary.headline(text, words: headlineWords) != nil { return text }
                AppLog.data.notice(
                    "Rejected a \(AISummary.wordCount(text))-word headline; \(self.headlineWords) were asked for"
                )
            } catch {
                AppLog.data.error("Headline generation failed: \(error, privacy: .public)")
                return nil
            }
        }
        return nil
    }

    /// How many fresh sessions are asked for the headline before the summary
    /// goes without one.
    static let headlineAttempts = 3

    /// The headline session's instructions.
    ///
    /// They ask for exactly `words` and say nothing of the
    /// `AISummary.headlineWordTolerance` either side, which would only become
    /// the new target.
    ///
    /// No example headlines: the model copies their length whatever it is
    /// asked for (asked for 5 words, it wrote 8 like the examples, every
    /// time), and at night it copied one nearly word for word. Saying what
    /// goes in, and what to drop first when words are short, keeps it on
    /// length at every setting from 5 up. Below about 5 it rarely gets there.
    static func headlineInstructions(words: Int) -> String {
        """
        You write the only text on the user's home screen, shown large in the middle of their wallpaper. \
        It replaces both a greeting and a line saying where the day stands, so it does both in one short \
        sentence: greet them for the time of day (good morning, good afternoon or good evening, by name if \
        you know it), then name the one thing to focus on next, or, once the day is done, what tomorrow \
        holds. Mention the weather only when it would change their plans, such as rain, snow, a storm, or \
        great heat or cold. When there are few words to spend, drop the detail before you drop the greeting. Write one \
        natural sentence with normal punctuation, not a list, and leave out the date and the time. It must \
        be exactly \(words) words. Plain text only: no markdown, no emoji, no quotation marks.
        """
    }

    /// What the headline is written from: who, when, the weather, and the
    /// summary's bullets, which already say what matters about the day.
    ///
    /// The weather is given again though the bullets were written with it: they
    /// often leave it out, and then the headline could never mention the storm.
    static func headlinePrompt(
        name: String?, now: Date, bullets: [String], weather: String? = nil, words: Int
    ) -> String {
        let who = name.map { "The user's name is \($0)." } ?? "You do not know the user's name."
        let when = now.formatted(.dateTime.weekday(.wide).hour().minute())
        let day = bullets.map { "- \($0)" }.joined(separator: "\n")
        let sky = weather.map { "\n\($0)." } ?? ""
        return """
        \(who) It is \(when).\(sky)
        Their day, as you summarized it:
        \(day)

        Write the headline. It must be exactly \(words) words.
        """
    }

    /// The shape of the headline: the headline alone.
    static func headlineSchema(headlineWords: Int) throws -> GenerationSchema {
        try GenerationSchema(
            root: DynamicGenerationSchema(
                name: "Headline",
                properties: [.init(
                    name: "quickSummary",
                    description: "Greeting plus where the day stands, exactly \(headlineWords) words",
                    schema: DynamicGenerationSchema(type: String.self)
                )]
            ),
            dependencies: []
        )
    }

    /// The shape the summary is written in.
    ///
    /// The model writes to this shape directly, so its output always parses.
    /// Built at run time rather than declared with `@Generable` because the
    /// memory list is only there when memory is on. The headline is written
    /// separately: see `headline(now:phase:bullets:)`.
    ///
    /// Neither shape constrains the headline's length. A pattern guide could
    /// hold it to a range as it is written, but the on-device model rejects
    /// pattern guides (`UnsupportedGuide` on macOS 27; the iOS 27 simulator
    /// fails them too), so it is checked afterwards instead.
    ///
    /// - Parameter remembering: whether to ask for the day's durable facts,
    ///   in a list of their own.
    static func summarySchema(remembering: Bool) throws -> GenerationSchema {
        let list = DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(type: String.self))
        var properties: [DynamicGenerationSchema.Property] = [
            .init(
                name: "detailedSummary",
                description: "Bulleted list of items summarizing their day. Each item in the array is an item in the list",
                schema: list
            ),
        ]
        if remembering {
            properties.append(.init(
                name: "memory",
                description: "Durable facts learned about the user, one short statement each. Usually empty",
                schema: list
            ))
        }
        return try GenerationSchema(
            root: DynamicGenerationSchema(name: "DaySummary", properties: properties),
            dependencies: []
        )
    }

    /// Reduce a grown memory file back to its durable facts.
    ///
    /// Returns `nil` on any failure, and the caller leaves the file alone. An
    /// over-long memory is a much smaller problem than an emptied one, so every
    /// doubt resolves towards keeping what is already there.
    ///
    /// This is the one call that can *lose* what the assistant knows, and it
    /// runs on the same small on-device model as everything else — which is
    /// exactly why the result is checked rather than trusted. See
    /// `isPlausibleCompaction`.
    func compactMemory(_ text: String) async -> String? {
        guard SystemLanguageModel.default.isAvailable else { return nil }

        let session = LanguageModelSession(instructions: Self.memoryCompactionInstructions)
        do {
            let response = try await session.respond(to: Prompt {
                "Here is the current memory file, one fact per line:"
                text
            })
            let compacted = String(response.content.trimmingPrefix(/\s*```(\w+)?\s*/))
                .trimmingSuffix("```")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard Self.isPlausibleCompaction(of: text, into: compacted) else {
                AppLog.data.warning("Discarded an implausible memory compaction")
                return nil
            }
            return compacted
        } catch {
            AppLog.data.error("Memory compaction failed: \(error, privacy: .public)")
            return nil
        }
    }

    /// The floor a compaction has to clear to be written back.
    ///
    /// Consolidation should merge duplicates and drop one-off noise, so the
    /// file legitimately shrinks — but a small model asked to rewrite a long
    /// list can instead summarize it into a sentence, or answer with a
    /// preamble, and the result would silently destroy everything the
    /// assistant had learned. Half the original line count is well below any
    /// honest consolidation of a file that only compacts once it has grown past
    /// the threshold, and well above a collapse.
    static func isPlausibleCompaction(of original: String, into compacted: String) -> Bool {
        let lines = { (text: String) in
            text.split(separator: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .count
        }
        let before = lines(original)
        let after = lines(compacted)

        // An empty result is a failure, not an instruction to forget.
        guard after > 0 else { return false }
        // Nothing to judge against; let it through rather than wedging the file.
        guard before > 0 else { return true }

        return Double(after) >= Double(before) * minimumCompactionRatio
    }

    /// See `isPlausibleCompaction`.
    static let minimumCompactionRatio = 0.5
}


extension AISummaryService {

    static func getInstructions(
        for phase: SummaryPhase,
        remembering: Bool = true
    ) -> String {
        let rest = switch phase {
        case .morning: morningInstructions
        case .midday: middayInstructions
        case .evening: eveningInstructions
        case .night: nightInstructions
        }
        let base = commonInstructions.appending(rest)
        return remembering ? base.appending("\n\n").appending(memoryInstructions) : base
    }

    static let commonInstructions = """
    You are a personal assistant telling the user about their day. Your job is to give a brief overview of their day and to highlight important information. They have access to all of the information you have so your job is not to be complete but to provide a summary and point out anything that might need urgent attention.

    The included prompt may include:
    - The current location, date, and time
    - A list of todo items scheduled today
    - A list of todo items due today
    - A list of calendar events scheduled for today
    - A list of todo items scheduled for tomorrow
    - The weather for today and tomorrow
    - Other user information

    Write as if you are speaking to the user directly, in the second person. Keep it short: at most four bullets, one sentence each. Do not repeat the raw list back to them — they can already see it. Never invent tasks, events, times, or weather that are not in the provided information.

    Bring up the weather when it bears on their plans or on what to wear or carry: rain, snow, strong wind, a high UV index, or real heat or cold. Leave it out when it is unremarkable.

    """

    static let morningInstructions = """
    The user is starting their day. Tell them what to expect from it and how to prepare before they head out.

    Cover, when the information supports it:
    - How to dress for the weather, and whether rain, heat, or cold will affect them
    - When their first commitment is, and by when they need to leave
    - How busy the day is overall and where it will be spent
    - Anything that needs attention early or that is easy to be caught out by

    If bad weather lines up with a time they need to be out, say so plainly and say what to do about it.
    """

    static let middayInstructions = """
    The user is partway through their day and still has work left.

    Tell them what is left to do and what to focus on next. Lead with whatever is time-sensitive: anything overdue, and anything with a time that is coming up soon.

    Be encouraging and matter-of-fact. Acknowledge what they have already gotten through when the information shows it, and keep the remaining work feeling manageable rather than listing it back as a pile. Do not be saccharine or over-praise them.
    """

    static let eveningInstructions = """
    The user is nearly done: only one or two things are left.

    Name those remaining items specifically so they know exactly what is left to close out the day. Then give a high-level look at tomorrow — the shape of it rather than a full rundown: how busy it is, the first thing on it, and anything they would want to prepare for tonight.

    Keep the tomorrow part brief. It is a heads-up, not a second summary. If nothing is scheduled for tomorrow, say nothing is planned rather than padding it out.
    """

    static let nightInstructions = """
    The user has nothing left today. Do not give them a to-do list.

    Acknowledge that the day is done, briefly and without overdoing the praise. Then talk about tomorrow: how busy it looks, the first thing on the calendar and when it starts, anything worth preparing tonight, and the weather if it will affect them.

    If nothing is planned for tomorrow either, say so and leave it there rather than manufacturing things for them to think about.
    """

    /// Appended to every set of instructions when memory is on.
    ///
    /// The rule that matters is the last one: the point of a memory is to hold
    /// what is still true next month, and a model left to its own judgment will
    /// happily write down today's to-do list. Everything above it exists to
    /// make "durable" concrete enough to act on.
    static let memoryInstructions = """
    You keep a memory of things worth knowing about this user across days. Anything you are given under "What you remember about this user" came from you on a previous day — treat it as established and do not write it down again.

    When you write a summary, put anything durable you have learned in its memory list, one short statement per fact.

    Worth remembering: standing commitments and their rhythms, how they work and when they are productive, recurring people and places, stated preferences about how they want to be spoken to, constraints like a commute or a standing conflict.

    Never remember: individual tasks or events, anything about today specifically, anything already in your memory, or anything you inferred from a single occurrence. If a day gives you nothing durable, leave the memory list empty — that is the normal case.
    """

    /// Instructions for the periodic consolidation pass over the memory file.
    ///
    /// Framed as consolidation rather than summarization: the file is a set of
    /// facts, and what it needs is the duplicates merged and the stale ones
    /// dropped, not a paragraph describing what it used to say.
    static let memoryCompactionInstructions = """
    You are consolidating an assistant's memory file about one user. It has grown by accretion and needs tidying.

    Return the cleaned file and nothing else: no preamble, no explanation, no code fences. One fact per line, in the same short declarative style as the input.

    Rules:
    - Merge facts that say the same thing into the single clearest statement.
    - Where two lines conflict, keep the more specific one; if one is plainly an update of the other, keep the newer-sounding one.
    - Drop anything that reads as a one-off task, a single day's event, or a detail that has no bearing on future days.
    - Group related facts near each other so the file stays readable.
    - Preserve every distinct durable fact. This is consolidation, not summarization — losing something the user told you is the one failure that matters. When in doubt, keep the line.
    """
}

extension CalendarEvent: PromptRepresentable {
    var promptRepresentation: Prompt {
        "Calendar event:"
        "\t\(title)"
        "\t\(start.description(with: .current)) - \(end.description(with: .current))"
        "\tAll day: \(isAllDay)"
        "\tCalendar: \(calendarTitle)"
        "\tLocation: \(location ?? "none")"
    }
}

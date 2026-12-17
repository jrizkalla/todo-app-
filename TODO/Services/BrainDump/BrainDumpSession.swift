import Foundation
import OSLog
import SwiftData

/// One Brain Dump, from the overlay opening to the to-dos being added.
///
/// Joins the three halves: the transcriber hears words, the interpreter reads
/// to-dos out of them, and the stage keeps the list the user sees. Words
/// arrive faster than the model can read them, so readings are run one at a
/// time, back to back, each on whatever has been said by the time it starts —
/// never queued per word, and never cancelled by new words, which would starve
/// a fast talker of any reading at all.
@MainActor
@Observable
final class BrainDumpSession {
    let transcriber = BrainDumpTranscriber()

    private(set) var stage = BrainDumpStage()
    /// What the recognizer and the keyboard have settled on.
    private(set) var settledText = ""
    /// The recognizer's guess at the words still being spoken.
    private(set) var volatileText = ""
    /// A reading is under way.
    private(set) var isReading = false
    /// Why the last reading failed, for the user. Cleared by the next success.
    private(set) var readingProblem: String?
    /// Adding has been asked for, and is waiting for the last words.
    private(set) var isFinishing = false

    let readiness: BrainDumpInterpreter.Readiness

    private let interpreter = BrainDumpInterpreter()
    private var resolver: BrainDumpResolver
    private let listNames: [String]
    private var readTask: Task<Void, Never>?
    /// The transcript the stage last finished reading.
    private var lastRead = ""

    init(context: ModelContext, calendar: Calendar, placement: ListDestination? = nil) {
        let projects = TodoQueries.projects(in: context).filter { $0.state.isResolved == false }
        let spaces = (try? context.fetch(TodoQueries.allSpacesDescriptor())) ?? []
        var resolver = BrainDumpResolver(
            projects: projects.map { .init(id: $0.uuid, name: $0.title) },
            spaces: spaces.map { .init(id: $0.uuid, name: $0.name) },
            calendar: calendar
        )
        resolver.placement = placement.flatMap { destination in
            BrainDumpResolver.Placement(destination, calendar: calendar) { id in
                TodoQueries.todo(uuid: id, in: context)?.title
            } spaceName: { id in
                TodoQueries.space(uuid: id, in: context)?.name
            }
        }
        self.resolver = resolver
        // Capped so a long-lived store cannot crowd the brain dump out of the
        // model's small context window.
        listNames = Array(
            (spaces.map(\.name) + projects.map(\.title))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(40)
        )
        readiness = interpreter.readiness

        transcriber.onFinal = { [weak self] words in self?.settle(words) }
        transcriber.onVolatile = { [weak self] words in self?.guessed(words) }
    }

    /// Everything said or typed so far, the unsettled tail included.
    var transcript: String { Self.join(settledText, volatileText) }

    var hasSpoken: Bool { !transcript.isEmpty }

    // MARK: Listening

    /// - Parameter listening: whether to turn the microphone on, or wait
    ///   for typing and the mic button.
    func begin(listening: Bool = true) async {
        interpreter.prewarm()
        if listening { await transcriber.start() }
    }

    func toggleListening() async {
        switch transcriber.phase {
        case .listening: await transcriber.stop()
        case .idle, .unavailable: await transcriber.start()
        default: break
        }
    }

    /// Words typed instead of said. Treated exactly like settled speech.
    func append(typed text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        settle(trimmed)
    }

    private func settle(_ words: String) {
        settledText = Self.join(settledText, words.trimmingCharacters(in: .whitespacesAndNewlines))
        volatileText = ""
        transcriptChanged()
    }

    private func guessed(_ words: String) {
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != volatileText else { return }
        volatileText = trimmed
        transcriptChanged()
    }

    private static func join(_ head: String, _ tail: String) -> String {
        if head.isEmpty { return tail }
        if tail.isEmpty { return head }
        return head + " " + tail
    }

    // MARK: Reading

    private func transcriptChanged() {
        guard readiness == .ready, readTask == nil else { return }
        readTask = Task { await readUntilCaughtUp() }
    }

    /// Read, and read again while there is more to read.
    private func readUntilCaughtUp() async {
        // A beat for a burst of words to land, so the first reading is not
        // of a single syllable.
        try? await Task.sleep(for: .milliseconds(250))

        while !Task.isCancelled {
            let text = transcript
            guard text != lastRead, !text.isEmpty else { break }
            isReading = true
            resolver.transcript = text
            do {
                try await interpreter.read(text, lists: listNames) { progress in
                    absorb(progress)
                }
                readingProblem = nil
            } catch is CancellationError {
                break
            } catch {
                AppLog.data.error("Brain Dump reading failed: \(String(describing: error), privacy: .public)")
                readingProblem = BrainDumpInterpreter.message(for: error)
            }
            lastRead = text
        }
        isReading = false
        readTask = nil
    }

    private func absorb(_ progress: BrainDumpInterpreter.Progress) {
        guard !Task.isCancelled else { return }
        resolver.now = Date()
        stage.absorb(
            progress.proposals,
            settled: progress.settled,
            titlesComplete: progress.titlesComplete,
            resolver: resolver
        )
    }

    // MARK: Editing

    func remove(_ id: StagedTodo.ID) {
        stage.remove(id)
    }

    // MARK: Finishing

    /// Stop listening and let the model finish with the last words, so what
    /// is added is everything that was said, not what had been read by the
    /// moment the button was pressed.
    func finish() async {
        isFinishing = true
        defer { isFinishing = false }
        if transcriber.isListening { await transcriber.stop() }
        // A reading under way will go round again for any words the stop
        // just settled; a stage already caught up starts none.
        transcriptChanged()
        await readTask?.value
    }

    /// Add the staged to-dos to the store.
    @discardableResult
    func commit(in context: ModelContext) -> [Todo] {
        let items = stage.items.filter { !$0.title.isEmpty }
        let created = TodoStore(context: context).create(staged: items)
        let reminders = created.flatMap(\.reminderList)
        if !reminders.isEmpty {
            Task {
                _ = await NotificationScheduler.shared.requestNotificationAuthorization()
                await NotificationScheduler.shared.syncAll(reminders: reminders)
            }
        }
        return created
    }

    /// Stop everything, for the overlay going away.
    func end() {
        readTask?.cancel()
        readTask = nil
        transcriber.cancel()
    }
}

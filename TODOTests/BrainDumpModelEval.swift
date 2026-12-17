import Testing
import Foundation
@testable import TODO

/// How well the on-device model reads brain dumps — not a pass/fail test, since
/// the model is not deterministic across OS releases, but a way to see its
/// readings side by side when changing the prompt.
///
/// Off unless asked for, because it needs Apple Intelligence and takes a
/// minute:
///
///     TEST_RUNNER_BRAIN_DUMP_EVAL=1 xcodebuild test … -only-testing:TODOTests/BrainDumpModelEval
///
/// Writes `build/brain-dump-eval.txt` in the repository.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BRAIN_DUMP_EVAL"] != nil))
struct BrainDumpModelEval {
    static let brainDumps = [
        "Okay so I need to call the dentist tomorrow at 3pm. Oh and pick up milk. The budget report for work is due Friday. Actually call the dentist on Thursday instead. And I want to go for a run every Monday and Wednesday.",
        "um let me think, I should book flights for the Lisbon trip sometime next week, and renew my passport before then, the passport has to be done by January 10th. Also buy a birthday present for Maya.",
        "Water the plants. Email Jordan about the Q3 Launch numbers, that's for the Q3 Launch project. Remind me at 6pm to take out the trash tonight. Learn the piano someday.",
        "So for home I need to fix the leaky faucet this weekend, it should take about 30 minutes, and clean the gutters. No wait, forget the gutters. Call mom on Sunday.",
        "pay the electricity bill by the 20th and every other Friday I need to take out the recycling oh and eggs and bread also text Alex about dinner tomorrow night",
        // Begins the way the instructions' example does, which once drew the
        // rest of the example out of the model.
        "Email Sam about the offsite. Book a haircut on Friday.",
    ]

    @Test func readAll() async throws {
        let interpreter = BrainDumpInterpreter()
        try #require(interpreter.readiness == .ready, "Apple Intelligence is not available here")

        let resolver = BrainDumpResolver(
            projects: [.init(id: UUID(), name: "Q3 Launch")],
            spaces: [.init(id: UUID(), name: "Work"), .init(id: UUID(), name: "Home")]
        )
        var report = ""
        for brainDump in Self.brainDumps {
            report += "BRAIN DUMP: \(brainDump)\n"
            let started = Date()
            var final: [BrainDumpProposal] = []
            var resolver = resolver
            resolver.transcript = brainDump
            var snapshots = 0
            do {
                try await interpreter.read(brainDump, lists: ["Work", "Home", "Q3 Launch"]) { progress in
                    snapshots += 1
                    final = progress.proposals
                }
            } catch {
                report += "  ERROR \(error)\n"
            }
            report += "  \(String(format: "%.1f", Date().timeIntervalSince(started)))s, \(snapshots) snapshots\n"
            for proposal in final {
                let todo = resolver.resolve(proposal)
                report += "  - \(todo.title)\(resolver.isHeard(proposal) ? "" : "  [DROPPED: not heard]")\n"
                report += "      model: when=\(proposal.when ?? "-") deadline=\(proposal.deadline ?? "-") list=\(proposal.list ?? "-") minutes=\(proposal.minutes.map(String.init) ?? "-") remind=\(proposal.remindAt ?? "-") repeats=\(proposal.repeats.map { "\($0.frequency) \($0.weekdays.sorted())" } ?? "-")\n"
                report += "      said: \(proposal.said ?? "-")\n"
                report += "      kept: schedule=\(todo.schedule) deadline=\(todo.deadline.map { "\($0.date)" } ?? "-") home=\(todo.home?.name ?? "-") alert=\(todo.alert.map { "\($0)" } ?? "-") repeat=\(todo.recurrence?.summary ?? "-")\n"
            }
            report += "\n"
        }

        let out = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/brain-dump-eval.txt")
        try report.write(to: out, atomically: true, encoding: .utf8)
    }
}

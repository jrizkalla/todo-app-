import AppIntents
import Foundation

/// Opens the app on Brain Dump.
///
/// Compiled into the app as well as the widget extension: a widget's button
/// may only open the app with an intent the app has too — run from the
/// extension alone, iOS refuses it ("openAppWhenRun is not supported in
/// extensions").
///
/// Leaves a request in the shared defaults and lets `openAppWhenRun` bring
/// the app forward, where `RootView` takes the request — the same two halves
/// as `OpenNewTodoIntent`, which explains why a control cannot simply hand
/// the app a URL. Nothing is written to the store: Brain Dump stages its to-dos
/// and adds them only when the user says so.
struct OpenBrainDumpIntent: AppIntent {
    static var title: LocalizedStringResource = "Brain Dump"
    static var description = IntentDescription("Opens Brain Dump, to turn what's on your mind into to-dos.")
    static var openAppWhenRun: Bool = true

    /// Open with the keyboard up instead of the microphone on.
    @Parameter(title: "Start Typing", default: false)
    var typing: Bool

    init() {}

    init(typing: Bool) {
        self.typing = typing
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        PendingBrainDump.set(typing ? .typing : .listening)
        // When the system runs this in the app, the app may already be in
        // front and past the moments it checks for a request.
        NotificationCenter.default.post(name: PendingBrainDump.didChange, object: nil)
        return .result()
    }
}

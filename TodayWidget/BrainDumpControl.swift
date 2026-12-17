import AppIntents
import SwiftUI
import WidgetKit

/// A Control Center button that opens Brain Dump, listening.
///
/// Like `AddTodoControl`, one control is three places: Control Center, the
/// Lock Screen's corner buttons, and the Action button. It listens rather
/// than waiting for typing because those are the places a hand is least free
/// — reaching for the phone to say "call the dentist, and milk" is the case
/// it is for.
struct BrainDumpControl: ControlWidget {
    static let kind = "BrainDumpControl"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenBrainDumpIntent(typing: false)) {
                // A system symbol is already a template the control pipeline
                // can flatten — unlike a drawn view; see `AddTodoControl`.
                Label("Brain Dump", systemImage: "mic.fill")
            }
        }
        .displayName("Brain Dump")
        .description("Say what's on your mind and turn it into to-dos.")
    }
}

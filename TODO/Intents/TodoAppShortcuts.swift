import AppIntents

/// The phrases Siri knows without any setup, and the actions Spotlight and the
/// Shortcuts app show up front.
///
/// Every other intent is still reachable — Shortcuts lists them all, and Siri
/// with Apple Intelligence can pick any of them from what was said — these are
/// the ones worth a phrase of their own. Phrases can only name entity and enum
/// parameters, never free text, which is why "add" asks for the title and
/// "complete" can name the to-do.
struct TodoAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddTodoIntent(),
            phrases: [
                "Add a to-do in \(.applicationName)",
                "Add a to-do to \(.applicationName)",
                "New \(.applicationName) to-do",
                "Remind me in \(.applicationName)",
            ],
            shortTitle: "Add To-Do",
            systemImageName: "plus.square"
        )
        AppShortcut(
            intent: GetTodosIntent(),
            phrases: [
                "What’s in my \(\.$list) in \(.applicationName)",
                "Show my \(\.$list) in \(.applicationName)",
                "What’s on my \(.applicationName) list",
                "What do I have to do in \(.applicationName)",
            ],
            shortTitle: "Get To-Dos",
            systemImageName: "list.bullet"
        )
        AppShortcut(
            intent: SetTodoStatusIntent(),
            phrases: [
                "Complete \(\.$todo) in \(.applicationName)",
                "Mark \(\.$todo) done in \(.applicationName)",
                "Complete a to-do in \(.applicationName)",
                "Mark a \(.applicationName) to-do as \(\.$status)",
            ],
            shortTitle: "Complete To-Do",
            systemImageName: "checkmark.square"
        )
        AppShortcut(
            intent: ScheduleTodoIntent(),
            phrases: [
                "Schedule \(\.$todo) in \(.applicationName)",
                "Reschedule \(\.$todo) in \(.applicationName)",
                "Schedule a to-do in \(.applicationName)",
            ],
            shortTitle: "Schedule To-Do",
            systemImageName: "calendar"
        )
        AppShortcut(
            intent: OpenTodoIntent(),
            phrases: [
                "Open \(\.$target) in \(.applicationName)",
            ],
            shortTitle: "Open To-Do",
            systemImageName: "arrow.up.forward.square"
        )
    }

    static let shortcutTileColor: ShortcutTileColor = .yellow
}

# Design seams for future features

The spec lists four features to design for but not implement. This documents the
seams already in place so each becomes an additive change rather than a
refactor.

## Shared foundations

Three pieces are deliberately free of any SwiftUI dependency, so a widget
extension, a CLI, or an intent handler can link them directly:

| Piece | File | Role |
| --- | --- | --- |
| `AppSchema` | `Models/ModelContainer+App.swift` | The single model list. Any target opens the same store by calling `ModelContainer.appContainer()`. |
| `TodoStore` | `Services/TodoStore.swift` | Every mutation, with the completion and filing rules applied. No view touches `ModelContext` directly. |
| `TodoQueries` | `Services/TodoQueries.swift` | Pure functions over `[Todo]`. Same filters for a widget timeline as for the sidebar. Main-actor-isolated, since `@Model` types are. |

`AppSchema.appGroupIdentifier` (`group.com.johnrizkalla.app.TODO`) is where the
store and `UserDefaults` live so multiple processes can share them.

**One setup step remains**: the App Group capability is not yet enabled on the
bundle id. Until it is, `AppSettings` falls back to `UserDefaults.standard` and
the store uses its default location — fine for the app alone, but a widget or
CLI would see a different database. Enable the capability in the developer
portal and add it to the entitlements before building either.

## Widgets

- Add a Widget Extension target; add it to the App Group.
- Open the store with `ModelContainer.appContainer()`.
- Build timelines from `TodoQueries.today(_:)` / `.overdue(_:)` — no new
  filtering code.
- `Todo.uuid` is a stable identifier for deep links, independent of SwiftData's
  `PersistentIdentifier`, which is not stable across processes.

## CLI on macOS

- Add a command-line target linking the model and service files.
- `TodoStore` is the whole API surface: `createTodo`, `setState`, `move`.
- `ExportService.markdown(for:)` already renders a list for terminal output.
- `TodoStore` is `@MainActor`; a CLI entry point needs `@main` with an async
  `main()` hopping to the main actor.

## Siri, App Intents, and Spotlight — implemented

Lives in `TODO/Intents/`. Everything runs in the app's own process on
`TODOApp.sharedContainer` (see `IntentStore`), so a change made by voice shows
up in open windows immediately and follows the same rules as an edit made by
hand.

- **Entities.** `TodoEntity` (to-dos and projects, every field as a
  `@Property`), `ProjectEntity` (for "which project?" parameters only), and
  `SpaceEntity` (also used by the Focus filter). All are keyed by `uuid`. The
  queries are `EnumerableEntityQuery`, which is what gives Shortcuts a
  "Find To-Dos" action filterable on any property.
- **Intents.** Add, Set Status, Edit (title/notes/duration), Schedule, Set Due
  Date, Move, Get To-Dos, Open To-Do, Open Space. Each changes a *single*
  to-do through `TodoStore`; there is deliberately no bulk edit and no delete.
  `setState`'s `needsSubtaskConfirmation` becomes Siri's confirmation prompt.
- **Spoken dates.** `AddTodoIntent` runs the title through `TitleParser`, so
  "call the plumber tomorrow" is scheduled for tomorrow — App Shortcut
  phrases cannot carry free text, so the date has to come from the title.
- **Spotlight.** `TodoEntity` and `SpaceEntity` are `IndexedEntity`s, which is
  also how Siri's semantic index sees them. `SpotlightIndexer` rebuilds the
  index after launch, daily, and after iCloud imports, and updates it
  incrementally from SwiftData's save notifications. Writes from the widget's
  process are picked up by the next rebuild. Tapping a result runs
  `OpenTodoIntent`, which `RootView` answers through `IntentNavigator`.
- **Phrases.** `TodoAppShortcuts` holds the zero-setup Siri phrases.

## Export

Reading calendar events is already implemented — see
`Services/CalendarEventStore.swift`, which the calendar view uses to show the
user's events alongside to-dos. Converting a to-do to an event, or an event to
a to-do, is implemented too: `Services/CalendarConverter.swift`, reached from
the context menus of both.

Export proper, which leaves the to-do in place, is what remains.
`Services/ExportService.swift` holds the mapping, unwired to any UI:

- `makeReminder(from:in:)` — `Todo` → `EKReminder`, carrying dates and alarms.
- For events, `CalendarConverter.draft(from:...)` and
  `CalendarEventStore.createEvent` already do the work.
- `markdown(for:)` — nested checklist text for manual export.

Both EventKit paths need write access, which the import flow
(`requestFullAccessToReminders`) and the calendar view
(`requestFullAccessToEvents`) already request.

## iCloud sync — currently off

The app opens a **local store**. Sync is disabled because the project's Apple
team (`6Z52P5J4X8`) is a personal/free account, and those cannot provision the
iCloud or Push capabilities at all — requesting them makes the app fail to sign
for a device with:

> Personal development teams do not support the Push Notifications and iCloud
> capabilities.

The schema and the mirroring code are unchanged and stay CloudKit-ready. Two
things are switched off together, and they must move together:

| Where | What |
| --- | --- |
| `TODO/TODO.entitlements` | The iCloud/Push keys, commented out with the exact block to restore |
| `ModelContainer.hasCloudKitEntitlement` | `false` — the compile-time gate `canUseCloudKit` reads |

**To enable sync with a paid Apple Developer account:**

1. Create the CloudKit container `iCloud.com.johnrizkalla.app.TODO` in the
   developer portal.
2. Restore the four keys listed in the comment in `TODO.entitlements`.
3. Set `hasCloudKitEntitlement = true`.
4. Update `cloudKitIsDisabledUntilEntitlementIsRestored`, which pins the current
   state so the flip is deliberate.

Flipping only one of steps 2 and 3 is the failure mode to avoid: with the flag
on and the entitlement missing, the store still opens but sync silently never
happens — the bug this replaced.

## Notes

- Every model property is optional or defaulted and no property is unique, which
  CloudKit mirroring requires. `ModelTests.schemaIsCloudKitCompatible` walks the
  schema and fails if a future change breaks either rule, and
  `RelationshipValidationTests` checks that every relationship keeps an inverse.
  Both run even with sync off, so the schema cannot drift out of
  CloudKit-compatibility while it is disabled.
- `CompletionState` and `Bucket` persist as raw strings, so new cases can be
  added without a migration.
- `Library/Application Support` does not exist in a fresh app container, so
  `appContainer` creates it before opening the store rather than relying on
  CoreData's recovery path.

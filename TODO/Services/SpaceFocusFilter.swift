import AppIntents
import Foundation
import SwiftData

/// Lets each system Focus choose which spaces stay visible.
///
/// This is what puts TODO under Settings → Focus → *a Focus* → Focus Filters.
/// The system runs it when the Focus turns on and again when it turns off,
/// passing the spaces the user selected; everything not selected is marked
/// hidden, and the app's sidebar and lists read that flag.
struct SpaceFocusFilterIntent: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "Filter Spaces"

    static var description = IntentDescription(
        "Choose which spaces stay visible in Kalends while this Focus is on."
    )

    /// The spaces to keep visible. Empty means "no filtering" rather than "hide
    /// everything" — a filter the user added but never configured should not
    /// blank out the app.
    @Parameter(title: "Visible Spaces")
    var spaces: [SpaceEntity]?

    /// Summary shown in Settings beneath the filter's row.
    var displayRepresentation: DisplayRepresentation {
        guard let spaces, !spaces.isEmpty else {
            return DisplayRepresentation(
                title: "All Spaces",
                subtitle: "Every space stays visible"
            )
        }

        let names = spaces.map(\.name).joined(separator: ", ")
        return DisplayRepresentation(
            title: "\(spaces.count) Space\(spaces.count == 1 ? "" : "s")",
            subtitle: "\(names)"
        )
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let container = try ModelContainer.appContainer(cloudKit: false)
        let context = container.mainContext
        let allSpaces = try context.fetch(FetchDescriptor<Space>())

        // No selection means the filter is inactive: clear every flag so the
        // app returns to showing everything.
        let visibleIDs = Set((spaces ?? []).map(\.id))

        for space in allSpaces {
            space.isHiddenByFocus = visibleIDs.isEmpty ? false : !visibleIDs.contains(space.uuid)
        }

        if context.hasChanges {
            try context.save()
        }

        return .result()
    }
}

import Foundation
import Observation

/// Which rows the user has selected, and what the platform's selection gestures
/// do to that set.
///
/// One row and several are the same selection: the row a tap or an arrow key
/// lands on is simply a set of one, so it is drawn, acted on and put down the
/// way ten are.
///
/// Deliberately free of SwiftUI and of `Todo`, for the same reasons as
/// `KeyboardCursor` beside it: it works on ids alone, so the list and anything
/// else that grows a multi-select can share it, and the rules — which are the
/// fiddly part — can be tested without building a view.
///
/// ## The anchor
///
/// A shift-click does not extend from *the last row clicked* but from an
/// anchor, which only a plain click or a Cmd-click moves. That is what makes
/// repeated shift-clicks re-draw the same range from one fixed end rather than
/// growing it a row at a time: shift-clicking row 5 then row 3 selects 3...5,
/// not 3...5 plus 5...3. Every platform's list behaves this way, and getting
/// it wrong is the thing people notice without being able to name.
struct TodoMultiSelection: Equatable {
    /// The picked rows. Unordered — the list draws them in its own order, and
    /// the actions apply to all of them at once.
    private(set) var ids: Set<UUID> = []

    /// Where a shift-extension measures from. See the note above.
    private(set) var anchor: UUID?

    /// The rows the last shift-extension covered, so the next one can replace
    /// its range rather than accumulate. See `apply(_:to:in:)`.
    private var extent: Set<UUID> = []

    /// Whether the user has explicitly asked for multi-select.
    ///
    /// iOS only in practice: there are no modifier keys on a phone, so the
    /// mode is entered from the toolbar and every tap then toggles a row. On
    /// macOS the modifiers say what the user meant, so the mode is implied by
    /// the set being non-empty and this stays false.
    private(set) var isExplicit = false

    init() {}

    /// True when the bar at the bottom should be on screen.
    ///
    /// Either at least one row is picked, or the user has turned the mode on
    /// and has not picked anything yet — the second case is what gives them
    /// somewhere to press Done.
    var isActive: Bool { !ids.isEmpty || isExplicit }

    var count: Int { ids.count }

    func contains(_ id: UUID) -> Bool { ids.contains(id) }

    /// The selected row, when there is exactly one — what the things only one
    /// row can do, like editing its title in place, are about.
    var sole: UUID? { ids.count == 1 ? ids.first : nil }

    /// Select this row alone.
    mutating func select(_ id: UUID) {
        ids = [id]
        anchor = id
        extent = []
    }

    // MARK: Gestures

    /// How a click or tap on a row was modified.
    enum Gesture {
        /// A plain click: this row alone becomes the selection.
        case replace
        /// Cmd-click, or any tap while iOS's explicit mode is on: add or
        /// remove this one row, leaving the rest alone.
        case toggle
        /// Shift-click: select everything between the anchor and this row.
        case extend
    }

    /// Apply a click on `id`, given the rows currently on screen in draw order.
    ///
    /// `order` is what a range means: "between" is a question about what the
    /// user can see, so the rows are taken as drawn rather than by any
    /// underlying sort.
    mutating func apply(_ gesture: Gesture, to id: UUID, in order: [UUID]) {
        switch gesture {
        case .replace:
            select(id)

        case .toggle:
            if ids.contains(id) {
                ids.remove(id)
                // Putting the last row down ends the selection, mode and all:
                // a Select mode with nothing in it is only a bar of actions
                // that have nothing to act on.
                if ids.isEmpty {
                    clear()
                    return
                }
                // The anchor cannot stay on a row that is no longer picked, or
                // a following shift-click would measure from a gap. The row
                // just deselected is still where the user's attention is, so
                // the next range starts there.
                if anchor == id { anchor = ids.isEmpty ? nil : id }
            } else {
                ids.insert(id)
                anchor = id
            }

        case .extend:
            // With nowhere to measure from, a shift-click is just a click.
            // This is the first-interaction case: the user shift-clicked
            // before selecting anything at all.
            guard let anchor, anchor != id,
                  let start = order.firstIndex(of: anchor),
                  let end = order.firstIndex(of: id)
            else {
                ids.insert(id)
                if self.anchor == nil { self.anchor = id }
                return
            }

            let range = start <= end ? start...end : end...start
            // Replaces the range rather than adding to it. A shift-click is
            // "select from the anchor to here", so walking the selection back
            // up towards the anchor has to *shrink* it — union would make the
            // range grow-only and leave rows picked that are no longer between
            // the two ends.
            //
            // Rows picked by Cmd-click outside the range survive: those were
            // chosen individually and are not part of what this range
            // describes. Only the previous range is replaced.
            let previousRange = previousExtent(in: order)
            ids.subtract(previousRange)
            ids.formUnion(order[range])
            extent = Set(order[range])
        }
    }

    /// The previous range, minus the anchor.
    private func previousExtent(in order: [UUID]) -> Set<UUID> {
        // The anchor is never dropped by an extension: it is the fixed end of
        // both the old range and the new one, so removing it here would clear
        // it out from under a range that is about to put it straight back.
        var previous = extent
        if let anchor { previous.remove(anchor) }
        return previous
    }

    // MARK: Arrow keys

    /// Move to the row above or below, leaving it the only one selected.
    ///
    /// Several selected rows narrow to one, carrying on from the row last
    /// clicked, as in any Mac list. At either end of the list there is nowhere
    /// to go, so they narrow to that row itself.
    ///
    /// - Returns: whether the selection changed.
    @discardableResult
    mutating func move(_ direction: KeyboardCursor.Direction, in order: [UUID]) -> Bool {
        let before = ids
        var cursor = KeyboardCursor(selection: anchor ?? sole)
        cursor.move(direction, in: order)
        guard let landed = cursor.selection else { return false }
        isExplicit = false
        select(landed)
        return ids != before
    }

    // MARK: Swiping

    /// iOS's swipe-to-select: flip one row, and turn the mode on if it is not
    /// already — a swipe is a way into Select mode as well as a way to pick
    /// a row once inside it.
    mutating func swipe(_ id: UUID, in order: [UUID]) {
        apply(.toggle, to: id, in: order)
        // Unless that swipe put the last row down, which ends the mode.
        if !ids.isEmpty { isExplicit = true }
    }

    // MARK: Mode

    /// Turn the explicit mode on — iOS's "Select" button.
    mutating func beginExplicit() {
        isExplicit = true
    }

    /// Put everything down: clears the set, the anchor and the mode.
    mutating func clear() {
        ids = []
        anchor = nil
        extent = []
        isExplicit = false
    }

    /// Select every row on screen.
    mutating func selectAll(in order: [UUID]) {
        ids = Set(order)
        anchor = order.first
        extent = []
    }

    /// Drop ids naming rows that are no longer on screen.
    ///
    /// Called when the visible set changes — completing a batch of to-dos in
    /// Today filters them all out, and a selection left pointing at rows that
    /// are gone would have the action bar reporting a count the user cannot
    /// see. Losing every row ends the mode, as putting the last one down does:
    /// completing the whole batch is the end of it.
    ///
    /// - Parameter previousOrder: where the rows were before. When given, a
    ///   lone selected row that leaves hands the selection to its nearest
    ///   surviving neighbour, so the arrow keys keep their place.
    mutating func reconcile(with order: [UUID], previousOrder: [UUID]? = nil) {
        guard !ids.isEmpty else { return }
        let visible = Set(order)
        if let sole, let previousOrder, !visible.contains(sole) {
            var cursor = KeyboardCursor(selection: sole)
            cursor.reconcile(with: order, previousOrder: previousOrder)
            if let neighbour = cursor.selection {
                select(neighbour)
                return
            }
        }
        ids.formIntersection(visible)
        if ids.isEmpty {
            clear()
            return
        }
        extent.formIntersection(visible)
        // An anchor naming a row that has gone would measure the next range
        // from nowhere, so it is dropped rather than guessed at.
        if let anchor, !visible.contains(anchor) { self.anchor = nil }
    }
}

/// Whether *some* list on screen has its selection bar up, for the parts of the app
/// that are not the list.
///
/// The app-wide create button reads it, since it floats over the
/// bottom-right corner the action bar occupies and would otherwise cover the
/// bar's own controls. The button lives in `RootView`, several layers above
/// whichever list owns the selection, and there is no binding between them —
/// so this is the narrow channel between the two rather than a second copy of
/// the selection.
///
/// Withdrawing the button is right for its own sake as well as for the layout:
/// "new to-do" is not an action on a selection, and a list mid-batch is not
/// where someone is about to start typing a new row.
@MainActor
@Observable
final class MultiSelectPresence {
    static let shared = MultiSelectPresence()

    private(set) var isActive = false

    /// The lists on screen with their action bar up.
    ///
    /// Counted by list rather than kept as one flag because lists overlap:
    /// going back from one list to another, or from tab to tab, the one
    /// returning appears before the one being left is gone, and its goodbye
    /// must not speak for the list that is staying.
    @ObservationIgnored private var lists: Set<UUID> = []

    /// How tall the action bar was last drawn, so the undo toast can sit above
    /// it rather than over its buttons.
    private(set) var barHeight: CGFloat = 0

    init() {}

    func setBarHeight(_ height: CGFloat) {
        guard barHeight != height else { return }
        barHeight = height
    }

    /// Called by a list as its selection, or the list itself, comes and goes.
    func setActive(_ active: Bool, for list: UUID) {
        if active { lists.insert(list) } else { lists.remove(list) }
        guard isActive == lists.isEmpty else { return }
        isActive = !lists.isEmpty
    }
}

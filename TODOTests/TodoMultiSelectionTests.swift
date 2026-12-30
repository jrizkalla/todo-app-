import Testing
import Foundation
import SwiftUI
@testable import TODO

/// What the selection gestures do to the set of picked rows.
///
/// The rules being pinned down here are the ones every list on every platform
/// has and nobody can quite state from memory — what a shift-click extends
/// *from*, what happens when it walks back towards its own anchor, and what a
/// modifier does before anything is selected at all. They are cheap to get
/// subtly wrong and expensive to notice.
struct TodoMultiSelectionTests {

    /// Five rows, in the order they are drawn.
    private let order: [UUID] = (0..<5).map { _ in UUID() }

    // MARK: Plain clicks

    @Test func plainClickSelectsOneRow() {
        var selection = TodoMultiSelection()
        selection.apply(.replace, to: order[2], in: order)

        #expect(selection.ids == [order[2]])
        #expect(selection.count == 1)
    }

    /// A plain click replaces rather than adds — otherwise there would be no
    /// way to narrow a selection back down without leaving the mode.
    @Test func plainClickReplacesTheSelection() {
        var selection = TodoMultiSelection()
        selection.apply(.toggle, to: order[0], in: order)
        selection.apply(.toggle, to: order[1], in: order)

        selection.apply(.replace, to: order[3], in: order)

        #expect(selection.ids == [order[3]])
    }

    // MARK: Toggle

    @Test func toggleAddsAndRemovesOneRowAtATime() {
        var selection = TodoMultiSelection()
        selection.apply(.toggle, to: order[1], in: order)
        selection.apply(.toggle, to: order[3], in: order)

        #expect(selection.ids == [order[1], order[3]])

        selection.apply(.toggle, to: order[1], in: order)

        #expect(selection.ids == [order[3]])
    }

    /// The bar appears on the first pick and goes once the last one is
    /// deselected — on macOS, where there is no mode to stay in.
    @Test func selectionGoesInactiveWhenEmptied() {
        var selection = TodoMultiSelection()
        selection.apply(.toggle, to: order[0], in: order)
        #expect(selection.isActive)

        selection.apply(.toggle, to: order[0], in: order)
        #expect(!selection.isActive)
    }

    // MARK: Shift-extension

    @Test func extendSelectsTheRangeFromTheAnchor() {
        var selection = TodoMultiSelection()
        selection.apply(.replace, to: order[1], in: order)

        selection.apply(.extend, to: order[3], in: order)

        #expect(selection.ids == [order[1], order[2], order[3]])
    }

    /// Ranges run both ways: shift-clicking *above* the anchor is as ordinary
    /// as clicking below it.
    @Test func extendWorksUpwards() {
        var selection = TodoMultiSelection()
        selection.apply(.replace, to: order[3], in: order)

        selection.apply(.extend, to: order[1], in: order)

        #expect(selection.ids == [order[1], order[2], order[3]])
    }

    /// The behaviour this model exists for: a second shift-click re-draws the
    /// range from the same fixed anchor rather than growing what is there. A
    /// union would make the selection grow-only, so walking the range back
    /// towards the anchor could never shrink it.
    @Test func repeatedExtendRedrawsFromTheAnchorRatherThanAccumulating() {
        var selection = TodoMultiSelection()
        selection.apply(.replace, to: order[0], in: order)
        selection.apply(.extend, to: order[4], in: order)
        #expect(selection.count == 5)

        selection.apply(.extend, to: order[2], in: order)

        #expect(selection.ids == [order[0], order[1], order[2]])
    }

    /// Rows picked out individually are not part of the range, so re-drawing
    /// it must not sweep them away.
    @Test func extendKeepsRowsPickedIndividuallyOutsideTheRange() {
        var selection = TodoMultiSelection()
        selection.apply(.toggle, to: order[4], in: order)
        selection.apply(.toggle, to: order[0], in: order)
        selection.apply(.extend, to: order[2], in: order)
        #expect(selection.ids == [order[0], order[1], order[2], order[4]])

        // Shrink the range; the individually picked row 4 stays.
        selection.apply(.extend, to: order[1], in: order)

        #expect(selection.ids == [order[0], order[1], order[4]])
    }

    /// Shift-clicking with nothing selected has nowhere to measure from, so it
    /// behaves as a plain pick rather than doing nothing.
    @Test func extendWithNoAnchorSelectsJustThatRow() {
        var selection = TodoMultiSelection()

        selection.apply(.extend, to: order[2], in: order)

        #expect(selection.ids == [order[2]])
        #expect(selection.anchor == order[2])
    }

    /// A Cmd-click moves the anchor, so the next shift-click measures from the
    /// row the user last touched rather than from wherever they began.
    @Test func toggleMovesTheAnchor() {
        var selection = TodoMultiSelection()
        selection.apply(.replace, to: order[0], in: order)
        selection.apply(.toggle, to: order[3], in: order)

        selection.apply(.extend, to: order[4], in: order)

        #expect(selection.ids == [order[0], order[3], order[4]])
    }

    // MARK: Mode

    /// iOS's Select button: the bar has to appear before anything is picked,
    /// or there is nowhere to press Done.
    @Test func explicitModeIsActiveWithNothingSelected() {
        var selection = TodoMultiSelection()
        selection.beginExplicit()

        #expect(selection.isActive)
        #expect(selection.count == 0)
    }

    /// Deselecting the last row ends the mode on iOS too: a Select mode with
    /// nothing picked is only a bar of actions with nothing to act on.
    @Test func explicitModeEndsWhenTheLastRowIsPutDown() {
        var selection = TodoMultiSelection()
        selection.beginExplicit()
        selection.apply(.toggle, to: order[0], in: order)
        selection.apply(.toggle, to: order[0], in: order)

        #expect(!selection.isActive)
        #expect(!selection.isExplicit)
    }

    /// Completing the whole batch filters every picked row out of Today; the
    /// mode goes with them.
    @Test func explicitModeEndsWhenEveryPickedRowLeaves() {
        var selection = TodoMultiSelection()
        selection.beginExplicit()
        selection.apply(.toggle, to: order[0], in: order)
        selection.apply(.toggle, to: order[1], in: order)

        selection.reconcile(with: [order[2], order[3]])

        #expect(!selection.isActive)
    }

    @Test func clearLeavesTheMode() {
        var selection = TodoMultiSelection()
        selection.beginExplicit()
        selection.apply(.toggle, to: order[0], in: order)

        selection.clear()

        #expect(!selection.isActive)
        #expect(selection.ids.isEmpty)
        #expect(selection.anchor == nil)
    }

    @Test func selectAllTakesEveryVisibleRow() {
        var selection = TodoMultiSelection()
        selection.selectAll(in: order)

        #expect(selection.ids == Set(order))
    }

    // MARK: One row

    /// One selected row is the same selection as several: the bar is up for it.
    @Test func selectingOneRowIsAnActiveSelection() {
        var selection = TodoMultiSelection()
        selection.select(order[1])

        #expect(selection.isActive)
        #expect(selection.sole == order[1])
    }

    /// iOS's flow: tap one, tap another to add it, tap both again to finish.
    @Test func aSecondRowJoinsTheFirst() {
        var selection = TodoMultiSelection()
        selection.select(order[1])
        selection.apply(.toggle, to: order[3], in: order)

        #expect(selection.ids == [order[1], order[3]])
        #expect(selection.sole == nil)

        selection.apply(.toggle, to: order[1], in: order)
        #expect(selection.sole == order[3])

        selection.apply(.toggle, to: order[3], in: order)
        #expect(!selection.isActive)
    }

    // MARK: Arrow keys

    @Test func arrowsStartAtAnEndOfTheList() {
        var down = TodoMultiSelection()
        down.move(.down, in: order)
        #expect(down.sole == order.first)

        var up = TodoMultiSelection()
        up.move(.up, in: order)
        #expect(up.sole == order.last)
    }

    /// Several rows narrow to one, carrying on from the row last clicked.
    @Test func arrowsCarryOnFromTheAnchor() {
        var selection = TodoMultiSelection()
        selection.select(order[0])
        selection.apply(.toggle, to: order[2], in: order)

        let moved = selection.move(.down, in: order)
        #expect(moved)
        #expect(selection.ids == [order[3]])
    }

    @Test func arrowsAtTheEndNarrowToTheRowTheyStartedFrom() {
        var selection = TodoMultiSelection()
        selection.select(order[0])
        selection.apply(.toggle, to: order[4], in: order)

        let narrowed = selection.move(.down, in: order)
        #expect(narrowed)
        #expect(selection.ids == [order[4]])

        let movedAgain = selection.move(.down, in: order)
        #expect(!movedAgain)
    }

    // MARK: Reconciling

    /// On a Mac, completing the one selected row passes the selection on.
    @Test func aLoneRowLeavingPassesTheSelectionToItsNeighbour() {
        var selection = TodoMultiSelection()
        selection.select(order[1])
        selection.reconcile(with: [order[0], order[2]], previousOrder: Array(order[0...2]))

        #expect(selection.sole == order[2])
    }

    /// Without a previous order, as on iOS, it simply ends.
    @Test func aLoneRowLeavingEndsTheSelectionWithoutAPreviousOrder() {
        var selection = TodoMultiSelection()
        selection.select(order[1])
        selection.reconcile(with: [order[0], order[2]])

        #expect(!selection.isActive)
    }

    /// Completing a batch in Today filters every one of them out; the count on
    /// the bar must not go on naming rows that are gone.
    @Test func reconcileDropsRowsThatLeftTheList() {
        var selection = TodoMultiSelection()
        selection.apply(.replace, to: order[0], in: order)
        selection.apply(.extend, to: order[2], in: order)

        selection.reconcile(with: [order[0], order[3], order[4]])

        #expect(selection.ids == [order[0]])
    }

    /// An anchor pointing at a row that has gone would measure the next range
    /// from nowhere.
    @Test func reconcileDropsAnAnchorThatLeft() {
        var selection = TodoMultiSelection()
        selection.apply(.replace, to: order[1], in: order)

        selection.reconcile(with: [order[0], order[2]])

        #expect(selection.anchor == nil)
        #expect(selection.ids.isEmpty)
    }

    /// A row leaving must not take the *previous range* bookkeeping with it in
    /// a way that makes the next extension misbehave.
    @Test func extendStillWorksAfterReconcile() {
        var selection = TodoMultiSelection()
        selection.apply(.replace, to: order[0], in: order)
        selection.apply(.extend, to: order[1], in: order)

        // Row 1 leaves; the anchor at row 0 survives.
        let remaining = [order[0], order[2], order[3], order[4]]
        selection.reconcile(with: remaining)
        #expect(selection.ids == [order[0]])

        selection.apply(.extend, to: order[3], in: remaining)

        #expect(selection.ids == [order[0], order[2], order[3]])
    }
}

/// What a click on a row means, given the modifier keys and the platform mode.
///
/// This is the macOS half of the feature stated as a rule rather than as three
/// gesture recognizers. The recognizers themselves belong to SwiftUI and only
/// fire on a real click — but which of them *should* win, and what an
/// unmodified click still has to do, is this app's decision and is exactly
/// what a regression would break silently.
struct RowClickIntentTests {

    /// An ordinary click selects the row alone.
    @Test func anUnmodifiedClickIsPlain() {
        #expect(RowClickIntent.resolve(modifiers: [], isSelecting: false) == .plain)
    }

    @Test func commandClickToggles() {
        #expect(RowClickIntent.resolve(modifiers: .command, isSelecting: false) == .toggle)
    }

    @Test func shiftClickExtends() {
        #expect(RowClickIntent.resolve(modifiers: .shift, isSelecting: false) == .extend)
    }

    /// Shift wins over Command, which is what every Mac list does.
    @Test func shiftBeatsCommandWhenBothAreDown() {
        #expect(RowClickIntent.resolve(modifiers: [.shift, .command], isSelecting: false) == .extend)
    }

    /// iOS's Select mode turns an unmodified tap into a toggle — the phone's
    /// substitute for having a Command key.
    @Test func anUnmodifiedTapTogglesInsideSelectMode() {
        #expect(RowClickIntent.resolve(modifiers: [], isSelecting: true) == .toggle)
    }

    /// Modifiers still win inside the mode, so a Mac running in a mode-like
    /// state — or an iPad with a keyboard — does not lose shift-ranges.
    @Test func shiftStillExtendsInsideSelectMode() {
        #expect(RowClickIntent.resolve(modifiers: .shift, isSelecting: true) == .extend)
    }

    /// Modifiers the app does not claim are not selection gestures; an
    /// Option-click must not silently behave like a Command-click.
    @Test func unclaimedModifiersFallThroughToAPlainClick() {
        #expect(RowClickIntent.resolve(modifiers: .option, isSelecting: false) == .plain)
        #expect(RowClickIntent.resolve(modifiers: .control, isSelecting: false) == .plain)
    }
}

/// Swiping a row on iOS: the way into Select mode as well as a way to pick
/// rows once inside it.
struct TodoMultiSelectionSwipeTests {

    private let order: [UUID] = (0..<4).map { _ in UUID() }

    @Test func swipingARowSelectsItAndTurnsTheModeOn() {
        var selection = TodoMultiSelection()
        selection.swipe(order[2], in: order)

        #expect(selection.ids == [order[2]])
        #expect(selection.isExplicit)
    }

    @Test func swipingAnotherRowAddsIt() {
        var selection = TodoMultiSelection()
        selection.swipe(order[0], in: order)
        selection.swipe(order[3], in: order)

        #expect(selection.ids == [order[0], order[3]])
    }

    @Test func swipingAPickedRowPutsItDown() {
        var selection = TodoMultiSelection()
        selection.swipe(order[1], in: order)
        selection.swipe(order[2], in: order)
        selection.swipe(order[1], in: order)

        #expect(selection.ids == [order[2]])
        #expect(selection.isActive)
    }

    /// Swiping the last picked row ends the mode rather than leaving an
    /// empty one behind.
    @Test func swipingTheLastPickedRowEndsTheMode() {
        var selection = TodoMultiSelection()
        selection.swipe(order[1], in: order)
        selection.swipe(order[1], in: order)

        #expect(!selection.isActive)
        #expect(!selection.isExplicit)
    }
}

/// Whether an action bar is up anywhere, which is what takes the create button
/// out of its way.
@MainActor
struct MultiSelectPresenceTests {
    private let list = UUID()
    private let other = UUID()

    @Test func followsOneListThroughLeavingAndComingBack() {
        let presence = MultiSelectPresence()
        presence.setActive(true, for: list)
        #expect(presence.isActive)
        presence.setActive(false, for: list)
        #expect(!presence.isActive)
        presence.setActive(true, for: list)
        #expect(presence.isActive)
    }

    /// Going back, the list returning appears before the one left is gone.
    @Test func aListLeavingDoesNotSpeakForTheOneReturning() {
        let presence = MultiSelectPresence()
        presence.setActive(true, for: list)
        presence.setActive(false, for: other)
        #expect(presence.isActive)
    }

    @Test func staysUpUntilTheLastListIsDone() {
        let presence = MultiSelectPresence()
        presence.setActive(true, for: list)
        presence.setActive(true, for: other)
        presence.setActive(true, for: other)
        presence.setActive(false, for: other)
        #expect(presence.isActive)
        presence.setActive(false, for: list)
        #expect(!presence.isActive)
    }
}

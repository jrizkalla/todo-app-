import CoreGraphics
import Foundation
import Testing
@testable import TODO

/// From a tap on a widget to the item on the Today page.
@MainActor
struct TodayFocusTests {
    @Test func aWidgetURLSurvivesTheTrip() {
        let id = UUID()
        #expect(AppURL.action(for: AppURL.today()) == .today(todo: nil))
        #expect(AppURL.action(for: AppURL.today(todo: id)) == .today(todo: id))
        #expect(AppURL.action(for: AppURL.newTodo) == .newTodo)
    }

    @Test func aBadItemStillOpensToday() {
        #expect(AppURL.action(for: URL(string: "todoapp://today?todo=nonsense")!) == .today(todo: nil))
        #expect(AppURL.action(for: URL(string: "other://today")!) == nil)
    }

    private func offset(_ y: CGFloat, height: CGFloat = 40) -> CGFloat {
        TodayFocus.offset(
            showing: CGRect(x: 0, y: y, width: 300, height: height),
            top: 600, end: 1500, pageHeight: 700, titleHeight: 44
        )
    }

    @Test func anItemGoesToTheMiddle() {
        #expect(offset(1330) == 1000)
    }

    @Test func thePageStaysUpAndWithinItsEnds() {
        #expect(offset(700) == 600)
        #expect(offset(2100) == 1500)
    }

    /// The page shows 600 to 1300, less the strip under the create button.
    @Test func anItemInViewFromTheTopDoesNotScroll() {
        #expect(offset(1000) == 600)
        #expect(offset(1180) == 600)
        #expect(offset(1181) > 800)
    }

    @Test func aTallItemKeepsItsTopInView() {
        #expect(offset(1200, height: 900) == 1140)
    }
}

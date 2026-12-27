import CoreGraphics
import SwiftUI
import Testing
@testable import TODO

/// How a tab comes on screen, given where the window was before.
@MainActor
struct TabTravelTests {
    private let screen = CGRect(x: 0, y: 0, width: 400, height: 800)

    @Test func theFirstTabJustAppears() {
        #expect(TabTravel().arrive(at: .today, in: screen) == .none)
    }

    @Test func aTabSlidesInFromItsOwnSide() {
        let travel = TabTravel()
        _ = travel.arrive(at: .today, in: screen)
        #expect(travel.arrive(at: .calendar, in: screen) == .slide(1))
        #expect(travel.arrive(at: .inbox, in: screen) == .slide(-1))
    }

    @Test func comingBackToTheSameTabDoesNotMove() {
        let travel = TabTravel()
        _ = travel.arrive(at: .today, in: screen)
        #expect(travel.arrive(at: .today, in: screen) == .none)
    }

    @Test func aCardsTabGrowsOutOfTheCardOnce() {
        let travel = TabTravel()
        _ = travel.arrive(at: .today, in: screen)
        travel.open(from: CGRect(x: 100, y: 200, width: 200, height: 400))
        #expect(travel.arrive(at: .calendar, in: screen) == .grow(UnitPoint(x: 0.5, y: 0.5)))
        // The next move has nothing to do with the card.
        #expect(travel.arrive(at: .today, in: screen) == .slide(-1))
    }

    @Test func aCardRunningOffScreenGrowsFromThePartInView() {
        let travel = TabTravel()
        _ = travel.arrive(at: .today, in: screen)
        travel.open(from: CGRect(x: 0, y: 400, width: 400, height: 2000))
        #expect(travel.arrive(at: .lists, in: screen) == .grow(UnitPoint(x: 0.5, y: 0.75)))
    }
}

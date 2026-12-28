import CoreGraphics
import Testing
@testable import TODO

/// Cards of very different heights changing places as one is dragged.
@MainActor
struct CardShuffleTests {
    private let shown: [TodayCard] = [.weather, .schedule, .anyTime]
    private let heights: [TodayCard: CGFloat] = [.weather: 260, .schedule: 180, .anyTime: 600]

    private func order(_ card: TodayCard, by distance: CGFloat) -> [TodayCard] {
        CardShuffleLayout.order(moving: card, by: distance, in: shown, heights: heights, spacing: 14)
    }

    @Test func aSmallMoveChangesNothing() {
        #expect(order(.weather, by: 60) == shown)
        #expect(order(.anyTime, by: -60) == shown)
        #expect(order(.schedule, by: 0) == shown)
    }

    /// Half of the 180-point schedule, and the gap before it.
    @Test func aCardGivesWayAtItsMiddle() {
        #expect(order(.weather, by: 103) == shown)
        #expect(order(.weather, by: 105) == [.schedule, .weather, .anyTime])
    }

    /// Any Time is 600 tall, and half of that would be 300.
    @Test func aTallCardGivesWaySooner() {
        #expect(order(.schedule, by: 14 + 109) == shown)
        #expect(order(.schedule, by: 14 + 111) == [.weather, .anyTime, .schedule])
    }

    @Test func aTallCardIsLiftedOverAShortOne() {
        #expect(order(.anyTime, by: -105) == [.weather, .anyTime, .schedule])
    }

    @Test func aLongDragPassesEveryCard() {
        #expect(order(.weather, by: 2000) == [.schedule, .anyTime, .weather])
        #expect(order(.anyTime, by: -2000) == [.anyTime, .weather, .schedule])
    }

    /// The gap the others leave is exactly the lifted card's own size.
    @Test func theOthersMakeRoom() {
        let new: [TodayCard] = [.schedule, .weather, .anyTime]
        func offset(_ card: TodayCard) -> CGFloat {
            CardShuffleLayout.offset(of: card, from: shown, to: new, heights: heights, spacing: 14)
        }
        #expect(offset(.schedule) == -274)
        #expect(offset(.weather) == 194)
        #expect(offset(.anyTime) == 0)
    }

    /// The column is 1068 tall, and the schedule starts 274 into it.
    @Test func aCardOnlyGivesALittlePastTheEnds() {
        func held(_ distance: CGFloat) -> CGFloat {
            CardShuffleLayout.held(.schedule, by: distance, in: shown, heights: heights, spacing: 14)
        }
        #expect(held(-200) == -200)
        #expect(held(-274) == -274)
        #expect(held(614) == 614)
        #expect(held(-280) < -274)
        #expect(held(-2000) > -274 - CardShuffleLayout.give)
        #expect(held(2000) > 614)
        #expect(held(2000) < 614 + CardShuffleLayout.give)
    }

    // MARK: A whole move

    private func shuffle() -> CardShuffle {
        let shuffle = CardShuffle()
        shuffle.heights = heights
        return shuffle
    }

    @Test func theOrderIsKeptOnlyAtTheEnd() {
        let shuffle = shuffle()
        var moves: [[TodayCard]] = []
        shuffle.pickUp(.weather, in: shown, at: .zero) { moves.append([$0, $1]) }
        shuffle.drag(by: CGSize(width: 0, height: 150))

        #expect(shuffle.order == [.schedule, .weather, .anyTime])
        #expect(moves.isEmpty)

        shuffle.letGo()
        shuffle.finish()
        #expect(moves == [[.weather, .schedule]])
        #expect(shuffle.lifted == nil)
        #expect(shuffle.offset(of: .schedule) == .zero)

        // The settling animation ending afterwards has nothing left to do.
        shuffle.finish()
        #expect(moves.count == 1)
    }

    @Test func aMoveTakenAwayKeepsTheOldOrder() {
        let shuffle = shuffle()
        var moved = false
        shuffle.pickUp(.weather, in: shown, at: .zero) { _, _ in moved = true }
        shuffle.drag(by: CGSize(width: 0, height: 150))
        shuffle.putBack()
        shuffle.finish()
        #expect(!moved)
    }

    /// Scrolling under a finger that is holding still moves the card too.
    @Test func scrollingCarriesTheCard() {
        let shuffle = shuffle()
        shuffle.pickUp(.weather, in: shown, at: .zero) { _, _ in }
        shuffle.drag(by: CGSize(width: 0, height: 50))
        shuffle.scroll(to: 70)
        #expect(shuffle.offset(of: .weather).height == 120)
        #expect(shuffle.order == [.schedule, .weather, .anyTime])
    }

    @Test func thePageScrollsOnlyTheWayTheCardIsHeaded() {
        let shuffle = shuffle()
        let screen = CGRect(x: 0, y: 60, width: 400, height: 700)
        // Picked up near the bottom.
        shuffle.pickUp(.weather, in: shown, at: CGPoint(x: 0, y: 740)) { _, _ in }
        #expect(shuffle.scrollSpeed(in: screen) == 0)
        shuffle.drag(by: CGSize(width: 0, height: 15))
        #expect(shuffle.scrollSpeed(in: screen) > 0)
        shuffle.drag(by: CGSize(width: 0, height: -300))
        #expect(shuffle.scrollSpeed(in: screen) == 0)
        shuffle.drag(by: CGSize(width: 0, height: -640))
        #expect(shuffle.scrollSpeed(in: screen) < 0)
    }
}

//
//  SnapMotionTests.swift
//  TODOTests
//

import Testing
@testable import TODO

/// The Today card's snap: fixed rates, so the time follows the distance.
struct SnapMotionTests {
    private func motion(_ distance: Double, from speed: Double = 0) -> SnapMotion {
        SnapMotion(
            distance: distance,
            initialSpeed: speed,
            acceleration: 20_000,
            deceleration: 20_000,
            maxSpeed: 3_000
        )
    }

    @Test func landsExactlyOnTheTarget() {
        for distance in [1.0, 40, 200, 633, 2_000] {
            for speed in [0.0, 800, 3_000, 9_000] {
                let move = motion(distance, from: speed)
                #expect(abs(move.position(at: move.duration) - distance) < 0.001)
                #expect(move.speed(at: move.duration) == 0)
            }
        }
    }

    @Test func neverRunsBackwardsOrPastTheTarget() {
        let move = motion(633, from: 1_400)
        var last = 0.0
        for step in 0...200 {
            let position = move.position(at: move.duration * Double(step) / 200)
            #expect(position >= last - 0.000_1)
            #expect(position <= 633 + 0.000_1)
            last = position
        }
    }

    @Test func aLongerMoveTakesLonger() {
        #expect(motion(100).duration < motion(300).duration)
        #expect(motion(300).duration < motion(633).duration)
    }

    @Test func aShortMoveNeverReachesTopSpeed() {
        // 2·√(d/a): speeding up half the way and slowing down the other half.
        let move = motion(100)
        #expect(move.cruiseTime == 0)
        #expect(abs(move.duration - 2 * (100.0 / 20_000).squareRoot()) < 0.000_1)
        #expect(move.peakSpeed < 3_000)
    }

    @Test func aLongMoveCruisesAtTopSpeed() {
        let move = motion(2_000)
        #expect(move.peakSpeed == 3_000)
        #expect(move.cruiseTime > 0)
    }

    @Test func carriesOnFromTheReleaseSpeed() {
        let move = motion(633, from: 1_400)
        #expect(move.speed(at: 0) == 1_400)
        #expect(move.duration < motion(633).duration)
    }

    @Test func aHardFlickIsNoFasterThanTopSpeed() {
        #expect(motion(633, from: 9_000) == motion(633, from: 3_000))
    }

    @Test func speedAwayFromTheTargetIsDropped() {
        #expect(motion(633, from: -1_400) == motion(633))
    }

    @Test func tooFastToStopInTimeSlowsHarderInsteadOfOvershooting() {
        // 3 000 pt/s needs 225 pt to stop at 20 000 pt/s²; give it 50.
        let move = motion(50, from: 3_000)
        #expect(move.deceleration > 20_000)
        #expect(move.accelerationTime == 0)
        #expect(abs(move.position(at: move.duration) - 50) < 0.001)
    }

    @Test func noDistanceIsNoMove() {
        let move = motion(0, from: 1_000)
        #expect(move.duration == 0)
        #expect(move.position(at: 1) == 0)
    }
}

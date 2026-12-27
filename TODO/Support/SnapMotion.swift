//
//  SnapMotion.swift
//  TODO
//

import SwiftUI

/// A move to a fixed point under constant acceleration, the way a physical
/// object would make it: speed up at a fixed rate to a top speed, hold it if
/// there is room, then slow at a fixed rate to stop exactly on the target.
///
/// The rates are what is fixed, not the time. A short hop is over quickly and
/// a long one takes longer, each at the same feel, rather than every move being
/// stretched or squeezed into one duration.
///
/// It can start already moving: a card let go mid-swipe carries on from the
/// speed it was released at instead of stopping dead and setting off again.
struct SnapMotion: Hashable {
    /// How far to travel, in points. Always positive: direction is the
    /// caller's business.
    let distance: Double

    /// Speed at the start, towards the target, in points per second.
    let initialSpeed: Double

    /// The rate the move speeds up at, in points per second squared.
    let acceleration: Double

    /// The rate it slows down at. Raised for this move only when it starts
    /// too fast to stop in time at the usual rate, so it never overshoots.
    let deceleration: Double

    /// The fastest it moves: what it cruises at on a long move.
    let peakSpeed: Double

    let accelerationTime: Double
    let cruiseTime: Double
    let decelerationTime: Double

    var duration: Double { accelerationTime + cruiseTime + decelerationTime }

    /// - Parameters:
    ///   - initialSpeed: towards the target. Speed away from it is dropped,
    ///     and anything above `maxSpeed` is capped, so a hard flick does not
    ///     make the move any faster than a gentle release.
    init(
        distance: Double,
        initialSpeed: Double = 0,
        acceleration: Double,
        deceleration: Double,
        maxSpeed: Double
    ) {
        let distance = max(distance, 0)
        let v0 = min(max(initialSpeed, 0), maxSpeed)
        self.distance = distance
        self.initialSpeed = v0
        self.acceleration = acceleration

        guard distance > 0 else {
            self.deceleration = deceleration
            peakSpeed = 0
            accelerationTime = 0
            cruiseTime = 0
            decelerationTime = 0
            return
        }

        // Already moving too fast to stop in time: slow down from the start,
        // just hard enough to land on the target.
        if v0 * v0 / (2 * deceleration) >= distance {
            let needed = v0 * v0 / (2 * distance)
            self.deceleration = needed
            peakSpeed = v0
            accelerationTime = 0
            cruiseTime = 0
            decelerationTime = v0 / needed
            return
        }
        self.deceleration = deceleration

        // The speed reached if it sped up the whole way and then slowed down
        // the whole way, with no cruise between.
        let unlimited = ((distance + v0 * v0 / (2 * acceleration))
            / (1 / (2 * acceleration) + 1 / (2 * deceleration))).squareRoot()
        let peak = min(unlimited, maxSpeed)
        peakSpeed = peak

        let speedingUp = (peak * peak - v0 * v0) / (2 * acceleration)
        let slowingDown = peak * peak / (2 * deceleration)
        accelerationTime = (peak - v0) / acceleration
        cruiseTime = max(distance - speedingUp - slowingDown, 0) / peak
        decelerationTime = peak / deceleration
    }

    /// Distance covered after `time` seconds, from 0 to `distance`.
    func position(at time: Double) -> Double {
        guard distance > 0 else { return 0 }
        let t = min(max(time, 0), duration)

        let t1 = min(t, accelerationTime)
        var covered = initialSpeed * t1 + acceleration * t1 * t1 / 2

        let t2 = min(max(t - accelerationTime, 0), cruiseTime)
        covered += peakSpeed * t2

        let t3 = min(max(t - accelerationTime - cruiseTime, 0), decelerationTime)
        covered += peakSpeed * t3 - deceleration * t3 * t3 / 2

        return min(covered, distance)
    }

    /// Speed after `time` seconds, in points per second.
    func speed(at time: Double) -> Double {
        guard distance > 0, time < duration else { return 0 }
        if time < accelerationTime { return initialSpeed + acceleration * time }
        if time < accelerationTime + cruiseTime { return peakSpeed }
        return max(peakSpeed - deceleration * (time - accelerationTime - cruiseTime), 0)
    }
}

/// `SnapMotion` as a SwiftUI animation, for whatever value it is applied to.
///
/// SwiftUI hands an animation the whole change as `value`; this moves it by
/// the share of the distance the motion has covered, so the same curve drives
/// a scroll position, an offset, or anything else that interpolates.
struct SnapAnimation: CustomAnimation {
    let motion: SnapMotion

    func animate<V: VectorArithmetic>(
        value: V, time: TimeInterval, context: inout AnimationContext<V>
    ) -> V? {
        guard motion.distance > 0, time < motion.duration else { return nil }
        return value.scaled(by: motion.position(at: time) / motion.distance)
    }

    func velocity<V: VectorArithmetic>(
        value: V, time: TimeInterval, context: AnimationContext<V>
    ) -> V? {
        guard motion.distance > 0 else { return nil }
        return value.scaled(by: motion.speed(at: time) / motion.distance)
    }
}

extension Animation {
    static func snap(_ motion: SnapMotion) -> Animation {
        Animation(SnapAnimation(motion: motion))
    }
}

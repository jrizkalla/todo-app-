//
//  FrameClock.swift
//  TODO
//

import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Calls back once per display frame: the timing behind an animation the app
/// drives by hand rather than through SwiftUI.
///
/// Needed where SwiftUI's own animations cannot reach. A scroll view animated
/// with `withAnimation` reports its destination straight away rather than
/// where it is on each frame, so anything computed from the scroll position
/// jumps to its end state while the content is still on its way there.
@MainActor
final class FrameClock {
    private var frame: ((TimeInterval) -> Bool)?
    private var completion: (() -> Void)?

    #if canImport(UIKit)
    private var link: CADisplayLink?
    #else
    private var timer: Timer?
    #endif

    /// Call `frame` once per frame with the time that frame will be on
    /// screen, until it returns `false`; then call `completion`.
    ///
    /// Times are seconds on the same clock as
    /// `ProcessInfo.processInfo.systemUptime`. Starting again replaces a run in
    /// progress without completing it.
    func run(
        _ frame: @escaping (TimeInterval) -> Bool,
        completion: @escaping () -> Void = {}
    ) {
        stop()
        self.frame = frame
        self.completion = completion

        #if canImport(UIKit)
        let link = CADisplayLink(target: Target(self), selector: #selector(Target.frame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        #else
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.advance(to: ProcessInfo.processInfo.systemUptime)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        #endif
    }

    /// End a run where it is, without its completion: for when the user takes
    /// hold of whatever it was moving.
    func stop() {
        #if canImport(UIKit)
        link?.invalidate()
        link = nil
        #else
        timer?.invalidate()
        timer = nil
        #endif
        frame = nil
        completion = nil
    }

    private func advance(to time: TimeInterval) {
        guard let frame else { return }
        if !frame(time) {
            let completion = completion
            stop()
            completion?()
        }
    }

    #if canImport(UIKit)
    /// The display link's target. A separate object because a display link
    /// holds its target strongly, which would keep the clock alive for as
    /// long as the link runs.
    private final class Target: NSObject {
        weak var clock: FrameClock?
        init(_ clock: FrameClock) { self.clock = clock }

        @objc func frame(_ link: CADisplayLink) {
            // The time the frame being prepared will be shown, not the time
            // of this callback, so the motion is sampled where the eye sees it.
            MainActor.assumeIsolated { clock?.advance(to: link.targetTimestamp) }
        }
    }
    #endif
}

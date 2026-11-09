//
//  TodayStatus.swift
//  TODO
//

import Foundation

/// The couple of words under the Today screen's wallpaper: where the day
/// stands, at a glance, before the user swipes up for the detail.
///
/// Counts the same rows as the Progress card (`ProgressSegment`), so "2 left"
/// at rest and "3 of 5 done" one swipe later can never disagree.
enum TodayStatus {
    static func phrase(done: Int, total: Int) -> String {
        let done = min(max(done, 0), total)
        let left = total - done

        guard total > 0 else { return "Nothing scheduled today" }
        guard left > 0 else { return "All done" }

        // Nothing finished yet: say how much the day holds, not "0% done".
        if done == 0 {
            return total == 1 ? "1 to-do today" : "\(total) to-dos today"
        }

        // The last couple are a count worth reading as a count.
        if left == 1 { return "1 left" }
        if left == 2 { return "2 left" }

        let fraction = Double(done) / Double(total)
        if fraction >= 0.75 { return "Almost there" }
        if fraction >= 0.5 { return "Halfway done" }
        return "\(left) to go"
    }
}

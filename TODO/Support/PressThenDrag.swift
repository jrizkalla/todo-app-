//
//  PressThenDrag.swift
//  TODO
//

import SwiftUI
#if os(iOS)
import UIKit
#endif

/// A long press that turns into a drag, built on UIKit's own recognizer.
///
/// SwiftUI's `LongPressGesture().sequenced(before: DragGesture())` takes the
/// touch away from the enclosing scroll views the moment it lands, even
/// attached simultaneously, so a swipe that began on a calendar block
/// neither scrolled the day nor paged to the next one. `UILongPressGestureRecognizer` takes part
/// in UIKit's own arbitration instead: if the finger moves before the press
/// duration is up, the press fails and the scroll view's pan gets the touch,
/// the same as for an event in Calendar. Held long enough, it recognizes and
/// keeps reporting the finger as it moves, which is the drag.
///
/// Translation is measured in global space, because what is being dragged is
/// itself what moves — a local reading would chase its own offset.
///
/// On macOS this type exists only so `BlockDragModifier` has the same shape
/// on both platforms; nothing attaches it there.
struct PressThenDrag {
    let minimumDuration: TimeInterval
    var isEnabled = true
    /// Set where a button may lie under the press. A button otherwise keeps
    /// the touch to itself however long it is held, and the press never
    /// succeeds. The button still thinks it was tapped when the finger lifts,
    /// so its action has to check whether the press was this instead.
    var worksOverButtons = false
    /// Given where the finger is, in global space, as the press succeeds.
    var onBegan: (CGPoint) -> Void = { _ in }
    let onChanged: (CGSize) -> Void
    let onEnded: () -> Void
    let onCancelled: () -> Void
}

#if os(iOS)
extension PressThenDrag: UIGestureRecognizerRepresentable {
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var start: CGPoint = .zero

        /// Beside anything but a scroll: that and this must still exclude each
        /// other, or the page would slide along under a drag.
        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            !(other is UIPanGestureRecognizer)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = minimumDuration
        recognizer.isEnabled = isEnabled
        if worksOverButtons { recognizer.delegate = context.coordinator }
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        // Turning one off cancels it, so only when it really changes.
        if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(
        _ recognizer: UILongPressGestureRecognizer,
        context: Context
    ) {
        let location = context.converter.location(in: .global)

        switch recognizer.state {
        case .began:
            context.coordinator.start = location
            onBegan(location)
            onChanged(.zero)
        case .changed:
            let start = context.coordinator.start
            onChanged(CGSize(width: location.x - start.x, height: location.y - start.y))
        case .ended:
            onEnded()
        case .cancelled, .failed:
            onCancelled()
        default:
            break
        }
    }
}
#endif

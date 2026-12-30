#if os(iOS)
import SwiftUI

/// Sits unseen in a screen and says when the user has come back to it.
///
/// `onAppear` cannot say that: it runs as a swipe back *starts*, when the
/// screen is first uncovered and the user may still change their mind. Acting
/// on it then ends the swipe at once, with the screen being left cut away
/// under the finger. UIKit knows whether a finger is driving the move, and
/// tells a view controller it has appeared only if the move went through.
private struct ScreenReturn: UIViewControllerRepresentable {
    let onReturn: () -> Void

    func makeUIViewController(context: Context) -> Watcher {
        let watcher = Watcher()
        watcher.view.isUserInteractionEnabled = false
        watcher.view.isAccessibilityElement = false
        return watcher
    }

    func updateUIViewController(_ watcher: Watcher, context: Context) {
        watcher.onReturn = onReturn
    }

    final class Watcher: UIViewController {
        var onReturn: (() -> Void)?
        /// Whether a swipe is uncovering this screen, and has yet to finish.
        private var isSwiping = false

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            isSwiping = transitionCoordinator?.initiallyInteractive ?? false
            // The back button, or no animation at all: nothing to call off.
            if !isSwiping { onReturn?() }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard isSwiping else { return }
            isSwiping = false
            onReturn?()
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            isSwiping = false
        }
    }
}

extension View {
    /// Run `action` when this screen comes back into view: at once for the
    /// back button, and for a swipe only when it has finished, and not at all
    /// if it is called off.
    func onScreenReturn(perform action: @escaping () -> Void) -> some View {
        background(ScreenReturn(onReturn: action).accessibilityHidden(true))
    }
}
#endif

#if os(iOS)
import SwiftUI
import UIKit

/// Swipe a row left to select it; keep going to delete it.
///
/// The row slides with the finger over a blue "select" action. Let go past
/// the first threshold and the row springs back selected, which also turns
/// the list's Select mode on. Nothing about the row changes before the finger
/// lifts: the action behind it is the only sign of what letting go will do,
/// so a swipe dragged back before release leaves no trace. Swipe all the way
/// across and the action turns red: letting go there deletes, without asking —
/// the delete can be undone, and a swipe that long is no accident.
///
/// Once begun, the swipe is the row's until the finger lifts. Only its
/// sideways travel counts: the finger can wander up or down — off the row,
/// over its neighbours — and the row keeps following it, so a thumb's arc
/// never turns a swipe into something else part-way through.
///
/// Not `swipeActions`. Those leave their buttons sitting out for a second tap
/// on a partial swipe, where this acts on release.
struct TodoSwipeToSelect: ViewModifier {
    /// Off while the row's title has the caret, where a sideways drag belongs
    /// to the text.
    let isEnabled: Bool
    /// The gap the list leaves above and below the row, which the action and
    /// the sliding row cover so they line up with the row's selection tint.
    let verticalBleed: EdgeInsets
    /// The finger lifted past the select threshold.
    let onSelect: () -> Void
    let onDelete: () -> Void

    private enum Stage: Equatable {
        case idle, tracking, armed, deleteArmed
    }

    @State private var offset: CGFloat = 0
    @State private var stage: Stage = .idle
    @State private var width: CGFloat = 0
    /// Bumped on each release that selects, for the haptic that marks it.
    @State private var selections = 0

    /// How far a swipe has to travel to select. Short, because selecting is
    /// cheap to undo — another swipe or tap puts it back.
    private static let selectDistance: CGFloat = 64
    /// How close to the row's leading edge the finger has to be carried to
    /// delete, as a fraction of the row's width: the swipe has to reach the
    /// end. Measured where the finger *is*, not how far it travelled, so a
    /// swipe started mid-row can still get there — a distance threshold set
    /// high enough to mean "the end" was out of reach from anywhere but the
    /// row's far right.
    private static let deleteEdgeFraction: CGFloat = 0.15
    /// And how far it has to have come, so a short flick that starts near the
    /// leading edge is never a delete.
    private static let deleteMinimumTravelFraction: CGFloat = 0.4

    func body(content: Content) -> some View {
        content
            // The row needs a face of its own while it slides, or the action
            // behind it would show through every gap between its labels.
            .background {
                RoundedRectangle(cornerRadius: Theme.Metrics.cornerRadius)
                    .fill(Color.rowCard)
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.Metrics.cornerRadius)
                            .strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1)
                    }
                    .padding(.top, -verticalBleed.top)
                    .padding(.bottom, -verticalBleed.bottom)
                    .opacity(offset < 0 ? 1 : 0)
            }
            .offset(x: offset)
            .background(alignment: .trailing) {
                action
                    .padding(.top, -verticalBleed.top)
                    .padding(.bottom, -verticalBleed.bottom)
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
            .background {
                SwipePanRecognizer(isEnabled: isEnabled) { phase in
                    handle(phase)
                }
            }
            // Delete is marked as the swipe reaches it, since it changes what
            // the swipe will do; selecting is marked when it happens.
            .sensoryFeedback(trigger: stage) { _, new in
                new == .deleteArmed ? .impact(weight: .medium) : nil
            }
            .sensoryFeedback(.impact(weight: .light), trigger: selections)
            .accessibilityAction(named: "Select") { onSelect() }
            .accessibilityAction(named: "Delete") { onDelete() }
    }

    /// What the swipe uncovers: the select action, or delete once the swipe
    /// is long enough for letting go to mean that.
    private var action: some View {
        let isDelete = stage == .deleteArmed
        let revealed = max(0, -offset)
        return RoundedRectangle(cornerRadius: Theme.Metrics.cornerRadius)
            .fill(isDelete ? Color.red : Color.accentColor)
            // Tucked under the row's rounded trailing corner so no white
            // shows between the two.
            .frame(width: revealed + Theme.Metrics.cornerRadius * 2)
            .overlay {
                Image(systemName: isDelete ? "trash" : "list.bullet")
                    // Mirrored so the dots sit at the end of each line, like
                    // the selection marks the rows grow on the right.
                    .scaleEffect(x: isDelete ? 1 : -1)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: max(revealed, 0))
                    .padding(.leading, Theme.Metrics.cornerRadius * 2)
                    .opacity(revealed > 12 ? 1 : 0)
            }
            .opacity(revealed > 0 ? 1 : 0)
            .animation(Theme.Animation.quick, value: isDelete)
    }

    private func handle(_ phase: SwipePanRecognizer.Phase) {
        switch phase {
        case .changed(let translation, let position):
            offset = min(0, translation)
            let travel = -offset
            let reachedEnd = width > 0
                && position <= width * Self.deleteEdgeFraction
                && travel >= width * Self.deleteMinimumTravelFraction
            let next: Stage = if reachedEnd {
                .deleteArmed
            } else if travel >= Self.selectDistance {
                .armed
            } else {
                .tracking
            }
            stage = next

        case .ended:
            finish(committing: true)
        case .cancelled:
            finish(committing: false)
        }
    }

    private func finish(committing: Bool) {
        let ended = stage
        stage = .idle
        switch ended {
        case .armed where committing:
            selections += 1
            onSelect()
            withAnimation(Theme.Animation.rowExpand) { offset = 0 }
        case .deleteArmed where committing:
            // Out the way it was going, then gone; the list's own removal
            // animation closes the gap.
            withAnimation(.easeOut(duration: 0.18)) { offset = -width - 40 } completion: {
                onDelete()
                offset = 0
            }
        default:
            withAnimation(Theme.Animation.rowExpand) { offset = 0 }
        }
    }
}

/// The pan behind the swipe, as a UIKit recognizer.
///
/// A SwiftUI `DragGesture` on a row inside a `List` takes the touch from the
/// list's own scrolling. This begins only for a drag that starts out leftward
/// and mostly sideways, and otherwise fails at once, so the list scrolls, the
/// leading "When" swipe still works, and a long press still lifts the row.
/// Once begun it keeps the touch for itself until the finger lifts, wherever
/// the finger goes: UIKit goes on reporting a recognized pan outside the view
/// it started on, and the list's scrolling is held off for as long as this
/// has not failed — see `shouldBeRequiredToFailBy`.
///
/// Attached by hand rather than through `UIGestureRecognizerRepresentable`,
/// which SwiftUI never instantiated inside a `List` row: an invisible view
/// laid behind the row finds the list cell above it and adds the recognizer
/// there, accepting only touches that start inside the row it sits behind —
/// a parent and its subtasks share one cell.
struct SwipePanRecognizer: UIViewRepresentable {
    enum Phase {
        /// How far the finger has moved sideways since the swipe began, and
        /// where it is now across the row, from its leading edge.
        case changed(translation: CGFloat, position: CGFloat)
        case ended
        case cancelled
    }

    let isEnabled: Bool
    let onPhase: (Phase) -> Void

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        anchor.coordinator = context.coordinator
        context.coordinator.anchor = anchor
        return anchor
    }

    func updateUIView(_ anchor: Anchor, context: Context) {
        context.coordinator.onPhase = onPhase
        context.coordinator.pan.isEnabled = isEnabled
    }

    static func dismantleUIView(_ anchor: Anchor, coordinator: Coordinator) {
        coordinator.detach()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPhase: onPhase) }

    /// Sits behind the row, sized to it, and hosts nothing.
    final class Anchor: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                coordinator?.detach()
            } else {
                coordinator?.attach()
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onPhase: (Phase) -> Void
        weak var anchor: UIView?
        private weak var host: UIView?
        let pan = UIPanGestureRecognizer()

        init(onPhase: @escaping (Phase) -> Void) {
            self.onPhase = onPhase
            super.init()
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            pan.addTarget(self, action: #selector(handle(_:)))
        }

        /// The list cell the row is drawn in. A recognizer only sees touches
        /// whose hit-tested view is inside the view it is on, and SwiftUI
        /// takes the hit at the cell's hosting view — so this anchor's own
        /// host, which sits beside the row rather than under the finger, never
        /// sees one. The cell is above both.
        func attach() {
            var candidate = anchor?.superview
            while let view = candidate, !(view is UICollectionViewCell) {
                candidate = view.superview
            }
            guard let cell = candidate, cell !== host else { return }
            detach()
            cell.addGestureRecognizer(pan)
            host = cell
        }

        func detach() {
            host?.removeGestureRecognizer(pan)
            host = nil
        }

        @objc private func handle(_ recognizer: UIPanGestureRecognizer) {
            switch recognizer.state {
            case .began, .changed:
                onPhase(.changed(
                    translation: recognizer.translation(in: recognizer.view).x,
                    position: recognizer.location(in: anchor).x
                ))
            case .ended:
                onPhase(.ended)
            case .cancelled, .failed:
                onPhase(.cancelled)
            default:
                break
            }
        }

        // MARK: UIGestureRecognizerDelegate

        /// Only touches that land on this row — the cell may hold several.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let anchor else { return false }
            return anchor.bounds.contains(touch.location(in: anchor))
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            let velocity = pan.velocity(in: pan.view)
            return velocity.x < 0 && abs(velocity.x) > abs(velocity.y) * 1.2
        }

        /// The list's own pans — its scrolling, and the swipe handler behind
        /// the leading "When" action — wait for this one to give up. Without
        /// that, the swipe handler can claim a sideways drag before this one is
        /// asked. It gives up at once on anything but a leftward swipe, so
        /// they lose nothing.
        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            other is UIPanGestureRecognizer && other !== pan
        }
    }
}

extension View {
    /// Attach swipe-to-select, with delete on a full swipe. See
    /// `TodoSwipeToSelect`.
    func todoSwipeToSelect(
        isEnabled: Bool,
        verticalBleed: EdgeInsets,
        onSelect: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) -> some View {
        modifier(TodoSwipeToSelect(
            isEnabled: isEnabled,
            verticalBleed: verticalBleed,
            onSelect: onSelect,
            onDelete: onDelete
        ))
    }
}
#endif

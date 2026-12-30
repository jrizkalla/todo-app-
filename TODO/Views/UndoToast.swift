import SwiftUI
import SwiftData

/// The transient "Undo" offer shown after a hard-to-reverse action.
///
/// The counterpart to Cmd+Z: on iOS there is no keyboard to press, so the
/// affordance has to appear on screen. It is deliberately small and short-lived
/// — the action already happened, and the toast is an offer, not a
/// confirmation the user has to dismiss before carrying on.
///
/// Attached once, at the app shell, rather than per list. The action that
/// raised it usually moved a row *out* of the list the user was on, so a toast
/// owned by that list would animate away together with the row it was offering
/// to bring back.
struct UndoToast: View {
    @State private var undoStack = UndoStack.shared
    @Environment(\.modelContext) private var context

    /// Go to the to-dos the action created. Handed in by the window the toast
    /// is drawn in, so Open moves that window and no other.
    var onOpen: ([UUID]) -> Void = { _ in }

    /// How long the offer stands before it fades on its own.
    private static let duration: Duration = .seconds(4)

    var body: some View {
        // Rendered from the stack's toast rather than a local copy, so undoing
        // from the keyboard on a Mac with a Catalyst-style window also clears
        // whatever the toast was offering.
        if let action = undoStack.toast {
            // Between the create button and the opposite edge there is not
            // always room for a long name and two worded buttons, so Open
            // gives up its word before the name is cut short.
            ViewThatFits(in: .horizontal) {
                offer(action, opensWithSymbol: false)
                offer(action, opensWithSymbol: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background {
                Capsule().fill(.regularMaterial)
            }
            .overlay {
                Capsule().strokeBorder(.separator.opacity(0.6), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
            // A swipe down is the other way to say "not interested", matching
            // how the system's own transient banners behave.
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onEnded { value in
                        guard value.translation.height > 0 else { return }
                        withAnimation(Theme.Animation.panel) { undoStack.dismissToast() }
                    }
            )
            .transition(.move(edge: .bottom).combined(with: .opacity))
            // Keyed to the generation rather than to the action, so a second
            // action replacing the first restarts the clock instead of
            // inheriting what was left of the previous one.
            .task(id: undoStack.toastGeneration) {
                let generation = undoStack.toastGeneration
                try? await Task.sleep(for: Self.duration)
                guard !Task.isCancelled else { return }
                withAnimation(Theme.Animation.panel) {
                    undoStack.dismissToast(ifGeneration: generation)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(action.name). Double tap Undo to reverse it.")
        }
    }

    private func offer(_ action: UndoableAction, opensWithSymbol: Bool) -> some View {
        HStack(spacing: 12) {
            Text(action.name)
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(1)

            Group {
                Button("Undo") {
                    undoStack.undo(in: context)
                }

                if !action.created.isEmpty {
                    Button {
                        undoStack.dismissToast()
                        onOpen(action.created)
                    } label: {
                        if opensWithSymbol {
                            Image(systemName: "arrow.right.circle.fill")
                        } else {
                            Text("Open")
                        }
                    }
                    .accessibilityLabel("Open")
                    .accessibilityHint(
                        action.created.count == 1
                            ? "Goes to the new to-do"
                            : "Shows the new to-dos in Recently Added"
                    )
                }
            }
            .font(.callout.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .lineLimit(1)
            .fixedSize()
        }
    }
}

extension View {
    /// Float the undo offer above this view, clear of the tab bar and of the
    /// multi-select bar.
    ///
    /// - Parameter onOpen: goes to the to-dos with these ids, for an action
    ///   that created some.
    func undoToast(onOpen: @escaping ([UUID]) -> Void) -> some View {
        modifier(UndoToastPlacement(onOpen: onOpen))
    }
}

/// Keeps the toast off every other control along the bottom edge.
///
/// Not only for looks: its Undo button takes any tap that lands on it, so when
/// it covered the tab bar, clearing a deadline and then tapping a tab put the
/// deadline straight back.
private struct UndoToastPlacement: ViewModifier {
    let onOpen: ([UUID]) -> Void

    @State private var multiSelect = MultiSelectPresence.shared

    /// How far the toast sits above whatever is under it.
    private static let gap: CGFloat = 8

    private var bottomClearance: CGFloat {
        let base = Theme.Metrics.createButtonTabBarClearance + Self.gap
        guard multiSelect.isActive else { return base }
        return base + Theme.Metrics.panelInset + multiSelect.barHeight
    }

    /// Room for the create button, which shares the toast's height on screen
    /// whenever the multi-select bar is down.
    private var sideClearance: CGFloat {
        multiSelect.isActive
            ? Theme.Metrics.panelInset
            : Theme.Metrics.createButtonInset + Theme.Metrics.createButtonSize + Self.gap
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            UndoToast(onOpen: onOpen)
                .padding(.horizontal, sideClearance)
                .padding(.bottom, bottomClearance)
                .animation(Theme.Animation.panel, value: bottomClearance)
                // The toast is an offer, not a layer over the app: anywhere it
                // is not drawn stays touchable, so the list underneath keeps
                // taking taps while it is on screen.
                .allowsHitTesting(true)
        }
        .animation(Theme.Animation.panel, value: UndoStack.shared.toastGeneration)
    }
}

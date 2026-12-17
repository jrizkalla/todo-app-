import SwiftUI

/// What the floating create button is showing besides itself.
enum CreateControlExpansion: Equatable {
    /// Just the button.
    case none
    /// The hold picker: Inbox, Today and This Week on a quarter circle around
    /// the button, waiting for it to be dragged onto one.
    case picker
    /// The menu a tap opens where "new" is not a to-do — the Lists sidebar,
    /// whose own things are spaces and projects.
    case menu
}

/// What the hold picker offers, and where each sits around the button.
///
/// A quarter circle opening up and to the left of the button, which is in the
/// bottom trailing corner: Inbox straight left, then Today and This Week, and
/// Brain Dump straight up. Each is a short drag of the thumb from the button.
///
/// Three are lists, which file a blank to-do there. Brain Dump is not a list: it
/// opens the overlay that turns speech into to-dos, which is why it has no
/// `destination`.
nonisolated enum QuickCreateTarget: CaseIterable, Identifiable, Hashable, Sendable {
    case inbox, today, thisWeek, brainDump

    var id: Self { self }

    var destination: ListDestination? {
        switch self {
        case .inbox: .inbox
        case .today: .today
        case .thisWeek: .thisWeek
        case .brainDump: nil
        }
    }

    @MainActor
    var symbolName: String {
        destination?.symbolName ?? "mic.fill"
    }

    /// Measured anticlockwise from the button's right, like a unit circle.
    var angle: Angle {
        switch self {
        case .inbox: .degrees(180)
        case .today: .degrees(150)
        case .thisWeek: .degrees(120)
        case .brainDump: .degrees(90)
        }
    }

    /// The sidebar's own colour for the list, so the picker reads as the same
    /// three lists — and purple for Brain Dump, which is no list.
    var tint: Color {
        switch self {
        case .inbox: .blue
        case .today: .yellow
        case .thisWeek: .green
        case .brainDump: .purple
        }
    }

    /// Where the target's centre sits relative to the button's, `radius` out.
    func offset(radius: CGFloat) -> CGSize {
        CGSize(
            width: radius * cos(angle.radians),
            height: -radius * sin(angle.radians)
        )
    }
}

/// One row in the create button's menu.
struct CreateMenuItem: Identifiable {
    let title: String
    let systemImage: String
    let action: () -> Void

    var id: String { title }
}

/// The floating "new" button, shared by every tab.
///
/// Three interactions, all on the one circle:
///
/// - **Tap** — `onTap`. What that means is the open screen's business, which
///   is why it is a bare closure; `RootView` routes it.
/// - **Tap, where "new" is not a to-do** — `onTap` sets `expansion` to
///   `.menu`, and `menuItems` open above the button; another tap closes them.
/// - **Press and hold** — fans Inbox, Today, This Week and Brain Dump out on a
///   quarter circle. The button follows the finger, and letting go over one
///   of them calls `onPick`; letting go anywhere else puts everything back.
///
/// A drag gesture rather than a `Button`, because a button cannot tell a tap
/// from a hold-and-drag: one gesture sees the touch from start to finish and
/// decides which it was.
struct CreateButton: View {
    @Binding var expansion: CreateControlExpansion
    /// What the menu offers, when `expansion` is `.menu`. Whether a tap
    /// opens it is `onTap`'s call, made when the tap lands.
    var menuItems: [CreateMenuItem] = []
    let onTap: () -> Void
    let onPick: (QuickCreateTarget) -> Void

    /// How far the finger has moved the button while picking.
    @State private var dragOffset: CGSize = .zero
    /// The target the button is over, if any.
    @State private var hovered: QuickCreateTarget?
    /// Whether a finger is down on the button, for the pressed look.
    @State private var isPressed = false
    /// The pending hold: fires the picker if the finger is still down when it
    /// wakes.
    @State private var holdTask: Task<Void, Never>?
    /// The targets out on the ring. Filled one at a time as the picker opens,
    /// so they fan out in order, and emptied all at once as it closes.
    ///
    /// Inserted rather than faded: inside a glass container a shape at zero
    /// opacity still draws its glass, so a hidden target has to not be there.
    @State private var shownTargets: Set<QuickCreateTarget> = []
    @State private var fanTask: Task<Void, Never>?
    @Namespace private var glassNamespace

    private let size = Theme.Metrics.createButtonSize
    private let radius = Theme.Metrics.createPickerRadius
    private let targetSize = Theme.Metrics.createPickerTargetSize

    /// How long a press must last to become a hold.
    private let holdDelay: Duration = .milliseconds(320)
    /// Moving this far before the hold fires opens the picker at once: a
    /// press that is already dragging is not going to be a tap.
    private let dragSlop: CGFloat = 12
    /// How near a target's centre the finger must be to pick it. Wider than
    /// the target itself, so a short drag toward it is enough; where two
    /// targets' zones overlap the nearer one wins.
    private var catchRadius: CGFloat { targetSize * 1.1 }

    private var isPicking: Bool { expansion == .picker }
    private var isShowingMenu: Bool { expansion == .menu }

    var body: some View {
        GlassEffectContainer(spacing: Theme.Metrics.createPickerMergeSpacing) {
            ZStack {
                ForEach(QuickCreateTarget.allCases) { target in
                    if shownTargets.contains(target) {
                        targetView(target)
                    }
                }

                button
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if isShowingMenu, !menuItems.isEmpty {
                menu(menuItems)
                    .offset(y: -(size + 12))
                    .transition(
                        .scale(scale: 0.3, anchor: .bottomTrailing)
                            .combined(with: .opacity)
                    )
            }
        }
        .padding(.trailing, Theme.Metrics.createButtonInset)
        .padding(.bottom, Theme.Metrics.createButtonInset)
        .onChange(of: isPicking) { _, picking in fan(open: picking) }
        .sensoryFeedback(.impact(weight: .medium), trigger: isPicking) { _, picking in picking }
        .sensoryFeedback(.selection, trigger: hovered) { _, target in target != nil }
    }

    // MARK: The button

    private var button: some View {
        // Over a target the button takes on its icon, so the two merged glass
        // shapes read as one list rather than a + on top of a star.
        Image(systemName: hovered?.symbolName ?? "plus")
            .font(.system(size: Theme.Metrics.createButtonGlyphSize, weight: .semibold))
            .foregroundStyle(.white)
            .contentTransition(.symbolEffect(.replace))
            // A × while the menu is open, which is also how it closes.
            .rotationEffect(.degrees(isShowingMenu ? 45 : 0))
            .frame(width: size, height: size)
            .glassEffect(
                .regular.tint(hovered?.tint ?? Color.accentColor).interactive(),
                in: .circle
            )
            .glassEffectID("create", in: glassNamespace)
            .contentShape(.circle)
            .scaleEffect(scale)
            .offset(dragOffset)
            .gesture(pressGesture)
            // On the circle alone, not the container, so the menu's rows stay
            // reachable as rows of their own.
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(isShowingMenu ? "Close" : "New")
            .accessibilityHint("Touch and hold to choose a list, or to speak your to-dos")
            .accessibilityAction { handleTap() }
            .modifier(PickerAccessibilityActions(onPick: onPick))
            .animation(Theme.Animation.quick, value: isPressed)
            .animation(Theme.Animation.quick, value: hovered)
            .animation(Theme.Animation.panel, value: isShowingMenu)
    }

    private var scale: CGFloat {
        if hovered != nil { return 0.82 }
        if isPicking { return 0.9 }
        return isPressed ? 0.92 : 1
    }

    // MARK: The picker

    private func targetView(_ target: QuickCreateTarget) -> some View {
        let isHovered = hovered == target

        return Image(systemName: target.symbolName)
            .font(.system(size: Theme.Metrics.createPickerGlyphSize, weight: .semibold))
            .foregroundStyle(target.tint)
            // The button carries the icon while it is over this target.
            .opacity(isHovered ? 0 : 1)
            .frame(width: targetSize, height: targetSize)
            .glassEffect(
                isHovered ? .regular.tint(target.tint) : .regular,
                in: .circle
            )
            // Sharing the container with the button, each target beads off
            // the button's glass as it comes in and is absorbed as it goes.
            .glassEffectID(target, in: glassNamespace)
            .glassEffectTransition(.matchedGeometry)
            .scaleEffect(isHovered ? 1.18 : 1)
            .offset(target.offset(radius: radius))
            .animation(Theme.Animation.quick, value: isHovered)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Fan the targets out in order — Inbox, Today, This Week, Brain Dump — or
    /// take them all back at once, so letting go never waits on the fan.
    private func fan(open: Bool) {
        fanTask?.cancel()
        guard open else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { shownTargets = [] }
            return
        }
        fanTask = Task { @MainActor in
            for (index, target) in QuickCreateTarget.allCases.enumerated() {
                if index > 0 { try? await Task.sleep(for: .milliseconds(40)) }
                guard !Task.isCancelled, isPicking else { return }
                _ = withAnimation(.spring(response: 0.38, dampingFraction: 0.72)) {
                    shownTargets.insert(target)
                }
            }
        }
    }

    // MARK: The menu

    private func menu(_ items: [CreateMenuItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Divider().padding(.leading, 52)
                }
                Button {
                    item.action()
                } label: {
                    Label {
                        Text(item.title)
                            .foregroundStyle(.primary)
                    } icon: {
                        Image(systemName: item.systemImage)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 24)
                    }
                    .font(.body)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 220)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
    }

    // MARK: The gesture

    /// One gesture for tap, hold and drag, told apart by time and distance.
    ///
    /// Measured in global space: the button moves with the finger, and in its
    /// own space every move would shift the origin it is measured from.
    private var pressGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if !isPressed {
                    isPressed = true
                    scheduleHold()
                }

                if isPicking {
                    track(value.translation)
                } else if value.translation.magnitude > dragSlop {
                    beginPicking()
                    track(value.translation)
                }
            }
            .onEnded { value in
                holdTask?.cancel()
                holdTask = nil
                isPressed = false

                if isPicking {
                    finishPicking()
                } else if value.translation.magnitude <= dragSlop {
                    handleTap()
                }
            }
    }

    private func scheduleHold() {
        holdTask?.cancel()
        holdTask = Task { @MainActor in
            try? await Task.sleep(for: holdDelay)
            guard !Task.isCancelled, isPressed, !isPicking else { return }
            beginPicking()
        }
    }

    private func beginPicking() {
        holdTask?.cancel()
        holdTask = nil
        withAnimation(Theme.Animation.panel) { expansion = .picker }
    }

    /// Follow the finger, and work out which target it is over.
    private func track(_ translation: CGSize) {
        // A little give past the ring, then resistance, so the button cannot
        // be dragged off across the screen.
        let reach = radius + targetSize / 2
        let distance = translation.magnitude
        var offset = translation
        if distance > reach {
            let excess = distance - reach
            let damped = reach + excess / (1 + excess / 40)
            offset = translation.scaled(by: damped / distance)
        }

        withAnimation(.interactiveSpring(response: 0.18, dampingFraction: 0.86)) {
            dragOffset = offset
        }

        let nearest = QuickCreateTarget.allCases.min {
            (offset - $0.offset(radius: radius)).magnitude
                < (offset - $1.offset(radius: radius)).magnitude
        }
        let isClose = nearest.map {
            (offset - $0.offset(radius: radius)).magnitude < catchRadius
        } ?? false
        let target = isClose ? nearest : nil
        if target != hovered { hovered = target }
    }

    private func finishPicking() {
        let picked = hovered
        withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
            dragOffset = .zero
            hovered = nil
            expansion = .none
        }
        // A beat later, so the collapse is under way before the list it
        // opens is built: in the same frame, building it stalled the fan
        // halfway home.
        if let picked {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(160))
                onPick(picked)
            }
        }
    }

    /// A tap closes the menu when it is open — the button is a × then — and
    /// otherwise is the screen's to answer.
    private func handleTap() {
        if isShowingMenu {
            withAnimation(Theme.Animation.panel) { expansion = .none }
        } else {
            onTap()
        }
    }
}

/// VoiceOver's way into the hold picker: one named action per list.
private struct PickerAccessibilityActions: ViewModifier {
    let onPick: (QuickCreateTarget) -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityAction(named: "New To-Do in Inbox") { onPick(.inbox) }
            .accessibilityAction(named: "New To-Do in Today") { onPick(.today) }
            .accessibilityAction(named: "New To-Do in This Week") { onPick(.thisWeek) }
            .accessibilityAction(named: "Brain Dump") { onPick(.brainDump) }
    }
}

private extension CGSize {
    var magnitude: CGFloat { (width * width + height * height).squareRoot() }

    func scaled(by factor: CGFloat) -> CGSize {
        CGSize(width: width * factor, height: height * factor)
    }

    static func - (lhs: CGSize, rhs: CGSize) -> CGSize {
        CGSize(width: lhs.width - rhs.width, height: lhs.height - rhs.height)
    }
}

#if DEBUG
#Preview("Create button") {
    @Previewable @State var expansion = CreateControlExpansion.none
    ZStack(alignment: .bottomTrailing) {
        Color.clear
        CreateButton(expansion: $expansion, onTap: {}, onPick: { _ in })
    }
}
#endif

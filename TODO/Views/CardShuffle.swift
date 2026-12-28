//
//  CardShuffle.swift
//  TODO
//

import SwiftUI

/// Moving the Today cards about: hold one and it lifts, the others stir and
/// make room for it as it passes, and it settles where it is let go.
///
/// Ours rather than the system's drag and drop, which carries a small copy of
/// the card under the finger while the real one stays behind.
///
/// Nothing in the layout moves until the end. The cards keep their places and
/// are only offset from them, so the held one stays exactly under the finger
/// and the others slide on a spring of their own. Once it has settled, the
/// order is changed and the offsets dropped in one step, which looks like
/// nothing at all.
@Observable
final class CardShuffle {
    /// The card in hand, or on its way to its place after being let go.
    private(set) var lifted: TodayCard?
    /// Whether a finger is still holding it.
    private(set) var isHeld = false
    /// The order the cards are laid out in, from the lift until the end.
    private(set) var start: [TodayCard] = []
    /// The order they would be in if the card were let go now.
    private(set) var order: [TodayCard] = []
    /// Where the lifted card is, from its place in the layout.
    private(set) var offset: CGSize = .zero

    /// Each card's height, as it is laid out.
    @ObservationIgnored var heights: [TodayCard: CGFloat] = [:]
    /// Space between the cards.
    static let spacing: CGFloat = 14

    @ObservationIgnored private var finger: CGPoint = .zero
    @ObservationIgnored private var translation: CGSize = .zero
    /// How far the page has scrolled under the held card.
    @ObservationIgnored private var scrolled: CGFloat = 0
    @ObservationIgnored private var commit: ((TodayCard, TodayCard) -> Void)?
    /// Told apart, so the end of one move cannot finish the next.
    @ObservationIgnored private var move = 0

    static let makeRoom: Animation = .spring(response: 0.36, dampingFraction: 0.82)
    static let pickUp: Animation = .spring(response: 0.28, dampingFraction: 0.72)
    static let settle: Animation = .spring(response: 0.34, dampingFraction: 0.84)

    // MARK: Moving

    /// - Parameter commit: given the card and the one whose place it took,
    ///   once it has settled there.
    func pickUp(
        _ card: TodayCard, in shown: [TodayCard], at finger: CGPoint,
        commit: @escaping (TodayCard, TodayCard) -> Void
    ) {
        // The last one may still be settling.
        finish()
        guard shown.contains(card) else { return }
        move += 1
        self.finger = finger
        self.commit = commit
        translation = .zero
        scrolled = 0
        start = shown
        order = shown
        withAnimation(Self.pickUp) {
            lifted = card
            isHeld = true
        }
    }

    func drag(by translation: CGSize) {
        guard isHeld else { return }
        self.translation = translation
        follow()
    }

    /// The page has scrolled this far since the card was picked up.
    func scroll(to scrolled: CGFloat) {
        guard isHeld else { return }
        self.scrolled = scrolled
        follow()
    }

    private func follow() {
        guard let lifted else { return }
        // Mostly up and down: there is only one column to put it in. The
        // little it gives sideways is what makes it feel held.
        let distance = translation.height + scrolled
        offset = CGSize(
            width: translation.width * 0.15,
            height: CardShuffleLayout.held(
                lifted, by: distance, in: start, heights: heights, spacing: Self.spacing
            )
        )
        let next = CardShuffleLayout.order(
            moving: lifted, by: distance, in: start, heights: heights, spacing: Self.spacing
        )
        if next != order {
            withAnimation(Self.makeRoom) { order = next }
        }
    }

    /// Let the card go: it settles into the gap the others have left.
    func letGo() {
        guard isHeld, let lifted else { return }
        let current = move
        let place = slot(of: lifted)
        withAnimation(Self.settle, completionCriteria: .removed) {
            isHeld = false
            offset = CGSize(width: 0, height: place)
        } completion: {
            if self.move == current { self.finish() }
        }
    }

    /// The hold was taken away rather than let go: everything goes back.
    func putBack() {
        guard isHeld else { return }
        withAnimation(Self.makeRoom) { order = start }
        letGo()
    }

    /// Make the new order the layout's own, in the same step as dropping the
    /// offsets that stood in for it.
    func finish() {
        guard let lifted else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if order != start, let index = order.firstIndex(of: lifted) {
                commit?(lifted, start[index])
            }
            self.lifted = nil
            isHeld = false
            offset = .zero
            start = []
            order = []
        }
        commit = nil
    }

    // MARK: Reading

    /// How far `card` is drawn from its place in the layout.
    ///
    /// Reads `offset` for the lifted card alone, so the others are not redrawn
    /// for every move of the finger.
    func offset(of card: TodayCard) -> CGSize {
        guard lifted != nil else { return .zero }
        return card == lifted ? offset : CGSize(width: 0, height: slot(of: card))
    }

    private func slot(of card: TodayCard) -> CGFloat {
        CardShuffleLayout.offset(of: card, from: start, to: order, heights: heights, spacing: Self.spacing)
    }

    /// How fast the page should scroll for the finger being near the edge of
    /// `viewport`, in points per second; positive is further down the page.
    ///
    /// Only once it has moved that way, so picking up a card that happens to be
    /// near the edge does not set the page off.
    func scrollSpeed(in viewport: CGRect) -> CGFloat {
        guard isHeld else { return 0 }
        let y = finger.y + translation.height
        let zone: CGFloat = 90
        let top: CGFloat = 600
        if translation.height < -10, y < viewport.minY + zone {
            return -top * min((viewport.minY + zone - y) / zone, 1)
        }
        if translation.height > 10, y > viewport.maxY - zone {
            return top * min((y - viewport.maxY + zone) / zone, 1)
        }
        return 0
    }
}

/// The arithmetic of cards of different heights changing places in a column.
enum CardShuffleLayout {
    /// How far into a card the lifted one's leading edge has to go for it to
    /// give way: halfway, or this for a tall one. Half of a long to-do list is
    /// most of a screen to drag across.
    static let reach: CGFloat = 110

    /// Where each card starts, from the top of the column.
    static func tops(
        _ order: [TodayCard], heights: [TodayCard: CGFloat], spacing: CGFloat
    ) -> [TodayCard: CGFloat] {
        var tops: [TodayCard: CGFloat] = [:]
        var y: CGFloat = 0
        for card in order {
            tops[card] = y
            y += (heights[card] ?? 0) + spacing
        }
        return tops
    }

    /// How far `card` moves when the column goes from one order to another.
    static func offset(
        of card: TodayCard, from old: [TodayCard], to new: [TodayCard],
        heights: [TodayCard: CGFloat], spacing: CGFloat
    ) -> CGFloat {
        guard old != new,
              let before = tops(old, heights: heights, spacing: spacing)[card],
              let after = tops(new, heights: heights, spacing: spacing)[card]
        else { return 0 }
        return after - before
    }

    /// How far past either end of the column a card can be pulled.
    static let give: CGFloat = 8

    /// How far `card` goes when dragged `distance`: all the way within the
    /// column, and less and less past its ends, where there is nowhere to put
    /// it and it would only cover the page's title.
    static func held(
        _ card: TodayCard, by distance: CGFloat, in order: [TodayCard],
        heights: [TodayCard: CGFloat], spacing: CGFloat
    ) -> CGFloat {
        let tops = tops(order, heights: heights, spacing: spacing)
        guard let top = tops[card], let last = order.last else { return distance }
        let end = (tops[last] ?? 0) + (heights[last] ?? 0)
        let highest = -top
        let lowest = max(end - top - (heights[card] ?? 0), highest)
        let within = min(max(distance, highest), lowest)
        let past = distance - within
        return within + past * give / (abs(past) + give)
    }

    /// The order with `card` dragged `distance` down from its place.
    ///
    /// Measured against where the cards started, not where they have moved to.
    /// Otherwise a card stepping aside would change the answer that moved it,
    /// and two of very different heights would trade places back and forth.
    static func order(
        moving card: TodayCard, by distance: CGFloat, in order: [TodayCard],
        heights: [TodayCard: CGFloat], spacing: CGFloat
    ) -> [TodayCard] {
        guard let from = order.firstIndex(of: card) else { return order }
        let tops = tops(order, heights: heights, spacing: spacing)
        let height = { (card: TodayCard) in heights[card] ?? 0 }
        let top = (tops[card] ?? 0) + distance
        let bottom = top + height(card)

        var to = from
        for (index, other) in order.enumerated() {
            let otherTop = tops[other] ?? 0
            let depth = min(height(other) / 2, reach)
            if index > from, bottom > otherTop + depth { to = max(to, index) }
            if index < from, top < otherTop + height(other) - depth { to = min(to, index) }
        }
        return TodayCard.moving(card, to: order[to], in: order)
    }
}

// MARK: On a card

extension EnvironmentValues {
    /// Whether the card this is in is being moved, or settling after it.
    @Entry var isCardLifted = false
}

extension View {
    /// Lets the user hold this Today card to move it among `shown`.
    ///
    /// - Parameter isEnabled: whether a hold picks it up at all.
    func shuffles(
        _ card: TodayCard, among shown: [TodayCard], in shuffle: CardShuffle, isEnabled: Bool,
        onPickUp: @escaping () -> Void,
        move: @escaping (TodayCard, TodayCard) -> Void
    ) -> some View {
        modifier(ShufflingCard(
            card: card, shown: shown, shuffle: shuffle, isEnabled: isEnabled,
            onPickUp: onPickUp, move: move
        ))
    }
}

private struct ShufflingCard: ViewModifier {
    let card: TodayCard
    let shown: [TodayCard]
    let shuffle: CardShuffle
    let isEnabled: Bool
    let onPickUp: () -> Void
    let move: (TodayCard, TodayCard) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isLifted: Bool { shuffle.lifted == card }

    func body(content: Content) -> some View {
        let isHeld = isLifted && shuffle.isHeld
        content
            .environment(\.isCardLifted, isLifted)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                shuffle.heights[card] = $0
            }
            .background {
                // The lift's own shadow, over the ones the card always has.
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Theme.Palette.card)
                    .shadow(color: .black.opacity(0.2), radius: 22, y: 14)
                    .opacity(isHeld ? 1 : 0)
            }
            .modifier(Stir(
                isActive: shuffle.isHeld && !isLifted && !reduceMotion,
                // Out of step with each other, as icons are.
                phase: Double(shown.firstIndex(of: card) ?? 0) * 0.37,
                height: shuffle.heights[card] ?? 0
            ))
            .scaleEffect(isHeld ? 1.025 : 1)
            .offset(shuffle.offset(of: card))
            .zIndex(isLifted ? 1 : 0)
            .modifier(HoldToMove(
                isEnabled: isEnabled && shown.count > 1,
                onBegan: { finger in
                    onPickUp()
                    shuffle.pickUp(card, in: shown, at: finger, commit: move)
                },
                onChanged: shuffle.drag,
                onEnded: shuffle.letGo,
                onCancelled: shuffle.putBack
            ))
            // The same move for anyone who cannot hold and drag.
            .accessibilityElement(children: .contain)
            .accessibilityActions {
                if let index = shown.firstIndex(of: card) {
                    if index > 0 {
                        Button("Move Up") { step(to: shown[index - 1]) }
                    }
                    if index < shown.count - 1 {
                        Button("Move Down") { step(to: shown[index + 1]) }
                    }
                }
            }
    }

    private func step(to target: TodayCard) {
        withAnimation(CardShuffle.makeRoom) { move(card, target) }
    }
}

/// The hold itself: `PressThenDrag` where there is a finger, which has to
/// share the screen with scrolling, and SwiftUI's own on a Mac, which does not.
private struct HoldToMove: ViewModifier {
    let isEnabled: Bool
    let onBegan: (CGPoint) -> Void
    let onChanged: (CGSize) -> Void
    let onEnded: () -> Void
    let onCancelled: () -> Void

    #if !os(iOS)
    /// Reset by SwiftUI however the gesture ends, which `onEnded` is not told
    /// of when it is cancelled.
    @GestureState private var isTracking = false
    @State private var hasBegun = false
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        content.gesture(PressThenDrag(
            minimumDuration: 0.35,
            isEnabled: isEnabled,
            worksOverButtons: true,
            onBegan: onBegan,
            onChanged: onChanged,
            onEnded: onEnded,
            onCancelled: onCancelled
        ))
        #else
        content
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.25)
                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                    .updating($isTracking) { value, tracking, _ in
                        if case .second = value { tracking = true }
                    }
                    .onChanged { value in
                        guard case .second(_, let drag?) = value else { return }
                        if !hasBegun {
                            hasBegun = true
                            onBegan(drag.startLocation)
                        }
                        onChanged(drag.translation)
                    }
                    .onEnded { _ in
                        guard hasBegun else { return }
                        hasBegun = false
                        onEnded()
                    },
                isEnabled: isEnabled
            )
            .onChange(of: isTracking) { _, tracking in
                if !tracking, hasBegun {
                    hasBegun = false
                    onCancelled()
                }
            }
        #endif
    }
}

/// The Home Screen's wobble, turned well down: each card rocks a fraction of a
/// degree about its middle while another is being moved.
private struct Stir: ViewModifier {
    let isActive: Bool
    /// Seconds into the rocking this card starts.
    let phase: Double
    let height: CGFloat
    @State private var width: CGFloat = 0

    /// Points the card's corners travel to either side. An angle would not do:
    /// one that barely shows on a short card swings the ends of a long one.
    private let sway: Double = 1.1
    /// Seconds for one rock there and back.
    private let period: Double = 0.34

    func body(content: Content) -> some View {
        let radius = max(hypot(width, height) / 2, 1)
        TimelineView(.animation(paused: !isActive)) { context in
            let time = context.date.timeIntervalSinceReferenceDate + phase
            content
                .modifier(Rock(
                    degrees: sin(time / period * 2 * .pi) * sway / radius * 180 / .pi,
                    lift: sin(time / (period * 1.3) * 2 * .pi) * 0.35,
                    amount: isActive ? 1 : 0
                ))
        }
        // Eases in and dies away, rather than snapping upright.
        .animation(.easeOut(duration: 0.25), value: isActive)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// Only `amount` animates; the rocking itself is set anew every frame.
    private struct Rock: ViewModifier, Animatable {
        var degrees: Double
        var lift: Double
        var amount: Double

        var animatableData: Double {
            get { amount }
            set { amount = newValue }
        }

        func body(content: Content) -> some View {
            content
                .rotationEffect(.degrees(degrees * amount))
                .offset(y: lift * amount)
        }
    }
}

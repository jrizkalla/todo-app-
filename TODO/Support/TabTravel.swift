import SwiftUI

/// Where a window's tabs are moving from, so the one arriving can animate in
/// from there.
///
/// A class SwiftUI does not watch, not view state: it is written as tabs
/// appear, in the middle of the switch, and redrawing `RootView` then makes
/// the tab bar slide back to the tab just left. See `RootView.sidebarCover`.
@MainActor
final class TabTravel {
    /// How a tab comes on screen.
    enum Arrival: Equatable {
        /// Already there: the tab the window opened on.
        case none
        /// From the side its tab sits on, relative to the one left: -1 from
        /// the leading side, 1 from the trailing side.
        case slide(CGFloat)
        /// Growing out of the card that was tapped, around this point.
        case grow(UnitPoint)
    }

    /// The tab last shown.
    private var current: AppTab?
    /// The card a move was started from, until the move happens.
    private var origin: CGRect?

    /// Note that the tab about to open was opened by the card at `frame`.
    func open(from frame: CGRect) {
        origin = frame
    }

    /// `tab` is now the one on screen, filling `container` in the window; says
    /// how it should get there.
    func arrive(at tab: AppTab, in container: CGRect) -> Arrival {
        defer {
            current = tab
            origin = nil
        }
        guard let current, current != tab else { return .none }
        if let origin, container.width > 0, container.height > 0 {
            // A card can run past the screen, so aim at the part in view.
            let seen = origin.intersection(container)
            let target = seen.isNull ? origin : seen
            return .grow(UnitPoint(
                x: (target.midX - container.minX) / container.width,
                y: (target.midY - container.minY) / container.height
            ))
        }
        let tabs = AppTab.allCases
        let from = tabs.firstIndex(of: current) ?? 0
        let to = tabs.firstIndex(of: tab) ?? 0
        return .slide(to > from ? 1 : -1)
    }
}

extension EnvironmentValues {
    /// Set by the window's tabs, for a card that opens one of them.
    @Entry var tabTravel: TabTravel?
}

#if os(iOS)
/// Sits unseen in a tab's content and, as the tab comes on screen, fades from
/// the old tab to the new one while the new one slides or grows into place.
/// The system swaps tabs with a cut.
///
/// Core Animation on the tab bar controller's own views rather than SwiftUI
/// modifiers. Offsetting or scaling a navigation stack in SwiftUI moves its
/// safe area with it, so the screen laid itself out again mid-move and
/// settled a few points off; and SwiftUI no longer has the old tab to fade
/// from. These animations change only what is drawn.
private struct TabArrival: UIViewRepresentable {
    let tab: AppTab
    let travel: TabTravel

    func makeUIView(context: Context) -> ArrivalView {
        let view = ArrivalView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: ArrivalView, context: Context) {
        view.tab = tab
        view.travel = travel
    }

    final class ArrivalView: UIView {
        var tab: AppTab?
        var travel: TabTravel?

        /// How far a tab slides. A nudge that says which way, not a page.
        private static let slide: CGFloat = 70
        /// The size a tab grows from.
        private static let smallest: CGFloat = 0.72
        private static let duration: CFTimeInterval = 0.38
        /// Shorter than the move, so two screens of text are not both
        /// readable for long.
        private static let fadeDuration: CFTimeInterval = 0.18

        /// Called as the tab bar controller puts this tab on screen, in the
        /// same transaction as it takes the old one off.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, let tab, let travel, let (screen, stage) = tabScreen else { return }
            let frame = screen.convert(screen.bounds, to: nil)
            let arrival = travel.arrive(at: tab, in: frame)
            guard arrival != .none else { return }

            let fade = CATransition()
            fade.type = .fade
            fade.duration = Self.fadeDuration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            stage.layer.add(fade, forKey: "tabArrivalFade")

            guard !UIAccessibility.isReduceMotionEnabled else { return }
            let move = CABasicAnimation(keyPath: "transform")
            move.fromValue = NSValue(caTransform3D: start(of: arrival, in: screen.bounds))
            move.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            move.duration = Self.duration
            move.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            screen.layer.add(move, forKey: "tabArrivalMove")
        }

        /// The whole screen of the tab this is in, and the view the tab bar
        /// controller swaps its tabs' screens in.
        ///
        /// The second is the outermost view that holds the screen without
        /// the tab bar. Not simply the screen's superview, which is a wrapper
        /// that comes and goes with the tab and so never held the old one.
        private var tabScreen: (screen: UIView, stage: UIView)? {
            var responder: UIResponder? = self
            var child: UIViewController?
            while let current = responder {
                if let tabs = current as? UITabBarController {
                    guard let screen = child?.view else { return nil }
                    var stage = screen
                    while let next = stage.superview, next !== tabs.view,
                          !tabs.tabBar.isDescendant(of: next) {
                        stage = next
                    }
                    return (screen, stage)
                }
                if let controller = current as? UIViewController { child = controller }
                responder = current.next
            }
            return nil
        }

        private func start(of arrival: TabTravel.Arrival, in bounds: CGRect) -> CATransform3D {
            switch arrival {
            case .none:
                return CATransform3DIdentity
            case .slide(let side):
                return CATransform3DMakeTranslation(side * Self.slide, 0, 0)
            case .grow(let point):
                // Scaled about its centre, then moved so `point` stays put.
                let rest = 1 - Self.smallest
                let shift = CATransform3DMakeTranslation(
                    (point.x - 0.5) * bounds.width * rest,
                    (point.y - 0.5) * bounds.height * rest,
                    0
                )
                return CATransform3DScale(shift, Self.smallest, Self.smallest, 1)
            }
        }
    }
}
#endif

extension View {
    /// Animate this in whenever `tab`, whose whole content it is, is
    /// switched to. The Mac switches at once, as its tabs do.
    @ViewBuilder
    func tabArrival(_ tab: AppTab, travel: TabTravel) -> some View {
        #if os(iOS)
        background(TabArrival(tab: tab, travel: travel).accessibilityHidden(true))
        #else
        self
        #endif
    }
}

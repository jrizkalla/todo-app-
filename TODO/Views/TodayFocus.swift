//
//  TodayFocus.swift
//  TODO
//

import SwiftUI

/// Something outside the app, a widget, asking for the Today screen.
struct TodayRequest: Equatable {
    /// Told apart, so asking for the same to-do twice is answered twice.
    let id = UUID()
    /// The to-do to scroll to, or `nil` for the screen itself.
    var todo: UUID?
}

/// The one item on the Today page that was asked for, and where it is.
///
/// One for each request. The row or block drawing the item says where it is,
/// and the page scrolls there; neither has to know about the other.
@Observable
final class TodayFocus {
    let request: UUID
    let todo: UUID
    /// Where the item is in the page's content, once it has been laid out.
    fileprivate(set) var frame: CGRect?

    init(request: UUID, todo: UUID) {
        self.request = request
        self.todo = todo
    }

    /// The scroll view's content, which `frame` is measured in.
    static let content = NamedCoordinateSpace.named("TodayPageContent")

    /// The strip at the bottom of the page the create button floats over.
    private static let createButtonClearance: CGFloat = 80

    /// The offset that puts an item at `frame` in the middle of the page.
    ///
    /// Never short of `top`, with the page fully up, nor past `end`. One too
    /// tall for the middle has its top kept clear of the title instead.
    ///
    /// Just `top` for one in view from there. Scrolling on to centre it would
    /// be a nudge for nothing, and stop with the title half shrunk.
    static func offset(
        showing frame: CGRect, top: CGFloat, end: CGFloat, pageHeight: CGFloat, titleHeight: CGFloat
    ) -> CGFloat {
        if frame.maxY - top <= pageHeight - createButtonClearance { return top }
        let centred = frame.midY - pageHeight / 2
        let underTitle = frame.minY - titleHeight - 16
        return min(max(min(centred, underTitle), top), max(end, top))
    }
}

extension EnvironmentValues {
    @Entry var todayFocus: TodayFocus?
}

extension View {
    /// Marks this as where `todo` is drawn on the Today page: if it is the one
    /// asked for, the page scrolls to it and it is lit for a moment.
    ///
    /// - Parameters:
    ///   - outset: how far the light reaches past this on every side.
    ///   - cornerRadius: the light's corners.
    func todayFocusTarget(_ todo: UUID?, outset: CGFloat = 0, cornerRadius: CGFloat = 5) -> some View {
        modifier(TodayFocusTarget(todo: todo, outset: outset, cornerRadius: cornerRadius))
    }
}

private struct TodayFocusTarget: ViewModifier {
    let todo: UUID?
    let outset: CGFloat
    let cornerRadius: CGFloat
    @Environment(\.todayFocus) private var focus

    func body(content: Content) -> some View {
        content.background {
            if let focus, focus.todo == todo {
                FocusLight(cornerRadius: cornerRadius)
                    .padding(-outset)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: TodayFocus.content)
                    } action: {
                        focus.frame = $0
                    }
                    // Afresh for each request, to report and light up again.
                    .id(focus.request)
            }
        }
    }
}

/// A wash behind the item, gone once the eye has found it.
private struct FocusLight: View {
    let cornerRadius: CGFloat
    @State private var isLit = true

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.accentColor.opacity(isLit ? 0.14 : 0))
            .task {
                try? await Task.sleep(for: .seconds(1.8))
                withAnimation(.easeOut(duration: 0.6)) { isLit = false }
            }
            .accessibilityHidden(true)
    }
}

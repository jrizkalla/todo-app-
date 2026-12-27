import SwiftUI

/// One task's share of a `TaskProgressRing`.
///
/// Holds the color as the stored hex rather than a `Color` so the widget can
/// carry it in a timeline entry, which is a snapshot taken outside the store.
struct ProgressSegment: Hashable {
    /// The task's `resolvedColorHex`, or nil for the app accent.
    var colorHex: String?
    var isDone: Bool
}

extension ProgressSegment {
    /// One segment per task the day's progress counts, finished work first.
    ///
    /// Built from `TodoQueries.progressCounted`, the same rows
    /// `widgetProgress` counts, so the ring always has exactly as many arcs as
    /// the "3 of 5" beside it has tasks.
    ///
    /// Finished work leads so the bright part of the ring is one unbroken run
    /// from the top, the way a single-color progress ring fills — the colors
    /// say *what* is done without making the user hunt for *how much*.
    static func segments(for todos: [Todo]) -> [ProgressSegment] {
        let all = TodoQueries.progressCounted(todos).map {
            ProgressSegment(colorHex: $0.resolvedColorHex, isDone: $0.state.isResolved)
        }
        return all.filter(\.isDone) + all.filter { !$0.isDone }
    }
}

/// A continuous ring colored by the day's tasks: finished work as one bright
/// sweep in the tasks' own colors, what is left in darkened versions of the
/// same underneath it.
///
/// Shared by the summary's progress card and the progress widget, so the two
/// draw the same day the same way.
///
/// Each task owns an equal slice of the circle, and its color sits at the
/// middle of that slice with the gradient blending into its neighbors — so
/// the ring reads as one smooth stroke rather than a row of tiles, while the
/// colors still say whose work is done and whose is left. The finished sweep
/// is drawn as its own arc with round caps on top of the remaining track,
/// which keeps the line between done and not done crisp however the colors
/// on either side of it blend.
///
/// The remaining track keeps its hues rather than turning gray because the
/// colors are the information — "the red project still has three to go" —
/// and only brightness says done or not. Darkened rather than faded: a faded
/// track picks up whatever is behind it, which on the summary's photo
/// backdrop is a different color on every background.
struct TaskProgressRing<Label: View>: View {
    let segments: [ProgressSegment]
    let diameter: CGFloat
    /// One ink at two strengths instead of the tasks' colors, for surfaces the
    /// system tints itself — the Lock Screen and tinted home screens — where
    /// hues are discarded and only brightness survives.
    var monochrome = false
    @ViewBuilder var label: Label
    @Environment(\.colorScheme) private var colorScheme

    /// Proportioned to the ring so it reads the same at every size rather than
    /// turning into a hairline when small and a band when large.
    private var lineWidth: CGFloat { diameter * 0.1 }

    private var fraction: Double {
        segments.isEmpty ? 0 : Double(segments.filter(\.isDone).count) / Double(segments.count)
    }

    var body: some View {
        ZStack {
            // An empty day draws the track alone, in neutral. A colored track
            // would claim a day that is not there.
            if segments.isEmpty {
                Circle()
                    .stroke(neutralTrack, lineWidth: lineWidth)
            } else {
                Group {
                    Circle()
                        .stroke(style(done: false), lineWidth: lineWidth)

                    // No arc at zero: a cap alone would draw a dot at the top
                    // that reads as one task finished.
                    if fraction > 0 {
                        Circle()
                            .trim(from: 0, to: fraction)
                            .stroke(style(done: true), lineWidth: lineWidth)

                        // A full ring has no ends to round.
                        if fraction < 1 {
                            cap(at: 0, color: capColor(\.first))
                            cap(at: fraction, color: capColor(\.last))
                        }
                    }
                }
                // From the top, clockwise — the direction a clock face and
                // every other progress ring on the device already run. The
                // gradients are laid out from 3 o'clock and turn with it.
                .rotationEffect(.degrees(-90))
            }

            label
        }
        .frame(width: diameter, height: diameter)
    }

    /// A round end for the finished sweep, drawn as a dot rather than with
    /// the stroke's `.round` cap.
    ///
    /// A stroke's cap reaches back past where the arc starts, and at the top
    /// that is the far end of the angular gradient — so the sweep's first
    /// task wore its last task's color as a blob at 12 o'clock. A dot takes
    /// exactly the color it is given. Placed by rotation rather than offset so
    /// that when the sweep grows, the end slides along the circle instead of
    /// cutting across it.
    private func cap(at location: Double, color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: lineWidth, height: lineWidth)
            .offset(x: diameter / 2)
            .rotationEffect(.degrees(location * 360))
    }

    private func capColor(_ end: KeyPath<[ProgressSegment], ProgressSegment?>) -> Color {
        if monochrome { return .primary }
        return segments.filter(\.isDone)[keyPath: end].map(bright) ?? neutralTrack
    }

    /// The finished sweep or the remaining track, as one gradient around the
    /// circle.
    ///
    /// The track carries every task's muted color, done ones included: the
    /// part under the finished sweep is hidden anyway, and leaving it in keeps
    /// the blend running the full way round instead of jumping where the
    /// sweep happens to end.
    ///
    /// Where the circle closes at the top, each gradient blends back into its
    /// first color only when that join is on show — the track on a day with
    /// nothing done, the sweep on a day with everything done. Otherwise the
    /// sweep's start covers the join, and blending there would only smear a
    /// finished task's muted color into the last stretch of remaining work.
    private func style(done: Bool) -> AnyShapeStyle {
        if monochrome {
            return AnyShapeStyle(done ? Color.primary : Color.primary.opacity(0.25))
        }

        let share = 1 / Double(segments.count)
        let slices = segments.enumerated().filter { !done || $0.element.isDone }
        guard let first = slices.first else { return AnyShapeStyle(neutralTrack) }

        let color = { (segment: ProgressSegment) in done ? bright(segment) : muted(segment) }
        let end = done ? fraction : 1
        let stops = [Gradient.Stop(color: color(first.element), location: 0)]
            + slices.map { index, segment in
                .init(color: color(segment), location: (Double(index) + 0.5) * share)
            }
            + [.init(color: wraps(done: done) ? color(first.element) : color(slices.last!.element),
                     location: end)]

        return AnyShapeStyle(
            AngularGradient(
                stops: stops,
                center: .center,
                startAngle: .degrees(0),
                endAngle: .degrees(360)
            )
        )
    }

    private func wraps(done: Bool) -> Bool {
        done ? fraction == 1 : fraction == 0
    }

    private func bright(_ segment: ProgressSegment) -> Color {
        segment.colorHex.map(Color.init(hex:)) ?? Theme.Palette.accent
    }

    /// Mixed toward the background rather than toward plain black or white,
    /// so the hue is dimmed *and* desaturated: muted enough that finished
    /// work is the obvious bright sweep, but still recognizably the same
    /// project. On a light surface that is a pale tint; a dark one would read
    /// as a heavy black ring there.
    private func muted(_ segment: ProgressSegment) -> Color {
        let ground = colorScheme == .dark ? Color(white: 0.12) : Color(white: 0.93)
        return bright(segment).mix(with: ground, by: colorScheme == .dark ? 0.7 : 0.75)
    }

    private var neutralTrack: Color {
        monochrome ? .primary.opacity(0.2) : .secondary.opacity(0.3)
    }
}

#if DEBUG
#Preview("Task progress ring") {
    HStack(spacing: 24) {
        TaskProgressRing(
            segments: [
                .init(colorHex: "#FF453A", isDone: true),
                .init(colorHex: "#0A84FF", isDone: true),
                .init(colorHex: "#FF453A", isDone: false),
                .init(colorHex: "#32D74B", isDone: false),
                .init(colorHex: nil, isDone: false),
            ],
            diameter: 80
        ) { Text("2/5") }

        TaskProgressRing(segments: [], diameter: 80) { EmptyView() }

        TaskProgressRing(
            segments: [.init(colorHex: nil, isDone: true), .init(colorHex: nil, isDone: false)],
            diameter: 80,
            monochrome: true
        ) { EmptyView() }
    }
    .padding()
    .background(.black)
}
#endif

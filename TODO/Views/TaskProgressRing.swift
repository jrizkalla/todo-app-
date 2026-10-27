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

/// A ring split into one arc per task: finished work in its own color, what is
/// left in a darkened version of the same.
///
/// Shared by the summary's progress card and the progress widget, so the two
/// draw the same day the same way.
///
/// The remaining arcs keep their hue rather than turning gray because the
/// colors are the information — "the red project still has three to go" —
/// and only their brightness says done or not. Darkened rather than faded:
/// a faded arc picks up whatever is behind it, which on the summary's photo
/// backdrop is a different color on every background.
struct TaskProgressRing<Label: View>: View {
    let segments: [ProgressSegment]
    let diameter: CGFloat
    /// One ink at two strengths instead of the tasks' colors, for surfaces the
    /// system tints itself — the Lock Screen and tinted home screens — where
    /// hues are discarded and only brightness survives.
    var monochrome = false
    @ViewBuilder var label: Label

    /// Proportioned to the ring so it reads the same at every size rather than
    /// turning into a hairline when small and a band when large.
    private var lineWidth: CGFloat { diameter * 0.12 }

    var body: some View {
        ZStack {
            // An empty day draws the track alone. A ring of zero arcs is the
            // honest picture of "nothing scheduled"; a full ring of remaining
            // work would claim a day that is not there.
            if segments.isEmpty {
                Circle()
                    .stroke(trackColor, lineWidth: lineWidth)
            } else {
                ForEach(Array(arcs.enumerated()), id: \.offset) { _, arc in
                    Circle()
                        .trim(from: arc.start, to: arc.end)
                        .stroke(arc.color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
                }
                // From the top, clockwise — the direction a clock face and
                // every other progress ring on the device already run.
                .rotationEffect(.degrees(-90))
            }

            label
        }
        .frame(width: diameter, height: diameter)
    }

    private struct Arc {
        let start: Double
        let end: Double
        let color: Color
    }

    /// Each segment's slice of the circle, with a gap cut between neighbors.
    ///
    /// The gap is a fixed length of stroke, so it looks the same at every ring
    /// size, but never more than a third of a slice: a busy day with dozens of
    /// tasks would otherwise be more gap than ring.
    private var arcs: [Arc] {
        let count = segments.count
        let share = 1 / Double(count)
        let gap = count > 1
            ? min(Double(lineWidth * 0.4 + 1) / (Double.pi * Double(diameter)), share / 3)
            : 0

        return segments.enumerated().map { index, segment in
            Arc(
                start: Double(index) * share + gap / 2,
                end: Double(index + 1) * share - gap / 2,
                color: color(for: segment)
            )
        }
    }

    private func color(for segment: ProgressSegment) -> Color {
        if monochrome {
            return segment.isDone ? .primary : .primary.opacity(0.25)
        }

        let base = segment.colorHex.map(Color.init(hex:)) ?? Theme.Palette.accent
        // Mixed toward near-black rather than plain black, so the hue is
        // dimmed *and* desaturated: muted enough that finished work is the
        // obvious bright run, but still recognizably the same project.
        return segment.isDone ? base : base.mix(with: Color(white: 0.12), by: 0.7)
    }

    private var trackColor: Color {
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

//
//  GlassText.swift
//  TODO
//

import SwiftUI
import CoreText
#if canImport(UIKit)
import UIKit
private typealias PlatformFont = UIFont
#else
import AppKit
private typealias PlatformFont = NSFont
#endif

/// A line of text made of Liquid Glass, like the Lock Screen's clock.
///
/// SwiftUI has no glass text style, but `glassEffect` takes any shape — so the
/// text is turned into one, from its glyph outlines, and the glass is cut to
/// it. The result refracts and catches light along the letterforms the way the
/// system's own glass does, rather than being white text with a blur behind.
///
/// One line only. A string too long for the space it is offered shrinks to fit
/// rather than wrapping, the way `minimumScaleFactor` would.
struct GlassText: View {
    let text: String
    var size: CGFloat
    /// Heavy strokes, because glass reads by its edges: thin letterforms leave
    /// too little of it to see.
    var weight: Font.Weight = .bold

    init(_ text: String, size: CGFloat, weight: Font.Weight = .bold) {
        self.text = text
        self.size = size
        self.weight = weight
    }

    var body: some View {
        let outline = TextOutline(text, size: size, weight: weight)
        let natural = outline.naturalSize

        Color.clear
            .frame(idealWidth: natural.width, idealHeight: natural.height)
            .aspectRatio(
                natural.height > 0 ? natural.width / natural.height : 1,
                contentMode: .fit
            )
            .frame(maxWidth: natural.width, maxHeight: natural.height)
            .glassEffect(.lockScreenText, in: outline)
            .accessibilityElement()
            .accessibilityLabel(text)
    }
}

/// An upward chevron in the same glass, for the "swipe up" hint.
struct GlassChevron: View {
    var lineWidth: CGFloat = 5

    var body: some View {
        Color.clear
            .glassEffect(.lockScreenText, in: ChevronShape(lineWidth: lineWidth))
    }
}

private extension Glass {
    /// Clear glass with a little white in it. Untinted, the letters all but
    /// vanish over the light end of a wallpaper; this keeps them reading as
    /// glass while giving them enough body to be read.
    static var lockScreenText: Glass { .clear.tint(.white.opacity(0.22)) }
}

/// The glyph outlines of one line of text, scaled to fit whatever rect it is
/// drawn in and centred there.
struct TextOutline: Shape {
    /// The outlines at their natural size, top-left origin, y down.
    private let outline: Path
    let naturalSize: CGSize

    init(_ string: String, size: CGFloat, weight: Font.Weight) {
        let font = PlatformFont.systemFont(ofSize: size, weight: weight.platformWeight)
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: string, attributes: [.font: font])
        )

        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)

        let path = CGMutablePath()
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        for run in runs {
            // Each run carries its own font: characters the system font lacks
            // fall back to another one, and their outlines come from that.
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let runFont = attributes[kCTFontAttributeName] as! CTFont

            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)

            for index in 0..<count {
                // Colour glyphs such as emoji have no outline and are skipped.
                guard let glyph = CTFontCreatePathForGlyph(runFont, glyphs[index], nil) else {
                    continue
                }
                // Core Text draws upward from the baseline; flip into SwiftUI's
                // downward space with the baseline `ascent` below the top.
                let place = CGAffineTransform(
                    a: 1, b: 0, c: 0, d: -1,
                    tx: positions[index].x, ty: ascent - positions[index].y
                )
                path.addPath(glyph, transform: place)
            }
        }

        outline = Path(path)
        naturalSize = CGSize(width: CGFloat(width), height: ascent + descent)
    }

    func path(in rect: CGRect) -> Path {
        guard naturalSize.width > 0, naturalSize.height > 0 else { return Path() }
        let scale = min(rect.width / naturalSize.width, rect.height / naturalSize.height)
        let fitted = CGSize(width: naturalSize.width * scale, height: naturalSize.height * scale)
        return outline.applying(
            CGAffineTransform(scaleX: scale, y: scale)
                .concatenating(CGAffineTransform(
                    translationX: rect.minX + (rect.width - fitted.width) / 2,
                    y: rect.minY + (rect.height - fitted.height) / 2
                ))
        )
    }
}

/// A rounded "^", as a filled outline so glass can take its shape.
struct ChevronShape: Shape {
    var lineWidth: CGFloat

    func path(in rect: CGRect) -> Path {
        let inset = lineWidth / 2
        var stroke = Path()
        stroke.move(to: CGPoint(x: rect.minX + inset, y: rect.maxY - inset))
        stroke.addLine(to: CGPoint(x: rect.midX, y: rect.minY + inset))
        stroke.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.maxY - inset))
        return stroke.strokedPath(
            StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        )
    }
}

private extension Font.Weight {
    var platformWeight: PlatformFont.Weight {
        switch self {
        case .ultraLight: .ultraLight
        case .thin: .thin
        case .light: .light
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        default: .regular
        }
    }
}

#if DEBUG
#Preview("Glass text") {
    ZStack {
        SummaryBackgroundView(background: .dawn, veil: 0)
        VStack(spacing: 24) {
            GlassText("Good afternoon John", size: 36)
            GlassChevron().frame(width: 34, height: 12)
            GlassText("Halfway done", size: 24)
        }
        .padding()
    }
}
#endif

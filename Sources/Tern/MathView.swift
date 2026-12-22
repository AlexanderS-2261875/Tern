import AppKit
import CoreText
import SwiftUI
import TernCore

/// A formula measured and ready to draw. Heights count from the line the letters stand on.
struct MathBox {
    var width: CGFloat
    var ascent: CGFloat
    var descent: CGFloat
    /// Draws with the start of the baseline at the point, y going up.
    var draw: (CGContext, CGPoint) -> Void

    var height: CGFloat { ascent + descent }

    static func space(_ width: CGFloat) -> MathBox { MathBox(width: width, ascent: 0, descent: 0) { _, _ in } }
}

/// Sets formulas in STIX Two, the typeface of scientific journals, which comes with macOS.
struct MathLayout {
    let color: CGColor

    private static func font(_ size: CGFloat, italic: Bool) -> CTFont {
        let name = italic ? "STIXTwoText-Italic" : "STIXTwoMath-Regular"
        if let font = NSFont(name: name, size: size) { return font }
        let serif = NSFont.systemFont(ofSize: size).fontDescriptor.withDesign(.serif) ?? .init()
        return NSFont(descriptor: italic ? serif.withSymbolicTraits(.italic) : serif, size: size) ?? .systemFont(ofSize: size)
    }

    func box(_ math: GraphMath, size: CGFloat) -> MathBox {
        /// The middle of a fraction, at the height of a minus sign.
        let axis = size * 0.26
        /// Exponents stay readable however deep they go.
        let small = max(size * 0.7, min(size, 8.5))
        switch math {
        case .symbol(let text, _, let isItalic): return glyphs(text, size, italic: isItalic)
        case .relation(let text, _):
            return row([.space(size * 0.24), glyphs(text, size, italic: false), .space(size * 0.24)])
        case .space(let width): return .space(width * size)
        case .row(let items): return row(items.map { box($0, size: size) })
        case .fraction(let a, let b):
            let inner = max(size * 0.88, min(size, 8.5))
            let (top, bottom) = (box(a, size: inner), box(b, size: inner))
            let width = max(top.width, bottom.width) + size * 0.3, gap = size * 0.16, line = max(0.8, size * 0.055)
            return MathBox(width: width + size * 0.12, ascent: axis + gap + top.height, descent: max(0, bottom.height + gap - axis)) { context, place in
                let start = place.x + size * 0.06
                top.draw(context, CGPoint(x: start + (width - top.width) / 2, y: place.y + axis + gap + top.descent))
                bottom.draw(context, CGPoint(x: start + (width - bottom.width) / 2, y: place.y + axis - gap - bottom.ascent))
                context.setFillColor(color)
                context.fill(CGRect(x: start, y: place.y + axis - line / 2, width: width, height: line))
            }
        case .script(let base, let sub, let sup):
            let main = box(base, size: size)
            let (below, above) = (sub.map { box($0, size: small) }, sup.map { box($0, size: small) })
            let rise = max(size * 0.36, main.ascent - size * 0.32), drop = max(size * 0.18, main.descent)
            return MathBox(width: main.width + max(below?.width ?? 0, above?.width ?? 0) + size * 0.06,
                           ascent: max(main.ascent, above.map { rise + $0.descent * 0.6 + $0.ascent } ?? 0),
                           descent: max(main.descent, below.map { drop + $0.descent } ?? 0)) { context, place in
                main.draw(context, place)
                let x = place.x + main.width + size * 0.04
                above?.draw(context, CGPoint(x: x, y: place.y + rise + above!.descent * 0.6))
                below?.draw(context, CGPoint(x: x, y: place.y - drop))
            }
        case .root(let content, let degree):
            let inside = box(content, size: size), index = degree.map { glyphs($0, size * 0.6, italic: false) }
            let gap = size * 0.14, line = max(0.8, size * 0.055), hook = size * 0.55
            let (up, down) = (max(inside.ascent, size * 0.6) + gap, inside.descent + size * 0.04)
            let lead = max(0, (index?.width ?? 0) - hook * 0.45)
            return MathBox(width: lead + hook + inside.width + size * 0.12, ascent: max(up + line, index.map { up * 0.55 + $0.height } ?? 0), descent: down) { context, place in
                let x = place.x + lead
                index?.draw(context, CGPoint(x: place.x, y: place.y + up * 0.55))
                context.setStrokeColor(color)
                context.setLineWidth(line)
                context.setLineJoin(.miter)
                context.move(to: CGPoint(x: x + hook * 0.08, y: place.y + up * 0.36))
                context.addLine(to: CGPoint(x: x + hook * 0.28, y: place.y + up * 0.46))
                context.addLine(to: CGPoint(x: x + hook * 0.55, y: place.y - down + line))
                context.addLine(to: CGPoint(x: x + hook * 0.95, y: place.y + up))
                context.addLine(to: CGPoint(x: x + hook + inside.width + size * 0.08, y: place.y + up))
                context.strokePath()
                inside.draw(context, CGPoint(x: x + hook, y: place.y))
            }
        case .fenced(let open, let content, let close):
            let inside = box(content, size: size)
            // The same reach above and below the axis, so both sides match.
            let reach = max(size * 0.5, inside.ascent - axis, inside.descent + axis) + size * 0.04
            return row([fence(open, reach, axis, size), inside, fence(close, reach, axis, size), .space(size * 0.04)])
        case .big(let symbol, _, let below, let above):
            let isIntegral = symbol == "∫"
            let sign = glyphs(symbol, size * (isIntegral ? 1.75 : 1.5), italic: false)
            // Centered on the axis.
            let shift = axis - (sign.ascent - sign.descent) / 2
            let (low, high) = (box(below, size: small), box(above, size: small))
            let (top, bottom) = (sign.ascent + shift, sign.descent - shift)
            if isIntegral {
                return MathBox(width: sign.width + max(low.width, high.width + size * 0.15) + size * 0.18, ascent: top + high.height * 0.45, descent: bottom + low.height * 0.4) { context, place in
                    sign.draw(context, CGPoint(x: place.x, y: place.y + shift))
                    high.draw(context, CGPoint(x: place.x + sign.width + size * 0.08, y: place.y + top - high.ascent * 0.6))
                    low.draw(context, CGPoint(x: place.x + sign.width * 0.78, y: place.y - bottom))
                }
            }
            let width = max(sign.width, low.width, high.width), gap = size * 0.1
            return MathBox(width: width + size * 0.16, ascent: top + gap + high.height, descent: bottom + gap + low.height) { context, place in
                sign.draw(context, CGPoint(x: place.x + (width - sign.width) / 2, y: place.y + shift))
                high.draw(context, CGPoint(x: place.x + (width - high.width) / 2, y: place.y + top + gap + high.descent))
                low.draw(context, CGPoint(x: place.x + (width - low.width) / 2, y: place.y - bottom - gap - low.ascent))
            }
        case .cases(let rows):
            let cells = rows.map { $0.map { box($0, size: size * 0.92) } }
            let columns = (0..<(cells.map(\.count).max() ?? 0)).map { column in cells.compactMap { $0.count > column ? $0[column].width : nil }.max() ?? 0 }
            let gap = size * 0.5, heights = cells.map { (up: $0.map(\.ascent).max() ?? 0, down: $0.map(\.descent).max() ?? 0) }
            let total = heights.reduce(0) { $0 + $1.up + $1.down } + gap * CGFloat(max(0, rows.count - 1))
            let brace = fence("{", total / 2 + size * 0.05, axis, size)
            let width = columns.reduce(0, +) + size * 0.9 * CGFloat(max(0, columns.count - 1))
            return MathBox(width: brace.width + size * 0.15 + width, ascent: axis + total / 2, descent: total / 2 - axis) { context, place in
                brace.draw(context, place)
                var y = place.y + axis + total / 2
                for (cells, height) in zip(cells, heights) {
                    y -= height.up
                    var x = place.x + brace.width + size * 0.15
                    for (cell, column) in zip(cells, columns) {
                        cell.draw(context, CGPoint(x: x, y: y))
                        x += column + size * 0.9
                    }
                    y -= height.down + gap
                }
            }
        }
    }

    private func row(_ boxes: [MathBox]) -> MathBox {
        MathBox(width: boxes.reduce(0) { $0 + $1.width }, ascent: boxes.map(\.ascent).max() ?? 0, descent: boxes.map(\.descent).max() ?? 0) { context, place in
            var x = place.x
            for box in boxes {
                box.draw(context, CGPoint(x: x, y: place.y))
                x += box.width
            }
        }
    }

    private func glyphs(_ text: String, _ size: CGFloat, italic: Bool) -> MathBox {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: Self.font(size, italic: italic), NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]))
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
        // A slanted letter may lean out of its own width, into what follows.
        let width = italic ? max(advance, bounds.maxX + size * 0.02) : advance
        return MathBox(width: width, ascent: max(0, bounds.maxY), descent: max(0, -bounds.minY)) { context, place in
            context.textMatrix = .identity
            context.textPosition = place
            CTLineDraw(line, context)
        }
    }

    /// A parenthesis as tall as what it holds. Tall ones grow wider more slowly.
    private func fence(_ text: String, _ reach: CGFloat, _ axis: CGFloat, _ size: CGFloat) -> MathBox {
        guard !text.isEmpty else { return .space(0) }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: Self.font(size, italic: false), NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]))
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard bounds.height > 0 else { return .space(0) }
        let tall = 2 * reach / bounds.height, wide = min(1.6, max(1, tall.squareRoot()))
        let side = size * 0.06
        return MathBox(width: bounds.width * wide + 2 * side, ascent: axis + reach, descent: reach - axis) { context, place in
            context.saveGState()
            context.translateBy(x: place.x + side - bounds.minX * wide, y: place.y + axis - reach - bounds.minY * tall)
            context.scaleBy(x: wide, y: tall)
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }
}

/// Shows a formula. One that is too wide shrinks, down to where it can still be read, and is cut off after that.
struct MathView: View {
    let math: GraphMath
    var size: CGFloat = 17
    var maxWidth: CGFloat = .infinity
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let layout = MathLayout(color: color)
        let full = layout.box(math, size: size)
        let box = full.width > maxWidth ? layout.box(math, size: max(size * 0.62, size * maxWidth / full.width)) : full
        Canvas { context, canvas in
            context.withCGContext { context in
                context.translateBy(x: 0, y: canvas.height)
                context.scaleBy(x: 1, y: -1)
                box.draw(context, CGPoint(x: 1, y: box.descent + 1))
            }
        }
        .frame(width: min(maxWidth, ceil(box.width) + 3), height: ceil(box.height) + 2)
        .mask(alignment: .leading) {
            if box.width > maxWidth { LinearGradient(stops: [.init(color: .black, location: 0.88), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing) } else { Rectangle() }
        }
        .accessibilityLabel(math.latex)
    }

    private var color: CGColor {
        var color = Theme.text.cgColor
        NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance { color = Theme.text.cgColor }
        return color
    }
}

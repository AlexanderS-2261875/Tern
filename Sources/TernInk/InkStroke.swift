import CoreGraphics
import Foundation
import PencilKit

/// One stroke of handwriting, in the coordinates of its PDF page.
public struct InkStroke: Identifiable, Equatable, Sendable {
    public struct Point: Equatable, Sendable {
        public var x, y, width, height, opacity, angle: Float

        public init(x: Float, y: Float, width: Float, height: Float, opacity: Float = 1, angle: Float = 0) {
            (self.x, self.y, self.width, self.height, self.opacity, self.angle) = (x, y, width, height, opacity, angle)
        }

        public var location: CGPoint { CGPoint(x: CGFloat(x), y: CGFloat(y)) }
    }

    public var id: UUID
    /// A highlighter lets the text show through; anything else is a pen.
    public var isMarker: Bool
    /// Red, green, blue and alpha, in sRGB.
    public var color: SIMD4<Float>
    /// Control points of the curve PencilKit draws through.
    public var points: [Point]

    public init(id: UUID = UUID(), isMarker: Bool = false, color: SIMD4<Float>, points: [Point]) {
        (self.id, self.isMarker, self.color, self.points) = (id, isMarker, color, points)
    }

    public func offset(x: CGFloat, y: CGFloat) -> InkStroke {
        var moved = self
        for index in moved.points.indices {
            moved.points[index].x += Float(x)
            moved.points[index].y += Float(y)
        }
        return moved
    }

    // MARK: In a file

    private static let version: UInt8 = 1

    /// Compact text that fits in a PDF annotation.
    var encoded: String {
        var data = Data([Self.version, isMarker ? 1 : 0])
        withUnsafeBytes(of: id.uuid) { data.append(contentsOf: $0) }
        func append(_ value: Float) { withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) } }
        for index in 0..<4 { append(color[index]) }
        for point in points { [point.x, point.y, point.width, point.height, point.opacity, point.angle].forEach(append) }
        return data.base64EncodedString()
    }

    init?(encoded: String) {
        guard let data = Data(base64Encoded: encoded), data.count >= 34 + 24, (data.count - 34) % 24 == 0, data[0] == Self.version else { return nil }
        let bytes = [UInt8](data)
        func float(_ at: Int) -> Float {
            Float(bitPattern: UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24)
        }
        isMarker = bytes[1] == 1
        id = bytes[2..<18].withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        color = SIMD4(float(18), float(22), float(26), float(30))
        points = stride(from: 34, to: bytes.count, by: 24).map {
            Point(x: float($0), y: float($0 + 4), width: float($0 + 8), height: float($0 + 12), opacity: float($0 + 16), angle: float($0 + 20))
        }
        guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.width.isFinite && $0.height.isFinite }) else { return nil }
    }

    // MARK: PencilKit

    /// `transform` leads from the canvas to the page.
    public init?(_ stroke: PKStroke, id: UUID = UUID(), transform: CGAffineTransform) {
        guard !stroke.path.isEmpty else { return nil }
        let whole = stroke.transform.concatenating(transform)
        // The stroke may have been resized with the lasso.
        let scale = Float(sqrt(abs(stroke.transform.a * stroke.transform.d - stroke.transform.b * stroke.transform.c)))
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let parts = stroke.ink.color.cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        self.id = id
        isMarker = stroke.ink.inkType == .marker
        color = parts.count >= 4 ? SIMD4(Float(parts[0]), Float(parts[1]), Float(parts[2]), Float(parts[3])) : SIMD4(0, 0, 0, 1)
        points = stroke.path.map { point in
            let place = point.location.applying(whole)
            return Point(x: Float(place.x), y: Float(place.y), width: Float(point.size.width) * scale, height: Float(point.size.height) * scale,
                         opacity: Float(point.opacity), angle: Float(point.azimuth))
        }
    }

    /// The stroke as PencilKit draws and erases it. `transform` leads from the page to the canvas.
    public func pencilStroke(transform: CGAffineTransform) -> PKStroke {
        #if os(macOS)
        let color = NSColor(srgbRed: CGFloat(color[0]), green: CGFloat(color[1]), blue: CGFloat(color[2]), alpha: CGFloat(color[3]))
        #else
        let color = UIColor(red: CGFloat(color[0]), green: CGFloat(color[1]), blue: CGFloat(color[2]), alpha: CGFloat(color[3]))
        #endif
        let points = points.enumerated().map { index, point in
            PKStrokePoint(location: point.location.applying(transform), timeOffset: Double(index) * 0.01,
                          size: CGSize(width: CGFloat(point.width), height: CGFloat(point.height)), opacity: CGFloat(point.opacity),
                          force: 1, azimuth: CGFloat(point.angle), altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(isMarker ? .marker : .pen, color: color), path: PKStrokePath(controlPoints: points, creationDate: Date()),
                        randomSeed: .random(in: .min ... .max))
    }

    // MARK: Drawing

    /// The places the ink passes through, close enough together to look like a curve.
    var outline: [Point] {
        guard points.count > 1 else { return points }
        // A uniform cubic B-spline, which is what PencilKit's control points describe, starting and ending on the outer points.
        let padded = [points[0], points[0]] + points + [points[points.count - 1], points[points.count - 1]]
        var result: [Point] = []
        for index in 0..<(padded.count - 3) {
            let (a, b, c, d) = (padded[index], padded[index + 1], padded[index + 2], padded[index + 3])
            let steps = max(1, min(24, Int((hypot(c.x - b.x, c.y - b.y) / 1.2).rounded(.up))))
            for step in 0..<steps {
                let t = Float(step) / Float(steps), s = 1 - t
                let w = (s * s * s / 6, (3 * t * t * t - 6 * t * t + 4) / 6, (-3 * t * t * t + 3 * t * t + 3 * t + 1) / 6, t * t * t / 6)
                func mix(_ key: KeyPath<Point, Float>) -> Float { a[keyPath: key] * w.0 + b[keyPath: key] * w.1 + c[keyPath: key] * w.2 + d[keyPath: key] * w.3 }
                result.append(Point(x: mix(\.x), y: mix(\.y), width: mix(\.width), height: mix(\.height), opacity: mix(\.opacity), angle: b.angle))
            }
        }
        result.append(points[points.count - 1])
        return result
    }

    /// How wide PencilKit draws a pen of some size, as measured: a size of 2.8 gives a line of 1.6, one of 5 a line of 6.
    private static func penWidth(_ point: Point) -> CGFloat { max(0.3, 2 * CGFloat(max(point.width, point.height)) - 4) }

    /// The marker's tip is an ellipse that lies along the direction the Pencil points in: wide across it, thin along it.
    private static let tip: (long: CGFloat, short: CGFloat) = (1.34, 0.48)

    private static func markerWidth(_ point: Point, dx: Float, dy: Float) -> CGFloat {
        // The angle is that of the canvas, which counts down where the page counts up.
        let between = CGFloat(atan2(-dy, dx) - point.angle)
        return CGFloat(max(point.width, point.height)) * hypot(tip.long * sin(between), tip.short * cos(between))
    }

    var averageWidth: CGFloat {
        guard isMarker else { return points.isEmpty ? 1 : points.reduce(0) { $0 + Self.penWidth($1) } / CGFloat(points.count) }
        var (sum, length): (CGFloat, CGFloat) = (0, 0)
        for (from, to) in zip(points, points.dropFirst()) {
            let (dx, dy) = (to.x - from.x, to.y - from.y)
            let step = CGFloat(hypot(dx, dy))
            sum += Self.markerWidth(from, dx: dx, dy: dy) * step
            length += step
        }
        return length > 0 ? max(0.3, sum / length) : CGFloat(points.first.map { max($0.width, $0.height) } ?? 1)
    }

    /// Everything the ink covers.
    public var bounds: CGRect {
        guard let first = points.first else { return .zero }
        var box = CGRect(origin: first.location, size: .zero)
        for point in points { box = box.union(CGRect(origin: point.location, size: .zero)) }
        let widest = points.map { isMarker ? CGFloat(max($0.width, $0.height)) * Self.tip.long : Self.penWidth($0) }.max() ?? 1
        let margin = widest / 2 + 1
        return box.insetBy(dx: -margin, dy: -margin)
    }

    /// Lines with round ends whose width follows the pressure of the Pencil.
    func draw(in context: CGContext) {
        let outline = outline
        guard let first = outline.first else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let color = CGColor(srgbRed: CGFloat(color[0]), green: CGFloat(color[1]), blue: CGFloat(color[2]), alpha: CGFloat(color[3]))
        context.setStrokeColor(color)
        context.setFillColor(color)
        if isMarker {
            context.setBlendMode(.multiply)
            context.setAlpha(0.8)
            // The flat tip of PencilKit's marker.
            context.setLineCap(.butt)
        }
        let width = Self.penWidth
        if outline.count == 1 {
            let size = isMarker ? averageWidth : width(first)
            return context.fillEllipse(in: CGRect(x: first.location.x - size / 2, y: first.location.y - size / 2, width: size, height: size))
        }
        if isMarker {
            // One line: pieces laid over each other would show where they overlap.
            context.setLineWidth(averageWidth)
            context.addLines(between: outline.map(\.location))
            return context.strokePath()
        }
        // Neighbours of nearly the same width go in one line, which keeps the file small.
        var run = [first.location], runWidth = width(first)
        for point in outline.dropFirst() {
            run.append(point.location)
            if abs(width(point) - runWidth) > runWidth * 0.06 {
                context.setLineWidth(runWidth)
                context.addLines(between: run)
                context.strokePath()
                run = [point.location]
                runWidth = width(point)
            }
        }
        if run.count > 1 {
            context.setLineWidth(runWidth)
            context.addLines(between: run)
            context.strokePath()
        }
    }
}

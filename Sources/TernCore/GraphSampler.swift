import CoreGraphics
import Foundation

/// The part of the plane on screen, and how big it is there.
public struct GraphArea: Equatable, Sendable {
    public var x: ClosedRange<Double>
    public var y: ClosedRange<Double>
    public var size: CGSize

    public init(x: ClosedRange<Double>, y: ClosedRange<Double>, size: CGSize) { (self.x, self.y, self.size) = (x, y, size) }

    var width: Double { x.upperBound - x.lowerBound }
    var height: Double { y.upperBound - y.lowerBound }
    /// How much of the plane one point of the screen covers.
    var stepX: Double { width / max(1, size.width) }
    var stepY: Double { height / max(1, size.height) }
}

/// Lines, dots and filled areas, in the numbers of the axes.
public struct GraphDrawing: Equatable, Sendable {
    public var lines: [[CGPoint]] = []
    public var dots: [CGPoint] = []
    public var areas: [[CGPoint]] = []
    /// The edge of an area that does not belong to it.
    public var isDashed = false
    /// A thin line only leads the eye from one dot to the next.
    public var isThin = false
    /// Drawn from a list of values, so all of it is known, also what is out of sight.
    public var isListed = false
}

extension GraphPlot {
    /// Works out what to draw in an area. Stops early, with what it has, when the task is cancelled.
    public func drawing(in area: GraphArea) -> GraphDrawing {
        switch shape {
        case .points(let points): return GraphDrawing(dots: points.filter { $0.x.isFinite && $0.y.isFinite }, isListed: true)

        case .curve(let program, let domain, let isSideways):
            let f = program.evaluator()
            func place(_ a: Double, _ b: Double) -> CGPoint { isSideways ? CGPoint(x: b, y: a) : CGPoint(x: a, y: b) }
            switch domain {
            case .values(let values): return sampled(values.map { place($0, f($0, 0)) }, in: area)
            case .interval(let low, let high):
                let along = isSideways ? area.y : area.x
                let (from, to) = (max(low, along.lowerBound), min(high, along.upperBound))
                guard from < to else { return GraphDrawing() }
                let step = (isSideways ? area.stepY : area.stepX) / 2, across = isSideways ? area.stepX : area.stepY
                let count = min(20_000, max(2, Int(((to - from) / step).rounded(.up))))
                return GraphDrawing(lines: Self.trace(from, to, count, tolerance: 4 * across) { f($0, 0) }.map { $0.map { place($0.0, $0.1) } })
            }

        case .polar(let program, let domain):
            let f = program.evaluator()
            return path(domain, in: area) { angle in
                let r = f(angle, 0)
                return CGPoint(x: r * cos(angle), y: r * sin(angle))
            }

        case .path(let x, let y, let domain):
            let (x, y) = (x.evaluator(), y.evaluator())
            return path(domain, in: area) { CGPoint(x: x($0, 0), y: y($0, 0)) }

        case .level(let program): return GraphDrawing(lines: Self.grid(program.evaluator(), area, fills: false).lines)

        case .region(let program, let isStrict):
            let found = Self.grid(program.evaluator(), area, fills: true)
            return GraphDrawing(lines: found.lines, areas: found.areas, isDashed: isStrict)
        }
    }

    /// Python's values as dots, joined by a thin line. Packed closer than dots can show, they are the line.
    private func sampled(_ points: [CGPoint], in area: GraphArea) -> GraphDrawing {
        let lines = points.split { !$0.x.isFinite || !$0.y.isFinite }.map(Array.init)
        let shown = lines.flatMap { $0 }
        var gap = Double.infinity
        if shown.count > 1 {
            let gaps = zip(shown, shown.dropFirst()).map { hypot(($1.x - $0.x) / area.stepX, ($1.y - $0.y) / area.stepY) }.sorted()
            gap = gaps[gaps.count / 2]
        }
        let isDense = gap < 7
        return GraphDrawing(lines: lines.filter { $0.count > 1 }, dots: isDense ? lines.filter { $0.count == 1 }.flatMap { $0 } : shown, isThin: !isDense, isListed: true)
    }

    private func path(_ domain: Domain, in area: GraphArea, _ at: (Double) -> CGPoint) -> GraphDrawing {
        switch domain {
        case .values(let values): return sampled(values.map(at), in: area)
        case .interval(let low, let high):
            // Halved again wherever two neighbours end up far apart on screen.
            let count = min(6000, max(600, Int((high - low) / (2 * .pi) * 400)))
            var (lines, line) = ([[CGPoint]](), [CGPoint]())
            func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot((a.x - b.x) / area.stepX, (a.y - b.y) / area.stepY) }
            func finish() {
                if line.count > 1 { lines.append(line) }
                line = []
            }
            func join(_ a: Double, _ p: CGPoint, _ b: Double, _ q: CGPoint, _ depth: Int) {
                guard q.x.isFinite, q.y.isFinite else { return finish() }
                guard p.x.isFinite, p.y.isFinite else { line = [q]; return }
                let isNear = abs(p.x - area.x.lowerBound) < 3 * area.width && abs(p.y - area.y.lowerBound) < 3 * area.height
                if distance(p, q) > 4, isNear {
                    guard depth < 8 else {
                        // Still far apart after all that: a jump.
                        if distance(p, q) > 40 { finish() }
                        return line.append(q)
                    }
                    let middle = (a + b) / 2, m = at(middle)
                    join(a, p, middle, m, depth + 1)
                    return join(middle, m, b, q, depth + 1)
                }
                line.append(q)
            }
            var (t, p) = (low, at(low))
            if p.x.isFinite, p.y.isFinite { line = [p] }
            for i in 1...count {
                if i % 32 == 0, Task.isCancelled { break }
                let next = low + (high - low) * Double(i) / Double(count), q = at(next)
                join(t, p, next, q, 0)
                (t, p) = (next, q)
            }
            finish()
            return GraphDrawing(lines: lines)
        }
    }

    /// Follows a function, leaving gaps where it has no value or jumps.
    private static func trace(_ from: Double, _ to: Double, _ count: Int, tolerance: Double, _ f: (Double) -> Double) -> [[(Double, Double)]] {
        var (lines, line) = ([[(Double, Double)]](), [(Double, Double)]())
        func finish() {
            if line.count > 1 { lines.append(line) }
            line = []
        }
        var (x, y) = (from, f(from))
        if y.isFinite { line = [(x, y)] }
        for i in 1...count {
            if i % 32 == 0, Task.isCancelled { break }
            let nextX = from + (to - from) * Double(i) / Double(count), nextY = f(nextX)
            if y.isFinite != nextY.isFinite {
                // Go right up to the edge, as with sqrt(x) at zero.
                var (inside, outside, value) = (y.isFinite ? x : nextX, y.isFinite ? nextX : x, y.isFinite ? y : nextY)
                for _ in 0..<40 {
                    let middle = (inside + outside) / 2, found = f(middle)
                    if found.isFinite { (inside, value) = (middle, found) } else { outside = middle }
                }
                if y.isFinite {
                    line.append((inside, value))
                    finish()
                } else {
                    line = [(inside, value), (nextX, nextY)]
                }
            } else if nextY.isFinite {
                if abs(nextY - y) > tolerance {
                    // Closing in on the steepest half tells a jump from a steep climb.
                    var (a, fa, b, fb) = (x, y, nextX, nextY)
                    for _ in 0..<30 {
                        let middle = (a + b) / 2, found = f(middle)
                        if !found.isFinite || abs(found - fa) > abs(fb - found) { (b, fb) = (middle, found) } else { (a, fa) = (middle, found) }
                        if !fb.isFinite { break }
                    }
                    if !fb.isFinite || abs(fb - fa) > 0.4 * abs(nextY - y) {
                        if a > x { line.append((a, fa)) }
                        finish()
                        if fb.isFinite, b < nextX { line.append((b, fb)) }
                    }
                }
                line.append((nextX, nextY))
            }
            (x, y) = (nextX, nextY)
        }
        finish()
        return lines
    }

    // MARK: Equations and areas

    /// Marching squares: follows where `f` crosses zero through a fine grid, and fills where it is above.
    private static func grid(_ f: (Double, Double) -> Double, _ area: GraphArea, fills: Bool) -> (lines: [[CGPoint]], areas: [[CGPoint]]) {
        let columns = max(8, min(400, Int(area.size.width / 4))), rows = max(8, min(400, Int(area.size.height / 4)))
        // Slightly off the round numbers, where a formula may be exactly zero along a whole line.
        let shift = 1e-7
        func x(_ i: Int) -> Double { area.x.lowerBound + area.width * (Double(i) / Double(columns) + shift) }
        func y(_ j: Int) -> Double { area.y.lowerBound + area.height * (Double(j) / Double(rows) + shift) }
        var values = [Double](repeating: 0, count: (columns + 1) * (rows + 1))
        for j in 0...rows {
            if Task.isCancelled { return ([], []) }
            for i in 0...columns { values[j * (columns + 1) + i] = f(x(i), y(j)) }
        }
        func value(_ i: Int, _ j: Int) -> Double { values[j * (columns + 1) + i] }

        /// The crossing on one side of a cell; nil at a jump, such as the pole of tan.
        func crossing(_ a: CGPoint, _ fa: Double, _ b: CGPoint, _ fb: Double) -> (point: CGPoint, isReal: Bool) {
            var (low, high, flow, fhigh) = (0.0, 1.0, fa, fb)
            var t = 0.5
            for step in 0..<8 {
                t = step % 2 == 0 ? low + (high - low) * flow / (flow - fhigh) : (low + high) / 2
                if !t.isFinite { t = (low + high) / 2 }
                let found = f(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
                if !found.isFinite { break }
                if (found > 0) == (flow > 0) { (low, flow) = (t, found) } else { (high, fhigh) = (t, found) }
            }
            // The best guess from the two values closest around zero.
            let best = low + (high - low) * flow / (flow - fhigh)
            if best.isFinite, min(abs(flow), abs(fhigh)) <= max(abs(fa), abs(fb)) { t = best }
            return (CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), min(abs(flow), abs(fhigh)) <= max(abs(fa), abs(fb)))
        }

        /// Shared between neighbours, so that a line runs on without a gap.
        var edges: [Int: (point: CGPoint, isReal: Bool)] = [:]
        func edge(_ i: Int, _ j: Int, isUpward: Bool) -> (key: Int, point: CGPoint, isReal: Bool) {
            let key = (j * (columns + 1) + i) * 2 + (isUpward ? 1 : 0)
            if let known = edges[key] { return (key, known.point, known.isReal) }
            let (i2, j2) = isUpward ? (i, j + 1) : (i + 1, j)
            let found = crossing(CGPoint(x: x(i), y: y(j)), value(i, j), CGPoint(x: x(i2), y: y(j2)), value(i2, j2))
            edges[key] = found
            return (key, found.point, found.isReal)
        }

        var segments: [(Int, Int)] = []
        var areas: [[CGPoint]] = []
        for j in 0..<rows {
            var full: Int?
            func endRun(_ i: Int) {
                if let start = full { areas.append([CGPoint(x: x(start), y: y(j)), CGPoint(x: x(i), y: y(j)), CGPoint(x: x(i), y: y(j + 1)), CGPoint(x: x(start), y: y(j + 1))]) }
                full = nil
            }
            for i in 0..<columns {
                let corners = [value(i, j), value(i + 1, j), value(i + 1, j + 1), value(i, j + 1)]
                guard corners.allSatisfy(\.isFinite) else { endRun(i); continue }
                let above = corners.map { $0 > 0 }
                if above.allSatisfy({ $0 }) { if fills, full == nil { full = i }; continue }
                endRun(i)
                guard above.contains(true) else { continue }
                let sides = [(i, j, false), (i + 1, j, true), (i, j + 1, false), (i, j, true)]
                let places = [CGPoint(x: x(i), y: y(j)), CGPoint(x: x(i + 1), y: y(j)), CGPoint(x: x(i + 1), y: y(j + 1)), CGPoint(x: x(i), y: y(j + 1))]
                var (crossed, polygon) = ([(key: Int, isReal: Bool)](), [CGPoint]())
                for side in 0..<4 {
                    if above[side] { polygon.append(places[side]) }
                    guard above[side] != above[(side + 1) % 4] else { continue }
                    let found = edge(sides[side].0, sides[side].1, isUpward: sides[side].2)
                    crossed.append((found.key, found.isReal))
                    polygon.append(found.point)
                }
                if fills { areas.append(polygon) }
                if crossed.count == 4 {
                    // Two lines through one cell: the middle tells which corners belong together.
                    let middle = f((places[0].x + places[2].x) / 2, (places[0].y + places[2].y) / 2) > 0
                    if middle == above[0] { crossed = [crossed[0], crossed[1], crossed[2], crossed[3]] } else { crossed = [crossed[3], crossed[0], crossed[1], crossed[2]] }
                }
                for k in stride(from: 0, to: crossed.count - 1, by: 2) where crossed[k].isReal && crossed[k + 1].isReal { segments.append((crossed[k].key, crossed[k + 1].key)) }
            }
            endRun(columns)
        }
        return (chained(segments).map { $0.map { edges[$0]!.point } }, areas)
    }

    /// Joins loose segments into long lines, which dash and bend properly.
    private static func chained(_ segments: [(Int, Int)]) -> [[Int]] {
        var near: [Int: [Int]] = [:]
        for (index, segment) in segments.enumerated() {
            near[segment.0, default: []].append(index)
            near[segment.1, default: []].append(index)
        }
        var used = [Bool](repeating: false, count: segments.count)
        func follow(_ start: Int) -> [Int] {
            var (line, end) = ([Int](), start)
            while let index = near[end]?.first(where: { !used[$0] }) {
                used[index] = true
                end = segments[index].0 == end ? segments[index].1 : segments[index].0
                line.append(end)
            }
            return line
        }
        var lines: [[Int]] = []
        for (index, segment) in segments.enumerated() where !used[index] {
            used[index] = true
            let ahead = follow(segment.1), behind = follow(segment.0)
            lines.append(behind.reversed() + [segment.0, segment.1] + ahead)
        }
        return lines
    }
}

public enum GraphTicks {
    /// Round numbers, about `spacing` points apart: 1, 2 or 5 times a power of ten.
    public static func step(_ range: ClosedRange<Double>, length: Double, spacing: Double = 80) -> Double {
        let rough = (range.upperBound - range.lowerBound) / max(1, length / spacing)
        let power = pow(10, log10(rough).rounded(.down))
        return power * ([1, 2, 5].first { $0 * power >= rough } ?? 10)
    }
}

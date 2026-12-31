import AppKit
import Observation
import SwiftUI
import TernCore

/// The graph of one RDF file: what is in it, where everything stands, and which part is in view.
@Observable
final class RDFGraphViewer {
    /// Types can also be written under a name, which keeps a big graph readable.
    var showsTypes = true { didSet { if showsTypes != oldValue { refresh() } } }
    var showsValues = true { didSet { if showsValues != oldValue { refresh() } } }
    private(set) var graph = RDFGraph()
    /// What the pointer is on, as an index into the nodes.
    fileprivate(set) var hovered: Int? { didSet { if hovered != oldValue { pane.needsDisplay = true } } }

    /// Called with the place in the text of a node that was clicked.
    @ObservationIgnored var onChoose: (NSRange) -> Void = { _ in }
    @ObservationIgnored fileprivate(set) var places: [CGPoint] = [] { didSet { drawnLines = nil } }
    /// How the arrows run, until something moves.
    @ObservationIgnored private var drawnLines: [Line]?
    @ObservationIgnored fileprivate var sizes: [CGSize] = []
    @ObservationIgnored private(set) var zoom: CGFloat = 1
    /// Where the middle of the graph is drawn.
    @ObservationIgnored fileprivate var offset = CGPoint.zero
    /// Until the user moves it, the graph stays fitted to the pane.
    @ObservationIgnored fileprivate var isFitted = true
    @ObservationIgnored private var source: (text: String, language: Language)?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private(set) lazy var pane = Pane(viewer: self)

    func show(_ text: String, _ language: Language) {
        guard source?.text != text || source?.language != language else { return }
        let isFirst = source == nil
        source = (text, language)
        refresh(delay: isFirst ? .zero : .milliseconds(250))
    }

    /// Finds new places for everything.
    func arrange() {
        isFitted = true
        refresh(keepsPlaces: false)
    }

    private func refresh(delay: Duration = .zero, keepsPlaces: Bool = true) {
        guard let source else { return }
        work?.cancel()
        let (showsTypes, showsValues) = (showsTypes, showsValues)
        work = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let graph = await Self.read(source.text, source.language, showsTypes, showsValues)
            guard !Task.isCancelled, let self else { return }
            let sizes = graph.nodes.map(Pane.size)
            let edges = graph.edges.map { RDFLayout.Link(from: $0.from, to: $0.to, label: Pane.size($0), rises: $0.rises) }
            let known = keepsPlaces ? knownPlaces(in: graph) : [:]
            let places = await Self.arrange(sizes, edges, known)
            guard !Task.isCancelled else { return }
            hovered = nil
            self.graph = graph
            (self.sizes, self.places) = (sizes, places)
            pane.setAccessibilityLabel("Graph with \(graph.nodes.count) nodes and \(graph.edges.count) links")
            if isFitted { fit() }
            pane.needsDisplay = true
        }
    }

    /// Where nodes that were there before stand. When most of them are new, it is better to start over.
    private func knownPlaces(in new: RDFGraph) -> [Int: CGPoint] {
        guard places.count == graph.nodes.count else { return [:] }
        var old = Dictionary(uniqueKeysWithValues: zip(graph.nodes.map(\.id), places))
        var known: [Int: CGPoint] = [:]
        for (i, node) in new.nodes.enumerated() { if let place = old.removeValue(forKey: node.id) { known[i] = place } }
        // A name that is being typed is another node with every letter, at the same place in the text.
        let renamed = Dictionary(graph.nodes.compactMap { node in old[node.id].map { (node.range.location, $0) } }) { first, _ in first }
        for (i, node) in new.nodes.enumerated() where known[i] == nil { known[i] = renamed[node.range.location] }
        return known.count * 2 >= new.nodes.count ? known : [:]
    }

    @concurrent
    private nonisolated static func read(_ text: String, _ language: Language, _ showsTypes: Bool, _ showsValues: Bool) async -> RDFGraph {
        RDFGraph(text, language: language, showsTypes: showsTypes, showsValues: showsValues)
    }

    @concurrent
    private nonisolated static func arrange(_ sizes: [CGSize], _ edges: [RDFLayout.Link], _ known: [Int: CGPoint]) async -> [CGPoint] {
        RDFLayout.places(sizes: sizes, edges: edges, known: known)
    }

    // MARK: View

    fileprivate func frame(_ index: Int) -> CGRect {
        CGRect(x: places[index].x - sizes[index].width / 2, y: places[index].y - sizes[index].height / 2, width: sizes[index].width, height: sizes[index].height)
    }

    /// Everything there is, in the graph's own coordinates.
    fileprivate var extent: CGRect {
        lines.reduce(places.indices.reduce(CGRect.null) { $0.union(frame($1)) }) { $0.union($1.words).union($1.path.bounds) }.insetBy(dx: -24, dy: -24)
    }

    // MARK: Arrows

    /// How one arrow is drawn.
    fileprivate struct Line {
        let path: NSBezierPath
        let tip: CGPoint
        /// Where it comes from as it arrives, for the arrowhead.
        let before: CGPoint
        /// The middle of its text, and how that is turned.
        var middle = CGPoint.zero
        var angle: CGFloat = 0
        /// Around the text.
        var words = CGRect.null
        fileprivate let start: CGPoint, control: CGPoint, side: CGFloat
        fileprivate let isLoop: Bool

        fileprivate func point(_ t: CGFloat) -> CGPoint {
            let u = 1 - t
            return CGPoint(x: u * u * start.x + 2 * u * t * control.x + t * t * tip.x, y: u * u * start.y + 2 * u * t * control.y + t * t * tip.y)
        }
    }

    fileprivate var lines: [Line] {
        if let drawnLines { return drawnLines }
        let lines = makeLines()
        drawnLines = lines
        return lines
    }

    private func makeLines() -> [Line] {
        guard sizes.count == places.count, graph.nodes.count == places.count else { return [] }
        let frames = places.indices.map(frame)
        // Statements between the same two nodes each have an arrow, and bend away from each other.
        var counts: [[Int]: Int] = [:], used: [[Int]: Int] = [:], widths: [[Int]: CGFloat] = [:]
        for edge in graph.edges {
            let pair = [min(edge.from, edge.to), max(edge.from, edge.to)]
            counts[pair, default: 0] += 1
            widths[pair] = max(widths[pair] ?? 0, Pane.size(edge).width)
        }
        var lines = graph.edges.map { edge in
            let pair = [min(edge.from, edge.to), max(edge.from, edge.to)], place = used[pair, default: 0]
            used[pair] = place + 1
            return Self.line(edge, frames, place: place, of: counts[pair]!, words: widths[pair]!)
        }
        // Texts keep clear of nodes, of each other, and if they can also of other arrows.
        let isSmall = lines.count <= 200
        // Beside a line down there is the least choice, so those texts come first.
        let isLevel = lines.map { abs($0.tip.y - $0.start.y) < abs($0.tip.x - $0.start.x) * 2.5 }
        var texts: [CGRect] = []
        for i in lines.indices.filter({ !isLevel[$0] }) + lines.indices.filter({ isLevel[$0] }) {
            let line = lines[i], size = Pane.size(graph.edges[i])
            let around = line.path.bounds.insetBy(dx: -size.width - 12, dy: -size.width - 12)
            let boxes = frames.filter { $0.intersects(around) }, words = texts.filter { $0.intersects(around) }
            let others = isSmall ? lines.indices.filter { $0 != i && lines[$0].path.bounds.insetBy(dx: -1, dy: -1).intersects(around) } : []
            var best: (cost: Double, middle: CGPoint, angle: CGFloat, pieces: [CGRect])?
            search: for (order, t) in [0.5, 0.42, 0.58, 0.34, 0.66, 0.26, 0.74].enumerated() {
                for flips in [false, true] {
                    let (middle, angle) = Self.spot(on: line, at: t, size, flips: flips), pieces = Self.pieces(size, middle, angle)
                    var cost = Double(order) * 0.3 + (flips ? 0.5 : 0)
                    for piece in pieces {
                        for box in boxes where box.intersects(piece) { cost += 10 }
                        for word in words where word.intersects(piece) { cost += 8 }
                        for other in others where RDFLayout.hits(piece, lines[other].start, lines[other].tip) { cost += 2 }
                    }
                    if best == nil || cost < best!.cost { best = (cost, middle, angle, pieces) }
                    // Nothing later can be better.
                    if best!.cost <= Double(order) * 0.3 { break search }
                }
            }
            guard let best else { continue }
            (lines[i].middle, lines[i].angle) = (best.middle, best.angle)
            lines[i].words = best.pieces.reduce(CGRect.null) { $0.union($1) }
            texts += best.pieces
        }
        return lines
    }

    private static func line(_ edge: RDFGraph.Edge, _ frames: [CGRect], place: Int, of count: Int, words: CGFloat) -> Line {
        let from = frames[edge.from], to = frames[edge.to], path = NSBezierPath()
        if edge.from == edge.to {
            // Out at the top and back in beside it.
            let a = CGPoint(x: from.midX - 12, y: from.minY), b = CGPoint(x: from.midX + 12, y: from.minY), high = 44 + CGFloat(place) * 26
            path.move(to: a)
            path.curve(to: b, controlPoint1: CGPoint(x: a.x - 22, y: a.y - high), controlPoint2: CGPoint(x: b.x + 22, y: b.y - high))
            return Line(path: path, tip: b, before: CGPoint(x: b.x + 22, y: b.y - high), start: a, control: CGPoint(x: from.midX, y: from.minY - high * 1.5), side: 1, isLoop: true)
        }
        // The same way for both directions, so that they do not bend onto each other.
        // Side by side, three or more lines down need room for the words between them.
        let isSteep = abs(to.midY - from.midY) > abs(to.midX - from.midX) * 2.5
        let sign: CGFloat = edge.from < edge.to ? 1 : -1, bend = (CGFloat(place) - CGFloat(count - 1) / 2) * (isSteep && count > 2 ? words * 2 + 50 : 48) * sign
        var start = CGPoint(x: from.midX, y: from.midY), end = CGPoint(x: to.midX, y: to.midY)
        let length = max(1, hypot(end.x - start.x, end.y - start.y))
        var control = CGPoint(x: (start.x + end.x) / 2 - (end.y - start.y) / length * bend, y: (start.y + end.y) / 2 + (end.x - start.x) / length * bend)
        (start, end) = (border(of: from, towards: control), border(of: to, towards: control))
        if bend == 0 {
            func isFree(_ a: CGPoint, _ b: CGPoint) -> Bool {
                !frames.indices.contains { $0 != edge.from && $0 != edge.to && RDFLayout.hits(frames[$0].insetBy(dx: -2, dy: -2), a, b) }
            }
            if !isFree(start, end) {
                // From side to side it may get past what is in the way.
                let isRight = to.midX > from.midX, isDown = to.midY > from.midY
                let across = (CGPoint(x: isRight ? from.maxX : from.minX, y: from.midY), CGPoint(x: isRight ? to.minX : to.maxX, y: to.midY))
                let down = (CGPoint(x: from.midX, y: isDown ? from.maxY : from.minY), CGPoint(x: to.midX, y: isDown ? to.minY : to.maxY))
                if (across.1.x - across.0.x) * (isRight ? 1 : -1) > 20, isFree(across.0, across.1) { (start, end) = across }
                else if (down.1.y - down.0.y) * (isDown ? 1 : -1) > 20, isFree(down.0, down.1) { (start, end) = down }
            }
            control = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        }
        path.move(to: start)
        if bend == 0 {
            path.line(to: end)
        } else {
            path.curve(to: end, controlPoint1: CGPoint(x: start.x + (control.x - start.x) * 2 / 3, y: start.y + (control.y - start.y) * 2 / 3),
                       controlPoint2: CGPoint(x: end.x + (control.x - end.x) * 2 / 3, y: end.y + (control.y - end.y) * 2 / 3))
        }
        // Text goes on the outside of a bend: 1 is above, or right of a line down.
        let outX = control.x - (start.x + end.x) / 2, outY = control.y - (start.y + end.y) / 2
        let side: CGFloat = bend == 0 ? 1 : (abs(end.x - start.x) < abs(end.y - start.y) * 0.4 ? outX >= 0 : outY <= 0) ? 1 : -1
        return Line(path: path, tip: end, before: bend == 0 ? start : control, start: start, control: control, side: side, isLoop: false)
    }

    /// Beside the line: along it, or level when the line is steep.
    private static func spot(on line: Line, at t: CGFloat, _ size: CGSize, flips: Bool) -> (CGPoint, CGFloat) {
        let point = line.point(t), side = flips ? -line.side : line.side
        if line.isLoop { return (CGPoint(x: line.point(0.5).x, y: line.path.bounds.minY - size.height / 2 - 1), 0) }
        var x = line.tip.x - line.start.x, y = line.tip.y - line.start.y
        if x < 0 { (x, y) = (-x, -y) }
        guard abs(y) < x * 2.5 else {
            // Far enough aside that a leaning line does not run into the text.
            let lean = abs(y) > 0 ? x / abs(y) * size.height / 2 : 0
            return (CGPoint(x: point.x + side * (size.width / 2 + 9 + lean), y: point.y), 0)
        }
        let length = max(1, hypot(x, y)), away = size.height / 2 + 2
        return (CGPoint(x: point.x + y / length * away * side, y: point.y - x / length * away * side), atan2(y, x))
    }

    /// A turned text as a row of small boxes.
    private static func pieces(_ size: CGSize, _ middle: CGPoint, _ angle: CGFloat) -> [CGRect] {
        if angle == 0 { return [CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2, width: size.width, height: size.height)] }
        let count = max(1, Int((size.width / size.height).rounded(.up))), step = size.width / CGFloat(count), box = size.height * 0.8
        return (0..<count).map { i in
            let along = (CGFloat(i) + 0.5) * step - size.width / 2
            return CGRect(x: middle.x + cos(angle) * along - box / 2, y: middle.y + sin(angle) * along - box / 2, width: box, height: box)
        }
    }

    /// Where a line from the middle of a box to a point leaves the box.
    private static func border(of box: CGRect, towards point: CGPoint) -> CGPoint {
        let dx = point.x - box.midX, dy = point.y - box.midY
        guard dx != 0 || dy != 0 else { return CGPoint(x: box.midX, y: box.midY) }
        let scale = min(dx == 0 ? .infinity : box.width / 2 / abs(dx), dy == 0 ? .infinity : box.height / 2 / abs(dy), 1)
        return CGPoint(x: box.midX + dx * scale, y: box.midY + dy * scale)
    }

    func fit() {
        isFitted = true
        let size = pane.bounds.size, extent = extent
        guard !places.isEmpty, size.width > 0, size.height > 0 else { return }
        zoom = min(1.15, size.width / extent.width, size.height / extent.height)
        offset = CGPoint(x: size.width / 2 - extent.midX * zoom, y: size.height / 2 - extent.midY * zoom)
        pane.needsDisplay = true
    }

    func zoom(_ factor: CGFloat, at point: CGPoint? = nil) {
        let point = point ?? CGPoint(x: pane.bounds.midX, y: pane.bounds.midY)
        let new = min(4, max(0.05, zoom * factor))
        offset = CGPoint(x: point.x - (point.x - offset.x) * new / zoom, y: point.y - (point.y - offset.y) * new / zoom)
        zoom = new
        isFitted = false
        pane.needsDisplay = true
    }

    fileprivate func pan(_ x: CGFloat, _ y: CGFloat) {
        offset.x += x
        offset.y += y
        isFitted = false
        pane.needsDisplay = true
    }

    func node(at point: CGPoint) -> Int? {
        let place = CGPoint(x: (point.x - offset.x) / zoom, y: (point.y - offset.y) / zoom)
        return places.indices.last { frame($0).insetBy(dx: -3, dy: -3).contains(place) }
    }

    /// The middle of a node in the pane.
    func point(of index: Int) -> CGPoint { CGPoint(x: places[index].x * zoom + offset.x, y: places[index].y * zoom + offset.y) }

    // MARK: Drawing

    final class Pane: NSView {
        /// Gone once its document is closed, which this view can outlive by a moment.
        private weak var owner: RDFGraphViewer?
        /// Only behind a check of `owner`, where events and drawing come in.
        private var viewer: RDFGraphViewer { owner! }
        private var last: NSPoint?
        private var dragged: Int?
        private var hasMoved = false

        init(viewer: RDFGraphViewer) {
            owner = viewer
            super.init(frame: .zero)
            clipsToBounds = true
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel("Graph")
        }

        required init?(coder: NSCoder) { fatalError("Not made from a file") }

        override var isFlipped: Bool { true }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            if let owner, owner.isFitted { owner.fit() }
        }

        private static let nameFont = Theme.font(size: 12)
        private static let smallFont = Theme.font(size: 10)

        // The look of a drawn RDF graph: grey boxes for resources, white ones with sharp corners for values, blue arrows,
        // and light blue boxes with thin grey arrows for classes and properties.
        private static let resource = (fill: Theme.color(light: 0xD9D9D9, dark: 0x43464D), line: Theme.color(light: 0x5F5F5F, dark: 0x8D929B))
        private static let schema = (fill: Theme.color(light: 0xE7EFFA, dark: 0x1F3049), line: Theme.color(light: 0x4F86CC, dark: 0x6C9BD8))
        private static let literal = (fill: Theme.color(light: 0xFFFFFF, dark: 0x1A1B1E), line: Theme.color(light: 0x6B6B6B, dark: 0x8D929B))
        private static let arrow = (line: Theme.color(light: 0x4A80C0, dark: 0x6C9BD8), text: Theme.color(light: 0x2A5286, dark: 0xA3C4EE))
        private static let schemaArrow = (line: Theme.color(light: 0x666666, dark: 0x8D929B), text: Theme.color(light: 0x333333, dark: 0xC3C7CE))

        private static func short(_ text: String, _ length: Int) -> String { text.count > length ? text.prefix(length - 1) + "…" : text }

        /// Long texts go over a few lines. All of it shows below when the pointer is on the node.
        private static func name(_ node: RDFGraph.Node) -> String {
            var lines: [String] = []
            for part in node.label.split(separator: "\n") {
                var line = ""
                for word in part.split(separator: " ", omittingEmptySubsequences: false) {
                    if !line.isEmpty, line.count + word.count >= 34 {
                        lines.append(line)
                        line = String(word)
                    } else {
                        line += (line.isEmpty ? "" : " ") + word
                    }
                }
                lines.append(line)
            }
            return lines.prefix(4).map { short($0, 48) }.joined(separator: "\n") + (lines.count > 4 ? "…" : "")
        }

        private static func types(_ node: RDFGraph.Node) -> String { short(node.types.map { $0.replacing("\n", with: "") }.joined(separator: ", "), 40) }

        private static let centered: NSParagraphStyle = {
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            return style
        }()

        fileprivate static func size(_ node: RDFGraph.Node) -> CGSize {
            var size = node.kind == .blank ? CGSize(width: 40, height: 12) : (name(node) as NSString).size(withAttributes: [.font: nameFont])
            if !node.types.isEmpty {
                let types = (types(node) as NSString).size(withAttributes: [.font: smallFont])
                size = CGSize(width: max(size.width, types.width), height: size.height + types.height)
            }
            return CGSize(width: max(30, size.width.rounded(.up) + 14), height: size.height.rounded(.up) + (node.kind == .blank ? 6 : 9))
        }

        fileprivate static func size(_ edge: RDFGraph.Edge) -> CGSize { (edge.label as NSString).size(withAttributes: [.font: smallFont]) }

        override func draw(_ dirtyRect: NSRect) {
            Theme.background.setFill()
            bounds.fill()
            guard owner?.places.isEmpty == false, let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            context.translateBy(x: viewer.offset.x, y: viewer.offset.y)
            context.scaleBy(x: viewer.zoom, y: viewer.zoom)
            let visible = CGRect(x: -viewer.offset.x / viewer.zoom, y: -viewer.offset.y / viewer.zoom, width: bounds.width / viewer.zoom, height: bounds.height / viewer.zoom)
            paint(context, visible: visible)
            context.restoreGState()
        }

        private func paint(_ context: CGContext, visible: CGRect) {
            let graph = viewer.graph, hovered = viewer.hovered
            var near: Set<Int> = []
            if let hovered {
                near.insert(hovered)
                for edge in graph.edges where edge.from == hovered || edge.to == hovered { near.formUnion([edge.from, edge.to]) }
            }
            let lines = viewer.lines
            for (edge, line) in zip(graph.edges, lines) where line.path.bounds.insetBy(dx: -8, dy: -8).intersects(visible) {
                let isLit = edge.from == hovered || edge.to == hovered
                context.setAlpha(hovered == nil || isLit ? 1 : 0.2)
                (edge.isSchema ? Self.schemaArrow : Self.arrow).line.setStroke()
                // Never thinner than can be seen from far away.
                let width = max((edge.isSchema ? 0.9 : 1.5) + (isLit ? 0.6 : 0), 0.6 / viewer.zoom)
                line.path.lineWidth = width
                line.path.stroke()
                head(at: line.tip, from: line.before, width)
            }
            for (i, node) in graph.nodes.enumerated() {
                let frame = viewer.frame(i)
                guard frame.intersects(visible) else { continue }
                let color = node.kind == .literal ? Self.literal : node.isSchema ? Self.schema : Self.resource
                let radius: CGFloat = node.kind == .literal ? 0 : 4, box = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
                // Arrows must not shine through a faded box.
                context.setAlpha(1)
                Theme.background.setFill()
                box.fill()
                context.setAlpha(hovered == nil || near.contains(i) ? 1 : 0.25)
                color.fill.setFill()
                box.fill()
                color.line.setStroke()
                box.lineWidth = max(i == hovered ? 2 : 0.8, 0.6 / viewer.zoom)
                box.stroke()
                let isTyped = !node.types.isEmpty
                write(Self.name(node), Self.nameFont, Theme.text, middle: CGPoint(x: frame.midX, y: frame.midY - (isTyped ? 6 : 0)))
                if isTyped { write(Self.types(node), Self.smallFont, Self.arrow.text, middle: CGPoint(x: frame.midX, y: node.kind == .blank ? frame.midY : frame.maxY - 11)) }
            }
            // From far away the words are only specks.
            if viewer.zoom > 0.3 {
                for (edge, line) in zip(graph.edges, lines) where line.words.intersects(visible) {
                    context.setAlpha(hovered == nil || edge.from == hovered || edge.to == hovered ? 1 : 0.2)
                    write(edge.label, Self.smallFont, (edge.isSchema ? Self.schemaArrow : Self.arrow).text, middle: line.middle, angle: line.angle)
                }
            }
            context.setAlpha(1)
        }

        private func write(_ text: String, _ font: NSFont, _ color: NSColor, middle: CGPoint, angle: CGFloat = 0) {
            guard !text.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: Self.centered]
            let size = (text as NSString).size(withAttributes: attributes)
            context.saveGState()
            context.translateBy(x: middle.x, y: middle.y)
            context.rotate(by: angle)
            (text as NSString).draw(in: CGRect(x: -size.width / 2 - 1, y: -size.height / 2, width: size.width + 2, height: size.height + 1), withAttributes: attributes)
            context.restoreGState()
        }

        /// An open arrowhead, in the color of the line.
        private func head(at tip: CGPoint, from: CGPoint, _ width: CGFloat) {
            let angle = atan2(tip.y - from.y, tip.x - from.x), head = NSBezierPath()
            func corner(_ side: CGFloat) -> CGPoint { CGPoint(x: tip.x - cos(angle + side) * 8, y: tip.y - sin(angle + side) * 8) }
            head.move(to: corner(-0.45))
            head.line(to: tip)
            head.line(to: corner(0.45))
            head.lineWidth = width
            head.lineJoinStyle = .miter
            head.stroke()
        }

        // MARK: Pointer

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        override func mouseMoved(with event: NSEvent) { owner?.hovered = owner?.node(at: convert(event.locationInWindow, from: nil)) }
        override func mouseExited(with event: NSEvent) { owner?.hovered = nil }

        override func mouseDown(with event: NSEvent) {
            guard owner != nil else { return }
            let point = convert(event.locationInWindow, from: nil)
            (last, dragged, hasMoved) = (point, viewer.node(at: point), false)
        }

        override func mouseDragged(with event: NSEvent) {
            guard owner != nil, let last else { return }
            let now = convert(event.locationInWindow, from: nil), x = now.x - last.x, y = now.y - last.y
            // A click may wobble a little.
            guard hasMoved || hypot(x, y) > 3 else { return }
            hasMoved = true
            self.last = now
            if let dragged, dragged < viewer.places.count {
                viewer.places[dragged].x += x / viewer.zoom
                viewer.places[dragged].y += y / viewer.zoom
                viewer.isFitted = false
                needsDisplay = true
            } else {
                viewer.pan(x, y)
            }
        }

        override func mouseUp(with event: NSEvent) {
            defer { (last, dragged) = (nil, nil) }
            guard owner != nil, last != nil, !hasMoved else { return }
            if let dragged, dragged < viewer.graph.nodes.count {
                viewer.onChoose(viewer.graph.nodes[dragged].range)
            } else if event.clickCount == 2 {
                viewer.zoom(1.6, at: convert(event.locationInWindow, from: nil))
            }
        }

        override func scrollWheel(with event: NSEvent) {
            guard owner != nil else { return }
            // A trackpad moves the graph; a wheel, or any scrolling with ⌘, zooms.
            if event.hasPreciseScrollingDeltas, !event.modifierFlags.contains(.command) {
                viewer.pan(event.scrollingDeltaX, event.scrollingDeltaY)
            } else {
                let turn = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : max(-1, min(1, event.scrollingDeltaY)) * 0.15
                viewer.zoom(exp(turn), at: convert(event.locationInWindow, from: nil))
            }
        }

        override func magnify(with event: NSEvent) {
            owner?.zoom(max(0.2, 1 + event.magnification), at: convert(event.locationInWindow, from: nil))
        }

        // MARK: Menu

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            for (title, action) in [("Copy Picture", #selector(copyPicture)), ("Fit", #selector(fit)), ("Arrange Again", #selector(arrange))] {
                menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
            }
            return menu
        }

        @objc private func fit() { owner?.fit() }
        @objc private func arrange() { owner?.arrange() }

        /// The whole graph, also what is out of view.
        @objc private func copyPicture() {
            guard let picture = picture() else { return NSSound.beep() }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([picture])
        }

        func picture() -> NSImage? {
            guard let extent = owner?.extent, !viewer.places.isEmpty else { return nil }
            viewer.hovered = nil
            // Sharp, but never so large that nothing can open it.
            let scale = min(2, 8000 / max(extent.width, extent.height))
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(extent.width * scale), pixelsHigh: Int(extent.height * scale), bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            let context = graphics.cgContext
            context.translateBy(x: 0, y: CGFloat(bitmap.pixelsHigh))
            context.scaleBy(x: scale, y: -scale)
            context.translateBy(x: -extent.minX, y: -extent.minY)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                Theme.background.setFill()
                extent.fill()
                let zoom = viewer.zoom
                viewer.zoom = 1
                paint(context, visible: extent)
                viewer.zoom = zoom
            }
            NSGraphicsContext.restoreGraphicsState()
            let image = NSImage(size: extent.size)
            image.addRepresentation(bitmap)
            return image
        }
    }
}

/// The graph of an RDF document beside its text. It follows what is typed.
struct RDFGraphView: View {
    let document: Document
    let isCurrent: () -> Bool

    private var viewer: RDFGraphViewer { document.rdf }

    var body: some View {
        VStack(spacing: 0) {
            PaneHost(pane: viewer.pane, isCurrent: isCurrent)
                .overlay {
                    if viewer.graph.nodes.isEmpty {
                        Text("Statements in this file show up here as a graph").font(.system(size: 12)).foregroundStyle(Paint.tertiary).allowsHitTesting(false)
                    }
                }
            bar
        }
        .onChange(of: document.textVersion, initial: true) { viewer.show(document.editor.text, document.language) }
        .onChange(of: document.language) { viewer.show(document.editor.text, document.language) }
        .onAppear(perform: connect)
    }

    private func connect() { viewer.onChoose = { [weak document] in document?.editor.select($0) } }

    private var bar: some View {
        HStack(spacing: 8) {
            Chip(title: "Types", isOn: viewer.showsTypes) { viewer.showsTypes.toggle() }
                .help("Draw types as nodes of their own, or write them under each name")
            Chip(title: "Values", isOn: viewer.showsValues) { viewer.showsValues.toggle() }
                .help("Show texts, numbers and dates")
            Text(status).lineLimit(1).truncationMode(.middle).help(status)
            Spacer(minLength: 4)
            IconButton(title: "Arrange Again", symbol: "arrow.triangle.2.circlepath") { viewer.arrange() }
            IconButton(title: "Fit", symbol: "arrow.up.left.and.arrow.down.right") { viewer.fit() }
            IconButton(title: "Zoom Out", symbol: "minus") { viewer.zoom(1 / 1.4) }
            IconButton(title: "Zoom In", symbol: "plus") { viewer.zoom(1.4) }
        }
        .font(.system(size: 11))
        .foregroundStyle(Paint.secondary)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .overlay(alignment: .top) { Paint.border.frame(height: 1) }
    }

    private var status: String {
        let graph = viewer.graph
        if let hovered = viewer.hovered, hovered < graph.nodes.count { return graph.nodes[hovered].detail.split(whereSeparator: \.isNewline).joined(separator: "  ") }
        if graph.total > graph.nodes.count { return "The first \(graph.nodes.count) of \(graph.total) nodes" }
        return "\(graph.nodes.count) node\(graph.nodes.count == 1 ? "" : "s"), \(graph.edges.count) link\(graph.edges.count == 1 ? "" : "s")"
    }

    private struct Chip: View {
        let title: String
        let isOn: Bool
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                Text(title)
                    .foregroundStyle(isOn ? Paint.accent : Paint.tertiary)
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .background(isOn ? Paint.selected : Paint.hover, in: .rect(cornerRadius: 5))
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .fixedSize()
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }
}

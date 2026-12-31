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
    @ObservationIgnored fileprivate(set) var places: [CGPoint] = []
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
            let edges = graph.edges.map { (from: $0.from, to: $0.to, length: Pane.length(of: $0, sizes)) }
            let known = keepsPlaces ? knownPlaces(in: graph) : [:]
            let places = await Self.arrange(sizes, edges, known)
            guard !Task.isCancelled else { return }
            hovered = nil
            (self.sizes, self.places) = (sizes, places)
            self.graph = graph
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
    private nonisolated static func arrange(_ sizes: [CGSize], _ edges: [(from: Int, to: Int, length: Double)], _ known: [Int: CGPoint]) async -> [CGPoint] {
        RDFLayout.places(sizes: sizes, edges: edges, known: known)
    }

    // MARK: View

    fileprivate func frame(_ index: Int) -> CGRect {
        CGRect(x: places[index].x - sizes[index].width / 2, y: places[index].y - sizes[index].height / 2, width: sizes[index].width, height: sizes[index].height)
    }

    /// Everything there is, in the graph's own coordinates.
    fileprivate var extent: CGRect { places.indices.reduce(CGRect.null) { $0.union(frame($1)) }.insetBy(dx: -24, dy: -24) }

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

        private static let nameFont = NSFont.systemFont(ofSize: 12, weight: .medium)
        private static let smallFont = NSFont.systemFont(ofSize: 10)

        private static func short(_ text: String, _ length: Int) -> String { text.count > length ? text.prefix(length - 1) + "…" : text }
        private static func name(_ node: RDFGraph.Node) -> String { short(node.label.isEmpty ? "\"\"" : node.label, 34) }
        private static func types(_ node: RDFGraph.Node) -> String { short(node.types.joined(separator: ", "), 40) }
        private static func label(_ edge: RDFGraph.Edge) -> String {
            short(edge.labels.prefix(3).joined(separator: ", ") + (edge.labels.count > 3 ? " +\(edge.labels.count - 3)" : ""), 48)
        }

        fileprivate static func size(_ node: RDFGraph.Node) -> CGSize {
            var size = (name(node) as NSString).size(withAttributes: [.font: nameFont])
            if !node.types.isEmpty {
                let types = (types(node) as NSString).size(withAttributes: [.font: smallFont])
                size = CGSize(width: max(size.width, types.width), height: size.height + types.height)
            }
            return CGSize(width: max(30, size.width.rounded(.up) + 20), height: size.height.rounded(.up) + 10)
        }

        /// Long enough to read what is written on it.
        fileprivate static func length(of edge: RDFGraph.Edge, _ sizes: [CGSize]) -> Double {
            (label(edge) as NSString).size(withAttributes: [.font: smallFont]).width + (sizes[edge.from].width + sizes[edge.to].width) / 2 + 40
        }

        private static func color(_ kind: RDFGraph.Kind) -> NSColor {
            switch kind {
            case .resource: Theme.color(for: .function)
            case .type: Theme.accent
            case .blank: Theme.secondary
            case .literal: Theme.color(for: .string)
            }
        }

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
            let pairs = Set(graph.edges.map { [$0.from, $0.to] })
            var labels: [(edge: RDFGraph.Edge, spots: [CGPoint], isLit: Bool)] = []
            for edge in graph.edges {
                let isLit = edge.from == hovered || edge.to == hovered
                context.setAlpha(hovered == nil || isLit ? 1 : 0.2)
                let spots = line(edge, bends: edge.from != edge.to && pairs.contains([edge.to, edge.from]), isLit: isLit, visible: visible)
                if !spots.isEmpty { labels.append((edge, spots, isLit)) }
            }
            // From far away the words are only specks.
            if viewer.zoom > 0.3 {
                var taken = graph.nodes.indices.map(viewer.frame).filter { $0.intersects(visible) }
                for (edge, spots, isLit) in labels {
                    // The first spot on the line where nothing is in the way, or else the middle.
                    let size = (Self.label(edge) as NSString).size(withAttributes: [.font: Self.smallFont])
                    func box(_ spot: CGPoint) -> CGRect { CGRect(x: spot.x - size.width / 2, y: spot.y - size.height / 2, width: size.width, height: size.height) }
                    let middle = spots.first { spot in !taken.contains { $0.intersects(box(spot)) } } ?? spots[0]
                    taken.append(box(middle))
                    context.setAlpha(hovered == nil || isLit ? 1 : 0.2)
                    write(Self.label(edge), Self.smallFont, isLit ? Theme.text : Theme.secondary, middle: middle, plate: true)
                }
            }
            for (i, node) in graph.nodes.enumerated() {
                let frame = viewer.frame(i)
                guard frame.intersects(visible) else { continue }
                context.setAlpha(hovered == nil || near.contains(i) ? 1 : 0.25)
                let color = Self.color(node.kind), radius = node.kind == .literal ? 3 : frame.height / 2
                let box = NSBezierPath(roundedRect: frame, xRadius: min(radius, 15), yRadius: min(radius, 15))
                Theme.background.setFill()
                box.fill()
                color.withAlphaComponent(i == hovered ? 0.28 : 0.13).setFill()
                box.fill()
                color.withAlphaComponent(i == hovered ? 1 : 0.6).setStroke()
                box.lineWidth = max(i == hovered ? 1.5 : 1, 0.6 / viewer.zoom)
                box.stroke()
                let isTyped = !node.types.isEmpty
                write(Self.name(node), Self.nameFont, Theme.text, middle: CGPoint(x: frame.midX, y: frame.midY - (isTyped ? 6 : 0)))
                if isTyped { write(Self.types(node), Self.smallFont, Theme.accent, middle: CGPoint(x: frame.midX, y: frame.midY + 8)) }
            }
            context.setAlpha(1)
        }

        private func write(_ text: String, _ font: NSFont, _ color: NSColor, middle: CGPoint, plate: Bool = false) {
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let size = (text as NSString).size(withAttributes: attributes)
            let origin = CGPoint(x: middle.x - size.width / 2, y: middle.y - size.height / 2)
            if plate {
                Theme.background.withAlphaComponent(0.88).setFill()
                NSBezierPath(roundedRect: CGRect(origin: origin, size: size).insetBy(dx: -3, dy: 0), xRadius: 3, yRadius: 3).fill()
            }
            (text as NSString).draw(at: origin, withAttributes: attributes)
        }

        /// Draws the arrow of a link, and returns where its label can go, the best place first.
        private func line(_ edge: RDFGraph.Edge, bends: Bool, isLit: Bool, visible: CGRect) -> [CGPoint] {
            let from = viewer.frame(edge.from), to = viewer.frame(edge.to)
            guard from.union(to).insetBy(dx: -60, dy: -60).intersects(visible) else { return [] }
            let path = NSBezierPath()
            // Never thinner than can be seen from far away.
            path.lineWidth = max(isLit ? 1.5 : 1, 0.6 / viewer.zoom)
            let color = isLit ? Theme.accent : Theme.tertiary
            color.setStroke()
            color.setFill()
            let start = CGPoint(x: from.midX, y: from.midY), end = CGPoint(x: to.midX, y: to.midY)
            if edge.from == edge.to {
                // Out at the top and back in beside it.
                let a = CGPoint(x: from.midX - 12, y: from.minY), b = CGPoint(x: from.midX + 12, y: from.minY)
                path.move(to: a)
                path.curve(to: b, controlPoint1: CGPoint(x: a.x - 22, y: a.y - 44), controlPoint2: CGPoint(x: b.x + 22, y: b.y - 44))
                path.stroke()
                arrow(at: b, from: CGPoint(x: b.x + 22, y: b.y - 44))
                return [CGPoint(x: from.midX, y: from.minY - 33)]
            }
            // Two links in opposite directions bend away from each other.
            let length = max(1, hypot(end.x - start.x, end.y - start.y)), bend: CGFloat = bends ? 34 : 0
            let control = CGPoint(x: (start.x + end.x) / 2 - (end.y - start.y) / length * bend, y: (start.y + end.y) / 2 + (end.x - start.x) / length * bend)
            let a = Self.border(of: from, towards: control), b = Self.border(of: to, towards: control)
            path.move(to: a)
            path.curve(to: b, controlPoint1: CGPoint(x: a.x + (control.x - a.x) * 2 / 3, y: a.y + (control.y - a.y) * 2 / 3),
                       controlPoint2: CGPoint(x: b.x + (control.x - b.x) * 2 / 3, y: b.y + (control.y - b.y) * 2 / 3))
            path.stroke()
            arrow(at: b, from: control)
            return [0.5, 0.42, 0.58, 0.34, 0.66, 0.26, 0.74].map { t in
                let u = 1 - t, middle = bends ? control : CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                return CGPoint(x: u * u * a.x + 2 * u * t * middle.x + t * t * b.x, y: u * u * a.y + 2 * u * t * middle.y + t * t * b.y)
            }
        }

        private func arrow(at tip: CGPoint, from: CGPoint) {
            let angle = atan2(tip.y - from.y, tip.x - from.x)
            let head = NSBezierPath()
            head.move(to: tip)
            for side in [-0.42, 0.42] { head.line(to: CGPoint(x: tip.x - cos(angle + side) * 8, y: tip.y - sin(angle + side) * 8)) }
            head.close()
            head.fill()
        }

        /// Where a line from the middle of a box to a point leaves the box.
        private static func border(of box: CGRect, towards point: CGPoint) -> CGPoint {
            let dx = point.x - box.midX, dy = point.y - box.midY
            guard dx != 0 || dy != 0 else { return CGPoint(x: box.midX, y: box.midY) }
            let scale = min(dx == 0 ? .infinity : box.width / 2 / abs(dx), dy == 0 ? .infinity : box.height / 2 / abs(dy), 1)
            return CGPoint(x: box.midX + dx * scale, y: box.midY + dy * scale)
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

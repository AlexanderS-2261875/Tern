import AppKit
import Observation
import TernCore

/// One open graph: its lines, what they mean, and the part of the plane on screen.
@Observable
final class GraphViewer {
    private(set) var lines: [GraphLine]
    private(set) var results: [UUID: GraphResult] = [:]
    /// The line being typed in.
    var focused: UUID?

    /// The plane on screen. Moving around does not count as a change to the file.
    private(set) var x: ClosedRange<Double>
    private(set) var y: ClosedRange<Double>
    @ObservationIgnored private var size = CGSize.zero
    /// Whether both axes count in steps of the same size, so that a circle is round.
    private(set) var isSquare: Bool

    /// What the lines look like, from the last time it was worked out.
    private(set) var drawings: [(color: Int, drawing: GraphDrawing)] = []
    /// The point under the pointer that lies on a curve.
    var probe: (point: CGPoint, color: Int)?

    @ObservationIgnored var onDirtyChange: (Bool) -> Void = { _ in }
    @ObservationIgnored private var saved: [GraphLine]
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var isStale = false
    @ObservationIgnored let undo = UndoManager()

    // Completion
    private(set) var suggestions: [GraphLibrary.Entry] = []
    var suggested = 0
    /// Set by the field being typed in, for a click on a suggestion.
    @ObservationIgnored var acceptSuggestion: (GraphLibrary.Entry) -> Void = { _ in }
    /// Set by the plane, which has the undo of everything but typing.
    @ObservationIgnored var takeKeyboard: () -> Void = {}
    /// Where the line being typed in is, in the graph's own view.
    var fieldFrame = CGRect.zero
    /// Where the pointer was when the list opened. Only moving it chooses, not the list appearing under it.
    @ObservationIgnored private(set) var pointerAtRest = NSPoint.zero
    @ObservationIgnored private var word = NSRange(location: 0, length: 0)

    private static let usual = -10.0...10.0

    init(text: String = "") {
        let file = GraphFile(text)
        let found = Self.withSliders(file.lines)
        (lines, saved) = (found, found)
        x = file.x ?? Self.usual
        y = file.y ?? Self.usual
        isSquare = file.y == nil
        undo.groupsByEvent = false
        if lines.isEmpty { lines = [GraphLine("", color: 0)] }
        read()
    }

    // MARK: File

    var text: String { GraphFile(lines: lines, x: x, y: y).text }

    private func content(_ lines: [GraphLine]) -> String { GraphFile(lines: lines).text }

    func markSaved() {
        saved = lines
        onDirtyChange(false)
    }

    /// Another program rewrote the file, or a draft comes back.
    func load(_ text: String, isSaved: Bool = true) {
        let file = GraphFile(text)
        let found = Self.withSliders(file.lines)
        guard content(found) != content(lines) else { return }
        lines = found.isEmpty ? [GraphLine("", color: 0)] : found
        if isSaved { saved = lines }
        (focused, suggestions) = (nil, [])
        undo.removeAllActions()
        changed()
    }

    private func changed() {
        read()
        onDirtyChange(content(lines) != content(saved))
    }

    // MARK: Lines

    private func index(_ id: UUID?) -> Int? { lines.firstIndex { $0.id == id } }

    private func read() {
        results = GraphSheet.results(for: lines)
        draw()
    }

    func setText(_ text: String, of id: UUID) {
        guard let index = index(id), lines[index].text != text else { return }
        lines[index].text = text
        if lines[index].number == nil { lines[index].slider = nil } else if lines[index].slider == nil { lines[index].slider = Self.usualSlider(lines[index].number!.value) }
        // A number typed past the end takes the slider along.
        if let value = lines[index].number?.value, let slider = lines[index].slider, value < slider.low || value > slider.high {
            let wide = Self.usualSlider(value)
            lines[index].slider = .init(low: min(slider.low, value < 0 ? wide.low : slider.low), high: max(slider.high, value > 0 ? wide.high : slider.high), step: slider.step)
        }
        changed()
    }

    /// A number written by hand in the file slides like one typed here.
    private static func withSliders(_ lines: [GraphLine]) -> [GraphLine] {
        lines.map { line in
            var line = line
            if let number = line.number, line.slider == nil { line.slider = Self.usualSlider(number.value) }
            return line
        }
    }

    private static func usualSlider(_ value: Double) -> GraphLine.Slider {
        let reach = abs(value) <= 10 ? 10 : pow(10, log10(abs(value)).rounded(.up))
        return .init(low: -reach, high: reach)
    }

    /// Changes lines in a way ⌘Z takes back. Typing has its own undo, inside the field.
    private func edit(_ name: String, _ change: () -> Void) {
        let before = lines
        change()
        register(name, before)
        changed()
    }

    private func register(_ name: String, _ before: [GraphLine]) {
        // Each change is a step of its own, however quickly they follow each other.
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        undo.registerUndo(withTarget: self) { viewer in
            MainActor.assumeIsolated {
                let now = viewer.lines
                viewer.lines = before
                viewer.register(name, now)
                viewer.changed()
            }
        }
        undo.setActionName(name)
    }

    @discardableResult
    func insert(after id: UUID? = nil, text: String = "") -> UUID {
        let place = index(id).map { $0 + 1 } ?? lines.count
        // The color used least, so neighbours differ.
        let used = Dictionary(grouping: lines.filter { ($0.number == nil || $0.number?.name == "r") && !$0.isNote && !$0.text.isEmpty }, by: \.color).mapValues(\.count)
        let color = (0..<GraphFile.colors).min { (used[$0] ?? 0, $0) < (used[$1] ?? 0, $1) } ?? 0
        let line = GraphLine(text, color: color)
        edit("Add Formula") { lines.insert(line, at: place) }
        focused = line.id
        return line.id
    }

    /// From the keyboard the line above goes on; from a button nothing does, and ⌘Z is the graph's.
    func delete(_ id: UUID, focusesNext: Bool = true) {
        guard let index = index(id) else { return }
        edit("Delete Formula") {
            lines.remove(at: index)
            if lines.isEmpty { lines = [GraphLine("", color: 0)] }
        }
        dismissSuggestions()
        focused = focusesNext ? lines[max(0, min(index - 1, lines.count - 1))].id : nil
        if !focusesNext { takeKeyboard() }
    }

    func toggle(_ id: UUID) {
        guard let index = index(id) else { return }
        edit(lines[index].isOn ? "Hide" : "Show") { lines[index].isOn.toggle() }
    }

    func setColor(_ color: Int, of id: UUID) {
        guard let index = index(id) else { return }
        edit("Color") { lines[index].color = color }
    }

    func setSlider(_ slider: GraphLine.Slider, of id: UUID) {
        guard let index = index(id), slider.low < slider.high else { return }
        edit("Slider Range") { lines[index].slider = slider }
    }

    /// Dragging a slider is one step to undo, however many numbers it passes.
    func beginSliding() { register("Slider", lines) }

    func setNumber(_ value: Double, of id: UUID) {
        guard let index = index(id), let number = lines[index].number, let slider = lines[index].slider else { return }
        // Fine enough to feel smooth, coarse enough to read.
        let step = slider.step ?? pow(10, (log10(slider.high - slider.low) - 2.3).rounded(.down))
        let round = min(slider.high, max(slider.low, slider.low + ((value - slider.low) / step).rounded() * step))
        guard round != number.value else { return }
        lines[index].text = "\(number.name) = \(GraphNumber.text(abs(round) < step * 1e-6 ? 0 : round, digits: 8))"
        changed()
    }

    /// Gives names that have no value yet a line with a slider.
    func define(_ names: [String], after id: UUID?, using parameters: [GraphLibrary.Parameter] = []) {
        var taken = Set(lines.compactMap { $0.text.prefixMatch(of: /\s*([A-Za-z_]\w*)\s*(\(|=)/).map { String($0.output.1) } })
        let place = index(id).map { $0 + 1 } ?? lines.count
        var added: [GraphLine] = []
        for name in names where taken.insert(name).inserted {
            let known = parameters.first { $0.name == name }
            let isWhole = ["n", "N", "k"].contains(name) && known.map { $0.range.lowerBound == $0.range.lowerBound.rounded() } == true
            added.append(GraphLine("\(name) = \(GraphNumber.text(known?.value ?? 1))", color: (lines.count + added.count) % GraphFile.colors,
                                   slider: known.map { .init(low: $0.range.lowerBound, high: $0.range.upperBound, step: isWhole ? 1 : nil) } ?? Self.usualSlider(1)))
        }
        guard !added.isEmpty else { return }
        edit("Add Sliders") { lines.insert(contentsOf: added, at: place) }
    }

    /// A new graph is ready to type in; one with formulas is looked at first.
    func focusFirst() {
        if lines.count == 1, lines[0].text.isEmpty { focused = lines[0].id } else { DispatchQueue.main.async { self.takeKeyboard() } }
    }

    func moveFocus(_ offset: Int) {
        guard let index = index(focused), lines.indices.contains(index + offset) else { return }
        focused = lines[index + offset].id
    }

    // MARK: Completion

    /// Looks at the word before the caret.
    func suggest(for text: String, caret: Int, isAsked: Bool = false) {
        let before = (text as NSString).substring(to: min(caret, text.utf16.count))
        guard !before.contains("#"), let match = before.firstMatch(of: /[A-Za-z_][A-Za-z0-9_]*$/) else { return dismissSuggestions() }
        let found = String(match.output)
        let start = before[..<match.range.lowerBound]
        // One letter is a variable far more often than the start of a function, and Return must not change it.
        let isKnown = GraphLibrary.isWhole(found) || lines.contains { $0.id != focused && $0.text.prefixMatch(of: /\s*([A-Za-z_]\w*)\s*=/).map { String($0.output.1) } == found }
        guard isAsked || (found.count > 1 && !isKnown) else { return dismissSuggestions() }
        let own = lines.compactMap { line -> GraphLibrary.Entry? in
            guard line.id != focused, let match = line.text.prefixMatch(of: /\s*([A-Za-z_]\w*)\s*(\([^)]*\))?\s*=/) else { return nil }
            let name = String(match.output.1)
            guard name.hasPrefix(found), name != found, !["x", "y", "r", "t", "theta"].contains(name) else { return nil }
            let isFunction = match.output.2 != nil
            return .init(name: name, kind: isFunction ? .function : .formula, insert: isFunction ? "\(name)(|)" : "\(name)|", detail: "Defined in this graph", words: "", shows: line.text)
        }
        // A whole curve only makes sense on an empty line.
        let isAlone = start.allSatisfy(\.isWhitespace)
        let matches = GraphLibrary.matches(found).filter { entry in (entry.kind != .curve || isAlone) && !own.contains { $0.name == entry.name } }
        let isDone = matches.count == 1 && matches[0].name == found
        suggestions = isDone ? own : Array((own + matches).prefix(40))
        suggested = 0
        pointerAtRest = NSEvent.mouseLocation
        word = NSRange(location: start.utf16.count, length: found.utf16.count)
    }

    func dismissSuggestions() { if !suggestions.isEmpty { suggestions = [] } }

    /// The list belongs to the word before the caret, and goes when the caret leaves it.
    func caretMoved(to place: Int) { if place != NSMaxRange(word) { dismissSuggestions() } }

    /// Returns the new text and where the caret goes.
    func accept(_ entry: GraphLibrary.Entry, in text: String) -> (text: String, caret: Int)? {
        let old = text as NSString
        guard NSMaxRange(word) <= old.length else { return nil }
        var insert = entry.insert
        // The parentheses may be there already.
        let rest = old.substring(from: NSMaxRange(word))
        var isInside = false
        if entry.kind != .curve, !insert.hasPrefix("("), rest.hasPrefix("("), let open = insert.firstIndex(of: "(") { (insert, isInside) = (insert[..<open] + "|", true) }
        // A point cannot follow y =; there only the call itself fits.
        if entry.kind == .formula, insert.hasPrefix("("), !old.substring(to: word.location).allSatisfy(\.isWhitespace),
           let call = insert.firstRange(of: entry.name), let end = insert[call.lowerBound...].firstIndex(of: ")") { insert = insert[call.lowerBound...end] + "|" }
        let caret = insert.firstIndex(of: "|").map { insert[..<$0].utf16.count } ?? insert.utf16.count
        let result = old.replacingCharacters(in: word, with: insert.replacing("|", with: "", maxReplacements: 1))
        let place = word.location + caret + (isInside ? 1 : 0)
        dismissSuggestions()
        if let id = focused {
            setText(result, of: id)
            define(entry.parameters.map(\.name), after: id, using: entry.parameters)
        }
        return (result, place)
    }

    // MARK: The plane

    func resize(_ new: CGSize) {
        guard new.width > 1, new.height > 1, new != size else { return }
        let old = size
        size = new
        if old == .zero {
            if isSquare { square() }
        } else {
            // The scale stays; there is only more or less of the plane.
            x = grown(x, by: new.width / old.width)
            y = grown(y, by: new.height / old.height)
        }
        draw()
    }

    private func grown(_ range: ClosedRange<Double>, by factor: Double) -> ClosedRange<Double> {
        let middle = (range.lowerBound + range.upperBound) / 2, half = (range.upperBound - range.lowerBound) / 2 * factor
        return middle - half...middle + half
    }

    private func square() {
        let middle = (y.lowerBound + y.upperBound) / 2, half = (x.upperBound - x.lowerBound) / 2 * size.height / size.width
        y = middle - half...middle + half
    }

    /// Shows the given part. Refuses what numbers cannot tell apart any more.
    func show(x newX: ClosedRange<Double>, y newY: ClosedRange<Double>) {
        for range in [newX, newY] {
            let width = range.upperBound - range.lowerBound
            guard width.isFinite, width > 1e-9 * max(1, abs(range.lowerBound)), width < 1e12 else { return }
        }
        (x, y) = (newX, newY)
        draw()
    }

    func pan(_ dx: CGFloat, _ dy: CGFloat) {
        guard size.width > 0 else { return }
        let (a, b) = (dx / size.width * (x.upperBound - x.lowerBound), dy / size.height * (y.upperBound - y.lowerBound))
        show(x: x.lowerBound - a...x.upperBound - a, y: y.lowerBound - b...y.upperBound - b)
    }

    /// The place given stays where it is.
    func zoom(_ factor: Double, at place: CGPoint? = nil) {
        let place = place ?? CGPoint(x: (x.lowerBound + x.upperBound) / 2, y: (y.lowerBound + y.upperBound) / 2)
        func scaled(_ range: ClosedRange<Double>, _ fixed: Double) -> ClosedRange<Double> {
            fixed + (range.lowerBound - fixed) / factor...fixed + (range.upperBound - fixed) / factor
        }
        guard factor.isFinite, factor > 0 else { return }
        show(x: scaled(x, place.x), y: scaled(y, place.y))
    }

    func reset() {
        (x, y, isSquare) = (Self.usual, Self.usual, true)
        square()
        draw()
    }

    /// Chooses the height so that everything drawn fits, over the same x. A graph of nothing but listed values has a width of its own.
    func fit() {
        var x = x
        if !drawings.isEmpty, drawings.allSatisfy(\.drawing.isListed) {
            let across = drawings.flatMap { $0.drawing.lines.flatMap { $0 } + $0.drawing.dots }.map(\.x)
            if let low = across.min(), let high = across.max(), low < high { x = low - (high - low) * 0.12...high + (high - low) * 0.12 }
        }
        var heights = drawings.flatMap { $0.drawing.lines.flatMap { $0 } + $0.drawing.dots }.filter { x.contains($0.x) }.map(\.y).sorted()
        guard heights.count > 1 else { return }
        // The climb towards a pole would flatten all the rest.
        if heights.count > 100 { heights = Array(heights[(heights.count / 50)..<(heights.count - heights.count / 50)]) }
        let (low, high) = (heights.first!, heights.last!)
        let room = max((high - low) * 0.12, max(abs(high), 1) * 1e-3)
        isSquare = false
        show(x: x, y: low - room...high + room)
    }

    /// Reads an axis written as a Python range, or as two numbers.
    func setAxis(isX: Bool, _ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespaces)
        let inside = text.wholeMatch(of: /(?:range)?\s*[(\[]?([^()\[\],]+(?:\([^()]*\))?[^()\[\],]*),([^,\[\]]+?)[)\]]?/)
        guard let inside, let low = number(String(inside.output.1)), let high = number(String(inside.output.2)), low < high else { return false }
        isSquare = false
        show(x: isX ? low...high : x, y: isX ? y : low...high)
        return true
    }

    private func number(_ text: String) -> Double? {
        let line = GraphLine(text, color: 0)
        return GraphSheet.results(for: [line])[line.id]?.value.flatMap(Double.init)
    }

    private var shownPlots: [(Int, GraphPlot)] {
        lines.filter(\.isOn).flatMap { line in (results[line.id]?.plots ?? []).map { (line.color, $0) } }
    }

    /// Works the curves out beside the main thread, with some room around the edges for when the view moves.
    /// Only one round runs at a time; what changed meanwhile gets the next.
    /// The tab closes.
    func stop() {
        isStale = false
        size = .zero
        work?.cancel()
    }

    private func draw() {
        guard size.width > 1 else { return }
        guard work == nil else { return isStale = true }
        isStale = false
        let area = GraphArea(x: grown(x, by: 1.4), y: grown(y, by: 1.4), size: CGSize(width: size.width * 1.4, height: size.height * 1.4))
        let plots = shownPlots
        work = Task { [weak self] in
            let found = await Self.work(plots, area)
            guard let self else { return }
            work = nil
            drawings = found
            if isStale { draw() }
        }
    }

    @concurrent
    nonisolated private static func work(_ plots: [(Int, GraphPlot)], _ area: GraphArea) async -> [(color: Int, drawing: GraphDrawing)] {
        plots.map { ($0.0, $0.1.drawing(in: area)) }
    }
}

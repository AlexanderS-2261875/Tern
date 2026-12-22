import AppKit
import SwiftUI
import TernCore

/// A graph: the formulas at the left, the plane at the right.
struct GraphView: View {
    let viewer: GraphViewer

    var body: some View {
        HStack(spacing: 0) {
            FormulaList(viewer: viewer).frame(width: FormulaRow.panelWidth)
            Paint.border.frame(width: 1)
            GraphCanvas(viewer: viewer, x: viewer.x, y: viewer.y, drawings: viewer.drawings, probe: viewer.probe)
        }
        .coordinateSpace(.named("graph"))
        .overlay(alignment: .topLeading) {
            if !viewer.suggestions.isEmpty {
                GeometryReader { place in
                    let below = viewer.fieldFrame.maxY + 6
                    // Above the line when there is no room under it.
                    let height = SuggestionList.height(viewer.suggestions.count)
                    let fits = below + height < place.size.height
                    SuggestionList(viewer: viewer)
                        .offset(x: viewer.fieldFrame.minX - 8, y: fits ? below : max(4, viewer.fieldFrame.minY - height - 6))
                }
            }
        }
    }
}

extension GraphFile {
    /// The chart colors: the terminal's six hues, which are already tuned for light and dark, and the text color.
    static func color(_ index: Int) -> NSColor {
        let order = [4, 1, 2, 5, 3, 6, 7]
        return Theme.terminal[order[index % order.count]]
    }
}

// MARK: Formulas

private struct FormulaList: View {
    let viewer: GraphViewer

    private static let examples = ["y = x**2 for x in range(-3, 4)", "y = sin(x)/x", "x**2 + y**2 = 9", "(3*cos(t), 2*sin(2*t))", "y = normal(x, 0, 2)"]

    private var isEmpty: Bool { viewer.lines.allSatisfy { $0.text.isEmpty } }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(viewer.lines) { line in
                        FormulaRow(viewer: viewer, line: line, result: viewer.results[line.id]).id(line.id)
                        Paint.border.frame(height: 1)
                    }
                    Button { viewer.insert() } label: {
                        Label("Add formula", systemImage: "plus").font(.system(size: 12))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 13).frame(height: 36).contentShape(.rect)
                            .modifier(HoverLift())
                    }
                    .buttonStyle(.plain)
                    if isEmpty { examples }
                }
            }
            .onChange(of: viewer.focused) { _, id in if let id { scroll.scrollTo(id) } }
        }
    }

    private var examples: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Try one").font(.system(size: 11, weight: .medium)).foregroundStyle(Paint.secondary).padding(.horizontal, 10).padding(.bottom, 2)
            ForEach(Self.examples, id: \.self) { example in
                Button {
                    if let id = viewer.lines.first?.id { viewer.setText(example, of: id) }
                } label: {
                    Text(example).font(.system(size: 11.5, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).frame(height: 28).contentShape(.rect)
                    .modifier(HoverLift(plate: true, radius: 7))
                }
                .buttonStyle(PressStyle())
            }
            Text("Type a few letters, such as “gau” or “cir”, and Tern offers functions and formulas.")
                .font(.system(size: 11)).foregroundStyle(Paint.tertiary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10).padding(.top, 8)
        }
        .padding(.horizontal, 4).padding(.top, 14)
    }
}

private struct FormulaRow: View {
    static let panelWidth: CGFloat = 340
    private static let contentWidth = panelWidth - 34 - 30

    let viewer: GraphViewer
    let line: GraphLine
    let result: GraphResult?
    @State private var isHovered = false
    @State private var fieldFrame = CGRect.zero

    private var isFocused: Bool { viewer.focused == line.id }
    /// A finished line shows as a formula, and as text again once it is clicked.
    private var showsText: Bool { isFocused || result?.math == nil || result?.error != nil }
    private var isDrawn: Bool { result?.plots.isEmpty == false }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ZStack { dot }.frame(width: 34, height: 22)
            VStack(alignment: .leading, spacing: 7) {
                if showsText {
                    FormulaField(viewer: viewer, id: line.id, text: line.text, isFocused: isFocused, isNote: line.isNote)
                        .frame(height: 22)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("graph")) } action: {
                            fieldFrame = $0
                            if viewer.focused == line.id { viewer.fieldFrame = $0 }
                        }
                        // A line that was there already does not move when it gets the keyboard.
                        .onChange(of: isFocused, initial: true) { _, now in if now, fieldFrame != .zero { viewer.fieldFrame = fieldFrame } }
                }
                if let math = result?.math {
                    HStack(spacing: 0) {
                        MathView(math: math, maxWidth: Self.contentWidth).opacity(line.isOn || !isDrawn ? 1 : 0.45)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 22)
                    .contentShape(.rect)
                    .onTapGesture { viewer.focused = line.id }
                    .help(showsText ? "" : line.text)
                }
                if let value = result?.value {
                    Text(verbatim: "= \(value)").font(.system(size: 12, design: .monospaced)).foregroundStyle(Paint.secondary).textSelection(.enabled).lineLimit(2)
                }
                if let number = line.number, let slider = line.slider, result?.error == nil { NumberSlider(viewer: viewer, id: line.id, value: number.value, slider: slider) }
                if let error = result?.error { problem(error) }
            }
            .frame(width: Self.contentWidth, alignment: .leading)
            IconButton(title: "Delete", symbol: "xmark", symbolSize: 9, weight: .bold) { viewer.delete(line.id, focusesNext: false) }
                .opacity(isHovered ? 1 : 0)
                .frame(width: 30, height: 22)
        }
        .padding(.vertical, 9)
        .background(isFocused ? Color(nsColor: Theme.currentLine) : .clear)
        .overlay(alignment: .leading) { if isFocused { Paint.accent.frame(width: 2) } }
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .contextMenu {
            if let math = result?.math {
                Button("Copy LaTeX") { copy(math.latex) }
            }
            Button("Copy Formula") { copy(line.text) }
            Divider()
            if isDrawn { colors }
            Button("Delete") { viewer.delete(line.id, focusesNext: false) }
        }
    }

    @ViewBuilder
    private var dot: some View {
        if isDrawn {
            let color = Color(nsColor: GraphFile.color(line.color))
            Button { viewer.toggle(line.id) } label: {
                Circle().fill(line.isOn ? color : .clear).strokeBorder(color, lineWidth: 1.5).frame(width: 12, height: 12)
                    .frame(width: 24, height: 22).contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .help(line.isOn ? "Hide. Right-click for another color" : "Show")
            .accessibilityLabel(line.isOn ? "Hide \(line.text)" : "Show \(line.text)")
            .contextMenu { colors }
        }
    }

    private var colors: some View {
        Menu("Color") {
            ForEach(Array(["Blue", "Red", "Green", "Purple", "Orange", "Teal", "Gray"].enumerated()), id: \.offset) { index, name in
                Toggle(name, isOn: Binding { line.color == index } set: { _ in viewer.setColor(index, of: line.id) })
            }
        }
    }

    private func problem(_ error: GraphError) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            // While typing, an unfinished formula is no mistake yet.
            Text(error.message).font(.system(size: 11.5)).foregroundStyle(isFocused ? Paint.secondary : Paint.error).fixedSize(horizontal: false, vertical: true)
            if !error.missing.isEmpty {
                Button { viewer.define(error.missing, after: line.id) } label: {
                    Text(error.missing.count == 1 ? "Add a slider for \(error.missing[0])" : "Add sliders for \(error.missing.joined(separator: ", "))")
                        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Paint.accent)
                        .padding(.horizontal, 9).frame(height: 22).background(Paint.selected, in: .rect(cornerRadius: 6)).contentShape(.rect)
                }
                .buttonStyle(PressStyle())
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct NumberSlider: View {
    let viewer: GraphViewer
    let id: UUID
    let value: Double
    let slider: GraphLine.Slider
    @State private var range = ""

    var body: some View {
        HStack(spacing: 8) {
            Slider(value: Binding { min(slider.high, max(slider.low, value)) } set: { viewer.setNumber($0, of: id) }, in: slider.low...slider.high) { isSliding in
                if isSliding { viewer.beginSliding() }
            }
            .controlSize(.small)
            .accessibilityLabel("Value")
            TextField("range", text: $range)
                .textFieldStyle(.plain)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Paint.secondary)
                .multilineTextAlignment(.trailing)
                .frame(width: 122)
                .help("How far the slider goes, as a Python range: start, stop, and a step if you like")
                .onSubmit(apply)
        }
        .onAppear { range = shown }
        .onChange(of: slider) { _, _ in range = shown }
    }

    private var shown: String {
        "range(\(GraphNumber.text(slider.low, digits: 6)), \(GraphNumber.text(slider.high, digits: 6))\(slider.step.map { ", " + GraphNumber.text($0, digits: 6) } ?? ""))"
    }

    private func apply() {
        let numbers = range.matches(of: /-?\d*\.?\d+(?:[eE][+\-]?\d+)?/).compactMap { Double($0.output) }
        guard numbers.count == 2 || numbers.count == 3, numbers[0] < numbers[1], numbers.count == 2 || numbers[2] > 0 else {
            NSSound.beep()
            return range = shown
        }
        viewer.setSlider(.init(low: numbers[0], high: numbers[1], step: numbers.count == 3 ? numbers[2] : nil), of: id)
    }
}

/// One line of text that knows about completion: arrows choose, Return and Tab accept, Escape closes.
struct FormulaField: NSViewRepresentable {
    let viewer: GraphViewer
    let id: UUID
    let text: String
    let isFocused: Bool
    let isNote: Bool

    final class Field: NSTextField {
        var onFocus: () -> Void = {}
        /// Asked for the keyboard, but perhaps not in the window yet: a line that was only just added.
        var awaitsKeyboard = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            claimKeyboard()
        }

        /// Not while SwiftUI is in the middle of updating.
        func claimKeyboard() {
            guard awaitsKeyboard, window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, awaitsKeyboard, let window else { return }
                awaitsKeyboard = false
                guard currentEditor() == nil else { return }
                window.makeFirstResponder(self)
                currentEditor()?.selectedRange = NSRange(location: stringValue.utf16.count, length: 0)
            }
        }

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { DispatchQueue.main.async { [weak self] in self?.onFocus() } }
            return accepted
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let viewer: GraphViewer
        let id: UUID
        weak var field: Field?
        private var isAccepting = false
        /// Tells typing from deleting.
        private var lastLength = 0
        var wasFocused = false

        init(viewer: GraphViewer, id: UUID) { (self.viewer, self.id) = (viewer, id) }

        func controlTextDidBeginEditing(_ notification: Notification) { prepare() }

        /// The window lends one editor to all its fields, so this one sets it up for formulas each time.
        func prepare() {
            guard let editor = field?.currentEditor() as? NSTextView else { return }
            lastLength = editor.string.count
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isAutomaticTextCompletionEnabled = false
            editor.inlinePredictionType = .no
            NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged), name: NSTextView.didChangeSelectionNotification, object: editor)
        }

        @objc private func selectionChanged(_ notification: Notification) {
            guard !isAccepting, let editor = field?.currentEditor(), !viewer.suggestions.isEmpty else { return }
            viewer.caretMoved(to: NSMaxRange(editor.selectedRange))
        }

        /// ⌃Space asks for the list, even after a single letter. The system's own list of words stays away.
        func control(_ control: NSControl, textView: NSTextView, completions words: [String], forPartialWordRange range: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String] {
            viewer.focused = id
            viewer.suggest(for: textView.string, caret: textView.selectedRange().location, isAsked: true)
            return []
        }

        /// Typing the parenthesis that completion put there already steps over it.
        private func stepOver(_ editor: NSTextView) {
            let text = editor.string as NSString, caret = editor.selectedRange().location
            guard caret > 0, caret < text.length, text.substring(with: NSRange(location: caret - 1, length: 2)) == "))",
                  editor.string.count(where: { $0 == ")" }) > editor.string.count(where: { $0 == "(" }) else { return }
            isAccepting = true
            editor.insertText("", replacementRange: NSRange(location: caret, length: 1))
            isAccepting = false
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field, !isAccepting else { return }
            if let editor = field.currentEditor() as? NSTextView, field.stringValue.count > lastLength { stepOver(editor) }
            lastLength = field.stringValue.count
            viewer.focused = id
            viewer.setText(field.stringValue, of: id)
            viewer.suggest(for: field.stringValue, caret: field.currentEditor()?.selectedRange.location ?? 0)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            // Another line may have the keyboard already.
            DispatchQueue.main.async { [viewer, id, weak field] in
                guard viewer.focused == id, field?.currentEditor() == nil else { return }
                viewer.dismissSuggestions()
                viewer.focused = nil
            }
        }

        func accept(_ entry: GraphLibrary.Entry) {
            guard let field, let editor = field.currentEditor() as? NSTextView, let result = viewer.accept(entry, in: field.stringValue) else { return }
            isAccepting = true
            // Through the editor, so that ⌘Z takes it back.
            editor.insertText(result.text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            editor.setSelectedRange(NSRange(location: result.caret, length: 0))
            lastLength = result.text.count
            isAccepting = false
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            let isChoosing = !viewer.suggestions.isEmpty
            switch command {
            case #selector(NSResponder.moveDown(_:)):
                if isChoosing { viewer.suggested = min(viewer.suggested + 1, viewer.suggestions.count - 1) } else { viewer.moveFocus(1) }
            case #selector(NSResponder.moveUp(_:)):
                if isChoosing { viewer.suggested = max(viewer.suggested - 1, 0) } else { viewer.moveFocus(-1) }
            case #selector(NSResponder.insertNewline(_:)):
                if isChoosing { accept(viewer.suggestions[viewer.suggested]) } else { viewer.insert(after: id) }
            case #selector(NSResponder.insertTab(_:)):
                if isChoosing { accept(viewer.suggestions[viewer.suggested]) } else { viewer.moveFocus(1) }
            case #selector(NSResponder.insertBacktab(_:)): viewer.moveFocus(-1)
            case #selector(NSResponder.cancelOperation(_:)):
                if isChoosing { viewer.dismissSuggestions() } else { textView.window?.makeFirstResponder(nil) }
            case #selector(NSResponder.deleteBackward(_:)) where textView.string.isEmpty && viewer.lines.count > 1:
                // Held down, it stops here instead of eating into the line above.
                if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { break }
                viewer.delete(id)
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(viewer: viewer, id: id) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.placeholderString = "y = sin(x)"
        field.delegate = context.coordinator
        field.stringValue = text
        field.setAccessibilityLabel("Formula")
        context.coordinator.field = field
        let (viewer, id) = (viewer, id)
        field.isAutomaticTextCompletionEnabled = false
        field.onFocus = { [weak coordinator = context.coordinator] in
            coordinator?.prepare()
            if viewer.focused != id { viewer.focused = id }
        }
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        field.font = isNote ? .systemFont(ofSize: 12.5) : Theme.font(size: 13)
        field.textColor = isNote ? Theme.secondary : Theme.text
        if field.stringValue != text { field.stringValue = text }
        let coordinator = context.coordinator
        if isFocused {
            viewer.acceptSuggestion = { [weak coordinator] in coordinator?.accept($0) }
            if !coordinator.wasFocused {
                field.awaitsKeyboard = true
                field.claimKeyboard()
            }
        } else {
            field.awaitsKeyboard = false
        }
        coordinator.wasFocused = isFocused
    }
}

private struct SuggestionList: View {
    /// Seven rows at most, and no empty space under fewer.
    static func height(_ count: Int) -> CGFloat { 121 + 26 * CGFloat(min(7, count)) }
    private static let width: CGFloat = 400

    let viewer: GraphViewer

    private var chosen: GraphLibrary.Entry? { viewer.suggestions.indices.contains(viewer.suggested) ? viewer.suggestions[viewer.suggested] : nil }

    var body: some View {
        VStack(spacing: 0) {
            // What the chosen one stands for, typeset.
            VStack(alignment: .leading, spacing: 0) {
                if let chosen {
                    Text(chosen.detail).font(.system(size: 11.5)).foregroundStyle(Paint.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    if let math = chosen.math { MathView(math: math, size: 18, maxWidth: Self.width - 28).frame(maxWidth: .infinity) }
                    Spacer(minLength: 4)
                }
            }
            .padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 6)
            .frame(height: 112)
            Paint.border.frame(height: 1)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(viewer.suggestions.enumerated()), id: \.element.id) { index, entry in
                            Button { viewer.acceptSuggestion(entry) } label: { row(entry, isChosen: index == viewer.suggested) }
                                .buttonStyle(.plain)
                                .focusable(false)
                                .onContinuousHover { phase in
                                    if case .active = phase, NSEvent.mouseLocation != viewer.pointerAtRest, viewer.suggested != index { viewer.suggested = index }
                                }
                        }
                    }
                    .padding(4)
                }
                // By name: rows known by their place would keep showing what stood there before.
                .onChange(of: chosen?.id) { _, id in if let id { scroll.scrollTo(id) } }
            }
        }
        .frame(width: Self.width, height: Self.height(viewer.suggestions.count))
        .modifier(PanelSurface())
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }

    private func row(_ entry: GraphLibrary.Entry, isChosen: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: entry.kind == .function ? "function" : entry.kind == .formula ? "x.squareroot" : "scribble.variable")
                .font(.system(size: 11)).foregroundStyle(isChosen ? Paint.accent : Paint.tertiary).frame(width: 18)
            Text(entry.name).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Paint.text)
            Spacer(minLength: 12)
            Text(entry.detail).font(.system(size: 11)).foregroundStyle(Paint.secondary).lineLimit(1)
        }
        .padding(.horizontal, 7)
        .frame(height: 26)
        .background(isChosen ? Paint.selected : .clear, in: .rect(cornerRadius: 6))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: The plane

struct GraphCanvas: NSViewRepresentable {
    let viewer: GraphViewer
    // Named here so that SwiftUI sees them change.
    let x: ClosedRange<Double>
    let y: ClosedRange<Double>
    let drawings: [(color: Int, drawing: GraphDrawing)]
    let probe: (point: CGPoint, color: Int)?

    func makeNSView(context: Context) -> Plane { Plane(viewer: viewer) }

    func updateNSView(_ plane: Plane, context: Context) { plane.needsDisplay = true }

    final class Plane: NSView {
        let viewer: GraphViewer
        private var grabbed: NSPoint?

        init(viewer: GraphViewer) {
            self.viewer = viewer
            super.init(frame: .zero)
            clipsToBounds = true
            viewer.takeKeyboard = { [weak self] in self?.window?.makeFirstResponder(self) }
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel("Graph")
        }

        required init?(coder: NSCoder) { fatalError("Not made from a file") }

        override var acceptsFirstResponder: Bool { true }
        override var undoManager: UndoManager? { viewer.undo }
        @objc func undo(_ sender: Any?) { viewer.undo.undo() }
        @objc func redo(_ sender: Any?) { viewer.undo.redo() }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            // Not while SwiftUI is laying out.
            DispatchQueue.main.async { [weak self] in self.map { $0.viewer.resize($0.bounds.size) } }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        // MARK: Places

        private var scale: CGSize {
            CGSize(width: bounds.width / (viewer.x.upperBound - viewer.x.lowerBound), height: bounds.height / (viewer.y.upperBound - viewer.y.lowerBound))
        }

        private func place(_ point: CGPoint) -> CGPoint {
            // Far outside, Core Graphics loses its precision and nobody sees the difference.
            CGPoint(x: min(1e5, max(-1e5, (point.x - viewer.x.lowerBound) * scale.width)), y: min(1e5, max(-1e5, (point.y - viewer.y.lowerBound) * scale.height)))
        }

        private func value(at place: CGPoint) -> CGPoint {
            CGPoint(x: viewer.x.lowerBound + place.x / scale.width, y: viewer.y.lowerBound + place.y / scale.height)
        }

        // MARK: Moving

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            viewer.focused = nil
            viewer.dismissSuggestions()
            grabbed = convert(event.locationInWindow, from: nil)
            NSCursor.closedHand.push()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let last = grabbed else { return }
            let now = convert(event.locationInWindow, from: nil)
            grabbed = now
            viewer.probe = nil
            viewer.pan(now.x - last.x, now.y - last.y)
        }

        override func mouseUp(with event: NSEvent) {
            if grabbed != nil { NSCursor.pop() }
            grabbed = nil
            if event.clickCount == 2 { viewer.zoom(2, at: value(at: convert(event.locationInWindow, from: nil))) }
        }

        override func scrollWheel(with event: NSEvent) {
            viewer.probe = nil
            // A trackpad moves the plane; a wheel, or any scrolling with ⌘, zooms.
            if event.hasPreciseScrollingDeltas, !event.modifierFlags.contains(.command) {
                viewer.pan(event.scrollingDeltaX, -event.scrollingDeltaY)
            } else {
                let turn = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : max(-1, min(1, event.scrollingDeltaY)) * 0.15
                viewer.zoom(exp(turn), at: value(at: convert(event.locationInWindow, from: nil)))
            }
        }

        override func magnify(with event: NSEvent) {
            viewer.probe = nil
            viewer.zoom(max(0.2, 1 + event.magnification), at: value(at: convert(event.locationInWindow, from: nil)))
        }

        override func mouseExited(with event: NSEvent) { viewer.probe = nil }

        override func mouseMoved(with event: NSEvent) { probe(at: convert(event.locationInWindow, from: nil)) }

        /// Finds the nearest point on a curve, if one is close by.
        func probe(at pointer: CGPoint) {
            var best: (point: CGPoint, color: Int)?
            var nearest = 14.0
            let scale = scale, middle = value(at: pointer)
            func consider(_ point: CGPoint, _ color: Int, bonus: Double = 0) {
                let distance = hypot((point.x - middle.x) * scale.width, (point.y - middle.y) * scale.height) - bonus
                if distance < nearest { (nearest, best) = (distance, (point, color)) }
            }
            for (color, drawing) in viewer.drawings {
                // Python's own values win over the line between them.
                for dot in drawing.dots { consider(dot, color, bonus: 6) }
                guard !drawing.isThin else { continue }
                for line in drawing.lines {
                    for (a, b) in zip(line, line.dropFirst()) {
                        let dx = (b.x - a.x) * scale.width, dy = (b.y - a.y) * scale.height, length = dx * dx + dy * dy
                        let t = length > 0 ? max(0, min(1, ((middle.x - a.x) * scale.width * dx + (middle.y - a.y) * scale.height * dy) / length)) : 0
                        consider(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), color)
                    }
                }
            }
            if best?.point != viewer.probe?.point { viewer.probe = best }
        }

        // MARK: Menu

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            for (title, action) in [("Copy Picture", #selector(copyPicture)), ("Fit", #selector(fit)), ("Back to the Middle", #selector(middle))] {
                menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
            }
            return menu
        }

        @objc private func fit() { viewer.fit() }
        @objc private func middle() { viewer.reset() }
        @objc func copy(_ sender: Any?) { copyPicture() }
        @objc private func copyPicture() {
            viewer.probe = nil
            guard let picture = bitmapImageRepForCachingDisplay(in: bounds) else { return }
            cacheDisplay(in: bounds, to: picture)
            guard let data = picture.representation(using: .png, properties: [:]) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setData(data, forType: .png)
        }

        // MARK: Drawing

        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext, bounds.width > 1, bounds.height > 1 else { return }
            Theme.background.setFill()
            bounds.fill()
            let (stepX, stepY) = (GraphTicks.step(viewer.x, length: bounds.width), GraphTicks.step(viewer.y, length: bounds.height, spacing: 64))
            lines(context, stepX, stepY)
            for (color, drawing) in viewer.drawings { draw(drawing, GraphFile.color(color), context) }
            labels(stepX, stepY)
            if let probe = viewer.probe { mark(probe.point, GraphFile.color(probe.color), context) }
        }

        private func multiples(_ step: Double, _ range: ClosedRange<Double>) -> [Double] {
            let (first, last) = ((range.lowerBound / step).rounded(.up), (range.upperBound / step).rounded(.down))
            guard step > 0, last >= first, last - first < 500 else { return [] }
            return (0...Int(last - first)).map { (first + Double($0)) * step }
        }

        private func lines(_ context: CGContext, _ stepX: Double, _ stepY: Double) {
            func rule(_ values: [Double], isX: Bool, _ color: NSColor, _ width: CGFloat = 1) {
                context.setFillColor(color.cgColor)
                for value in values {
                    let p = place(CGPoint(x: isX ? value : 0, y: isX ? 0 : value))
                    // On whole pixels, so every line is as sharp as the next.
                    context.fill(isX ? CGRect(x: p.x.rounded() - (width / 2).rounded(.down), y: 0, width: width, height: bounds.height) : CGRect(x: 0, y: p.y.rounded() - (width / 2).rounded(.down), width: bounds.width, height: width))
                }
            }
            for (step, color) in [(0.2, Theme.border.withAlphaComponent(0.45)), (1, Theme.border)] {
                rule(multiples(stepX * step, viewer.x), isX: true, color)
                rule(multiples(stepY * step, viewer.y), isX: false, color)
            }
            if viewer.x.contains(0) { rule([0], isX: true, Theme.tertiary) }
            if viewer.y.contains(0) { rule([0], isX: false, Theme.tertiary) }
        }

        private func labels(_ stepX: Double, _ stepY: Double) {
            let halo = NSShadow()
            halo.shadowColor = Theme.background
            halo.shadowBlurRadius = 3
            halo.shadowOffset = .zero
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular), .foregroundColor: Theme.secondary, .shadow: halo]
            func text(_ value: Double, _ step: Double) -> NSAttributedString {
                NSAttributedString(string: GraphNumber.text(abs(value) < step / 1e6 ? 0 : value, digits: 7).replacing("-", with: "−"), attributes: attributes)
            }
            // The numbers follow the axes, and stay at the edge when an axis is out of sight.
            let origin = place(.zero)
            for value in multiples(stepX, viewer.x) where abs(value) > stepX / 2 {
                let label = text(value, stepX), size = label.size(), x = place(CGPoint(x: value, y: 0)).x
                guard x - size.width / 2 > 2, x + size.width / 2 < bounds.width - 2 else { continue }
                label.draw(at: CGPoint(x: x - size.width / 2, y: min(bounds.height - size.height - 4, max(4, origin.y - size.height - 3))))
            }
            for value in multiples(stepY, viewer.y) where abs(value) > stepY / 2 {
                let label = text(value, stepY), size = label.size(), y = place(CGPoint(x: 0, y: value)).y
                guard y - size.height / 2 > 2, y + size.height / 2 < bounds.height - 2 else { continue }
                label.draw(at: CGPoint(x: min(bounds.width - size.width - 5, max(5, origin.x - size.width - 5)), y: y - size.height / 2))
            }
            if bounds.contains(origin) {
                let zero = text(0, 1), size = zero.size()
                zero.draw(at: CGPoint(x: origin.x - size.width - 5, y: origin.y - size.height - 3))
            }
        }

        private func draw(_ drawing: GraphDrawing, _ color: NSColor, _ context: CGContext) {
            context.saveGState()
            defer { context.restoreGState() }
            func add(_ points: [CGPoint], to path: CGMutablePath) {
                guard let first = points.first else { return }
                path.move(to: place(first))
                for point in points.dropFirst() { path.addLine(to: place(point)) }
            }
            if !drawing.areas.isEmpty {
                let path = CGMutablePath()
                for area in drawing.areas {
                    add(area, to: path)
                    path.closeSubpath()
                }
                context.addPath(path)
                context.setFillColor(color.withAlphaComponent(0.16).cgColor)
                context.fillPath()
            }
            context.setLineJoin(.round)
            context.setLineCap(drawing.isDashed ? .butt : .round)
            context.setLineWidth(drawing.isThin ? 1 : 2)
            context.setStrokeColor(drawing.isThin ? color.withAlphaComponent(0.45).cgColor : color.cgColor)
            if drawing.isDashed { context.setLineDash(phase: 0, lengths: [6, 4]) }
            for line in drawing.lines {
                let path = CGMutablePath()
                add(line, to: path)
                context.addPath(path)
                context.strokePath()
            }
            context.setLineDash(phase: 0, lengths: [])
            context.setFillColor(color.cgColor)
            for dot in drawing.dots {
                let p = place(dot)
                if bounds.insetBy(dx: -5, dy: -5).contains(p) { context.fillEllipse(in: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)) }
            }
        }

        private func mark(_ point: CGPoint, _ color: NSColor, _ context: CGContext) {
            let p = place(point)
            Theme.background.setFill()
            context.fillEllipse(in: CGRect(x: p.x - 6.5, y: p.y - 6.5, width: 13, height: 13))
            color.setFill()
            context.fillEllipse(in: CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9))
            // No more digits than the screen can tell apart.
            func text(_ value: Double, _ scale: CGFloat) -> String {
                let step = pow(10, (log10(0.5 / scale)).rounded(.down)), round = (value / step).rounded() * step
                return GraphNumber.text(abs(round) < step / 2 ? 0 : round, digits: 7).replacing("-", with: "−")
            }
            let label = NSAttributedString(string: "(\(text(point.x, scale.width)), \(text(point.y, scale.height)))",
                                           attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium), .foregroundColor: Theme.text])
            let size = label.size()
            var box = CGRect(x: p.x + 12, y: p.y + 10, width: size.width + 14, height: size.height + 8)
            if box.maxX > bounds.width - 4 { box.origin.x = p.x - 12 - box.width }
            if box.maxY > bounds.height - 4 { box.origin.y = p.y - 10 - box.height }
            let card = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
            Theme.panel.setFill()
            card.fill()
            Theme.strongBorder.setStroke()
            card.stroke()
            label.draw(at: CGPoint(x: box.minX + 7, y: box.minY + 4))
        }
    }
}

/// The status bar of a graph: what the axes show, written as Python ranges that can be changed.
struct GraphBar: View {
    let viewer: GraphViewer

    var body: some View {
        HStack(spacing: 14) {
            AxisField(viewer: viewer, isX: true, range: viewer.x)
            AxisField(viewer: viewer, isX: false, range: viewer.y)
            Spacer()
            Group {
                Button("Fit") { viewer.fit() }.help("Show all of every curve")
                Button("Reset View") { viewer.reset() }.help("Back to the middle, with both axes alike (⌘0)")
            }
            .buttonStyle(PressStyle())
            .modifier(HoverLift())
            IconButton(title: "Zoom Out (⌘−)", symbol: "minus") { viewer.zoom(1 / 1.5) }
            IconButton(title: "Zoom In (⌘+)", symbol: "plus") { viewer.zoom(1.5) }
        }
        .font(.system(size: 11))
        .foregroundStyle(Paint.secondary)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .overlay(alignment: .top) { Paint.border.frame(height: 1) }
    }
}

private struct AxisField: View {
    let viewer: GraphViewer
    let isX: Bool
    let range: ClosedRange<Double>
    @State private var text = ""
    @FocusState private var isFocused: Bool

    private var shown: String {
        // As many digits as the width of the axis calls for.
        let step = pow(10, (log10(range.upperBound - range.lowerBound) - 2.5).rounded(.down))
        func short(_ value: Double) -> String { GraphNumber.text((value / step).rounded() * step, digits: 8) }
        return "range(\(short(range.lowerBound)), \(short(range.upperBound)))"
    }

    var body: some View {
        HStack(spacing: 5) {
            Text(isX ? "x in" : "y in").foregroundStyle(Paint.tertiary)
            TextField("range(-10, 10)", text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .frame(width: 142)
                .onSubmit {
                    if !viewer.setAxis(isX: isX, text) { NSSound.beep() }
                    text = shown
                }
        }
        .font(.system(size: 11, design: .monospaced))
        .help("What the \(isX ? "x" : "y") axis shows. Type another range and press Return")
        .onAppear { text = shown }
        .onChange(of: range) { _, _ in text = shown }
        .onChange(of: isFocused) { _, now in if !now { text = shown } }
    }
}

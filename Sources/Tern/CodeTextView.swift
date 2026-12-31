import AppKit
import TernCore

/// An NSTextView with the typing behaviour programmers expect.
class CodeTextView: NSTextView {
    var language = Language.plain
    var unit = "    "
    var onType: (String) -> Void = { _ in }
    /// Told where pasted text ended up.
    var onPaste: (NSRange) -> Void = { _ in }
    var onKey: (NSEvent) -> Bool = { _ in false }
    var onHover: (Int?) -> Void = { _ in }
    var drawNotes: (NSRect) -> Void = { _ in }
    var onCommandClick: () -> Void = {}
    var onCommandRightClick: () -> Void = {}
    var onComplete: () -> Void = {}
    var currentLineRect: () -> NSRect? = { nil }

    private var code: NSString { string as NSString }

    func apply(_ edit: Editing.Edit) {
        breakUndoCoalescing()
        restoreSelectionOnUndo(selectedRange())
        super.insertText(edit.replacement, replacementRange: edit.range)
        setSelectedRange(edit.selection)
        breakUndoCoalescing()
        scrollRangeToVisible(selectedRange())
    }

    /// Separate replacements that undo as one step, so that an added import does not turn everything
    /// between it and the caret into one change. They must not overlap, and come last in the text first.
    func apply(_ edits: [LSP.TextEdit], selection: NSRange) {
        breakUndoCoalescing()
        undoManager?.beginUndoGrouping()
        restoreSelectionOnUndo(selectedRange())
        for edit in edits {
            super.insertText(edit.text, replacementRange: edit.range)
            breakUndoCoalescing()
        }
        undoManager?.endUndoGrouping()
        setSelectedRange(selection)
        scrollRangeToVisible(selection)
    }

    /// Adds something before the caret, such as a declaration, without moving the text the user is looking at.
    func insertAbove(_ edit: LSP.TextEdit) {
        let selection = selectedRange()
        guard NSMaxRange(edit.range) <= selection.location else { return }
        let isOutOfSight = edit.range.location < characterIndexForInsertion(at: NSPoint(x: 0, y: visibleRect.minY))
        let old = firstRect(forCharacterRange: selection, actualRange: nil)
        breakUndoCoalescing()
        restoreSelectionOnUndo(selection)
        super.insertText(edit.text, replacementRange: edit.range)
        setSelectedRange(NSRange(location: selection.location + edit.text.utf16.count - edit.range.length, length: selection.length))
        breakUndoCoalescing()
        if isOutOfSight {
            let moved = old.minY - firstRect(forCharacterRange: selectedRange(), actualRange: nil).minY
            scroll(NSPoint(x: visibleRect.minX, y: visibleRect.minY + moved))
        }
        scrollRangeToVisible(selectedRange())
    }

    /// Left to itself, undo selects whatever it puts back. Registered before an edit, this runs after its undo.
    private func restoreSelectionOnUndo(_ selection: NSRange) {
        undoManager?.registerUndo(withTarget: self) { view in
            view.setSelectedRange(selection)
            view.scrollRangeToVisible(selection)
        }
    }

    // MARK: Typing

    private static let pairs: [String: String] = ["(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'", "`": "`"]

    /// In Turtle `<` always opens an IRI; elsewhere it can mean "less than", or start an arrow.
    private func closer(for typed: String) -> String? { typed == "<" && language.isTurtleFamily && language != .notation3 ? ">" : Self.pairs[typed] }

    private var isProse: Bool { language == .plain || language == .markdown }

    override func insertText(_ value: Any, replacementRange: NSRange) {
        insertTyped(value, replacementRange)
        if let text = value as? String, replacementRange.location == NSNotFound, text.count == 1, !hasMarkedText() { onType(text) }
    }

    private func insertTyped(_ value: Any, _ replacementRange: NSRange) {
        guard let typed = value as? String ?? (value as? NSAttributedString)?.string,
              replacementRange.location == NSNotFound, typed.utf16.count == 1, !hasMarkedText(), !isProse else {
            return super.insertText(value, replacementRange: replacementRange)
        }
        let selection = selectedRange()
        let next = character(at: NSMaxRange(selection))
        let previous = character(at: selection.location - 1)

        if selection.length > 0, let closer = closer(for: typed) {
            let inner = code.substring(with: selection)
            return apply(.init(range: selection, replacement: typed + inner + closer,
                               selection: NSRange(location: selection.location + 1, length: selection.length)))
        }
        if selection.length == 0, next == typed, Self.pairs.values.contains(typed) || (typed == ">" && language.isTurtleFamily) {
            return setSelectedRange(NSRange(location: selection.location + 1, length: 0))
        }
        if selection.length == 0, let closer = closer(for: typed) {
            let isQuote = closer == typed
            let nextIsOpen = next.map { " \t\n)]},;:.>".contains($0) } ?? true
            let previousBlocksQuote = previous.map { $0 == typed || ($0.first!.isLetter && !isStringPrefix(before: selection.location)) || $0.first!.isNumber } ?? false
            if nextIsOpen, !(isQuote && previousBlocksQuote) {
                super.insertText(typed + closer, replacementRange: replacementRange)
                return setSelectedRange(NSRange(location: selection.location + 1, length: 0))
            }
        }
        super.insertText(value, replacementRange: replacementRange)
        if typed == ">", language == .html || language == .xml {
            let caret = selectedRange().location
            let start = max(0, caret - 2000)
            if let closing = Editing.closingTag(after: code.substring(with: NSRange(location: start, length: caret - start))) {
                super.insertText(closing, replacementRange: replacementRange)
                setSelectedRange(NSRange(location: caret, length: 0))
            }
        }
    }

    /// True right after the `f` in `f"..."`, so quotes still close in Python string prefixes.
    private func isStringPrefix(before location: Int) -> Bool {
        guard language == .python, let last = character(at: location - 1), "rbfuRBFU".contains(last) else { return false }
        guard let before = character(at: location - 2)?.first else { return true }
        return !(before.isLetter || before.isNumber || before == "_")
    }

    private func character(at offset: Int) -> String? {
        guard offset >= 0, offset < code.length else { return nil }
        return code.substring(with: code.rangeOfComposedCharacterSequence(at: offset))
    }

    override func insertNewline(_ sender: Any?) {
        apply(Editing.newline(in: code, selection: selectedRange(), language: language, unit: unit))
    }

    override func insertTab(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length > 0, code.substring(with: selection).contains("\n") {
            return apply(Editing.indent(code, selection: selection, unit: unit))
        }
        if unit == "\t" { return super.insertText("\t", replacementRange: selection) }
        let lineStart = code.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let width = unit.count - (selection.location - lineStart) % unit.count
        super.insertText(String(repeating: " ", count: width), replacementRange: selection)
    }

    override func insertBacktab(_ sender: Any?) { outdentSelection(sender) }

    override func deleteBackward(_ sender: Any?) {
        let selection = selectedRange()
        guard selection.length == 0, selection.location > 0, !hasMarkedText() else { return super.deleteBackward(sender) }
        let caret = selection.location
        if !isProse, let previous = character(at: caret - 1), let next = character(at: caret), closer(for: previous) == next {
            return apply(.init(range: NSRange(location: caret - 1, length: 2), replacement: "",
                               selection: NSRange(location: caret - 1, length: 0)))
        }
        let lineStart = code.lineRange(for: selection).location
        let before = code.substring(with: NSRange(location: lineStart, length: caret - lineStart))
        if unit != "\t", before.count > 1, before.allSatisfy({ $0 == " " }) {
            let width = (before.count - 1) % unit.count + 1
            return super.insertText("", replacementRange: NSRange(location: caret - width, length: width))
        }
        super.deleteBackward(sender)
    }

    /// Option-Delete removes one word or one run of symbols, not everything back to the previous word.
    override func deleteWordBackward(_ sender: Any?) {
        let selection = selectedRange()
        guard selection.length == 0, !hasMarkedText() else { return super.deleteWordBackward(sender) }
        let start = Editing.wordBoundary(in: code, from: selection.location, forward: false)
        super.insertText("", replacementRange: NSRange(location: start, length: selection.location - start))
    }

    override func deleteWordForward(_ sender: Any?) {
        let selection = selectedRange()
        guard selection.length == 0, !hasMarkedText() else { return super.deleteWordForward(sender) }
        let end = Editing.wordBoundary(in: code, from: selection.location, forward: true)
        super.insertText("", replacementRange: NSRange(location: selection.location, length: end - selection.location))
    }

    override func paste(_ sender: Any?) {
        let start = selectedRange().location
        super.paste(sender)
        let end = selectedRange().location
        if end > start { onPaste(NSRange(location: start, length: end - start)) }
    }

    // MARK: Commands

    @objc func indentSelection(_ sender: Any?) {
        apply(Editing.indent(code, selection: selectedRange(), unit: unit))
    }

    @objc func outdentSelection(_ sender: Any?) {
        apply(Editing.outdent(code, selection: selectedRange(), unit: unit))
    }

    @objc func toggleComment(_ sender: Any?) {
        guard let edit = Editing.toggleComment(code, selection: selectedRange(), language: language) else { return NSSound.beep() }
        apply(edit)
    }

    override func keyDown(with event: NSEvent) {
        if onKey(event) { return }
        super.keyDown(with: event)
    }

    override func complete(_ sender: Any?) { onComplete() }

    func wordRange(at offset: Int) -> NSRange {
        func isWord(_ offset: Int) -> Bool {
            guard offset >= 0, offset < code.length, let scalar = Unicode.Scalar(code.character(at: offset)) else { return false }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
        }
        var (start, end) = (offset, offset)
        while isWord(start - 1) { start -= 1 }
        while isWord(end) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    // MARK: Mouse

    private func offset(under event: NSEvent) -> Int? {
        guard let layoutManager, let textContainer, code.length > 0 else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        guard visibleRect.contains(point) else { return nil }
        let inside = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: inside, in: textContainer)
        guard layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(inside) else { return nil }
        return layoutManager.characterIndexForGlyph(at: glyph)
    }

    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        hoverArea.map(removeTrackingArea)
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onHover(offset(under: event))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover(nil)
    }

    override func mouseDown(with event: NSEvent) {
        onHover(nil)
        if event.modifierFlags.contains(.command), language == .python, let offset = offset(under: event) {
            setSelectedRange(NSRange(location: offset, length: 0))
            return onCommandClick()
        }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onHover(nil)
        if event.modifierFlags.contains(.command), language == .python, let offset = offset(under: event) {
            setSelectedRange(NSRange(location: offset, length: 0))
            return onCommandRightClick()
        }
        super.rightMouseDown(with: event)
    }

    override var rangeForUserCompletion: NSRange {
        let caret = selectedRange().location
        // Prefixed names like skos:broader complete as a whole.
        let extra = language.isTurtleFamily || language == .sparql ? ":-_?@" : "_"
        var start = caret
        while start > 0, let scalar = Unicode.Scalar(code.character(at: start - 1)),
              CharacterSet.alphanumerics.contains(scalar) || extra.unicodeScalars.contains(scalar) { start -= 1 }
        return NSRange(location: start, length: caret - start)
    }

    // MARK: Drawing

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard selectedRange().length == 0, let line = currentLineRect() else { return }
        Theme.currentLine.setFill()
        NSRect(x: rect.minX, y: line.minY, width: rect.width, height: line.height).intersection(rect).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawNotes(dirtyRect)
    }
}

/// Line numbers, drawn beside the scroll view so they stay put when it scrolls sideways.
final class GutterView: NSView {
    weak var editor: EditorController?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill()
        bounds.fill()
        guard let editor else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: max(9, editor.fontSize - 2), weight: .regular)]
        let height = ("0" as NSString).size(withAttributes: attributes).height
        editor.enumerateVisibleLines { line, rect, severity, isEdited in
            let frame = convert(rect, from: editor.textView)
            guard frame.maxY >= bounds.minY, frame.minY <= bounds.maxY else { return }
            var style = attributes
            style[.foregroundColor] = line == editor.currentLine ? Theme.text : Theme.lineNumber
            let label = "\(line)" as NSString
            let width = label.size(withAttributes: style).width
            label.draw(at: NSPoint(x: bounds.width - width - 10, y: frame.minY + (editor.lineHeight - height) / 2), withAttributes: style)
            if isEdited {
                // A bar beside the number marks lines changed since the last save.
                Theme.accent.withAlphaComponent(0.75).setFill()
                NSRect(x: bounds.width - 4, y: frame.minY, width: 2, height: frame.height).fill()
            }
            if let severity {
                severity.nsColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: 5, y: frame.minY + editor.lineHeight / 2 - 3, width: 6, height: 6)).fill()
            }
        }
    }
}

final class EditorPane: NSView {
    let gutter = GutterView()
    let scrollView: NSScrollView
    var gutterWidth: CGFloat = 44 {
        didSet { if gutterWidth != oldValue { needsLayout = true } }
    }

    init(scrollView: NSScrollView) {
        self.scrollView = scrollView
        super.init(frame: .zero)
        clipsToBounds = true
        gutter.clipsToBounds = true
        addSubview(scrollView)
        addSubview(gutter)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// A document is ready to type in as soon as it is on screen.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // After SwiftUI has finished placing views, or it may move the focus again.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window else { return }
            window.makeFirstResponder(scrollView.documentView)
        }
    }

    override func layout() {
        super.layout()
        gutter.frame = NSRect(x: 0, y: 0, width: gutterWidth, height: bounds.height)
        scrollView.frame = NSRect(x: gutterWidth, y: 0, width: max(0, bounds.width - gutterWidth), height: bounds.height)
        // A jump asked for before the pane had its place is carried out now.
        DispatchQueue.main.async { [weak self] in self?.gutter.editor?.revealSelection() }
    }
}

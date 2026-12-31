import AppKit
import TernCore

/// Owns the text view of one document and keeps its colors, line numbers and underlines current.
final class EditorController: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
    let textView: CodeTextView
    let pane: EditorPane
    var onChange: () -> Void = {}
    var importableModules: Set<String> = []

    private unowned let document: Document
    private let storage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))

    private(set) var version = 0
    private var tokens: [Token] = []
    private var tokensVersion = -1
    private var paintedRange = NSRange(location: 0, length: 0)
    private(set) var lines = LineIndex("")
    private var semantic: [Token] = []
    private var unused: [NSRange] = []
    private var occurrences: [NSRange] = []
    /// The message written after each line with a problem.
    private var notes: [Int: (problem: Problem, count: Int)] = [:]
    private var hasOccurrences = false
    private(set) lazy var assist = Assist(editor: self, document: document)
    var onSelectionChange: () -> Void = {}
    private var highlightTask: Task<Void, Never>?
    private var brackets: [NSRange] = []
    private var edited = EditedRanges()

    private(set) var fontSize = Preferences.shared.fontSize
    private(set) var lineHeight: CGFloat = 16
    var currentLine: Int { document.line }
    var text: String { textView.string }

    /// Below this size, coloring is fast enough to do on every keystroke.
    private static let immediateLimit = 60_000

    init(document: Document) {
        self.document = document
        storage.addLayoutManager(layoutManager)
        layoutManager.allowsNonContiguousLayout = true
        layoutManager.addTextContainer(container)
        textView = CodeTextView(frame: .zero, textContainer: container)

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.background
        pane = EditorPane(scrollView: scrollView)
        super.init()

        textView.delegate = self
        storage.delegate = self
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.usesFontPanel = false
        // macOS text substitutions corrupt code.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.inlinePredictionType = .no
        textView.backgroundColor = Theme.background
        textView.textColor = Theme.text
        textView.insertionPointColor = Theme.accent
        textView.textContainerInset = NSSize(width: 2, height: 8)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.setAccessibilityLabel("Editor")
        textView.currentLineRect = { [weak self] in self?.currentLineRect() }
        textView.drawNotes = { [weak self] in self?.drawNotes(in: $0) }
        pane.gutter.editor = self

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.frameDidChangeNotification, object: textView)

        storage.setAttributedString(NSAttributedString(string: document.savedText, attributes: baseAttributes()))
        textView.typingAttributes = baseAttributes()
        applyLanguage()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        edited.clear()
        refresh()
        textView.onComplete = { [weak self] in self?.assist.complete() }
        _ = assist
    }

    // MARK: Appearance

    private func baseAttributes() -> [NSAttributedString.Key: Any] {
        let font = Theme.font(size: fontSize)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = (fontSize * 0.28).rounded()
        style.tabStops = []
        style.defaultTabInterval = ("    " as NSString).size(withAttributes: [.font: font]).width
        lineHeight = layoutManager.defaultLineHeight(for: font)
        return [.font: font, .paragraphStyle: style, .foregroundColor: Theme.text]
    }

    func setFontSize(_ size: CGFloat) {
        guard size != fontSize else { return }
        fontSize = size
        let attributes = baseAttributes()
        storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        textView.typingAttributes = attributes
        repaint()
    }

    func languageChanged() {
        applyLanguage()
        refresh()
        onChange()
    }

    private func applyLanguage() {
        textView.language = document.language
        textView.unit = Editing.indentUnit(of: text, language: document.language)
        setWraps(document.language == .markdown || document.language == .plain)
    }

    private(set) var wraps = false

    func setWraps(_ wraps: Bool) {
        self.wraps = wraps
        textView.isHorizontallyResizable = !wraps
        container.widthTracksTextView = wraps
        let width = wraps ? pane.scrollView.contentSize.width : .greatestFiniteMagnitude
        if wraps { textView.setFrameSize(NSSize(width: width, height: textView.frame.height)) }
        container.size = NSSize(width: wraps ? max(0, width - 4) : width, height: .greatestFiniteMagnitude)
        textView.needsDisplay = true
        pane.gutter.needsDisplay = true
    }

    // MARK: Changes

    func textDidChange(_ notification: Notification) {
        refresh()
        document.updateDirty(text)
        if !document.isDirty { edited.clear() }
        onChange()
        assist.textChanged()
    }

    /// Keeps the server's colors in place while typing, until it sends new ones.
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        edited.record(range, delta: delta, in: textStorage.mutableString)
        // `lines` still describes the old text here.
        let followed = Lint.following(document.problems, range: range, delta: delta, old: lines)
        if followed != document.problems { document.problems = followed }
        let oldEnd = NSMaxRange(range) - delta
        func shifted(_ old: NSRange) -> NSRange? {
            if NSMaxRange(old) < range.location { return old }
            if old.location > oldEnd { return NSRange(location: old.location + delta, length: old.length) }
            return nil
        }
        semantic = semantic.compactMap { token in shifted(token.range).map { Token(range: $0, kind: token.kind) } }
        unused = unused.compactMap(shifted)
        occurrences = occurrences.compactMap(shifted)
    }

    /// Writes each line's problem after its text.
    func drawNotes(in dirty: NSRect) {
        guard !notes.isEmpty, storage.length > 0 else { return }
        let font = Theme.font(size: max(9, fontSize - 2))
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        for (line, note) in notes where line <= lines.count {
            let range = lines.range(ofLine: line)
            let end = NSMaxRange(range)
            guard range.length > 0, end <= storage.length else { continue }
            let glyph = layoutManager.glyphIndexForCharacter(at: end - 1)
            let used = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let origin = textView.textContainerOrigin
            let left = used.maxX + origin.x + 24
            let message = note.count > 1 ? "\(note.problem.message)  +\(note.count - 1)" : note.problem.message
            let color = note.problem.severity.nsColor
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
            let size = (message as NSString).size(withAttributes: attributes)
            // Long lines keep a readable stretch of the message, reached by scrolling.
            let width = min(size.width, max(textView.visibleRect.maxX - left - 12, 260))
            let box = NSRect(x: left, y: used.minY + origin.y + (lineHeight - size.height) / 2, width: width, height: size.height)
            guard box.insetBy(dx: -6, dy: -2).intersects(dirty) else { continue }
            color.withAlphaComponent(0.1).setFill()
            NSBezierPath(roundedRect: box.insetBy(dx: -6, dy: -1), xRadius: 4, yRadius: 4).fill()
            (message as NSString).draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
        }
    }

    func apply(_ edits: [LSP.TextEdit]) {
        let caret = textView.selectedRange().location
        guard let edit = Editing.merge(edits, in: text as NSString) else { return }
        let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        if let smallest = Editing.difference(from: text as NSString, to: result as NSString, caret: caret) { textView.apply(smallest) }
    }

    func replaceAll(with text: String) {
        let caret = textView.selectedRange().location
        let length = (text as NSString).length
        storage.setAttributedString(NSAttributedString(string: text, attributes: baseAttributes()))
        // Earlier undo steps describe text that no longer exists.
        undoManager.removeAllActions()
        textView.setSelectedRange(NSRange(location: min(caret, length), length: 0))
        refresh()
        document.updateDirty(text)
        if !document.isDirty { edited.clear() }
        onChange()
    }

    /// The text is now what is on disk, so no line counts as edited any more.
    func markSaved() {
        edited.clear()
        pane.gutter.needsDisplay = true
    }

    private let undoManager = UndoManager()
    func undoManager(for view: NSTextView) -> UndoManager? { undoManager }

    private func refresh() {
        version += 1
        lines = LineIndex(storage.mutableString)
        updateNotes()
        let digits = max(3, String(lines.count).count)
        pane.gutterWidth = CGFloat(digits) * fontSize * 0.62 + 24
        updateCaret()

        highlightTask?.cancel()
        if storage.length <= Self.immediateLimit {
            tokens = Highlighter.tokens(for: text, language: document.language)
            tokensVersion = version
            repaint()
        } else {
            let (current, snapshot, language) = (version, text, document.language)
            highlightTask = Task { [weak self] in
                if self?.tokensVersion != -1 { try? await Task.sleep(for: .milliseconds(120)) }
                guard !Task.isCancelled else { return }
                let tokens = await Self.tokenize(snapshot, language)
                guard let self, self.version == current else { return }
                self.tokens = tokens
                self.tokensVersion = current
                self.repaint()
            }
        }
        pane.gutter.needsDisplay = true
    }

    @concurrent
    private nonisolated static func tokenize(_ text: String, _ language: Language) async -> [Token] {
        Highlighter.tokens(for: text, language: language)
    }

    // MARK: Painting

    @objc private func scrolled() {
        paintVisible()
        pane.gutter.needsDisplay = true
        if textView.enclosingScrollView?.window != nil, scrollOrigin != pane.scrollView.contentView.bounds.origin {
            scrollOrigin = pane.scrollView.contentView.bounds.origin
            if !assist.isCompleting { assist.dismiss() }
        }
    }

    private var scrollOrigin = NSPoint.zero

    private func repaint() {
        paintedRange = NSRange(location: 0, length: 0)
        paintVisible()
    }

    /// Code the linter finds unused, dimmed along with the server's.
    func addUnused(_ ranges: [NSRange], version: Int) {
        guard version == self.version else { return }
        unused += ranges.filter { !unused.contains($0) }
    }

    private func updateNotes() {
        notes = [:]
        // Errors come first, so the first problem of a line is the one to show.
        for problem in document.problems {
            let line = lines.line(at: problem.range.location)
            if notes[line] == nil { notes[line] = (problem, 1) } else { notes[line]?.count += 1 }
        }
        textView.needsDisplay = true
    }

    func problemsChanged() {
        updateNotes()
        repaint()
        pane.gutter.needsDisplay = true
    }

    private func visibleCharacters() -> NSRange {
        let rect = textView.visibleRect.offsetBy(dx: -textView.textContainerOrigin.x, dy: -textView.textContainerOrigin.y)
        // Only the vertical extent matters: long lines are colored in full.
        let band = NSRect(x: 0, y: rect.minY, width: max(rect.maxX, 1), height: max(rect.height, 1))
        let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: band, in: container)
        return layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    /// Colors are temporary attributes on the visible part only, which is why big files stay quick.
    private func paintVisible() {
        guard tokensVersion == version, storage.length > 0 else { return }
        let visible = visibleCharacters()
        if paintedRange.length > 0, visible.location >= paintedRange.location, NSMaxRange(visible) <= NSMaxRange(paintedRange) { return }
        let start = max(0, visible.location - 3000)
        let range = NSRange(location: start, length: min(storage.length, NSMaxRange(visible) + 3000) - start)

        for key in [NSAttributedString.Key.foregroundColor, .underlineStyle, .underlineColor] {
            layoutManager.removeTemporaryAttribute(key, forCharacterRange: range)
        }
        var low = 0, high = tokens.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(tokens[mid].range) <= range.location { low = mid + 1 } else { high = mid }
        }
        while low < tokens.count, tokens[low].range.location < NSMaxRange(range) {
            layoutManager.addTemporaryAttribute(.foregroundColor, value: Theme.color(for: tokens[low].kind), forCharacterRange: tokens[low].range)
            low += 1
        }
        for token in semantic where NSIntersectionRange(token.range, range).length > 0 && NSMaxRange(token.range) <= storage.length {
            layoutManager.addTemporaryAttribute(.foregroundColor, value: Theme.color(for: token.kind), forCharacterRange: token.range)
        }
        for range in unused where NSMaxRange(range) <= storage.length {
            layoutManager.addTemporaryAttribute(.foregroundColor, value: Theme.unused, forCharacterRange: range)
        }
        for problem in document.problems {
            guard let shown = problem.range.intersection(range), shown.length > 0, NSMaxRange(shown) <= storage.length else { continue }
            layoutManager.addTemporaryAttributes([
                .underlineStyle: NSUnderlineStyle.thick.rawValue,
                .underlineColor: problem.severity.nsColor,
            ], forCharacterRange: shown)
        }
        paintedRange = range
    }

    // MARK: Caret

    func textViewDidChangeSelection(_ notification: Notification) {
        updateCaret()
        textView.needsDisplay = true
        pane.gutter.needsDisplay = true
        assist.selectionChanged()
        onSelectionChange()
    }

    private func updateCaret() {
        let selection = textView.selectedRange()
        let offset = min(selection.location, lines.length)
        let (line, column) = (lines.line(at: offset), lines.column(at: offset))
        if document.line != line { document.line = line }
        if document.column != column { document.column = column }

        for range in brackets where NSMaxRange(range) <= storage.length {
            layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
        }
        brackets = []
        guard selection.length == 0, tokensVersion == version,
              let (a, b) = Editing.matchingBracket(in: storage.mutableString, caret: offset, tokens: tokens) else { return }
        brackets = [NSRange(location: a, length: 1), NSRange(location: b, length: 1)]
        for range in brackets {
            layoutManager.addTemporaryAttribute(.backgroundColor, value: Theme.bracket, forCharacterRange: range)
        }
    }

    private func rect(ofLine line: Int) -> NSRect {
        let start = lines.range(ofLine: line).location
        let origin = textView.textContainerOrigin
        if start >= storage.length {
            // The empty line after a final newline has no glyphs of its own.
            let extra = layoutManager.extraLineFragmentRect
            let height = extra.height > 0 ? extra.height : lineHeight
            return NSRect(x: 0, y: extra.minY + origin.y, width: textView.bounds.width, height: height)
        }
        let glyph = layoutManager.glyphIndexForCharacter(at: start)
        return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: 0, dy: origin.y)
    }

    private func currentLineRect() -> NSRect? {
        let line = document.line
        let first = rect(ofLine: line)
        let last = lines.range(ofLine: line)
        guard wraps, last.length > 0 else { return first }
        let glyph = layoutManager.glyphIndexForCharacter(at: NSMaxRange(last) - 1)
        return first.union(layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: 0, dy: textView.textContainerOrigin.y))
    }

    func enumerateVisibleLines(_ body: (Int, NSRect, Problem.Severity?, Bool) -> Void) {
        let changed = edited.lines(in: lines)
        var severities: [Int: Problem.Severity] = [:]
        for problem in document.problems {
            let line = lines.line(at: problem.range.location)
            if severities[line] != .error { severities[line] = problem.severity }
        }
        let visible = visibleCharacters()
        for line in lines.line(at: visible.location)...lines.line(at: min(NSMaxRange(visible), lines.length)) {
            body(line, rect(ofLine: line), severities[line], changed.contains(line))
        }
    }

    func goTo(line: Int, column: Int = 1) {
        let target = lines.range(ofLine: line)
        select(NSRange(location: target.location + min(max(column - 1, 0), target.length), length: 0))
    }

    func select(_ range: NSRange) {
        let location = min(range.location, storage.length)
        textView.setSelectedRange(NSRange(location: location, length: min(range.length, storage.length - location)))
        // The pane may not be in the window yet, or still without a size, when its tab was only just chosen.
        needsReveal = true
        DispatchQueue.main.async { [weak self] in self?.revealSelection() }
    }

    private var needsReveal = false

    /// Scrolls to the selection asked for by `select`, once the pane is on screen. The pane calls this when it is laid out.
    func revealSelection() {
        guard needsReveal, let window = pane.window, pane.scrollView.contentSize.height > 0 else { return }
        needsReveal = false
        window.makeFirstResponder(textView)
        let range = textView.selectedRange()
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let target = layoutManager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: 0, dy: textView.textContainerOrigin.y)
        let visible = textView.visibleRect
        if target.minY < visible.minY || target.maxY > visible.maxY {
            // A line that was out of sight lands in the middle, not on the edge.
            let top = min(target.midY - visible.height / 2, textView.frame.height - visible.height)
            textView.scroll(NSPoint(x: visible.minX, y: max(0, top)))
        }
        textView.scrollRangeToVisible(range)
    }

    // MARK: For the assistant

    func position(of offset: Int) -> JSON {
        let line = lines.line(at: offset)
        return ["line": .number(Double(line - 1)), "character": .number(Double(lines.column(at: offset) - 1))]
    }

    func screenRect(of range: NSRange) -> NSRect {
        let safe = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        return textView.firstRect(forCharacterRange: safe.length == range.length ? range : NSRange(location: min(range.location, storage.length), length: 0), actualRange: nil)
    }

    func tokenKind(at offset: Int) -> TokenKind? {
        var low = 0, high = tokens.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(tokens[mid].range) <= offset { low = mid + 1 } else { high = mid }
        }
        return low < tokens.count && tokens[low].range.contains(offset) ? tokens[low].kind : nil
    }

    /// What the language server knows about the text at `version`.
    func setSemantics(_ tokens: [Token], unused: [NSRange], version: Int) {
        guard version == self.version else { return }
        semantic = tokens
        self.unused = unused
        repaint()
    }

    func setOccurrences(_ ranges: [NSRange]) {
        guard !ranges.isEmpty || hasOccurrences else { return }
        // Clear everywhere: text typed next to a marked word takes on its background.
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: storage.length))
        for range in brackets where NSMaxRange(range) <= storage.length {
            layoutManager.addTemporaryAttribute(.backgroundColor, value: Theme.bracket, forCharacterRange: range)
        }
        hasOccurrences = !ranges.isEmpty
        occurrences = ranges.filter { NSMaxRange($0) <= storage.length }
        for range in occurrences { layoutManager.addTemporaryAttribute(.backgroundColor, value: Theme.occurrence, forCharacterRange: range) }
    }

    /// Completions without a language server: words from the file plus the language's vocabulary.
    func words(excluding typed: NSRange) -> [LSP.Completion] {
        let content = text as NSString
        let line = content.substring(with: content.lineRange(for: NSRange(location: typed.location, length: 0)))
        if document.language == .python, line.range(of: #"^\s*(import|from)\b"#, options: .regularExpression) != nil {
            return importableModules.map { .init(word: $0, kind: .module) }
        }
        if Prefixes.areDeclared(in: document.language), Prefixes.isDeclaring(at: NSMaxRange(typed), in: content) {
            // Accepting one writes the rest of its declaration.
            return Prefixes.names.filter { !Prefixes.isDeclared($0, in: text) }.map { name in
                var item = LSP.Completion(word: name + ":", kind: .module)
                item.detail = Prefixes.iri(for: name)
                return item
            }
        }
        let pattern = document.language.isTurtleFamily || document.language == .sparql
            ? #"[?@]?[\p{L}_][\p{L}\p{N}_\-]*(?::[\p{L}\p{N}_\-]*)?"#
            : document.language == .css || document.language == .html ? #"[\p{L}_][\p{L}\p{N}_\-]+"# : #"[\p{L}_][\p{L}\p{N}_]+"#
        let near = NSIntersectionRange(NSRange(location: max(0, typed.location - 200_000), length: 400_000), NSRange(location: 0, length: content.length))
        var found: Set<String> = []
        (try? NSRegularExpression(pattern: pattern))?.enumerateMatches(in: text, range: near) { match, _, _ in
            if let match, NSIntersectionRange(match.range, typed).length == 0 { found.insert(content.substring(with: match.range)) }
        }
        let vocabulary = Set(Vocabulary.words(for: document.language))
        return found.subtracting(vocabulary).map { .init(word: $0) } + vocabulary.map { .init(word: $0, kind: $0.contains(":") ? .property : .keyword) }
    }
}

import AppKit
import Observation
import PDFKit
import SwiftUI
import TernInk

/// Reads and marks up one PDF. PDFKit draws the pages; the tools work on a layer above them.
@Observable
final class PDFViewer {
    enum Tool: String, CaseIterable, Identifiable {
        case select, highlight, underline, strikethrough, pen, rectangle, oval, line, arrow, text, note, eraser
        var id: String { rawValue }

        var title: String {
            switch self {
            case .select: "Select"
            case .highlight: "Highlight"
            case .underline: "Underline"
            case .strikethrough: "Strike Through"
            case .pen: "Draw"
            case .rectangle: "Rectangle"
            case .oval: "Oval"
            case .line: "Line"
            case .arrow: "Arrow"
            case .text: "Text Box"
            case .note: "Note"
            case .eraser: "Eraser"
            }
        }

        var symbol: String {
            switch self {
            case .select: "cursorarrow"
            case .highlight: "highlighter"
            case .underline: "underline"
            case .strikethrough: "strikethrough"
            case .pen: "pencil.tip"
            case .rectangle: "rectangle"
            case .oval: "circle"
            case .line: "line.diagonal"
            case .arrow: "arrow.up.right"
            case .text: "character.textbox"
            case .note: "note.text"
            case .eraser: "eraser"
            }
        }

        /// Pressed with `modifiers` while a PDF is in front.
        var key: Character? {
            switch self {
            case .select: nil
            case .highlight: "h"
            case .underline: "u"
            case .strikethrough: "x"
            case .pen: "d"
            case .rectangle: "k"
            case .oval: "i"
            case .line: "l"
            case .arrow: "a"
            case .text: "t"
            case .note: "n"
            case .eraser: "e"
            }
        }

        /// Marking text takes Control, as in Preview; the other tools take Shift.
        var modifiers: NSEvent.ModifierFlags { isMarkup ? [.command, .control] : [.command, .shift] }

        var help: String { key.map { "\(title) (\(isMarkup ? "⌃⌘" : "⇧⌘")\($0.uppercased()))" } ?? "\(title) (Esc)" }

        var isMarkup: Bool { self == .highlight || self == .underline || self == .strikethrough }
    }

    static func opens(_ url: URL) -> Bool { url.pathExtension.lowercased() == "pdf" }

    static let markupColors: [(String, NSColor)] = [
        ("Yellow", NSColor(srgbRed: 1, green: 0.85, blue: 0.2, alpha: 1)), ("Green", NSColor(srgbRed: 0.45, green: 0.85, blue: 0.35, alpha: 1)),
        ("Blue", NSColor(srgbRed: 0.35, green: 0.7, blue: 1, alpha: 1)), ("Pink", NSColor(srgbRed: 1, green: 0.45, blue: 0.65, alpha: 1)),
        ("Purple", NSColor(srgbRed: 0.7, green: 0.5, blue: 1, alpha: 1)),
    ]
    static let inkColors: [(String, NSColor)] = [
        ("Red", NSColor(srgbRed: 0.9, green: 0.2, blue: 0.2, alpha: 1)), ("Blue", NSColor(srgbRed: 0.15, green: 0.4, blue: 0.9, alpha: 1)),
        ("Green", NSColor(srgbRed: 0.1, green: 0.6, blue: 0.3, alpha: 1)), ("Orange", NSColor(srgbRed: 0.95, green: 0.55, blue: 0.1, alpha: 1)),
        ("Black", NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)),
    ]
    static let widths: [(String, CGFloat)] = [("Thin", 1), ("Medium", 2.5), ("Thick", 5)]

    private(set) var tool = Tool.select
    var markupColor = 0
    var inkColor = 0
    var width: CGFloat = 2.5
    var showsThumbnails = true { didSet { pane.thumbnailsChanged() } }
    private(set) var page = 1
    private(set) var pageCount = 0
    private(set) var zoom: CGFloat = 1
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var isProtected = false
    var query = ""
    private(set) var matches: (current: Int, count: Int)?
    /// Goes up when ⌘F asks for the search field.
    private(set) var searchRequests = 0

    @ObservationIgnored var onDirtyChange: (Bool) -> Void = { _ in }
    @ObservationIgnored private(set) lazy var pane = PDFPane(viewer: self)
    @ObservationIgnored let undoManager = UndoManager()
    @ObservationIgnored var url: URL
    /// Steps away from what is on disk; undoing past a save counts below zero.
    @ObservationIgnored private var changes = 0
    @ObservationIgnored private var savedForms: [String] = []
    @ObservationIgnored private var found: [PDFSelection] = []
    @ObservationIgnored private var searched = ""

    init(url: URL) { self.url = url }

    var pdf: PDFDocument? { pane.view.document }

    func load(_ url: URL? = nil) {
        if let url { self.url = url }
        let previous = pdf.map { _ in page }
        var document = PDFDocument(url: self.url)
        // Shown as on the iPad; the file itself changes when it is saved.
        if let data = document.flatMap(InkFile.redrawn) { document = PDFDocument(data: data) ?? document }
        pane.show(document)
        // Saving would drop a password or the owner's restrictions, so such files are read only.
        isProtected = document?.isEncrypted ?? false
        if isProtected { tool = .select }
        pageCount = document?.pageCount ?? 0
        undoManager.removeAllActions()
        changes = 0
        savedForms = formValues()
        found = []
        matches = nil
        pane.startAt(page: min(previous ?? 1, pageCount))
        report()
    }

    /// A new pane for the same document, kept at the same page and zoom. PDFKit's view does not reliably draw after
    /// being moved to another window, so a tab that moves gets a view that never was anywhere else.
    func rebuild() {
        guard let document = pdf else { return }
        let (current, scale, fitted) = (page, pane.view.scaleFactor, pane.view.autoScales)
        pane.layerView.forgetAll()
        pane.view.document = nil
        pane = PDFPane(viewer: self)
        pane.show(document)
        if !fitted { pane.view.scaleFactor = scale }
        pane.startAt(page: current)
    }

    func write(to destination: URL) throws {
        pane.finishTyping()
        // Built in memory first: PDFKit reads pages from the file it would be overwriting.
        try data().write(to: destination.resolvingSymlinksInPath(), options: .atomic)
        url = destination
        changes = 0
        savedForms = formValues()
        reportDirty()
    }

    /// The PDF with its marks, as saving would write it.
    func data() throws -> Data {
        guard let data = pdf?.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    // MARK: Tools

    func choose(_ new: Tool) {
        pane.finishTyping()
        if isProtected, new != .select { return NSSound.beep() }
        // Text that is already selected is marked at once, as in Preview.
        if new.isMarkup, pane.view.currentSelection?.string?.isEmpty == false { return mark(new) }
        tool = new
        pane.toolChanged()
    }

    /// From the keyboard, the same keys again put the tool down.
    func toggle(_ new: Tool) {
        choose(tool == new ? .select : new)
    }

    /// Marks the selected text, one annotation on each page it reaches.
    func mark(_ kind: Tool) {
        guard !isProtected, kind.isMarkup, let selection = pane.view.currentSelection else { return }
        var rects: [(PDFPage, [NSRect])] = []
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let bounds = line.bounds(for: page)
                guard bounds.width > 0.5 else { continue }
                if let index = rects.firstIndex(where: { $0.0 === page }) { rects[index].1.append(bounds) } else { rects.append((page, [bounds])) }
            }
        }
        // Thin lines need a stronger color than a highlighter does.
        let color = kind == .highlight ? Self.markupColors[markupColor].1 : Self.inkColors[inkColor].1
        let added = rects.map { page, lines in
            let bounds = lines.dropFirst().reduce(lines[0]) { $0.union($1) }
            let type: PDFAnnotationSubtype = kind == .highlight ? .highlight : kind == .underline ? .underline : .strikeOut
            let annotation = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
            // Opaque: a PDF does not keep the alpha, so a lighter color would darken once reopened. PDFKit lets the text show through.
            annotation.color = color
            // Corners of each line, from the annotation's own origin: top left, top right, bottom left, bottom right.
            annotation.quadrilateralPoints = lines.flatMap { line in
                let r = line.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
                return [NSPoint(x: r.minX, y: r.maxY), NSPoint(x: r.maxX, y: r.maxY), NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.maxX, y: r.minY)].map(NSValue.init(point:))
            }
            return (annotation, page)
        }
        pane.view.clearSelection()
        add(added, named: kind.title)
    }

    // MARK: Changes

    func add(_ annotations: [(PDFAnnotation, PDFPage)], named name: String) {
        guard !annotations.isEmpty else { return }
        for (annotation, page) in annotations { page.addAnnotation(annotation) }
        register(name) { $0.remove(annotations, named: name) }
        pane.fixScale()
    }

    func remove(_ annotations: [(PDFAnnotation, PDFPage)], named name: String = "Delete") {
        guard !annotations.isEmpty else { return }
        let annotations = annotations + annotations.compactMap { note, page in MarkFile.popup(of: note, on: page).map { ($0, page) } }
        for (annotation, page) in annotations { page.removeAnnotation(annotation) }
        pane.forget(annotations.map(\.0))
        register(name) { $0.add(annotations, named: name) }
    }

    func move(_ annotation: PDFAnnotation, to bounds: NSRect) {
        let old = annotation.bounds
        guard bounds != old else { return }
        annotation.bounds = bounds
        register("Move") { $0.move(annotation, to: old) }
    }

    func setText(_ text: String, of annotation: PDFAnnotation) {
        let old = annotation.contents ?? ""
        guard text != old else { return }
        annotation.contents = text
        register("Typing") { $0.setText(old, of: annotation) }
    }

    private func register(_ name: String, undo: @escaping (PDFViewer) -> Void) {
        undoManager.registerUndo(withTarget: self) { undo($0) }
        undoManager.setActionName(name)
        if undoManager.isUndoing {
            changes -= 1
        } else {
            // A new change after undoing past a save can never lead back to the saved file.
            changes = changes < 0 && !undoManager.isRedoing ? 1_000_000 : changes + 1
        }
        pane.refresh()
        reportDirty()
    }

    func undo() {
        pane.finishTyping()
        undoManager.undo()
        report()
    }

    func redo() {
        undoManager.redo()
        report()
    }

    /// Filling in a form changes the file too, and PDFKit does not say when it happens.
    private func formValues() -> [String] {
        guard let pdf else { return [] }
        return (0..<pdf.pageCount).flatMap { pdf.page(at: $0)?.annotations ?? [] }.filter { $0.type == "Widget" }
            .map { "\($0.widgetStringValue ?? "")|\($0.buttonWidgetState.rawValue)" }
    }

    func reportDirty() {
        onDirtyChange(changes != 0 || (!savedForms.isEmpty && formValues() != savedForms))
        (canUndo, canRedo) = (undoManager.canUndo, undoManager.canRedo)
    }

    // MARK: Looking

    func zoomIn() { pane.view.zoomIn(nil) }
    func zoomOut() { pane.view.zoomOut(nil) }
    func fit() { pane.view.autoScales = true }
    func zoom(to scale: CGFloat) { pane.view.scaleFactor = scale }

    func go(to number: Int) {
        if let target = pdf?.page(at: min(max(number, 1), pageCount) - 1) { pane.view.go(to: target) }
    }

    func report() {
        if let current = pane.view.currentPage, let index = pdf?.index(for: current), index + 1 != page { page = index + 1 }
        if abs(pane.view.scaleFactor - zoom) > 0.0001 { zoom = pane.view.scaleFactor }
        (canUndo, canRedo) = (undoManager.canUndo, undoManager.canRedo)
    }

    func askForSearch() { searchRequests += 1 }

    /// Shows the next place the text appears, or the one before.
    func find(backwards: Bool = false) {
        guard let pdf, !query.isEmpty else { return clearSearch() }
        var index: Int
        if query != searched || matches == nil {
            searched = query
            found = pdf.findString(query, withOptions: .caseInsensitive)
            index = backwards ? found.count - 1 : 0
        } else {
            index = (matches!.current - 1 + (backwards ? -1 : 1) + found.count) % max(found.count, 1)
        }
        guard !found.isEmpty else { return matches = (0, 0) }
        index = min(max(index, 0), found.count - 1)
        matches = (index + 1, found.count)
        pane.view.setCurrentSelection(found[index], animate: true)
        pane.view.scrollSelectionToVisible(nil)
    }

    /// Shows the pages light on dark, in every PDF. The file itself is not touched.
    func toggleDark() {
        Preferences.shared.pdfDark.toggle()
        NotificationCenter.default.post(name: PDFPane.lookChanged, object: nil)
    }

    func clearSearch() {
        found = []
        matches = nil
        pane.view.clearSelection()
    }
}

/// Page thumbnails beside the pages, with the drawing layer over them.
final class PDFPane: NSView {
    private unowned let viewer: PDFViewer
    let view = ReaderView()
    private let thumbnails = PDFThumbnailView()
    private(set) lazy var layerView = MarkupLayer(viewer: viewer, view: view)
    private let message = NSTextField(labelWithString: "")
    private static let thumbnailWidth: CGFloat = 132

    fileprivate init(viewer: PDFViewer) {
        self.viewer = viewer
        super.init(frame: .zero)
        clipsToBounds = true
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.backgroundColor = Theme.panel
        view.undo = viewer.undoManager
        view.onChange = { [weak viewer] in viewer?.reportDirty() }
        view.onKey = { [weak self] in self?.layerView.handle($0) ?? false }
        thumbnails.pdfView = view
        thumbnails.thumbnailSize = NSSize(width: 92, height: 120)
        thumbnails.backgroundColor = Theme.background
        message.textColor = Theme.secondary
        message.translatesAutoresizingMaskIntoConstraints = false
        [thumbnails, view, layerView, message].forEach(addSubview)
        NSLayoutConstraint.activate([message.centerXAnchor.constraint(equalTo: centerXAnchor), message.centerYAnchor.constraint(equalTo: centerYAnchor)])
        NotificationCenter.default.addObserver(self, selector: #selector(refreshLook), name: Self.lookChanged, object: nil)
        refreshLook()
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: .PDFViewPageChanged, object: view)
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: .PDFViewScaleChanged, object: view)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    static let lookChanged = Notification.Name("TernPDFLookChanged")
    private var isDark = false

    /// What a white page and black ink become on dark pages: #24262B, close to the app's dark panels, and #E8E8E8.
    /// In linear light, which is what the filters work in.
    private static let darkPaper = (red: 0.0176, green: 0.0194, blue: 0.0242), darkInk = 0.807

    /// Squeezes black to white into dark paper to ink.
    private static var softening: CIFilter {
        CIFilter(name: "CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: darkInk - darkPaper.red, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: darkInk - darkPaper.green, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: darkInk - darkPaper.blue, w: 0),
            "inputBiasVector": CIVector(x: darkPaper.red, y: darkPaper.green, z: darkPaper.blue, w: 0),
        ])!
    }

    /// Dark pages: everything under this view is inverted as it is drawn, and the hues turned back so
    /// colors stay themselves. The result is then lifted off black: a white page becomes a dark gray and
    /// black ink a soft white, which leaves dark colors room to show. What is drawn is not changed, so saved marks keep their real colors.
    @objc private func refreshLook() {
        let dark = Preferences.shared.pdfDark
        wantsLayer = true
        if dark != isDark || contentFilters.isEmpty == dark {
            isDark = dark
            let invert = CIFilter(name: "CIColorInvert")!
            let hue = CIFilter(name: "CIHueAdjust", parameters: [kCIInputAngleKey: Double.pi])!
            contentFilters = dark ? [invert, hue, Self.softening] : []
        }
        // The space around the pages is inverted too, so it starts out the other way.
        view.backgroundColor = dark ? NSColor(white: 0.985, alpha: 1) : Theme.panel
        thumbnails.backgroundColor = dark ? NSColor(white: 0.99, alpha: 1) : Theme.background
    }

    override func layout() {
        super.layout()
        let side = viewer.showsThumbnails && viewer.pageCount > 1 ? Self.thumbnailWidth : 0
        thumbnails.isHidden = side == 0
        thumbnails.frame = NSRect(x: 0, y: 0, width: side, height: bounds.height)
        view.frame = NSRect(x: side, y: 0, width: max(0, bounds.width - side), height: bounds.height)
        layerView.frame = view.frame
        layerView.needsDisplay = true
        // After PDFKit has sized its pages for this frame.
        if startPage != nil { DispatchQueue.main.async { [weak self] in self?.scrollToStart() } }
    }

    fileprivate func show(_ document: PDFDocument?) {
        finishTyping()
        layerView.forgetAll()
        view.document = document
        message.stringValue = document == nil ? "This PDF could not be read." : ""
        needsLayout = true
    }

    /// The page to show once the pages have somewhere to be shown: before that, PDFKit ends up at the last one.
    private var startPage: Int?

    func startAt(page: Int) {
        startPage = page
        needsLayout = true
    }

    private func scrollToStart() {
        guard let number = startPage, view.bounds.height > 0, window != nil, let page = view.document?.page(at: number - 1) else { return }
        startPage = nil
        // PDFKit leaves a page blank when its view got the document before it was on screen, until it is told to go
        // there; asked at once, it ignores that too.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [view] in view.go(to: page) }
        viewer.report()
    }

    private var fixesScale = false

    /// PDFKit's layers made while the pane had no window, or before it moved to another one, keep drawing at
    /// one pixel per point and look blurry on a sharp screen. This brings them up to the screen's scale.
    func fixScale() {
        guard !fixesScale else { return }
        fixesScale = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            fixesScale = false
            guard let scale = window?.backingScaleFactor else { return }
            // PDFKit draws the pages again at the zoom, but not the marks on them, which would stay soft.
            let zoomed = min(scale * max(1, view.scaleFactor), 16)
            func fix(_ layer: CALayer) {
                let wanted = String(describing: type(of: layer)).hasSuffix("AnnotationEffect") ? zoomed : scale
                if layer.contentsScale < wanted || (wanted == zoomed && abs(layer.contentsScale - wanted) > 0.01) {
                    layer.contentsScale = wanted
                    layer.setNeedsDisplay()
                }
                layer.sublayers?.forEach(fix)
            }
            [view, thumbnails].compactMap(\.layer).forEach(fix)
        }
        // PDFKit makes some of its layers a moment after a zoom.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, window != nil else { return }
            let before = zoomedOnce
            zoomedOnce = view.scaleFactor
            if before != zoomedOnce { fixScale() }
        }
    }
    private var zoomedOnce: CGFloat = 0

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        fixScale()
    }

    /// Where the reader was when the pane left a window, so it is still there in the next one.
    private var leftAt: PDFDestination?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if window != nil, newWindow == nil || newWindow !== window, view.document != nil { leftAt = view.currentDestination }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
        guard window != nil, view.document != nil else { return }
        // PDFKit stays blank when it is moved to another window until it is made to lay out and draw again.
        for delay in [0.05, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, window != nil else { return }
                layoutSubtreeIfNeeded()
                view.layoutDocumentView()
                if let leftAt { view.go(to: leftAt) }
                [view, thumbnails, layerView].forEach { $0.needsDisplay = true }
                view.documentView?.needsDisplay = true
                fixScale()
                viewer.report()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.leftAt = nil }
    }

    // MARK: Keys

    /// Taken here, before the menus, which do not reliably reach a view like this one.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // Only with the keyboard in this PDF, and not while typing into it.
        guard let focus = window?.firstResponder as? NSView, focus.isDescendant(of: self), !(focus is NSText),
              let key = event.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: event) }
        if key == "z", modifiers == .command {
            viewer.undo()
        } else if key == "z", modifiers == [.command, .shift] {
            viewer.redo()
        } else if let tool = PDFViewer.Tool.allCases.first(where: { $0.modifiers == modifiers && $0.key.map(String.init) == key }) {
            viewer.toggle(tool)
        } else {
            return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// Edit > Undo and Redo, chosen with the pointer.
    @objc func undo(_ sender: Any?) { viewer.undo() }
    @objc func redo(_ sender: Any?) { viewer.redo() }

    func thumbnailsChanged() { needsLayout = true }
    func toolChanged() { layerView.toolChanged() }
    func finishTyping() { layerView.finishTyping() }
    func forget(_ annotations: [PDFAnnotation]) { layerView.forget(annotations) }

    /// PDFKit does not always redraw a page by itself when its annotations change.
    func refresh() {
        view.annotationsChanged(on: view.visiblePages)
        layerView.needsDisplay = true
    }

    @objc private func moved() {
        viewer.report()
        layerView.needsDisplay = true
        fixScale()
    }

    @objc private func scrolled(_ note: Notification) {
        guard let clip = note.object as? NSView, clip.isDescendant(of: view) else { return }
        layerView.moved()
        fixScale()
    }
}

/// PDFKit's view, with our own undo history and a word when something in it may have changed.
final class ReaderView: PDFView {
    var undo: UndoManager?
    var onChange: () -> Void = {}
    var onKey: (NSEvent) -> Bool = { _ in false }

    override var undoManager: UndoManager? { undo }

    /// Form fields take their typing in views of their own; this catches it as focus and keys move on.
    override func keyUp(with event: NSEvent) {
        super.keyUp(with: event)
        onChange()
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        onChange()
    }

    override func keyDown(with event: NSEvent) {
        if !onKey(event) { super.keyDown(with: event) }
    }

    func annotationsChanged(on pages: [PDFPage]) {
        for page in pages { annotationsChanged(on: page) }
    }
}

/// Takes the pointer while a tool is in hand, or when it is over an annotation; otherwise PDFKit gets it.
final class MarkupLayer: NSView, NSTextFieldDelegate {
    private unowned let viewer: PDFViewer
    private unowned let view: PDFView
    private(set) var selected: (annotation: PDFAnnotation, page: PDFPage)?
    /// Points of the stroke or shape being drawn, in this view.
    private var points: [NSPoint] = []
    private var start: (point: NSPoint, page: PDFPage)?
    private var dragged: NSRect?
    private var typing: (field: NSTextField, annotation: PDFAnnotation, page: PDFPage, isNew: Bool)?

    init(viewer: PDFViewer, view: PDFView) {
        self.viewer = viewer
        self.view = view
        super.init(frame: .zero)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var undoManager: UndoManager? { viewer.undoManager }

    // MARK: Who gets the pointer

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let found = super.hitTest(point) else { return nil }
        if found !== self || viewer.tool != .select { return found }
        let local = convert(point, from: superview)
        if annotation(at: local) != nil { return self }
        if NSApp.currentEvent?.type == .leftMouseDown, selected != nil {
            selected = nil
            needsDisplay = true
        }
        return nil
    }

    /// The topmost mark at a point. Links, form fields and pop-ups stay PDFKit's business.
    private func annotation(at point: NSPoint) -> (annotation: PDFAnnotation, page: PDFPage)? {
        let inView = view.convert(point, from: self)
        guard let page = view.page(for: inView, nearest: false) else { return nil }
        let place = view.convert(inView, to: page)
        let kinds: Set = ["Highlight", "Underline", "StrikeOut", "Squiggly", "Ink", "Square", "Circle", "Line", "FreeText", "Text", "Stamp"]
        return page.annotations.last { kinds.contains($0.type ?? "") && $0.bounds.insetBy(dx: -3, dy: -3).contains(place) }.map { ($0, page) }
    }

    override func resetCursorRects() {
        switch viewer.tool {
        case .select: break
        case .highlight, .underline, .strikethrough: addCursorRect(bounds, cursor: .iBeam)
        case .eraser: addCursorRect(bounds, cursor: .disappearingItem)
        default: addCursorRect(bounds, cursor: .crosshair)
        }
    }

    func toolChanged() {
        selected = nil
        view.clearSelection()
        window?.invalidateCursorRects(for: self)
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func forget(_ annotations: [PDFAnnotation]) {
        if let selected, annotations.contains(where: { $0 === selected.annotation }) { self.selected = nil }
        needsDisplay = true
    }

    func forgetAll() {
        selected = nil
        points = []
        start = nil
        needsDisplay = true
    }

    /// The pages scrolled under the layer.
    func moved() {
        finishTyping()
        needsDisplay = true
    }

    // Scrolling and pinching belong to the pages below.
    override func scrollWheel(with event: NSEvent) { view.documentView?.enclosingScrollView?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { view.scaleFactor *= 1 + event.magnification }

    // MARK: Pointer

    private func place(_ point: NSPoint, on page: PDFPage) -> NSPoint { view.convert(view.convert(point, from: self), to: page) }
    private func screen(_ rect: NSRect, on page: PDFPage) -> NSRect { convert(view.convert(rect, from: page), from: view) }

    override func mouseDown(with event: NSEvent) {
        finishTyping()
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard let page = view.page(for: view.convert(point, from: self), nearest: true) else { return }
        start = (point, page)
        points = [point]
        dragged = nil
        switch viewer.tool {
        case .select:
            selected = annotation(at: point)
            if event.clickCount == 2, let selected, ["FreeText", "Text"].contains(selected.annotation.type ?? "") {
                type(into: selected.annotation, on: selected.page, isNew: false)
            }
        case .eraser:
            if let hit = annotation(at: point) { viewer.remove([hit]) }
        case .highlight, .underline, .strikethrough:
            view.clearSelection()
        default: break
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = convert(event.locationInWindow, from: nil)
        switch viewer.tool {
        case .select:
            guard let selected, !["Highlight", "Underline", "StrikeOut", "Squiggly"].contains(selected.annotation.type ?? "") else { return }
            let (from, to) = (place(start.point, on: selected.page), place(point, on: selected.page))
            dragged = selected.annotation.bounds.offsetBy(dx: to.x - from.x, dy: to.y - from.y)
        case .eraser:
            if let hit = annotation(at: point) { viewer.remove([hit]) }
        case .highlight, .underline, .strikethrough:
            guard let page = view.page(for: view.convert(point, from: self), nearest: true) else { return }
            view.currentSelection = view.document?.selection(from: start.page, at: place(start.point, on: start.page), to: page, at: place(point, on: page))
        case .pen: points.append(point)
        default: points = [start.point, point]
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            start = nil
            points = []
            dragged = nil
            needsDisplay = true
        }
        guard let start else { return }
        let tool = viewer.tool
        let color = PDFViewer.inkColors[viewer.inkColor].1
        let places = points.map { place($0, on: start.page) }
        switch tool {
        case .select:
            if let selected, let dragged { viewer.move(selected.annotation, to: dragged) }
        case .highlight, .underline, .strikethrough:
            viewer.mark(tool)
        case .pen where places.count > 1:
            let bounds = Self.enclosing(places).insetBy(dx: -viewer.width, dy: -viewer.width)
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: NSPoint(x: places[0].x - bounds.minX, y: places[0].y - bounds.minY))
            places.dropFirst().forEach { path.line(to: NSPoint(x: $0.x - bounds.minX, y: $0.y - bounds.minY)) }
            let annotation = shape(.ink, bounds, color)
            annotation.add(path)
            viewer.add([(annotation, start.page)], named: tool.title)
        case .rectangle, .oval:
            let bounds = Self.enclosing(places)
            guard bounds.width > 3, bounds.height > 3 else { return }
            viewer.add([(shape(tool == .rectangle ? .square : .circle, bounds, color), start.page)], named: tool.title)
        case .line, .arrow:
            guard places.count == 2, hypot(places[1].x - places[0].x, places[1].y - places[0].y) > 3 else { return }
            let bounds = Self.enclosing(places).insetBy(dx: -4 * viewer.width, dy: -4 * viewer.width)
            let annotation = shape(.line, bounds, color)
            annotation.startPoint = NSPoint(x: places[0].x - bounds.minX, y: places[0].y - bounds.minY)
            annotation.endPoint = NSPoint(x: places[1].x - bounds.minX, y: places[1].y - bounds.minY)
            if tool == .arrow { annotation.endLineStyle = .closedArrow }
            viewer.add([(annotation, start.page)], named: tool.title)
        case .text:
            var bounds = Self.enclosing(places)
            if bounds.width < 40 { bounds = NSRect(x: places[0].x, y: places[0].y - 20, width: 180, height: 22) }
            let annotation = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
            MarkFile.setStyle(of: annotation, size: 13, color: color)
            type(into: annotation, on: start.page, isNew: true)
        case .note:
            let bounds = NSRect(x: places[0].x - 10, y: places[0].y - 10, width: 20, height: 20)
            let annotation = PDFAnnotation(bounds: bounds, forType: .text, withProperties: nil)
            annotation.color = PDFViewer.markupColors[viewer.markupColor].1
            type(into: annotation, on: start.page, isNew: true)
        default: break
        }
    }

    private func shape(_ type: PDFAnnotationSubtype, _ bounds: NSRect, _ color: NSColor) -> PDFAnnotation {
        let annotation = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
        annotation.color = color
        let border = PDFBorder()
        border.lineWidth = viewer.width
        annotation.border = border
        return annotation
    }

    private static func enclosing(_ points: [NSPoint]) -> NSRect {
        let (x, y) = (points.map(\.x), points.map(\.y))
        return NSRect(x: x.min() ?? 0, y: y.min() ?? 0, width: (x.max() ?? 0) - (x.min() ?? 0), height: (y.max() ?? 0) - (y.min() ?? 0))
    }

    // MARK: Text

    private func type(into annotation: PDFAnnotation, on page: PDFPage, isNew: Bool) {
        var frame = screen(annotation.bounds, on: page)
        if annotation.type == "Text" { frame = NSRect(x: frame.maxX + 4, y: frame.minY - 2, width: 220, height: 24) }
        frame.size = NSSize(width: max(frame.width, 160), height: max(frame.height, 24))
        let field = NSTextField(string: annotation.contents ?? "")
        field.frame = frame
        field.placeholderString = annotation.type == "Text" ? "Note" : "Text"
        field.delegate = self
        addSubview(field)
        typing = (field, annotation, page, isNew)
        window?.makeFirstResponder(field)
    }

    func finishTyping() {
        guard let (field, annotation, page, isNew) = typing else { return }
        typing = nil
        let text = field.stringValue
        field.removeFromSuperview()
        if isNew {
            guard !text.isEmpty else { return }
            annotation.contents = text
            viewer.add([(annotation, page)], named: annotation.type == "Text" ? "Note" : "Text Box")
        } else if text.isEmpty {
            viewer.remove([(annotation, page)])
        } else {
            viewer.setText(text, of: annotation)
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) { finishTyping() }

    // MARK: Keys

    /// Delete removes the chosen mark; Escape puts the tool down.
    func handle(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 51, 117:
            guard let selected else { return false }
            viewer.remove([selected])
        case 53:
            if viewer.tool == .select, selected == nil { return false }
            selected = nil
            viewer.choose(.select)
            needsDisplay = true
        default: return false
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if !handle(event) { view.keyDown(with: event) }
    }

    // The layer holds the keyboard after a click, but the text to copy is in the pages beside it.
    @objc func copy(_ sender: Any?) { view.copy(sender) }
    override func selectAll(_ sender: Any?) { view.selectAll(sender) }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        if let selected {
            Theme.accent.setStroke()
            let outline = NSBezierPath(rect: screen(dragged ?? selected.annotation.bounds, on: selected.page).insetBy(dx: -3, dy: -3))
            outline.lineWidth = 1.5
            outline.setLineDash([4, 3], count: 2, phase: 0)
            outline.stroke()
        }
        guard points.count > 1, let first = points.first, let last = points.last else { return }
        let path = NSBezierPath()
        switch viewer.tool {
        case .pen:
            path.move(to: first)
            points.dropFirst().forEach(path.line(to:))
        case .rectangle, .text: path.appendRect(Self.enclosing(points))
        case .oval: path.appendOval(in: Self.enclosing(points))
        case .line, .arrow:
            path.move(to: first)
            path.line(to: last)
        default: return
        }
        PDFViewer.inkColors[viewer.inkColor].1.setStroke()
        path.lineWidth = max(1, viewer.width * view.scaleFactor)
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }
}

/// Puts a document's PDF in the window. Each document keeps its own pane, with its place and history.
/// The tools above the pages.
struct PDFToolbar: View {
    @Bindable var viewer: PDFViewer
    @FocusState private var isSearching: Bool

    /// How much of the tools stands in the row; the rest folds into menus when the window is narrow.
    private enum Room: CaseIterable { case all, drawingFolded, toolsFolded }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Room.allCases, id: \.self) { row($0) }
        }
        .frame(height: 34)
        .onChange(of: viewer.searchRequests) { isSearching = true }
    }

    private func row(_ room: Room) -> some View {
        HStack(spacing: 2) {
            button("rectangle.stack", "Page Thumbnails", isOn: viewer.showsThumbnails) { viewer.showsThumbnails.toggle() }
                .disabled(viewer.pageCount < 2)
            divider
            Group {
                let shown: [PDFViewer.Tool] = switch room {
                case .all: PDFViewer.Tool.allCases
                case .drawingFolded: [.select, .highlight, .underline, .strikethrough]
                case .toolsFolded: [.select]
                }
                ForEach(shown) { tool in
                    button(tool.symbol, tool.title, help: tool.help, isOn: viewer.tool == tool) { viewer.choose(tool) }
                    if tool == .select || tool == .strikethrough { divider }
                }
                if room != .all { toolMenu(PDFViewer.Tool.allCases.filter { !shown.contains($0) }) }
                divider
                if room == .all { colorMenu } else { foldedColors }
                widthMenu
                divider
                button("arrow.uturn.backward", "Undo") { viewer.undo() }.disabled(!viewer.canUndo)
                button("arrow.uturn.forward", "Redo") { viewer.redo() }.disabled(!viewer.canRedo)
            }
            .disabled(viewer.isProtected)
            if viewer.isProtected {
                Text("Protected PDF: read only").font(.system(size: 11)).foregroundStyle(Paint.secondary).padding(.leading, 8)
            }
            divider
            button("moon", "Dark Pages", help: "Show the pages light on dark (⌥⌘I). The file does not change", isOn: Preferences.shared.pdfDark) { viewer.toggleDark() }
            Spacer(minLength: 8)
            search
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
    }

    /// The tools that found no room, under the one in use.
    private func toolMenu(_ tools: [PDFViewer.Tool]) -> some View {
        let current = tools.first { $0 == viewer.tool }
        return Menu {
            ForEach(tools) { tool in
                Toggle(isOn: Binding { viewer.tool == tool } set: { _ in viewer.choose(tool) }) { Label(tool.title, systemImage: tool.symbol) }
            }
        } label: {
            Image(systemName: current?.symbol ?? "pencil.tip.crop.circle").font(.system(size: 13)).frame(width: 26, height: 24)
                .foregroundStyle(current == nil ? Paint.secondary : Paint.accent)
                .background(current == nil ? .clear : Paint.selected, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
                .modifier(HoverLift(plate: true))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More tools")
        .accessibilityLabel(current?.title ?? "More tools")
    }

    private var foldedColors: some View {
        let colors = usesMarkupColors ? PDFViewer.markupColors : PDFViewer.inkColors
        let chosen = usesMarkupColors ? viewer.markupColor : viewer.inkColor
        return Menu {
            ForEach(Array(colors.enumerated()), id: \.offset) { index, color in
                Toggle(color.0, isOn: Binding { index == chosen } set: { _ in
                    if usesMarkupColors { viewer.markupColor = index } else { viewer.inkColor = index }
                })
            }
        } label: {
            Circle().fill(Color(nsColor: colors[chosen].1)).frame(width: 14, height: 14)
                .overlay { Circle().strokeBorder(Paint.strongBorder) }
                .frame(width: 26, height: 24).contentShape(.rect)
                .modifier(HoverLift(plate: true))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Color")
        .accessibilityLabel("Color, \(colors[chosen].0)")
    }

    private var divider: some View { Paint.border.frame(width: 1, height: 16).padding(.horizontal, 5) }

    private func button(_ symbol: String, _ title: String, help: String? = nil, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13)).frame(width: 26, height: 24)
                .foregroundStyle(isOn ? Paint.accent : Paint.secondary)
                .background(isOn ? Paint.selected : .clear, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
                .modifier(HoverLift(plate: true))
        }
        .help(help ?? title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// Marking and drawing keep their own colors: a yellow highlighter and a red pen.
    private var usesMarkupColors: Bool { viewer.tool == .highlight || viewer.tool == .note || viewer.tool == .select }

    private var colorMenu: some View {
        let colors = usesMarkupColors ? PDFViewer.markupColors : PDFViewer.inkColors
        let chosen = usesMarkupColors ? viewer.markupColor : viewer.inkColor
        return HStack(spacing: 5) {
            ForEach(Array(colors.enumerated()), id: \.offset) { index, color in
                Button {
                    if usesMarkupColors { viewer.markupColor = index } else { viewer.inkColor = index }
                } label: {
                    Circle().fill(Color(nsColor: color.1)).frame(width: 14, height: 14)
                        .overlay { Circle().strokeBorder(Paint.strongBorder) }
                        .padding(2)
                        .overlay { if index == chosen { Circle().strokeBorder(Paint.accent, lineWidth: 1.5) } }
                }
                .help(color.0)
                .accessibilityLabel(color.0)
            }
        }
        .padding(.horizontal, 3)
    }

    private var widthMenu: some View {
        Menu {
            Picker("Line Width", selection: $viewer.width) {
                ForEach(PDFViewer.widths, id: \.1) { Text($0.0).tag($0.1) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "lineweight").font(.system(size: 13)).foregroundStyle(Paint.secondary).frame(width: 26, height: 24).contentShape(.rect)
                .modifier(HoverLift(plate: true))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Line width")
        .accessibilityLabel("Line width")
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Paint.tertiary)
            TextField("Search", text: $viewer.query)
                .textFieldStyle(.plain)
                .focused($isSearching)
                .onSubmit {
                    viewer.find(backwards: NSEvent.modifierFlags.contains(.shift))
                    isSearching = true
                }
                .onChange(of: viewer.query) { if viewer.query.isEmpty { viewer.clearSearch() } }
                .onExitCommand {
                    viewer.query = ""
                    isSearching = false
                }
            if let matches = viewer.matches {
                Text("\(matches.current) of \(matches.count)").monospacedDigit().foregroundStyle(Paint.tertiary).fixedSize()
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8)
        .frame(height: 24)
        .frame(minWidth: 90, idealWidth: 130, maxWidth: 210)
        .background(Paint.hover, in: .rect(cornerRadius: 6))
    }
}

/// Under a PDF: where you are and how large it is shown.
struct PDFBar: View {
    let viewer: PDFViewer

    var body: some View {
        HStack(spacing: 10) {
            Button { viewer.go(to: viewer.page - 1) } label: { Image(systemName: "chevron.up").padding(.horizontal, 4).contentShape(.rect) }
                .disabled(viewer.page <= 1).accessibilityLabel("Previous page")
            Text("Page \(viewer.page) of \(viewer.pageCount)").monospacedDigit()
            Button { viewer.go(to: viewer.page + 1) } label: { Image(systemName: "chevron.down").padding(.horizontal, 4).contentShape(.rect) }
                .disabled(viewer.page >= viewer.pageCount).accessibilityLabel("Next page")
            Spacer()
            Menu {
                Button("Zoom to Fit") { viewer.fit() }
                Divider()
                ForEach([0.5, 0.75, 1, 1.5, 2, 4], id: \.self) { scale in
                    Button("\(Int(scale * 100))%") { viewer.zoom(to: scale) }
                }
            } label: {
                Text(viewer.zoom, format: .percent.precision(.fractionLength(0))).monospacedDigit().padding(.horizontal, 6).frame(height: 20).contentShape(.rect)
                    .modifier(HoverLift(plate: true))
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Zoom: ⌘+ and ⌘−, or pinch. ⌘0 fits")
        }
        .buttonStyle(.plain)
        .font(.system(size: 11))
        .foregroundStyle(Paint.secondary)
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: 30)
    }
}

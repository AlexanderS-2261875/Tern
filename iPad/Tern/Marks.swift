import Observation
import PDFKit
import TernInk
import UIKit

/// The marks of the Mac app on the iPad: highlights, shapes, text boxes and notes. Handwriting is PencilKit's.
@Observable
final class Marks {
    enum Tool: String, CaseIterable, Identifiable {
        case write, select, highlight, underline, strikethrough, rectangle, oval, line, arrow, text, note, eraser
        var id: String { rawValue }

        var title: String {
            switch self {
            case .write: "Write"
            case .select: "Select"
            case .highlight: "Highlight"
            case .underline: "Underline"
            case .strikethrough: "Strike Through"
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
            case .write: "pencil.tip.crop.circle"
            case .select: "cursorarrow"
            case .highlight: "highlighter"
            case .underline: "underline"
            case .strikethrough: "strikethrough"
            case .rectangle: "rectangle"
            case .oval: "circle"
            case .line: "line.diagonal"
            case .arrow: "arrow.up.right"
            case .text: "character.textbox"
            case .note: "note.text"
            case .eraser: "eraser"
            }
        }

        var isMarkup: Bool { self == .highlight || self == .underline || self == .strikethrough }
        /// Notes and highlights are light, all else is drawn in a stronger color.
        var usesMarkupColors: Bool { self == .highlight || self == .note }
        var hasWidth: Bool { [.rectangle, .oval, .line, .arrow].contains(self) }
    }

    /// The same as on the Mac.
    static let markupColors: [(name: String, color: UIColor)] = [
        ("Yellow", UIColor(red: 1, green: 0.85, blue: 0.2, alpha: 1)), ("Green", UIColor(red: 0.45, green: 0.85, blue: 0.35, alpha: 1)),
        ("Blue", UIColor(red: 0.35, green: 0.7, blue: 1, alpha: 1)), ("Pink", UIColor(red: 1, green: 0.45, blue: 0.65, alpha: 1)),
        ("Purple", UIColor(red: 0.7, green: 0.5, blue: 1, alpha: 1)),
    ]
    static let inkColors: [(name: String, color: UIColor)] = [
        ("Red", UIColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1)), ("Blue", UIColor(red: 0.15, green: 0.4, blue: 0.9, alpha: 1)),
        ("Green", UIColor(red: 0.1, green: 0.6, blue: 0.3, alpha: 1)), ("Orange", UIColor(red: 0.95, green: 0.55, blue: 0.1, alpha: 1)),
        ("Black", UIColor(red: 0, green: 0, blue: 0, alpha: 1)),
    ]
    static let widths: [(name: String, width: CGFloat)] = [("Thin", 1), ("Medium", 2.5), ("Thick", 5)]

    struct Mark {
        let annotation: PDFAnnotation
        let page: PDFPage
    }

    /// A text box or note whose text is being written.
    struct Typing: Identifiable {
        let id = UUID()
        let mark: Mark
        let isNew: Bool
        var isNote: Bool { mark.annotation.type == "Text" }
    }

    private(set) var tool = Tool.write
    var markupColor = 0
    var inkColor = 0
    var width: CGFloat = 2.5
    private(set) var selected: Mark?
    var typing: Typing?

    @ObservationIgnored private unowned let reader: Reader
    /// Names of the marks the file has, by page.
    @ObservationIgnored private var saved: [Int: Set<String>] = [:]
    /// Names as they were found. What a mark looks like can change, and its name with it.
    @ObservationIgnored private var names: [ObjectIdentifier: String] = [:]
    @ObservationIgnored private(set) var isTouched = false

    init(reader: Reader) { self.reader = reader }

    // MARK: Tools

    func choose(_ new: Tool) {
        guard !reader.isProtected || new == .select else { return }
        // Text that is already selected is marked at once.
        if new.isMarkup, reader.controller.selection?.string?.isEmpty == false { return mark(new) }
        select(nil)
        tool = new
        reader.controller.toolChanged()
    }

    func select(_ mark: Mark?) {
        if mark?.annotation !== selected?.annotation { selected = mark }
        reader.controller.showSelection()
    }

    // MARK: The file

    func load(_ document: PDFDocument) {
        (saved, names, selected, typing, isTouched) = ([:], [:], nil, nil, false)
        if reader.isProtected { tool = .select }
        for index in 0..<document.pageCount {
            for annotation in document.page(at: index)?.annotations ?? [] where MarkFile.isMark(annotation) {
                let name = MarkFile.id(of: annotation)
                names[ObjectIdentifier(annotation)] = name
                saved[index, default: []].insert(name)
            }
        }
    }

    private func name(of annotation: PDFAnnotation) -> String { names[ObjectIdentifier(annotation)] ?? MarkFile.id(of: annotation) }

    /// What to change in the file, and the names it has after that.
    func takeChanges(of document: PDFDocument) -> (changes: MarkFile.Changes, names: [Int: Set<String>]) {
        guard isTouched else { return (.init(), saved) }
        isTouched = false
        var (removed, added, now): (Set<String>, [Int: [PDFAnnotation]], [Int: Set<String>]) = ([], [:], [:])
        for index in 0..<document.pageCount {
            let before = saved[index] ?? []
            var here: Set<String> = []
            for annotation in document.page(at: index)?.annotations ?? [] where MarkFile.isMark(annotation) {
                let name = name(of: annotation)
                here.insert(name)
                if !before.contains(name) { added[index, default: []].append(annotation) }
            }
            removed.formUnion(before.subtracting(here))
            if !here.isEmpty { now[index] = here }
        }
        return (.init(removed: removed, adding: added), now)
    }

    func didSave(_ names: [Int: Set<String>]) { saved = names }
    func saveFailed() { isTouched = true }

    // MARK: Changes

    /// Marks the selected text, one annotation on each page it reaches.
    func mark(_ kind: Tool) {
        guard !reader.isProtected, kind.isMarkup, let selection = reader.controller.selection else { return }
        var rects: [(page: PDFPage, lines: [CGRect])] = []
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let bounds = line.bounds(for: page)
                guard bounds.width > 0.5 else { continue }
                if let index = rects.firstIndex(where: { $0.page === page }) { rects[index].lines.append(bounds) } else { rects.append((page, [bounds])) }
            }
        }
        let color = kind == .highlight ? Self.markupColors[markupColor].color : Self.inkColors[inkColor].color
        let added = rects.map { page, lines in
            let bounds = lines.dropFirst().reduce(lines[0]) { $0.union($1) }
            let annotation = PDFAnnotation(bounds: bounds, forType: kind == .highlight ? .highlight : kind == .underline ? .underline : .strikeOut, withProperties: nil)
            annotation.color = color
            // Corners of each line, from the annotation's own origin: top left, top right, bottom left, bottom right.
            annotation.quadrilateralPoints = lines.flatMap { line in
                let r = line.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
                return [CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY)].map { NSValue(cgPoint: $0) }
            }
            return Mark(annotation: annotation, page: page)
        }
        reader.controller.clearSelection()
        add(added)
    }

    /// A shape from one corner or end to the other, in the page's own measure.
    func addShape(_ kind: Tool, from start: CGPoint, to end: CGPoint, on page: PDFPage) {
        let box = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        let annotation: PDFAnnotation
        switch kind {
        case .rectangle, .oval:
            guard box.width > 3, box.height > 3 else { return }
            annotation = PDFAnnotation(bounds: box, forType: kind == .rectangle ? .square : .circle, withProperties: nil)
        case .line, .arrow:
            guard hypot(box.width, box.height) > 3 else { return }
            let bounds = box.insetBy(dx: -4 * width, dy: -4 * width)
            annotation = PDFAnnotation(bounds: bounds, forType: .line, withProperties: nil)
            annotation.startPoint = CGPoint(x: start.x - bounds.minX, y: start.y - bounds.minY)
            annotation.endPoint = CGPoint(x: end.x - bounds.minX, y: end.y - bounds.minY)
            if kind == .arrow { annotation.endLineStyle = .closedArrow }
        case .text:
            let bounds = box.width < 40 ? CGRect(x: start.x, y: start.y - 20, width: 200, height: 22) : box
            annotation = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
            MarkFile.setStyle(of: annotation, size: 13, color: Self.inkColors[inkColor].color)
            return typing = Typing(mark: Mark(annotation: annotation, page: page), isNew: true)
        case .note:
            annotation = PDFAnnotation(bounds: CGRect(x: start.x - 10, y: start.y - 10, width: 20, height: 20), forType: .text, withProperties: nil)
            annotation.color = Self.markupColors[markupColor].color
            return typing = Typing(mark: Mark(annotation: annotation, page: page), isNew: true)
        default: return
        }
        annotation.color = Self.inkColors[inkColor].color
        let border = PDFBorder()
        border.lineWidth = width
        annotation.border = border
        add([Mark(annotation: annotation, page: page)])
    }

    func editSelected() {
        guard let selected, canEdit(selected) else { return }
        typing = Typing(mark: selected, isNew: false)
    }

    func canEdit(_ mark: Mark) -> Bool { ["FreeText", "Text"].contains(mark.annotation.type ?? "") && MarkFile.canChange(mark.annotation) }

    func finishTyping(_ typing: Typing, _ text: String) {
        self.typing = nil
        let (annotation, text) = (typing.mark.annotation, text.trimmingCharacters(in: .whitespacesAndNewlines))
        if text.isEmpty { return typing.isNew ? () : remove([typing.mark]) }
        if typing.isNew {
            annotation.contents = text
            if !typing.isNote { annotation.bounds = fitting(annotation, text) }
            add([typing.mark])
        } else if text != annotation.contents {
            change(typing.mark, text: text, bounds: typing.isNote ? annotation.bounds : fitting(annotation, text))
        }
    }

    /// Room for all of the text, growing down from the top.
    private func fitting(_ box: PDFAnnotation, _ text: String) -> CGRect {
        let old = box.bounds
        let needed = (text as NSString).boundingRect(with: CGSize(width: old.width - 8, height: 5000), options: [.usesLineFragmentOrigin], attributes: [.font: box.font ?? .systemFont(ofSize: 13)], context: nil)
        let height = max(old.height, needed.height.rounded(.up) + 8)
        return CGRect(x: old.minX, y: old.maxY - height, width: old.width, height: height)
    }

    func move(_ mark: Mark, to bounds: CGRect) {
        guard bounds != mark.annotation.bounds, MarkFile.canChange(mark.annotation) else { return }
        change(mark, text: mark.annotation.contents, bounds: bounds)
    }

    private func change(_ mark: Mark, text: String?, bounds: CGRect) {
        let (oldText, oldBounds) = (mark.annotation.contents, mark.annotation.bounds)
        mark.annotation.contents = text
        mark.annotation.bounds = bounds
        // The one in the file is replaced by this.
        names[ObjectIdentifier(mark.annotation)] = MarkFile.rename(mark.annotation)
        reader.undoManager.registerUndo(withTarget: self) { $0.change(mark, text: oldText, bounds: oldBounds) }
        changed([mark])
    }

    private func add(_ marks: [Mark]) {
        guard !marks.isEmpty else { return }
        for mark in marks {
            if names[ObjectIdentifier(mark.annotation)] == nil { names[ObjectIdentifier(mark.annotation)] = MarkFile.rename(mark.annotation) }
            mark.page.addAnnotation(mark.annotation)
        }
        reader.undoManager.registerUndo(withTarget: self) { $0.remove(marks) }
        changed(marks)
    }

    func remove(_ marks: [Mark]) {
        guard !marks.isEmpty else { return }
        for mark in marks { mark.page.removeAnnotation(mark.annotation) }
        if let selected, marks.contains(where: { $0.annotation === selected.annotation }) { self.selected = nil }
        reader.undoManager.registerUndo(withTarget: self) { $0.add(marks) }
        changed(marks)
    }

    private func changed(_ marks: [Mark]) {
        isTouched = true
        reader.controller.redraw(marks.map(\.page))
        reader.marksChanged()
    }
}

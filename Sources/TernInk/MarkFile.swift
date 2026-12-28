import Foundation
import PDFKit
#if os(macOS)
public typealias InkColor = NSColor
private typealias InkFont = NSFont
#else
public typealias InkColor = UIColor
private typealias InkFont = UIFont
#endif

/// Highlights, shapes, text boxes and notes in a PDF: ordinary annotations, whoever made them.
public enum MarkFile {
    /// Links, form fields and pop-ups are not marks.
    public static let kinds: Set = ["Highlight", "Underline", "StrikeOut", "Squiggly", "Ink", "Square", "Circle", "Line", "FreeText", "Text", "Stamp"]

    public static func isMark(_ annotation: PDFAnnotation) -> Bool {
        kinds.contains(annotation.type ?? "") && annotation.value(forAnnotationKey: InkFile.key) == nil
    }

    /// PDFKit does not keep the usual /NM when it writes a file.
    private static let key = PDFAnnotationKey(rawValue: "/TernMark")

    /// The name a mark has in the file, or else what it looks like, to find the same one again in a newer version.
    public static func id(of annotation: PDFAnnotation) -> String {
        if let name = annotation.value(forAnnotationKey: key) as? String, !name.isEmpty { return name }
        let b = annotation.bounds
        let place = [b.minX, b.minY, b.width, b.height].map { String(Int(($0 * 10).rounded())) }.joined(separator: ",")
        return "\(annotation.type ?? "")|\(place)|\(annotation.contents ?? "")"
    }

    /// Gives a new or changed mark a name of its own.
    @discardableResult public static func rename(_ annotation: PDFAnnotation) -> String {
        let name = UUID().uuidString
        annotation.setValue(name, forAnnotationKey: key)
        return name
    }

    // MARK: Text boxes

    private static let styleKey = PDFAnnotationKey(rawValue: "/TernText")

    /// Sets how a text box looks, and keeps it beside the text: PDFKit forgets the font and its color when it reads a file.
    public static func setStyle(of box: PDFAnnotation, size: CGFloat, color: InkColor) {
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        #if os(macOS)
        (color.usingColorSpace(.sRGB) ?? .black).getRed(&r, green: &g, blue: &b, alpha: &a)
        #else
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        box.setValue([size, r, g, b].map { String(format: "%.3f", $0) }.joined(separator: " "), forAnnotationKey: styleKey)
        restoreStyle(of: box)
    }

    /// Whether the style was there to restore.
    @discardableResult static func restoreStyle(of box: PDFAnnotation) -> Bool {
        let numbers = (box.value(forAnnotationKey: styleKey) as? String)?.split(separator: " ").compactMap { Double($0) } ?? []
        guard numbers.count == 4, (4...200).contains(numbers[0]) else { return false }
        // One that every PDF reader has. The system font has no name a PDF knows, and turns into Times.
        box.font = InkFont(name: "Helvetica", size: numbers[0])
        #if os(macOS)
        box.fontColor = NSColor(srgbRed: numbers[1], green: numbers[2], blue: numbers[3], alpha: 1)
        #else
        box.fontColor = UIColor(red: numbers[1], green: numbers[2], blue: numbers[3], alpha: 1)
        #endif
        box.color = .clear
        return true
    }

    /// Marks that can be moved or written again and still look the same. Others can only be taken away.
    public static func canChange(_ annotation: PDFAnnotation) -> Bool {
        switch annotation.type {
        case "Square", "Circle", "Line", "Text": true
        case "FreeText": restoreStyle(of: annotation)
        default: false
        }
    }

    /// The window with a note's text, which the iPad's PDFKit writes beside every note. Reading a file gives no way
    /// from the one to the other, but they hold the same text and are close together.
    public static func popup(of note: PDFAnnotation, on page: PDFPage) -> PDFAnnotation? {
        guard note.type == "Text", let text = note.contents, !text.isEmpty else { return nil }
        func distance(_ popup: PDFAnnotation) -> CGFloat { hypot(popup.bounds.minX - note.bounds.maxX, popup.bounds.minY - note.bounds.maxY) }
        return page.annotations.filter { $0.type == "Popup" && $0.contents == text }.min { distance($0) < distance($1) }
    }

    /// Not `copy()`: PDFKit leaves what that makes out of the file, without a word.
    static func duplicate(_ annotation: PDFAnnotation) -> PDFAnnotation {
        var properties = annotation.annotationKeyValues
        // These belong to the file it came from; its look is drawn anew.
        for name in ["/P", "/Parent", "/Popup", "/AP"] { properties[name] = nil }
        let result = PDFAnnotation(bounds: annotation.bounds, forType: PDFAnnotationSubtype(rawValue: "/" + (annotation.type ?? "")), withProperties: properties)
        if annotation.type == "FreeText" { restoreStyle(of: result) }
        return result
    }

    /// Marks to take out of a file and to put in, by page number from zero. The added ones are copies nothing else uses.
    public struct Changes: @unchecked Sendable {
        public var removed: Set<String>
        public var added: [Int: [PDFAnnotation]]
        public var isEmpty: Bool { removed.isEmpty && added.isEmpty }

        public init(removed: Set<String> = [], adding: [Int: [PDFAnnotation]] = [:]) {
            self.removed = removed
            added = adding.mapValues { $0.map(MarkFile.duplicate) }
        }
    }

    static func apply(_ changes: Changes, to document: PDFDocument) {
        guard !changes.isEmpty else { return }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            var known: Set<String> = []
            for annotation in page.annotations where isMark(annotation) {
                let id = id(of: annotation)
                if changes.removed.contains(id) {
                    if let popup = popup(of: annotation, on: page) { page.removeAnnotation(popup) }
                    page.removeAnnotation(annotation)
                } else {
                    known.insert(id)
                }
            }
            for annotation in changes.added[index] ?? [] where !known.contains(id(of: annotation)) { page.addAnnotation(annotation) }
        }
    }
}

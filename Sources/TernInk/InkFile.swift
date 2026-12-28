import Foundation
import PDFKit

/// Handwriting in a PDF. Every stroke is an ink annotation of its own, so any reader shows it and can remove it,
/// with the pressure of the Pencil kept beside it for writing on.
public enum InkFile {
    public enum Failure: LocalizedError {
        case unreadable, locked, unwritable

        public var errorDescription: String? {
            switch self {
            case .unreadable: "This PDF could not be read."
            case .locked: "This PDF is protected, so it can only be read."
            case .unwritable: "The handwriting could not be put into this PDF."
            }
        }
    }

    static let key = PDFAnnotationKey(rawValue: "/TernInk")

    /// Tells how a stroke was drawn into the file. Before the second way, pens came out much thicker than on the iPad.
    static let look = PDFAnnotationKey(rawValue: "/TernLook")
    static let currentLook = "2"

    private static func isOutdated(_ annotation: PDFAnnotation) -> Bool { annotation.value(forAnnotationKey: look) as? String != currentLook }

    /// The PDF with its older strokes drawn as they look on the iPad, or nothing when there are none.
    public static func redrawn(_ document: PDFDocument) -> Data? {
        guard !document.isEncrypted, !document.isLocked,
              (0..<document.pageCount).contains(where: { document.page(at: $0)?.annotations.contains { $0.type == "Ink" && isOutdated($0) && stroke($0) != nil } == true }),
              let data = document.dataRepresentation() else { return nil }
        return try? self.data(data, removing: [], adding: [:])
    }

    /// The strokes on each page, by page number from zero.
    public static func strokes(in document: PDFDocument) -> [Int: [InkStroke]] {
        var result: [Int: [InkStroke]] = [:]
        for index in 0..<document.pageCount {
            let found = document.page(at: index)?.annotations.compactMap(stroke) ?? []
            if !found.isEmpty { result[index] = found }
        }
        return result
    }

    /// Takes the strokes off the pages, for a canvas to show them instead.
    public static func lift(from document: PDFDocument) -> [Int: [InkStroke]] {
        let strokes = strokes(in: document)
        for index in strokes.keys {
            guard let page = document.page(at: index) else { continue }
            for annotation in page.annotations where stroke(annotation) != nil { page.removeAnnotation(annotation) }
        }
        return strokes
    }

    /// The same PDF with some strokes less and some more. Everything else in it stays, whoever put it there.
    public static func data(_ data: Data, removing removed: Set<UUID>, adding added: [Int: [InkStroke]], marks: MarkFile.Changes = .init()) throws -> Data {
        guard let document = PDFDocument(data: data) else { throw Failure.unreadable }
        guard !document.isEncrypted else { throw Failure.locked }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            var known: Set<UUID> = []
            for annotation in page.annotations {
                guard let stroke = stroke(annotation) else { continue }
                if removed.contains(stroke.id) {
                    page.removeAnnotation(annotation)
                    continue
                }
                known.insert(stroke.id)
                if isOutdated(annotation) {
                    page.removeAnnotation(annotation)
                    page.addAnnotation(InkAnnotation(stroke))
                }
            }
            for stroke in added[index] ?? [] where !known.contains(stroke.id) { page.addAnnotation(InkAnnotation(stroke)) }
        }
        MarkFile.apply(marks, to: document)
        guard added.keys.allSatisfy({ $0 < document.pageCount }), marks.added.keys.allSatisfy({ $0 < document.pageCount }), let result = document.dataRepresentation() else { throw Failure.unwritable }
        return result
    }

    private static func stroke(_ annotation: PDFAnnotation) -> InkStroke? {
        guard annotation.type == "Ink", let text = annotation.value(forAnnotationKey: key) as? String, let stroke = InkStroke(encoded: text) else { return nil }
        // Kept from the annotation's corner, so a stroke moved on the Mac is found where it went.
        return stroke.offset(x: annotation.bounds.minX, y: annotation.bounds.minY)
    }
}

/// PDFKit asks this to draw itself when the file is written, which is how the varying width gets into the PDF.
private final class InkAnnotation: PDFAnnotation {
    private let ink: InkStroke

    init(_ stroke: InkStroke) {
        ink = stroke
        let bounds = stroke.bounds
        super.init(bounds: bounds, forType: .ink, withProperties: nil)
        let local = stroke.offset(x: -bounds.minX, y: -bounds.minY)
        #if os(macOS)
        color = NSColor(srgbRed: CGFloat(ink.color[0]), green: CGFloat(ink.color[1]), blue: CGFloat(ink.color[2]), alpha: CGFloat(ink.color[3]))
        let path = NSBezierPath()
        let places = local.outline.map(\.location)
        path.move(to: places[0])
        places.dropFirst().forEach { path.line(to: $0) }
        #else
        color = UIColor(red: CGFloat(ink.color[0]), green: CGFloat(ink.color[1]), blue: CGFloat(ink.color[2]), alpha: CGFloat(ink.color[3]))
        let path = UIBezierPath()
        let places = local.outline.map(\.location)
        path.move(to: places[0])
        places.dropFirst().forEach { path.addLine(to: $0) }
        #endif
        add(path)
        let border = PDFBorder()
        border.lineWidth = stroke.averageWidth
        self.border = border
        setValue(local.encoded, forAnnotationKey: InkFile.key)
        setValue(InkFile.currentLook, forAnnotationKey: InkFile.look)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(with box: PDFDisplayBox, in context: CGContext) { ink.draw(in: context) }
}

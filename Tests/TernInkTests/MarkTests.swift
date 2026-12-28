import AppKit
import PDFKit
import Testing
@testable import TernInk

private func blank() -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 300, height: 400)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    for _ in 0..<2 { context.beginPDFPage(nil); context.endPDFPage() }
    context.closePDF()
    return data as Data
}

private func mark(_ type: PDFAnnotationSubtype, _ y: CGFloat = 100, named: Bool = true) -> PDFAnnotation {
    let annotation = PDFAnnotation(bounds: CGRect(x: 20, y: y, width: 120, height: 14), forType: type, withProperties: nil)
    annotation.color = NSColor(srgbRed: 1, green: 0.8, blue: 0.2, alpha: 1)
    if named { MarkFile.rename(annotation) }
    return annotation
}

/// Annotations go with their document, so these are kept.
nonisolated(unsafe) private var open: [PDFDocument] = []
private let lock = NSLock()

private func marks(_ data: Data, _ page: Int = 0) -> [PDFAnnotation] {
    let document = PDFDocument(data: data)!
    lock.withLock { open.append(document) }
    return document.page(at: page)!.annotations.filter(MarkFile.isMark)
}

@Test func marksSurviveTheFileWithTheirNames() throws {
    let highlight = mark(.highlight)
    highlight.quadrilateralPoints = [NSPoint(x: 0, y: 14), NSPoint(x: 120, y: 14), .zero, NSPoint(x: 120, y: 0)].map(NSValue.init(point:))
    let arrow = mark(.line, 200)
    (arrow.startPoint, arrow.endPoint, arrow.endLineStyle) = (NSPoint(x: 5, y: 2), NSPoint(x: 90, y: 12), .closedArrow)
    arrow.border = PDFBorder()
    arrow.border?.lineWidth = 5
    let text = mark(.freeText, 300)
    MarkFile.setStyle(of: text, size: 15, color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    text.contents = "é = mc²"
    let data = try InkFile.data(blank(), removing: [], adding: [:], marks: .init(adding: [1: [highlight, arrow, text]]))
    let read = marks(data, 1)
    #expect(marks(data).isEmpty)
    #expect(read.map(MarkFile.id) == [highlight, arrow, text].map(MarkFile.id))
    #expect(read.map(\.bounds) == [highlight, arrow, text].map(\.bounds))
    #expect(read[0].quadrilateralPoints?.map(\.pointValue) == highlight.quadrilateralPoints?.map(\.pointValue))
    #expect(abs((read[0].color.usingColorSpace(.sRGB)?.blueComponent ?? 1) - 0.2) < 0.02)
    #expect(MarkFile.canChange(read[2]) && !MarkFile.canChange(read[0]))
    #expect(read[2].font?.pointSize == 15 && (read[2].fontColor?.usingColorSpace(.sRGB)?.redComponent ?? 0) > 0.95)
    #expect(abs(read[1].startPoint.x - 5) < 0.1 && read[1].border?.lineWidth == 5)
    #expect(abs(read[1].endPoint.x - 90) < 0.1 && read[1].endLineStyle == .closedArrow)
    #expect(read[2].contents == "é = mc²")
    // The names are still there once the Mac has saved the file.
    #expect(marks(PDFDocument(data: data)!.dataRepresentation()!, 1).map(MarkFile.id) == read.map(MarkFile.id))
}

@Test func removesMarksMadeElsewhereAndLeavesTheRest() throws {
    let document = PDFDocument(data: blank())!
    let (first, second) = (mark(.highlight, 100, named: false), mark(.square, 200, named: false))
    [first, second].forEach { document.page(at: 0)!.addAnnotation($0) }
    let file = document.dataRepresentation()!
    let id = MarkFile.id(of: marks(file)[0])
    // Meanwhile the Mac adds one and saves.
    let mac = PDFDocument(data: file)!
    mac.page(at: 0)!.addAnnotation(mark(.circle, 300, named: false))
    let result = try InkFile.data(mac.dataRepresentation()!, removing: [], adding: [:], marks: .init(removed: [id]))
    #expect(marks(result).map(\.type) == ["Square", "Circle"])
}

@Test func addsAMarkOnlyOnce() throws {
    let changes = MarkFile.Changes(adding: [0: [mark(.square)]])
    let once = try InkFile.data(blank(), removing: [], adding: [:], marks: changes)
    #expect(marks(try InkFile.data(once, removing: [], adding: [:], marks: changes)).count == 1)
}

@Test func handwritingIsNoMark() throws {
    let stroke = InkStroke(color: SIMD4(0, 0, 0, 1), points: (0...5).map { .init(x: 50 + Float($0) * 10, y: 50, width: 2, height: 2) })
    let data = try InkFile.data(blank(), removing: [], adding: [0: [stroke]], marks: .init(adding: [0: [mark(.underline)]]))
    #expect(marks(data).map(\.type) == ["Underline"])
    #expect(InkFile.strokes(in: PDFDocument(data: data)!)[0]?.count == 1)
}

/// Deleted, saved, and brought back by Undo: also a mark that came from a file.
@Test func aMarkFromAFileCanBePutBack() throws {
    let file = try InkFile.data(blank(), removing: [], adding: [:], marks: .init(adding: [0: [mark(.strikeOut), mark(.freeText, 200)]]))
    let old = marks(file), ids = old.map(MarkFile.id)
    let without = try InkFile.data(file, removing: [], adding: [:], marks: .init(removed: Set(ids)))
    #expect(marks(without).isEmpty)
    let again = marks(try InkFile.data(without, removing: [], adding: [:], marks: .init(adding: [0: old])))
    #expect(again.map(MarkFile.id) == ids && again.map(\.bounds) == old.map(\.bounds))
}

/// A shape from a file, moved on the iPad and saved, looks as it did.
@Test func aMovedShapeKeepsItsLook() throws {
    let shapes = [mark(.square), mark(.circle, 150), mark(.line, 200)]
    for shape in shapes {
        shape.border = PDFBorder()
        shape.border?.lineWidth = 5
    }
    (shapes[2].startPoint, shapes[2].endPoint, shapes[2].endLineStyle) = (NSPoint(x: 5, y: 2), NSPoint(x: 90, y: 12), .closedArrow)
    let file = try InkFile.data(blank(), removing: [], adding: [:], marks: .init(adding: [0: shapes]))
    let read = marks(file), old = read.map(MarkFile.id)
    for shape in read {
        shape.bounds = shape.bounds.offsetBy(dx: 30, dy: 40)
        MarkFile.rename(shape)
    }
    let moved = marks(try InkFile.data(file, removing: [], adding: [:], marks: .init(removed: Set(old), adding: [0: read])))
    #expect(moved.count == 3)
    for (now, before) in zip(moved, shapes) {
        #expect(now.bounds == before.bounds.offsetBy(dx: 30, dy: 40))
        #expect(now.border?.lineWidth == 5)
        #expect(abs((now.color.usingColorSpace(.sRGB)?.blueComponent ?? 1) - 0.2) < 0.02)
    }
    #expect(abs(moved[2].endPoint.x - 90) < 0.1 && abs(moved[2].startPoint.y - 2) < 0.1 && moved[2].endLineStyle == .closedArrow)
}

/// The iPad's PDFKit writes a popup with the same text beside a note. It has to go when the note does.
@Test func aNoteTakesItsPopupAlong() throws {
    let document = PDFDocument(data: blank())!, page = document.page(at: 0)!
    let notes = [mark(.text), mark(.text, 200), mark(.text, 300)]
    for (note, text) in zip(notes, ["same", "same", "other"]) {
        note.contents = text
        let popup = PDFAnnotation(bounds: CGRect(x: note.bounds.maxX, y: note.bounds.maxY + 4, width: 72, height: 36), forType: .popup, withProperties: nil)
        popup.contents = text
        page.addAnnotation(note)
        page.addAnnotation(popup)
    }
    #expect(MarkFile.popup(of: notes[1], on: page)?.bounds.minY == notes[1].bounds.maxY + 4)
    MarkFile.apply(.init(removed: [MarkFile.id(of: notes[1])]), to: document)
    // PDFKit on the Mac adds empty ones of its own while a note is shown, and takes them away itself.
    let left = page.annotations.filter { $0.type == "Popup" && $0.contents != nil }
    #expect(left.map(\.contents) == ["same", "other"])
    #expect(left.map(\.bounds.minY) == [notes[0], notes[2]].map { $0.bounds.maxY + 4 })
    #expect(page.annotations.filter(MarkFile.isMark).count == 2)
}

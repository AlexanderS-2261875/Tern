import AppKit
import PDFKit
import Testing
@testable import TernInk

private func blank() -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 300, height: 400)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    context.beginPDFPage(nil)
    context.endPDFPage()
    context.closePDF()
    return data as Data
}

private func stroke(_ y: Float) -> InkStroke { InkStroke(color: SIMD4(0, 0, 0, 1), points: (0...5).map { .init(x: 50 + Float($0) * 10, y: y, width: 3, height: 3) }) }

private func square(_ y: CGFloat) -> PDFAnnotation {
    let mark = PDFAnnotation(bounds: CGRect(x: 20, y: y, width: 50, height: 14), forType: .square, withProperties: nil)
    MarkFile.rename(mark)
    return mark
}

private func strokes(_ data: Data) -> Set<UUID> { Set(InkFile.strokes(in: PDFDocument(data: data)!).values.joined().map(\.id)) }

private func marks(_ data: Data) -> Set<String> {
    let document = PDFDocument(data: data)!
    return Set(document.page(at: 0)!.annotations.filter(MarkFile.isMark).map(MarkFile.id))
}

/// Writes as the iPad does: into the pages it keeps, with a note of what changed.
private func write(_ data: inout Data, _ draft: inout InkDraft, removing: Set<UUID> = [], adding: [InkStroke] = [], marks: MarkFile.Changes = .init()) throws {
    let added = adding.isEmpty ? [:] : [0: adding]
    data = try InkFile.data(data, removing: removing, adding: added, marks: marks)
    draft.note(removing: removing, adding: added, marks: marks)
}

@Test func theMacsChangesAndTheDraftComeTogether() throws {
    let (old, gone, mac, a, b) = (stroke(50), stroke(80), stroke(110), stroke(140), stroke(170))
    let (oldMark, goneMark, macMark, newMark) = (square(200), square(230), square(260), square(290))
    let file = try InkFile.data(blank(), removing: [], adding: [0: [old, gone]], marks: .init(adding: [0: [oldMark, goneMark]]))
    var (written, draft) = (file, InkDraft(base: InkDraft.hash(file)))
    try write(&written, &draft, adding: [a])
    try write(&written, &draft, removing: [gone.id], adding: [b], marks: .init(removed: [MarkFile.id(of: goneMark)], adding: [0: [newMark]]))
    // Untouched meanwhile: just what was written.
    #expect(try draft.merged(written, into: file) == written)
    let changed = try InkFile.data(file, removing: [old.id], adding: [0: [mac]], marks: .init(adding: [0: [macMark]]))
    let result = try draft.merged(written, into: changed)
    #expect(strokes(result) == [mac.id, a.id, b.id])
    #expect(marks(result) == Set([oldMark, macMark, newMark].map(MarkFile.id)))
    // Once more, as after losing the connection halfway.
    #expect(strokes(try draft.merged(written, into: result)) == [mac.id, a.id, b.id])
}

@Test func aScribbleTakenAwayLeavesNothingToSync() throws {
    let (old, a, mark) = (stroke(50), stroke(80), square(200))
    let file = try InkFile.data(blank(), removing: [], adding: [0: [old]])
    var (written, draft) = (file, InkDraft(base: InkDraft.hash(file)))
    try write(&written, &draft, adding: [a], marks: .init(adding: [0: [mark]]))
    #expect(!draft.isEmpty)
    try write(&written, &draft, removing: [a.id], marks: .init(removed: [MarkFile.id(of: mark)]))
    #expect(draft.isEmpty)
    // The same for something of the file that was erased and brought back by Undo.
    try write(&written, &draft, removing: [old.id])
    #expect(!draft.isEmpty)
    try write(&written, &draft, adding: [old])
    #expect(draft.isEmpty && strokes(written) == [old.id])
}

@Test func aDraftSurvivesBeingPutAway() throws {
    var (written, draft) = (blank(), InkDraft(base: "x"))
    try write(&written, &draft, adding: [stroke(50)], marks: .init(adding: [0: [square(100)]]))
    #expect(try PropertyListDecoder().decode(InkDraft.self, from: PropertyListEncoder().encode(draft)) == draft)
}

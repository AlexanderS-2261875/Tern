import AppKit
import PDFKit
import PencilKit
import Testing
@testable import TernInk

private func blank(pages: Int = 2) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 300, height: 400)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    for _ in 0..<pages { context.beginPDFPage(nil); context.endPDFPage() }
    context.closePDF()
    return data as Data
}

/// Thin at the start, thick at the end.
private func swelling(_ y: Float = 200) -> InkStroke {
    InkStroke(color: SIMD4(0, 0, 1, 1), points: (0...20).map { .init(x: 50 + Float($0) * 10, y: y, width: 2.5 + Float($0) * 0.4, height: 2.5 + Float($0) * 0.4) })
}

/// How many dark dots there are in a column of the page.
private func thickness(_ data: Data, x: Int) -> Int {
    let page = PDFDocument(data: data)!.page(at: 0)!
    let context = CGContext(data: nil, width: 600, height: 800, bitsPerComponent: 8, bytesPerRow: 2400, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(.white)
    context.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
    context.scaleBy(x: 2, y: 2)
    page.draw(with: .cropBox, to: context)
    let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
    return (0..<800).count { bytes[$0 * 2400 + x * 2 * 4] < 128 }
}

@Test func strokeSurvivesTheFile() throws {
    let stroke = swelling()
    let written = try InkFile.data(blank(), removing: [], adding: [1: [stroke]])
    let read = try #require(InkFile.strokes(in: PDFDocument(data: written)!)[1]?.first)
    #expect(read.id == stroke.id)
    #expect(read.points.count == stroke.points.count)
    #expect(zip(read.points, stroke.points).allSatisfy { abs($0.x - $1.x) < 0.05 && abs($0.y - $1.y) < 0.05 && abs($0.width - $1.width) < 0.01 })
}

@Test func pressureShowsInOtherReadersToo() throws {
    var data = try InkFile.data(blank(), removing: [], adding: [0: [swelling()]])
    let (thin, thick) = (thickness(data, x: 70), thickness(data, x: 240))
    #expect(thin > 0 && thick > thin * 2, "\(thin) \(thick)")
    // The Mac saves the file again after marking it, without knowing about the ink.
    let document = PDFDocument(data: data)!
    document.page(at: 0)!.addAnnotation(PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 20, height: 20), forType: .square, withProperties: nil))
    data = document.dataRepresentation()!
    #expect(abs(thickness(data, x: 240) - thick) <= 2)
    #expect(InkFile.strokes(in: PDFDocument(data: data)!)[0]?.count == 1)
}

@Test func strokeMovedOnTheMacIsFoundWhereItWent() throws {
    let document = PDFDocument(data: try InkFile.data(blank(), removing: [], adding: [0: [swelling()]]))!
    let annotation = document.page(at: 0)!.annotations[0]
    annotation.bounds = annotation.bounds.offsetBy(dx: 0, dy: 50)
    let moved = PDFDocument(data: document.dataRepresentation()!)!
    #expect(abs((InkFile.strokes(in: moved)[0]?.first?.points[0].y ?? 0) - 250) < 0.1)
}

@Test func removingAndAddingLeavesTheRest() throws {
    let (a, b, c) = (swelling(100), swelling(200), swelling(300))
    let first = try InkFile.data(blank(), removing: [], adding: [0: [a, b]])
    let document = PDFDocument(data: first)!
    document.page(at: 0)!.addAnnotation(PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 20, height: 20), forType: .square, withProperties: nil))
    let second = try InkFile.data(document.dataRepresentation()!, removing: [a.id], adding: [0: [c, b]])
    let result = PDFDocument(data: second)!
    #expect(Set(InkFile.strokes(in: result)[0]!.map(\.id)) == [b.id, c.id])
    #expect(result.page(at: 0)!.annotations.contains { $0.type == "Square" })
}

@Test func pencilKitAndBack() throws {
    let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 400)
    let stroke = swelling()
    let back = try #require(InkStroke(stroke.pencilStroke(transform: flip), id: stroke.id, transform: flip.inverted()))
    #expect(back.points.count == stroke.points.count)
    #expect(zip(back.points, stroke.points).allSatisfy { abs($0.x - $1.x) < 0.1 && abs($0.y - $1.y) < 0.1 && abs($0.width - $1.width) < 0.05 })
    #expect(back.color == stroke.color)
}

@Test func damagedInkIsIgnored() {
    #expect(InkStroke(encoded: "AQ==") == nil)
    #expect(InkStroke(encoded: "not ink") == nil)
}

/// Sizes and widths as measured from PencilKit on an iPad.
@Test(arguments: [(2.5, 1.0), (2.8, 1.6), (4, 4), (6, 8), (12, 20)]) func penIsAsWideAsOnTheIPad(size: Float, width: Double) throws {
    let line = InkStroke(color: SIMD4(0, 0, 0, 1), points: (0...10).map { .init(x: 50 + Float($0) * 20, y: 200, width: size, height: size) })
    #expect(abs(line.averageWidth - width) < 0.05)
    // Two dots a point.
    let dots = thickness(try InkFile.data(blank(), removing: [], adding: [0: [line]]), x: 150)
    #expect(abs(Double(dots) - width * 2) <= 1.5, "\(dots)")
}

@Test(arguments: [(0.0, 6.7), (30, 11.4), (45, 14.3), (90, 18.8), (135, 14.7), (180, 6.7)]) func markerFollowsItsTip(degrees: Double, width: Double) {
    let line = InkStroke(isMarker: true, color: SIMD4(1, 1, 0, 1), points: (0...10).map {
        .init(x: 50 + Float($0) * 20, y: 200, width: 14, height: 14, angle: Float(degrees * .pi / 180))
    })
    #expect(abs(line.averageWidth - width) < 0.7, "\(line.averageWidth)")
}

/// Strokes from before are drawn anew, stay the same strokes, and are left alone after that.
@Test func olderStrokesAreRedrawnOnce() throws {
    let stroke = swelling()
    let document = PDFDocument(data: try InkFile.data(blank(), removing: [], adding: [0: [stroke]]))!
    #expect(InkFile.redrawn(document) == nil)
    let annotation = document.page(at: 0)!.annotations[0]
    annotation.removeValue(forAnnotationKey: InkFile.look)
    annotation.bounds = annotation.bounds.offsetBy(dx: 0, dy: 30)
    let old = PDFDocument(data: document.dataRepresentation()!)!
    let new = PDFDocument(data: try #require(InkFile.redrawn(old)))!
    let strokes = try #require(InkFile.strokes(in: new)[0])
    #expect(strokes.map(\.id) == [stroke.id])
    #expect(abs(strokes[0].points[0].y - 230) < 0.1)
    #expect(InkFile.redrawn(new) == nil)
}

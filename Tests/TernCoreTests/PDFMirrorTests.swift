import Foundation
import Testing
@testable import TernCore

private struct Place {
    let root = FileManager.default.temporaryDirectory.appending(path: "mirror-\(UUID().uuidString)")
    var source: URL { root.appending(path: "UNI") }
    var copy: URL { root.appending(path: "Cloud/UNI") }
    var originals: URL { root.appending(path: "Originals") }

    init() throws { try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true) }

    func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("%PDF-1.4 \(text) %%EOF".utf8).write(to: url)
    }

    func text(_ url: URL) -> String? {
        (try? String(contentsOf: url, encoding: .utf8))?.replacingOccurrences(of: "%PDF-1.4 ", with: "").replacingOccurrences(of: " %%EOF", with: "")
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
}

@Test func mirrorCopiesOnlyPDFs() throws {
    let place = try Place()
    try place.write("one", place.source.appending(path: "a/one.pdf"))
    try place.write("junk", place.source.appending(path: ".venv/x.pdf"))
    try place.write("junk", place.source.appending(path: "node_modules/x.pdf"))
    try place.write("code", place.source.appending(path: "main.py"))
    var mirror = PDFMirror(source: place.source, copy: place.copy)
    #expect(mirror.sync().copied == 1)
    #expect(place.text(place.copy.appending(path: "a/one.pdf")) == "one")
    #expect(!place.exists(place.copy.appending(path: "main.py")) && !place.exists(place.copy.appending(path: "node_modules")))
    #expect(mirror.sync() == PDFMirror.Report())
}

@Test func handwritingComesBack() throws {
    let place = try Place()
    let (original, twin) = (place.source.appending(path: "one.pdf"), place.copy.appending(path: "one.pdf"))
    try place.write("one", original)
    var mirror = PDFMirror(source: place.source, copy: place.copy)
    _ = mirror.sync()
    try place.write("one with ink", twin)
    #expect(mirror.sync(busy: [original]).waiting == 1)
    #expect(place.text(original) == "one")
    let report = mirror.sync(originals: place.originals)
    #expect(report.updated.map(\.lastPathComponent) == ["one.pdf"])
    #expect(place.text(original) == "one with ink")
    #expect(place.text(place.originals.appending(path: "one.pdf")) == "one")
    // Only the first version is kept.
    try place.write("one with more ink", twin)
    _ = mirror.sync(originals: place.originals)
    #expect(place.text(original) == "one with more ink")
    #expect(place.text(place.originals.appending(path: "one.pdf")) == "one")
    // And changes on the Mac go the other way.
    try place.write("marked on the Mac", original)
    #expect(mirror.sync().copied == 1)
    #expect(place.text(twin) == "marked on the Mac")
}

@Test func bothChangedKeepsBoth() throws {
    let place = try Place()
    let (original, twin) = (place.source.appending(path: "one.pdf"), place.copy.appending(path: "one.pdf"))
    try place.write("one", original)
    var mirror = PDFMirror(source: place.source, copy: place.copy)
    _ = mirror.sync()
    try place.write("from the Mac", original)
    try place.write("from the iPad", twin)
    #expect(mirror.sync().kept.count == 1)
    #expect(place.text(original) == "from the Mac" && place.text(twin) == "from the Mac")
    #expect(place.text(place.source.appending(path: "one (iPad).pdf")) == "from the iPad")
}

@Test func aBrokenCopyNeverReplacesTheOriginal() throws {
    let place = try Place()
    let (original, twin) = (place.source.appending(path: "one.pdf"), place.copy.appending(path: "one.pdf"))
    try place.write("one", original)
    var mirror = PDFMirror(source: place.source, copy: place.copy)
    _ = mirror.sync()
    try Data("%PDF-1.4 half".utf8).write(to: twin)
    #expect(mirror.sync().waiting == 1)
    #expect(place.text(original) == "one")
    // Deleted on the iPad: the original stays and is copied again.
    try FileManager.default.removeItem(at: twin)
    #expect(mirror.sync().copied == 1)
    #expect(place.text(original) == "one")
}

@Test func missingFolderChangesNothing() throws {
    let place = try Place()
    let (original, twin) = (place.source.appending(path: "one.pdf"), place.copy.appending(path: "one.pdf"))
    try place.write("one", original)
    var mirror = PDFMirror(source: place.source, copy: place.copy)
    _ = mirror.sync()
    let away = place.root.appending(path: "away")
    try FileManager.default.moveItem(at: place.source, to: away)
    #expect(mirror.sync().problems.count == 1)
    #expect(place.exists(twin))
    try FileManager.default.moveItem(at: away, to: place.source)
    // Deleted here after being written on there: the handwriting wins.
    try FileManager.default.removeItem(at: original)
    try place.write("one with ink", twin)
    #expect(mirror.sync().updated.count == 1)
    #expect(place.text(original) == "one with ink")
}

@Test func mirrorIsRemembered() throws {
    let place = try Place()
    try place.write("one", place.source.appending(path: "één oefening.pdf"))
    var mirror = PDFMirror(source: place.source, copy: place.copy)
    _ = mirror.sync()
    var again = try JSONDecoder().decode(PDFMirror.self, from: JSONEncoder().encode(mirror))
    #expect(again.sync() == PDFMirror.Report())
}

@Test func foldersOfOneNameStayApart() throws {
    #expect(PDFMirror.name(for: URL(filePath: "/UNI/Databases/notes"), besides: []) == "notes")
    #expect(PDFMirror.name(for: URL(filePath: "/UNI/Databases/notes"), besides: ["notes"]) == "Databases – notes")
    #expect(PDFMirror.name(for: URL(filePath: "/UNI/Databases/Notes"), besides: ["notes", "databases – notes"]) == "Databases – Notes 2")

    // “Notes” and “notes” with a file of the same name: writing on one must never reach the other.
    let place = try Place()
    let folders = ["Algorithms/notes", "Databases/Notes"].map { place.root.appending(path: $0) }
    var mirrors: [PDFMirror] = []
    for folder in folders {
        try place.write(folder.lastPathComponent, folder.appending(path: "week1.pdf"))
        let name = PDFMirror.name(for: folder, besides: mirrors.map(\.copy.lastPathComponent))
        mirrors.append(PDFMirror(source: folder, copy: place.root.appending(path: "Cloud/\(name)")))
    }
    for _ in 0..<2 { for index in mirrors.indices { #expect(mirrors[index].sync().kept.isEmpty) } }
    try place.write("ink", mirrors[1].copy.appending(path: "week1.pdf"))
    for _ in 0..<2 { for index in mirrors.indices { _ = mirrors[index].sync() } }
    #expect(place.text(folders[0].appending(path: "week1.pdf")) == "notes")
    #expect(place.text(folders[1].appending(path: "week1.pdf")) == "ink")
}

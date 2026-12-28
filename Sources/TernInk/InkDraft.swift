import CryptoKit
import Foundation
import PDFKit

/// What was written on a PDF since it was last the same as the one in iCloud. The written pages are kept beside it,
/// and this says which strokes and marks on them are new, so they can go into a newer version of the file as well.
public struct InkDraft: Codable, Equatable, Sendable {
    /// The file it was written on, by its content.
    public let base: String
    private var strokes: Set<UUID> = []
    private var removedStrokes: Set<UUID> = []
    private var marks: Set<String> = []
    private var removedMarks: Set<String> = []

    public init(base: String) { self.base = base }

    public static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Nothing is left of it: all that was written was taken away again.
    public var isEmpty: Bool { strokes.isEmpty && removedStrokes.isEmpty && marks.isEmpty && removedMarks.isEmpty }

    public mutating func note(removing removed: Set<UUID>, adding added: [Int: [InkStroke]], marks changes: MarkFile.Changes) {
        Self.note(removed, Set(added.values.joined().map(\.id)), &strokes, &removedStrokes)
        Self.note(changes.removed, Set(changes.added.values.joined().map(MarkFile.id)), &marks, &removedMarks)
    }

    private static func note<ID>(_ removed: Set<ID>, _ added: Set<ID>, _ new: inout Set<ID>, _ gone: inout Set<ID>) {
        // What is new here was never in the file, so there is nothing to take out of it.
        gone.formUnion(removed.subtracting(new))
        new.subtract(removed)
        // What comes back by Undo is in the file still.
        new.formUnion(added.subtracting(gone))
        gone.subtract(added)
    }

    /// The file as it is now, with all that was written in it.
    public func merged(_ written: Data, into current: Data) throws -> Data {
        if Self.hash(current) == base { return written }
        guard let document = PDFDocument(data: written) else { throw InkFile.Failure.unreadable }
        let added = InkFile.strokes(in: document).mapValues { $0.filter { strokes.contains($0.id) } }.filter { !$0.value.isEmpty }
        var newMarks: [Int: [PDFAnnotation]] = [:]
        for index in 0..<document.pageCount {
            let found = document.page(at: index)?.annotations.filter { MarkFile.isMark($0) && marks.contains(MarkFile.id(of: $0)) } ?? []
            if !found.isEmpty { newMarks[index] = found }
        }
        return try InkFile.data(current, removing: removedStrokes, adding: added, marks: .init(removed: removedMarks, adding: newMarks))
    }
}

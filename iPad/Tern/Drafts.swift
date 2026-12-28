import Foundation
import Observation
import TernInk

/// PDFs with handwriting that is only on this iPad so far. It goes to iCloud when the person taps Sync.
@Observable
final class Drafts {
    static let shared = Drafts()

    nonisolated struct Draft: Codable, Sendable {
        let path: String
        var changes: InkDraft
        /// The whole PDF, with what was written.
        var written: Data
        var url: URL { URL(filePath: path) }
    }

    /// The names of their files here, one for each PDF.
    private(set) var names: Set<String>
    private static let folder = URL.applicationSupportDirectory.appending(path: "Not Synced")

    private init() { names = Set((try? FileManager.default.contentsOfDirectory(atPath: Self.folder.path)) ?? []) }

    private static func name(_ url: URL) -> String { InkDraft.hash(Data(url.standardizedFileURL.path.utf8)) }
    func holds(_ url: URL) -> Bool { !names.isEmpty && names.contains(Self.name(url)) }

    func draft(of url: URL) async throws -> Draft? {
        let name = Self.name(url)
        return names.contains(name) ? try await Self.read(name) : nil
    }

    private static func read(_ name: String) async throws -> Draft {
        let place = folder.appending(path: name)
        return try await Task.detached { try PropertyListDecoder().decode(Draft.self, from: Data(contentsOf: place)) }.value
    }

    func keep(_ changes: InkDraft, _ written: Data, of url: URL) async throws {
        let (name, folder) = (Self.name(url), Self.folder)
        try await Task.detached {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try encoder.encode(Draft(path: url.standardizedFileURL.path, changes: changes, written: written)).write(to: folder.appending(path: name), options: .atomic)
        }.value
        names.insert(name)
    }

    func drop(_ url: URL) throws {
        let name = Self.name(url)
        guard names.contains(name) else { return }
        try FileManager.default.removeItem(at: Self.folder.appending(path: name))
        names.remove(name)
    }

    private struct Holder { weak var reader: Reader? }
    @ObservationIgnored private var open: [String: Holder] = [:]

    /// One window for each PDF: with two, the one would write over what the other keeps. False when it is taken.
    func claim(_ url: URL, for reader: Reader) -> Bool {
        let name = Self.name(url)
        if let other = open[name]?.reader, other !== reader { return false }
        open[name] = Holder(reader: reader)
        return true
    }

    func release(_ url: URL, by reader: Reader) {
        let name = Self.name(url)
        if open[name]?.reader === reader { open[name] = nil }
    }

    /// For PDFs that the Mac changed as well.
    enum Choice { case both, mac }

    /// Syncs all but the PDF that is open, which does so itself. Without a choice, PDFs that the Mac changed as well
    /// are left as they are. Gives back their names, and what went wrong.
    func syncAll(except open: URL?, choice: Choice? = nil) async -> (undecided: [String], problem: String?) {
        var (undecided, problem): ([String], String?) = ([], nil)
        for name in names where name != open.map(Self.name) {
            do {
                let draft = try await Self.read(name)
                if choice != .both, try await FileAccess.isChanged(draft.url, since: draft.changes, presenter: nil) {
                    if choice == .mac { try drop(draft.url) } else { undecided.append(draft.url.deletingPathExtension().lastPathComponent) }
                    continue
                }
                _ = try await FileAccess.sync(draft.changes, draft.written, to: draft.url, presenter: nil)
                try drop(draft.url)
            } catch { problem = error.localizedDescription }
        }
        return (undecided.sorted(), problem)
    }
}

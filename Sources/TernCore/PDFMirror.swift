import CryptoKit
import Foundation

/// Keeps a copy of every PDF of a folder somewhere else, such as iCloud Drive, and brings changes made there back.
/// Nothing else in the folder is copied. When both sides changed, both versions are kept.
public struct PDFMirror: Codable, Equatable, Sendable {
    /// How a file looked when both sides were last the same.
    struct Record: Codable, Equatable, Sendable {
        var hash: String
        var source: Stamp
        var copy: Stamp
    }

    struct Stamp: Codable, Equatable, Sendable {
        var size: Int
        var date: Double
    }

    public struct Report: Equatable, Sendable {
        /// Originals that now hold what was written on the copy.
        public var updated: [URL] = []
        /// Files put beside an original because both had changed.
        public var kept: [URL] = []
        public var copied = 0
        public var removed = 0
        /// Files that could not be looked at yet: still downloading, or open with unsaved changes.
        public var waiting = 0
        public var problems: [String] = []
        public init() {}
    }

    public let source: URL
    public let copy: URL
    private(set) var records: [String: Record] = [:]

    public init(source: URL, copy: URL) {
        self.source = source.standardizedFileURL
        self.copy = copy.standardizedFileURL
    }

    public var count: Int { records.count }

    /// What to call the copy of a folder beside those already there. Many courses have a folder called “notes”.
    /// Disks take “Notes” and “notes” for one folder, and two mirrors in one folder would write over each other's files.
    public static func name(for folder: URL, besides taken: [String]) -> String {
        func key(_ name: String) -> String { name.folding(options: .caseInsensitive, locale: nil) }
        let keys = Set(taken.map(key))
        var name = folder.lastPathComponent
        if keys.contains(key(name)) { name = "\(folder.deletingLastPathComponent().lastPathComponent) – \(name)" }
        let plain = name
        var number = 2
        while keys.contains(key(name)) {
            name = "\(plain) \(number)"
            number += 1
        }
        return name
    }

    /// Folders full of other people's files.
    private static let skipped: Set = ["node_modules", "site-packages", "__pycache__", "venv", "env"]

    /// `busy` are originals with unsaved changes, left alone until those are saved.
    /// The first time an original is written to, it is put aside in `originals` as it was.
    public mutating func sync(busy: Set<URL> = [], originals: URL? = nil) -> Report {
        var report = Report()
        let files = FileManager.default
        var isFolder: ObjCBool = false
        // A folder that is gone, perhaps on a drive that is not connected, says nothing about its files.
        guard files.fileExists(atPath: source.path, isDirectory: &isFolder), isFolder.boolValue, let found = Self.pdfs(in: source) else {
            report.problems.append("“\(source.lastPathComponent)” could not be read.")
            return report
        }
        let busyPaths = Set(busy.map(\.standardizedFileURL.path))
        for path in Set(found).union(records.keys).sorted() {
            let (original, twin) = (source.appending(path: path), copy.appending(path: path))
            if busyPaths.contains(original.path) {
                report.waiting += 1
                continue
            }
            do {
                try keepConflicts(of: twin, beside: original, &report)
                try sync(path, original, twin, originals: originals?.appending(path: path), &report)
            } catch {
                report.problems.append("“\(original.lastPathComponent)”: \(error.localizedDescription)")
            }
        }
        return report
    }

    private mutating func sync(_ path: String, _ original: URL, _ twin: URL, originals: URL?, _ report: inout Report) throws {
        let files = FileManager.default
        let known = records[path]
        let (here, there) = (Self.stamp(original), Self.stamp(twin))
        if let known, known.source == here, known.copy == there { return }

        if there != nil, !Self.isDownloaded(twin) {
            try? files.startDownloadingUbiquitousItem(at: twin)
            report.waiting += 1
            return
        }
        guard let here else {
            // Deleted or renamed on this side. What was written on the copy since then must not go with it.
            guard let known, there != nil else { records[path] = nil; return }
            let data = try Self.read(twin)
            if Self.hash(data) == known.hash {
                try files.trashItem(at: twin, resultingItemURL: nil)
                records[path] = nil
                report.removed += 1
            } else if Self.isWhole(data) {
                try Self.write(data, to: original)
                record(path, data, original, twin)
                report.updated.append(original)
            } else {
                report.waiting += 1
            }
            return
        }
        let mine = try Self.read(original)
        guard there != nil else {
            try Self.write(mine, to: twin)
            record(path, mine, original, twin)
            report.copied += 1
            return
        }
        let theirs = try Self.read(twin)
        let (myHash, theirHash) = (Self.hash(mine), Self.hash(theirs))
        if myHash == theirHash {
            record(path, mine, original, twin)
        } else if theirHash == known?.hash {
            try Self.write(mine, to: twin)
            record(path, mine, original, twin)
            report.copied += 1
        } else if !Self.isWhole(theirs) {
            // Half arrived: the next time will do.
            report.waiting += 1
        } else if myHash == known?.hash {
            // Saved by something else while this was reading.
            guard Self.stamp(original) == here else { report.waiting += 1; return }
            if let originals, !files.fileExists(atPath: originals.path) { try Self.write(mine, to: originals) }
            try Self.write(theirs, to: original)
            record(path, theirs, original, twin)
            report.updated.append(original)
        } else {
            report.kept.append(try Self.keep(theirs, beside: original))
            try Self.write(mine, to: twin)
            record(path, mine, original, twin)
        }
    }

    /// iCloud keeps the loser when two devices changed a file at once, but shows it nowhere.
    private func keepConflicts(of twin: URL, beside original: URL, _ report: inout Report) throws {
        for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: twin) ?? [] where version.hasLocalContents {
            let data = try Data(contentsOf: version.url)
            if Self.isWhole(data) { report.kept.append(try Self.keep(data, beside: original)) }
            version.isResolved = true
            try? version.remove()
        }
    }

    private mutating func record(_ path: String, _ data: Data, _ original: URL, _ twin: URL) {
        guard let here = Self.stamp(original), let there = Self.stamp(twin) else { return }
        records[path] = Record(hash: Self.hash(data), source: here, copy: there)
    }

    // MARK: Files

    /// How many PDFs a folder has, and how large they are together.
    public static func size(of folder: URL) -> (count: Int, bytes: Int) {
        let found = pdfs(in: folder) ?? []
        return (found.count, found.reduce(0) { $0 + (stamp(folder.appending(path: $1))?.size ?? 0) })
    }

    static func pdfs(in folder: URL) -> [String]? {
        // The real path, as the files below it will be named: /private/var, not /var.
        guard let real = realpath(folder.path, nil) else { return nil }
        defer { free(real) }
        let root = String(cString: real) + "/"
        guard let walk = FileManager.default.enumerator(at: URL(filePath: root), includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        var result: [String] = []
        for case let url as URL in walk {
            if skipped.contains(url.lastPathComponent) { walk.skipDescendants() }
            guard url.pathExtension.lowercased() == "pdf", (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let path = url.path
            if path.hasPrefix(root) { result.append(String(path.dropFirst(root.count))) }
        }
        return result
    }

    private static func stamp(_ url: URL) -> Stamp? {
        guard let values = try? FileManager.default.attributesOfItem(atPath: url.path), let date = values[.modificationDate] as? Date else { return nil }
        return Stamp(size: values[.size] as? Int ?? 0, date: date.timeIntervalSince1970)
    }

    private static func isDownloaded(_ url: URL) -> Bool {
        let status = try? URL(filePath: url.path).resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        return status == nil || status == .current
    }

    private static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// A PDF from its first mark to its last.
    private static func isWhole(_ data: Data) -> Bool {
        data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil && data.suffix(2048).range(of: Data("%%EOF".utf8)) != nil
    }

    private static func read(_ url: URL) throws -> Data {
        var (problem, result): (NSError?, Result<Data, Error>?)
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { place in
            result = Result { try Data(contentsOf: place) }
        }
        if let problem { throw problem }
        return try result?.get() ?? { throw CocoaError(.fileReadUnknown) }()
    }

    private static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var (problem, result): (NSError?, Result<Void, Error>?)
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &problem) { place in
            result = Result { try data.write(to: place, options: .atomic) }
        }
        if let problem { throw problem }
        try result?.get()
    }

    private static func keep(_ data: Data, beside original: URL) throws -> URL {
        let (folder, name) = (original.deletingLastPathComponent(), original.deletingPathExtension().lastPathComponent)
        var number = 1
        while true {
            let place = folder.appending(path: "\(name) (iPad\(number == 1 ? "" : " \(number)")).pdf")
            if !FileManager.default.fileExists(atPath: place.path) {
                try write(data, to: place)
                return place
            }
            number += 1
        }
    }
}

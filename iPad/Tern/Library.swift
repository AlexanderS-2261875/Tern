import Foundation
import Observation

/// The PDFs Tern on the Mac keeps in iCloud Drive. The person chooses that folder once.
@Observable
final class Library {
    nonisolated struct Item: Identifiable, Hashable, Sendable {
        let url: URL
        let isFolder: Bool
        let isDownloaded: Bool
        var id: URL { url }
        var name: String { isFolder ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent }
    }

    private(set) var root: URL?
    /// Paths below the root of the PDFs opened last, newest first.
    private(set) var recent: [String]

    private static let (bookmarkKey, recentKey) = ("folder", "recent")

    init() {
        recent = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        #if DEBUG
        // Lets a test work in a folder of its own.
        if let path = ProcessInfo.processInfo.environment["TERN_FOLDER"] {
            root = URL(filePath: path)
            return
        }
        #endif
        guard let bookmark = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale), url.startAccessingSecurityScopedResource() else { return }
        root = url
        if isStale { remember(url) }
    }

    func choose(_ folder: URL) {
        guard folder.startAccessingSecurityScopedResource() else { return }
        root?.stopAccessingSecurityScopedResource()
        root = folder
        remember(folder)
    }

    private func remember(_ folder: URL) {
        if let bookmark = try? folder.bookmarkData() { UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey) }
    }

    func path(of url: URL) -> String {
        guard let root else { return url.lastPathComponent }
        let (base, path) = (root.standardizedFileURL.path + "/", url.standardizedFileURL.path)
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : url.lastPathComponent
    }

    func opened(_ url: URL) {
        let path = path(of: url)
        recent = Array(([path] + recent.filter { $0 != path }).prefix(8))
        UserDefaults.standard.set(recent, forKey: Self.recentKey)
    }

    // MARK: Listing

    /// Folders first, then PDFs, each by name.
    nonisolated static func contents(of folder: URL) async -> [Item] {
        await Task.detached {
            var result: [Item] = []
            var problem: NSError?
            // Coordinated, so that iCloud fills in a folder it has not brought to this iPad yet.
            NSFileCoordinator().coordinate(readingItemAt: folder, options: .withoutChanges, error: &problem) { place in
                let found = (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: [.isDirectoryKey, .ubiquitousItemDownloadingStatusKey])) ?? []
                result = found.compactMap { item($0, in: folder) }
            }
            return result.sorted { $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }.value
    }

    /// Every PDF whose name or folder has all the words.
    nonisolated static func search(_ text: String, in root: URL) async -> [Item] {
        let words = text.split(separator: " ")
        return await Task.detached {
            guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .ubiquitousItemDownloadingStatusKey]) else { return [] }
            var result: [Item] = []
            while let url = walk.nextObject() as? URL, result.count < 200 {
                guard let item = item(url, in: url.deletingLastPathComponent()), !item.isFolder else { continue }
                let place = item.url.path.dropFirst(root.path.count)
                if words.allSatisfy({ place.localizedStandardContains($0) }) { result.append(item) }
            }
            return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }.value
    }

    private nonisolated static func item(_ url: URL, in folder: URL) -> Item? {
        var name = url.lastPathComponent
        // “.name.pdf.icloud” stands for a file that is only in iCloud so far.
        if name.hasPrefix("."), name.hasSuffix(".icloud") {
            name = String(name.dropFirst().dropLast(7))
            return name.lowercased().hasSuffix(".pdf") ? Item(url: folder.appending(path: name), isFolder: false, isDownloaded: false) : nil
        }
        guard !name.hasPrefix(".") else { return nil }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .ubiquitousItemDownloadingStatusKey])
        if values?.isDirectory == true { return Item(url: folder.appending(path: name), isFolder: true, isDownloaded: true) }
        guard name.lowercased().hasSuffix(".pdf") else { return nil }
        let status = values?.ubiquitousItemDownloadingStatus
        return Item(url: folder.appending(path: name), isFolder: false, isDownloaded: status == nil || status != .notDownloaded)
    }
}

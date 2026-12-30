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

    private static let (bookmarkKey, recentKey, isAboveKey) = ("folder", "recent", "folderIsAbove")
    /// What the person chose and gave access to: the root, or the folder it is in.
    @ObservationIgnored private var chosen: URL?
    /// A folder inside the Tern folder, chosen before. It hides the folders beside it, so Tern asks for the whole one.
    private(set) var tooDeep: URL?

    init() {
        recent = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        #if DEBUG
        // Lets a test work in a folder of its own.
        if let path = ProcessInfo.processInfo.environment["TERN_FOLDER"] {
            root = URL(filePath: path)
            watch()
            return
        }
        #endif
        guard let bookmark = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale), url.startAccessingSecurityScopedResource() else { return }
        if Self.ternFolder(above: url) != nil {
            url.stopAccessingSecurityScopedResource()
            tooDeep = url
            return
        }
        chosen = url
        root = UserDefaults.standard.bool(forKey: Self.isAboveKey) ? url.appending(path: Self.name) : url
        watch()
        if isStale { remember(url) }
    }

    /// False when the folder is only a part of the Tern folder; nothing changes then.
    func choose(_ folder: URL) -> Bool {
        guard Self.ternFolder(above: folder) == nil else { return false }
        guard folder.startAccessingSecurityScopedResource() else { return true }
        let previous = root ?? tooDeep
        stopWatching()
        chosen?.stopAccessingSecurityScopedResource()
        chosen = folder
        // Someone who stops one step early, at iCloud Drive itself, still means the Tern folder in it.
        let inside = folder.appending(path: Self.name)
        let isAbove = folder.lastPathComponent != Self.name && FileManager.default.fileExists(atPath: inside.path)
        root = isAbove ? inside : folder
        UserDefaults.standard.set(isAbove, forKey: Self.isAboveKey)
        if let previous { keepPlaces(from: previous) }
        tooDeep = nil
        watch()
        remember(folder)
        return true
    }

    /// Where to start looking: the Tern folder, so that Open is all there is to tap.
    var suggestion: URL {
        if let tooDeep, let tern = Self.ternFolder(above: tooDeep) { return tern }
        // Where iPadOS keeps iCloud Drive. If that ever changes, the person starts where they were last.
        return root ?? URL(filePath: "/private/var/mobile/Library/Mobile Documents/\(Self.drive)/\(Self.name)")
    }

    /// The Tern folder in iCloud Drive, if this folder is somewhere inside it.
    nonisolated static func ternFolder(above folder: URL) -> URL? {
        let parts = folder.standardizedFileURL.pathComponents
        guard let index = parts.firstIndex(of: drive), parts.count > index + 2, parts[index + 1] == name else { return nil }
        return URL(filePath: NSString.path(withComponents: Array(parts[...(index + 1)])))
    }

    /// The PDFs opened last, and the page each was on, are remembered by their path below the root.
    private func keepPlaces(from previous: URL) {
        guard let root else { return }
        let (old, new) = (previous.standardizedFileURL.path, root.standardizedFileURL.path + "/")
        guard old.hasPrefix(new) else { return }
        let inside = old.dropFirst(new.count) + "/"
        recent = recent.map { inside + $0 }
        let store = UserDefaults.standard
        store.set(recent, forKey: Self.recentKey)
        for (key, value) in store.dictionaryRepresentation() where key.hasPrefix(Self.pagePrefix) {
            store.removeObject(forKey: key)
            store.set(value, forKey: Self.pagePrefix + inside + key.dropFirst(Self.pagePrefix.count))
        }
    }

    /// Before the path of a PDF, for the page it was on.
    nonisolated static let pagePrefix = "page:"

    // MARK: Watching

    /// Goes up when something in the folder changed, for the lists to look again.
    private(set) var changes = 0
    @ObservationIgnored private var watcher: FolderWatcher?

    /// Tells iCloud that the folder is being looked at, so what the Mac adds arrives while it is.
    func watch() {
        stopWatching()
        guard let root else { return }
        let watcher = FolderWatcher(root) { [weak self] in Task { @MainActor in self?.changes += 1 } }
        NSFileCoordinator.addFilePresenter(watcher)
        self.watcher = watcher
        changes += 1
    }

    func lookAgain() { changes += 1 }

    /// An app in the background must not hold up others that write in the folder.
    func stopWatching() {
        if let watcher { NSFileCoordinator.removeFilePresenter(watcher) }
        watcher = nil
    }

    /// What the Mac calls its folder in iCloud Drive.
    private nonisolated static let name = "Tern"
    private nonisolated static let drive = "com~apple~CloudDocs"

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

    /// The PDFs opened last that are still there.
    nonisolated static func existing(_ paths: [String], in root: URL) async -> [Item] {
        await Task.detached {
            paths.compactMap { path in
                let url = root.appending(path: path), files = FileManager.default
                let isHere = files.fileExists(atPath: url.path)
                let stub = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
                return isHere || files.fileExists(atPath: stub.path) ? Item(url: url, isFolder: false, isDownloaded: isHere) : nil
            }
        }.value
    }

    // MARK: Listing

    /// Folders first, then PDFs, each by name.
    nonisolated static func contents(of folder: URL) async throws -> [Item] {
        try await Task.detached {
            var result: Result<[Item], Error> = .success([])
            var problem: NSError?
            // Coordinated, so that iCloud fills in a folder it has not brought to this iPad yet.
            NSFileCoordinator().coordinate(readingItemAt: folder, options: .withoutChanges, error: &problem) { place in
                result = Result {
                    try FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: [.isDirectoryKey, .ubiquitousItemDownloadingStatusKey])
                        .compactMap { item($0, in: folder) }
                }
            }
            if let problem { throw problem }
            return try result.get().sorted { $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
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

/// Hears of changes anywhere in a folder, also those iCloud brings.
private nonisolated final class FolderWatcher: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let changed: @Sendable () -> Void

    init(_ folder: URL, changed: @escaping @Sendable () -> Void) {
        (presentedItemURL, self.changed) = (folder, changed)
        super.init()
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
    }

    func presentedItemDidChange() { changed() }
    func presentedSubitemDidChange(at url: URL) { changed() }
    func presentedSubitemDidAppear(at url: URL) { changed() }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { changed() }
}

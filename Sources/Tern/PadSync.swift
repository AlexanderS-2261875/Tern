import AppKit
import Observation
import SwiftUI
import TernCore

/// Keeps the PDFs of chosen folders in iCloud Drive, where Tern on the iPad writes on them, and puts the
/// handwriting back into the files on this Mac.
@Observable
final class PadSync {
    private(set) var mirrors: [PDFMirror] = []
    private(set) var isSyncing = false
    private(set) var status = ""

    @ObservationIgnored private unowned let workspace: Workspace
    @ObservationIgnored private var watchers: [FolderWatcher] = []
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var again = false

    init(workspace: Workspace) { self.workspace = workspace }

    // MARK: Places

    private static let settings = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "local.tern.editor.debug")
    private static let store = override("TERN_PAD_STATE") ?? settings.appending(path: "iPad.json")
    private static let drive = URL.homeDirectory.appending(path: "Library/Mobile Documents/com~apple~CloudDocs")
    /// The folder to choose in Tern on the iPad.
    static let cloud = override("TERN_CLOUD") ?? drive.appending(path: "Tern")

    /// Lets a test stay away from the real iCloud Drive.
    private static func override(_ name: String) -> URL? {
        #if DEBUG
        ProcessInfo.processInfo.environment[name].map { URL(filePath: $0) }
        #else
        nil
        #endif
    }

    // MARK: Folders

    func start() {
        guard let data = try? Data(contentsOf: Self.store), let saved = try? JSONDecoder().decode([PDFMirror].self, from: data), !saved.isEmpty else { return }
        mirrors = saved
        watch()
        syncSoon()
    }

    func holds(_ folder: URL) -> Bool { mirrors.contains { Self.contains($0.source, folder) } }

    private static func contains(_ outer: URL, _ inner: URL) -> Bool { (inner.standardizedFileURL.path + "/").hasPrefix(outer.standardizedFileURL.path + "/") }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Sync with iPad"
        panel.message = "Tern copies the PDFs in this folder to iCloud Drive, for the iPad to write on."
        if panel.runModal() == .OK, let folder = panel.url { ask(folder) }
    }

    /// Says how much will go to iCloud before anything does.
    func ask(_ folder: URL) {
        guard Self.cloud.path.contains("Mobile Documents") == false || FileManager.default.fileExists(atPath: Self.drive.path) else {
            return workspace.front.alert("iCloud Drive is off", "Turn it on in System Settings, under your name, then iCloud.")
        }
        guard !holds(folder) else { return workspace.front.alert("“\(folder.lastPathComponent)” is on the iPad already", "Its PDFs are kept the same on both sides.") }
        guard !mirrors.contains(where: { Self.contains(folder, $0.source) }) else {
            return workspace.front.alert("Part of “\(folder.lastPathComponent)” is on the iPad already", "Stop syncing that folder first, then add this one.")
        }
        guard !Self.contains(Self.cloud, folder), !Self.contains(folder, Self.cloud) else {
            return workspace.front.alert("That folder holds the iPad’s copies", "Choose the folder your PDFs are in.")
        }
        Task {
            let size = await Task.detached { PDFMirror.size(of: folder) }.value
            guard size.count > 0 else { return workspace.front.alert("No PDFs in “\(folder.lastPathComponent)”", "Choose a folder that has some.") }
            let alert = NSAlert()
            alert.messageText = "Sync the PDFs in “\(folder.lastPathComponent)” with your iPad?"
            alert.informativeText = "Tern will copy \(size.count) \(size.count == 1 ? "PDF" : "PDFs") (\(Int64(size.bytes).formatted(.byteCount(style: .file)))) to the Tern folder in iCloud Drive. "
                + "What you write on them on the iPad is saved into the files here. Other files are not copied."
            alert.addButton(withTitle: "Sync with iPad")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn { add(folder) }
        }
    }

    func add(_ folder: URL) {
        let name = PDFMirror.name(for: folder, besides: mirrors.map(\.copy.lastPathComponent))
        mirrors.append(PDFMirror(source: folder, copy: Self.cloud.appending(path: name)))
        save()
        watch()
        syncSoon(after: 0)
    }

    /// Brings the last handwriting back first; the copies go to the Trash.
    func remove(_ mirror: PDFMirror) {
        Task {
            while isSyncing { try? await Task.sleep(for: .milliseconds(100)) }
            pending?.cancel()
            await run()
            guard let current = mirrors.first(where: { $0.source == mirror.source }) else { return }
            guard lastWaiting == 0, lastProblems.isEmpty else {
                return workspace.front.alert("Not everything is back from the iPad yet", "\(status). Try again when it is.")
            }
            try? FileManager.default.trashItem(at: current.copy, resultingItemURL: nil)
            mirrors.removeAll { $0.source == mirror.source }
            save()
            watch()
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: Self.store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(mirrors).write(to: Self.store, options: .atomic)
    }

    // MARK: Syncing

    @ObservationIgnored private var lastWaiting = 0
    @ObservationIgnored private var lastProblems: [String] = []

    private func watch() {
        watchers = []
        guard !mirrors.isEmpty else { return }
        try? FileManager.default.createDirectory(at: Self.cloud, withIntermediateDirectories: true)
        watchers = (mirrors.map(\.source) + [Self.cloud]).map { folder in
            FolderWatcher(folder) { [weak self] paths in
                if paths.contains(where: { $0.lowercased().hasSuffix(".pdf") }) { self?.syncSoon() }
            }
        }
    }

    /// Files often change several times in a row.
    func syncSoon(after seconds: Double = 1.5) {
        guard !mirrors.isEmpty else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            // Not cancelled any more: a pass that has begun is finished.
            Task { [weak self] in await self?.run() }
        }
    }

    private func run() async {
        guard !isSyncing else { return again = true }
        isSyncing = true
        // Marks that are not saved yet would be lost if the file changed under them.
        let busy = Set(workspace.all.flatMap(\.allDocuments).filter { $0.pdf != nil && $0.isDirty }.compactMap(\.url))
        let before = mirrors
        let originals = Self.store.deletingLastPathComponent().appending(path: "PDFs before iPad")
        let (after, report) = await Task.detached(priority: .utility) {
            var (after, total) = (before, PDFMirror.Report())
            for index in after.indices {
                let report = after[index].sync(busy: busy, originals: originals.appending(path: after[index].copy.lastPathComponent))
                total.updated += report.updated
                total.kept += report.kept
                total.problems += report.problems
                total.waiting += report.waiting
            }
            return (after, total)
        }.value
        // Folders may have been added in the meantime.
        for mirror in after { if let index = mirrors.firstIndex(where: { $0.source == mirror.source }) { mirrors[index] = mirror } }
        if after != before { save() }
        isSyncing = false
        (lastWaiting, lastProblems) = (report.waiting, report.problems)
        let time = Date.now.formatted(date: .omitted, time: .shortened)
        status = report.problems.first ?? (report.waiting > 0 ? "Waiting for \(report.waiting) \(report.waiting == 1 ? "PDF" : "PDFs")" : "Up to date at \(time)")
        if !report.updated.isEmpty { workspace.diskChanged() }
        if !report.kept.isEmpty {
            workspace.front.alert("Changed on the Mac and the iPad", "Both versions were kept. The iPad’s is beside yours: " + report.kept.map { "“\($0.lastPathComponent)”" }.joined(separator: ", ") + ".")
        }
        if again {
            again = false
            syncSoon()
        } else if report.waiting > 0 {
            syncSoon(after: 20)
        }
    }
}

/// File > iPad.
struct PadMenu: View {
    let pad: PadSync
    let folder: URL?

    var body: some View {
        Menu("iPad") {
            if let folder {
                Button("Sync PDFs of “\(folder.lastPathComponent)” with iPad…") { pad.ask(folder) }.disabled(pad.holds(folder))
            }
            Button("Sync a Folder’s PDFs with iPad…") { pad.choose() }
            if !pad.mirrors.isEmpty {
                Divider()
                ForEach(pad.mirrors, id: \.source) { mirror in
                    Menu("\(title(of: mirror)), \(mirror.count) \(mirror.count == 1 ? "PDF" : "PDFs")") {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([mirror.source]) }
                        Button("Stop Syncing") { pad.remove(mirror) }
                    }
                }
                Divider()
                Text(pad.isSyncing ? "Syncing…" : pad.status)
                Button("Sync Now") { pad.syncSoon(after: 0) }.disabled(pad.isSyncing)
            }
        }
    }

    /// The folder's name, with where it is when another has the same name.
    private func title(of mirror: PDFMirror) -> String {
        let name = mirror.source.lastPathComponent
        let isShared = pad.mirrors.contains { $0.source != mirror.source && $0.source.lastPathComponent.lowercased() == name.lowercased() }
        return isShared ? "\(name) in \((mirror.source.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)" : name
    }
}

import AppKit
import Observation
import TernCore

struct TreeRow: Identifiable, Equatable {
    let url: URL
    let depth: Int
    let isFolder: Bool
    let isExpanded: Bool
    var id: String { url.path }
}

/// A searchable list over the editor.
enum Palette: Equatable {
    case files, symbols([LSP.Symbol]), locations(String, [LSP.Location]), search

    var title: String {
        switch self {
        case .files: "Open file by name"
        case .search: "Search in all files"
        case .symbols: "Go to symbol in this file"
        case .locations(let title, _): title
        }
    }
}

struct PaletteItem: Identifiable {
    enum Icon { case file, symbol(LSP.Completion.Kind) }
    let id: String
    let title: String
    let subtitle: String
    let icon: Icon
    let search: String
    /// Line 0 opens the file where it was last.
    let location: LSP.Location
}

/// One open project: its folder, its tabs and its own shell. The one without a folder holds loose files.
@Observable
final class Project: Identifiable {
    let folder: URL?
    fileprivate(set) var documents: [Document] = []
    fileprivate(set) var active: Document?
    fileprivate(set) var groups = TabGroups<UUID>()
    @ObservationIgnored fileprivate var expanded: Set<String> = []
    /// Files to reopen the first time the project comes to the front.
    @ObservationIgnored fileprivate var pending: Preferences.Session?
    @ObservationIgnored private(set) lazy var terminal = TerminalSession()
    @ObservationIgnored fileprivate(set) var hasTerminal = false

    fileprivate init(folder: URL?) { self.folder = folder }

    var name: String { folder?.lastPathComponent ?? "No project" }
    var path: String { folder.map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath } ?? "" }
    var hasUnsavedChanges: Bool { documents.contains(where: \.isDirty) }
    fileprivate var key: String { folder?.path ?? "" }
}

@Observable
final class AppModel {
    enum Prompt: Identifiable {
        case newFile(URL), newFolder(URL), rename(URL), addPackage(String), goToLine, renameSymbol(String), newGroup(Document), renameGroup(TabGroup)
        var id: String {
            switch self {
            case .newFile(let url): "file:\(url.path)"
            case .newFolder(let url): "folder:\(url.path)"
            case .rename(let url): "rename:\(url.path)"
            case .addPackage(let name): "package:\(name)"
            case .goToLine: "line"
            case .renameSymbol(let name): "symbol:\(name)"
            case .newGroup(let document): "group:\(document.id)"
            case .renameGroup(let group): "regroup:\(group.id)"
            }
        }
    }

    /// The open projects, in the order they were opened.
    private(set) var projects: [Project] = []
    /// The project in front. Without any project, the one that holds loose files.
    private(set) var project: Project
    @ObservationIgnored private let loose = Project(folder: nil)
    var showsProjects = false

    var folder: URL? { project.folder }
    private(set) var rows: [TreeRow] = []
    private(set) var documents: [Document] {
        get { project.documents }
        set { project.documents = newValue }
    }
    private(set) var active: Document? {
        get { project.active }
        set { project.active = newValue }
    }
    private(set) var environments: [PythonEnvironment] = []
    private(set) var interpreters: [Interpreter] = []
    private(set) var folderChoice = EnvironmentChoice.none
    private(set) var tools = Tools.locate()
    enum Panel { case output, terminal }
    /// What the panel under the editor shows, if it is open.
    var panel: Panel?
    var showsOutput: Bool {
        get { panel == .output }
        set { if newValue { panel = .output } else if panel == .output { panel = nil } }
    }
    var palette: Palette?
    var prompt: Prompt?

    let id = UUID()
    /// The main window remembers its projects and tabs; a detached one is gone once closed.
    let isMain: Bool
    @ObservationIgnored weak var workspace: Workspace?
    @ObservationIgnored weak var window: NSWindow?
    /// The Share button, for the share menu to open under.
    @ObservationIgnored weak var shareAnchor: NSView?
    /// Where a new window should appear.
    @ObservationIgnored var spot: NSPoint?
    @ObservationIgnored var sidebarWidth: CGFloat = 0
    /// Whether the window fills the screen, where it has no title bar and draws its own buttons.
    var isFullScreen = false
    /// How far the menu bar reaches over the top of the window in full screen.
    var menuBarOverlap: CGFloat = 0
    /// Where macOS had the window buttons before full screen, from the top left.
    @ObservationIgnored var buttonPlaces: [CGRect] = []
    /// Where each tab and group name is in the window, for a dragged one to land on.
    @ObservationIgnored var tabPlaces: [UUID: CGRect] = [:]

    /// Shared by all windows.
    let python: PythonSupport
    let runner = Runner()
    let plugins = PluginCenter()
    var terminal: TerminalSession { project.terminal }
    let preferences = Preferences.shared

    private var expanded: Set<String> {
        get { project.expanded }
        set { project.expanded = newValue }
    }
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var checks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var history: [LSP.Location] = []
    @ObservationIgnored private var highlight: Task<Void, Never>?
    /// Environments uv built for single scripts, by script path.
    private(set) var scriptEnvironments: [String: PythonEnvironment] = [:]
    @ObservationIgnored private var environmentScan: Task<Void, Never>?

    nonisolated static let hiddenNames: Set<String> = [".git", ".DS_Store", "__pycache__", ".mypy_cache", ".ruff_cache", ".pytest_cache"]

    init(python: PythonSupport, isMain: Bool = true) {
        self.python = python
        self.isMain = isMain
        project = loose
        runner.output.openLocation = { [weak self] url, line in
            self?.open(url).active?.editor.goTo(line: line)
        }
        Task { await loadInterpreters() }
    }

    // MARK: Session

    func restore() {
        let stored = preferences.projects.filter { FileManager.default.fileExists(atPath: $0) }
        projects = stored.map { Project(folder: URL(filePath: $0, directoryHint: .isDirectory)) }
        for project in projects + [loose] { project.pending = preferences.sessions[project.key] }
        bring(projects.first { $0.key == preferences.currentProject } ?? projects.first ?? loose)
        recoverDrafts()
    }

    /// Brings back what was unsaved when Tern last ended without asking.
    private func recoverDrafts() {
        let front = project
        for draft in Drafts.all() {
            if let owner = projects.first(where: { $0.key == draft.project }) { switchTo(owner) }
            let url = draft.path.map { URL(filePath: $0) }
            if let url, FileManager.default.fileExists(atPath: url.path) {
                open(url)
                guard let document = active, document.url?.path == url.standardizedFileURL.path else { continue }
                document.recover(draft)
            } else {
                // Its file is gone, but the text need not be.
                if draft.language == Document.graphKind { newGraph() } else { newDocument() }
                active?.recover(draft)
            }
        }
        switchTo(front)
    }

    private func rememberFiles(of project: Project? = nil) {
        let project = project ?? self.project
        // A project that never came to the front still has its files waiting.
        guard isMain, project.pending == nil else { return }
        let groups = project.groups.all.map { group in
            Preferences.Session.Group(group: group, files: project.documents.filter { project.groups.group(of: $0.id)?.id == group.id }.compactMap { $0.url?.path })
        }
        preferences.sessions[project.key] = .init(files: project.documents.compactMap { $0.url?.path }, active: project.active?.url?.path, groups: groups)
    }

    private func rememberProjects() {
        guard isMain else { return }
        preferences.projects = projects.map(\.key)
        preferences.currentProject = project.folder?.path
        let known = Set(projects.map(\.key) + [""])
        preferences.sessions = preferences.sessions.filter { known.contains($0.key) }
    }

    // MARK: Projects

    /// Brings a project to the front, with its own tabs, file tree and shell.
    func switchTo(_ project: Project) {
        showsProjects = false
        guard project !== self.project else { return }
        active?.editor.assist.dismiss()
        palette = nil
        prompt = nil
        bring(project)
    }

    private func bring(_ project: Project) {
        self.project = project
        rememberProjects()
        if let pending = project.pending {
            project.pending = nil
            for path in pending.files where FileManager.default.fileExists(atPath: path) && !documents.contains(where: { $0.url?.path == path }) {
                if let document = try? Document(contentsOf: URL(filePath: path)) { add(document) }
            }
            for stored in pending.groups ?? [] {
                let tabs = stored.files.compactMap { path in documents.first { $0.url?.path == path }?.id }
                arrange { $0.insert(stored.group, around: tabs, order: &$1) }
            }
            project.active = documents.first { $0.url?.path == pending.active } ?? documents.last
        }
        watch()
        documents.forEach { $0.reloadIfChanged() }
        if let active { activate(active) }
        if panel == .terminal { showTerminal() }
    }

    func switchToNeighbor(_ offset: Int) {
        guard projects.count > 1, let index = projects.firstIndex(where: { $0 === project }) else { return }
        switchTo(projects[(index + offset + projects.count) % projects.count])
    }

    /// Closes a project and its tabs; the folder itself is left alone.
    func close(_ closing: Project) {
        guard let index = projects.firstIndex(where: { $0 === closing }) else { return }
        if closing.hasUnsavedChanges {
            switchTo(closing)
            guard confirmClose(closing.documents) else { return }
        }
        let wasInFront = closing === project
        for document in closing.documents {
            retire(document)
        }
        closing.documents = []
        closing.active = nil
        closing.groups = .init()
        if closing.hasTerminal { closing.terminal.stop() }
        projects.remove(at: index)
        if wasInFront { bring(projects.isEmpty ? loose : projects[min(index, projects.count - 1)]) } else { rememberProjects() }
    }

    /// Asks about unsaved changes in every project. Returns false if the user cancels.
    func confirmQuit() -> Bool {
        for candidate in projects + [loose] where candidate.hasUnsavedChanges {
            switchTo(candidate)
            if !confirmClose(candidate.documents) { return false }
        }
        return true
    }

    /// Ends what this window has running.
    func shutDown() {
        runner.stop()
        watcher?.stop()
        allDocuments.forEach {
            $0.notebook?.shutDown()
            $0.media?.stop()
        }
        for project in projects + [loose] where project.hasTerminal { project.terminal.stop() }
    }

    // MARK: Moving between windows

    var allDocuments: [Document] { (projects + [loose]).flatMap(\.documents) }

    /// A detached window works in the same folder as the one it came from.
    func adopt(folder: URL?) {
        guard let folder else { return }
        let project = Project(folder: folder)
        projects = [project]
        bring(project)
    }

    /// Lets a tab go to another window. Its text, undo history and language server go with it.
    func release(_ document: Document) {
        guard owner(of: document) != nil else { return }
        checks.removeValue(forKey: document.id)?.cancel()
        document.editor.assist.dismiss()
        document.pdf?.rebuild()
        takeOut(document)
    }

    private func owner(of document: Document) -> Project? {
        (projects + [loose]).first { $0.documents.contains { $0 === document } }
    }

    /// Ends the work that goes on for a document whose tab closes.
    private func retire(_ document: Document) {
        checks.removeValue(forKey: document.id)?.cancel()
        document.editor.assist.dismiss()
        python.detach(document)
        document.notebook?.shutDown()
        document.graph?.stop()
        document.media?.stop()
        document.discardDraft()
    }

    /// Removes a tab from the project it is in, which need not be the one in front.
    private func takeOut(_ document: Document) {
        guard let owner = owner(of: document), let index = owner.documents.firstIndex(where: { $0 === document }) else { return }
        owner.documents.remove(at: index)
        owner.groups.forget(document.id)
        if owner.active === document {
            owner.active = nil
            let next = owner.documents.isEmpty ? nil : owner.documents[min(index, owner.documents.count - 1)]
            if owner === project, let next { activate(next) } else { owner.active = next }
        }
        rememberFiles(of: owner)
        workspace?.closeIfEmpty(self)
    }

    func receive(_ document: Document) {
        add(document)
        activate(document)
    }

    /// Lets go of every tab, once the user has agreed to what happens to unsaved changes.
    func discardAll() {
        for document in allDocuments {
            retire(document)
        }
        for project in projects + [loose] { (project.documents, project.active, project.groups) = ([], nil, .init()) }
    }

    // MARK: Folder

    func openPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = false
        panel.message = "Open a project folder or files"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { open(url) }
    }

    /// Returns the window the file is now shown in, which is another one if it was already open there.
    @discardableResult
    func open(_ url: URL) -> AppModel {
        let url = url.standardizedFileURL
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            if let existing = projects.first(where: { $0.folder?.path == url.path }) {
                switchTo(existing)
                return self
            }
            let added = Project(folder: url)
            if project === loose {
                // Loose files come along, so nothing disappears behind the new project.
                added.documents = loose.documents
                added.active = loose.active
                added.groups = loose.groups
                loose.documents = []
                loose.active = nil
                loose.groups = .init()
                preferences.sessions[""] = nil
            }
            projects.append(added)
            switchTo(added)
            rememberFiles()
            return self
        }
        if let existing = documents.first(where: { $0.url?.path == url.path }) {
            activate(existing)
            return self
        }
        // Two copies of one file would overwrite each other.
        if let held = workspace?.holder(of: url), held.model !== self || !isMain {
            held.model.show(held.document)
            return held.model
        }
        do {
            let document = try Document(contentsOf: url)
            add(document)
            activate(document)
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        } catch {
            alert("Could not open “\(url.lastPathComponent)”", error.localizedDescription)
        }
        return self
    }

    /// Brings this window and one of its tabs to the front.
    private func show(_ document: Document) {
        if let owner = owner(of: document) { switchTo(owner) }
        activate(document)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Follows the folder of the project in front.
    private func watch() {
        watcher?.stop()
        watcher = folder.map { url in
            FolderWatcher(url) { [weak self] paths in
                self?.diskChanged()
                let sources = paths.filter { ($0.hasSuffix(".py") || $0.hasSuffix(".pyi") || $0.hasSuffix("pyproject.toml")) && !$0.contains("/site-packages/") }
                self?.python.filesChanged(sources.prefix(500).map { URL(filePath: $0) })
            }
        }
        reloadTree()
        refreshEnvironments()
    }

    func diskChanged() {
        reloadTree()
        documents.forEach { $0.reloadIfChanged() }
        refreshEnvironments()
    }

    private func reloadTree() {
        guard let folder else { return rows = [] }
        var result: [TreeRow] = []
        func visit(_ directory: URL, depth: Int) {
            let children = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            let entries = children.filter { !Self.hiddenNames.contains($0.lastPathComponent) }
                .map { (url: $0, isFolder: (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false) }
                .sorted {
                    $0.isFolder != $1.isFolder ? $0.isFolder
                        : $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
                }
            for entry in entries {
                let isExpanded = entry.isFolder && expanded.contains(entry.url.path)
                result.append(TreeRow(url: entry.url, depth: depth, isFolder: entry.isFolder, isExpanded: isExpanded))
                if isExpanded { visit(entry.url, depth: depth + 1) }
            }
        }
        visit(folder, depth: 0)
        if result != rows { rows = result }
    }

    func setExpanded(_ url: URL, _ isExpanded: Bool) {
        if isExpanded { expanded.insert(url.path) } else { expanded.remove(url.path) }
        reloadTree()
    }

    func activateRow(_ row: TreeRow) {
        if row.isFolder { setExpanded(row.url, !row.isExpanded) } else { open(row.url) }
    }

    func displayPath(_ url: URL) -> String {
        if let folder, url.path.hasPrefix(folder.path + "/") { return String(url.path.dropFirst(folder.path.count + 1)) }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }

    // MARK: Panel

    /// ⌘T: shows the terminal and gives it the keyboard; pressed again there, hides it.
    func toggleTerminal() {
        if panel == .terminal, terminal.view.window?.firstResponder === terminal.view { hidePanel() } else { showTerminal() }
    }

    func showTerminal() {
        startTerminal()
        panel = .terminal
        terminal.view.focus()
    }

    /// The shell starts in the project folder, or beside the current file when no folder is open.
    func startTerminal() {
        let project = project
        project.hasTerminal = true
        terminal.onExit = { [weak self, weak project] in if self?.panel == .terminal, self?.project === project { self?.hidePanel() } }
        terminal.start(in: folder ?? active?.url?.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser)
    }

    var canPreview: Bool { active.map { $0.language == .markdown || RDFGraph.reads($0.language) } ?? false }

    func togglePreview() {
        guard let active, canPreview else { return NSSound.beep() }
        active.showsPreview.toggle()
    }

    func hidePanel() {
        panel = nil
        // Give the keyboard back to the code.
        if let view = active?.editor.textView { DispatchQueue.main.async { view.window?.makeFirstResponder(view) } }
    }

    // MARK: Files

    func submit(_ prompt: Prompt, _ input: String) {
        let value = input.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return }
        do {
            switch prompt {
            case .goToLine:
                if let line = Int(value) { active?.editor.goTo(line: line) }
            case .renameSymbol:
                Task { await renameSymbol(to: value) }
            case .newGroup(let document):
                group(document, as: value)
            case .renameGroup(let group):
                update(group) { $0.name = value }
            case .addPackage:
                addPackages(value.split(separator: " ").map(String.init))
            case .newFile(let parent):
                let url = parent.appending(path: value)
                guard !FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: url)
                if parent != folder { expanded.insert(parent.path) }
                reloadTree()
                open(url)
            case .newFolder(let parent):
                try FileManager.default.createDirectory(at: parent.appending(path: value), withIntermediateDirectories: true)
                if parent != folder { expanded.insert(parent.path) }
                reloadTree()
            case .rename(let url):
                guard !value.contains("/") else { throw CocoaError(.fileWriteInvalidFileName) }
                let destination = url.deletingLastPathComponent().appending(path: value)
                try FileManager.default.moveItem(at: url, to: destination)
                for window in workspace?.all ?? [self] { window.moved(url, to: destination) }
                reloadTree()
                refreshEnvironments()
            }
        } catch {
            alert("That did not work", error.localizedDescription)
        }
    }

    /// Follows a file or folder that was renamed.
    private func moved(_ url: URL, to destination: URL) {
        for document in allDocuments {
            guard let path = document.url?.path, path == url.path || path.hasPrefix(url.path + "/") else { continue }
            document.moved(to: URL(filePath: destination.path + path.dropFirst(url.path.count)))
            guard document.notebook == nil, document.graph == nil, document.pdf == nil, document.viewer == nil, document.media == nil else { continue }
            let language = Language.detect(filename: document.name, content: document.editor.text)
            if language != document.language { setLanguage(language, for: document) }
        }
        rememberFiles()
    }

    func trash(_ url: URL) {
        let windows = (workspace?.all ?? [self]).map { window in
            (window, window.allDocuments.filter { $0.url?.path == url.path || $0.url?.path.hasPrefix(url.path + "/") == true })
        }
        guard windows.allSatisfy({ $0.0.confirmClose($0.1) }) else { return }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            for (window, affected) in windows { affected.forEach(window.remove) }
            reloadTree()
        } catch {
            alert("Could not move “\(url.lastPathComponent)” to the Trash", error.localizedDescription)
        }
    }

    // MARK: Documents

    func newGraph() {
        let document = Document(graph: GraphViewer())
        add(document)
        activate(document)
    }

    func newDocument() {
        let document = Document()
        add(document)
        activate(document)
    }

    private func add(_ document: Document) {
        documents.append(document)
        document.projectPath = folder?.path
        document.editor.onChange = { [weak self, weak document] in
            if let document {
                document.keepDraft()
                document.textVersion += 1
                self?.scheduleCheck(document)
            }
        }
        document.editor.onSelectionChange = { [weak self, weak document] in
            if let document { self?.highlightOccurrences(in: document) }
        }
        document.editor.textView.onCommandClick = { [weak self] in self?.goToDefinition() }
        document.editor.textView.onCommandRightClick = { [weak self] in self?.findUsages() }
        document.media?.reveal = { [weak self, weak document] in
            // Asked through the window that holds the tab now.
            guard let self, let document else { return }
            (document.url.flatMap { self.workspace?.holder(of: $0)?.model } ?? self).show(document)
        }
        document.notebook?.makeCommand = { [weak self, weak document] in
            // Asked through the window that holds the tab now.
            guard let self, let document, let url = document.url else { return nil }
            let holder = workspace?.holder(of: url)?.model ?? self
            holder.updateChoice(document)
            return holder.tools.uv.map { NotebookKernel.command(for: url, choice: document.choice, uv: $0) }
        }
        updateChoice(document)
    }

    func activate(_ document: Document) {
        if active !== document { active?.editor.assist.dismiss() }
        active = document
        document.editor.setFontSize(preferences.fontSize)
        document.notebook?.setFontSize(preferences.fontSize)
        rememberFiles()
        updateChoice(document)
        scheduleCheck(document, delay: .zero)
        if let notebook = document.notebook { return notebook.focusSelected() }
        if let graph = document.graph { return graph.focusFirst() }
        DispatchQueue.main.async {
            let view: NSView = document.viewer?.pane ?? document.media?.pane ?? document.pdf?.pane.view ?? document.editor.textView
            view.window?.makeFirstResponder(view)
        }
    }

    func activateNeighbor(_ offset: Int) {
        // Tabs folded away in a group are skipped.
        let shown = tabItems.compactMap(\.document)
        guard let active, let index = shown.firstIndex(where: { $0 === active }) else { return }
        activate(shown[(index + offset + shown.count) % shown.count])
    }

    // MARK: Recordings

    /// What the Playback menu acts on: the recording in front, or else the one that plays behind it.
    var playback: MediaViewer? { active?.media ?? MediaViewer.current }

    /// Text being typed, to put the time of a recording in.
    var canInsertTime: Bool {
        guard let active, MediaViewer.current != nil else { return false }
        return active.media == nil && active.viewer == nil && active.pdf == nil && active.graph == nil && active.notebook == nil
    }

    func insertTime() {
        guard canInsertTime, let active, let media = MediaViewer.current else { return NSSound.beep() }
        active.editor.textView.insertText("[\(MediaTime.text(media.time))] ", replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    // MARK: Tab groups

    /// What the row of tabs shows, in order.
    enum TabItem: Identifiable {
        case label(TabGroup, count: Int)
        case tab(Document, TabGroup?)

        var id: UUID {
            switch self {
            case .label(let group, _): group.id
            case .tab(let document, _): document.id
            }
        }

        var document: Document? { if case .tab(let document, _) = self { document } else { nil } }
    }

    var groups: [TabGroup] { project.groups.all }

    var tabItems: [TabItem] {
        let byID = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
        return project.groups.items(order: documents.map(\.id), active: active?.id).compactMap { item in
            switch item {
            case .label(let group, let count): .label(group, count: count)
            case .tab(let id, let group): byID[id].map { .tab($0, group) }
            }
        }
    }

    func group(of document: Document) -> TabGroup? { project.groups.group(of: document.id) }

    /// Changes the groups, and the order of the tabs with them.
    private func arrange(_ change: (inout TabGroups<UUID>, inout [UUID]) -> Void) {
        let byID = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
        var order = documents.map(\.id)
        change(&project.groups, &order)
        documents = order.compactMap { byID[$0] }
        rememberFiles()
    }

    func group(_ document: Document, as name: String) {
        arrange { $0.insert(TabGroup(name: name, color: $0.nextColor), around: [document.id], order: &$1) }
    }

    /// Without a group, the tab leaves the one it is in.
    func move(_ document: Document, to group: TabGroup?) {
        arrange { groups, order in
            if let group { groups.add(document.id, to: group.id, order: &order) } else { groups.remove(document.id, order: &order) }
        }
    }

    func move(_ document: Document, to spot: TabGroups<UUID>.Spot) { arrange { $0.move(document.id, to: spot, order: &$1) } }

    func move(_ group: TabGroup, to spot: TabGroups<UUID>.Spot) { arrange { $0.move(group: group.id, to: spot, order: &$1) } }

    /// Makes a group of two tabs, one dropped on the other, and asks for its name. Escape keeps the one it got.
    func merge(_ document: Document, onto other: Document) {
        let taken = Set(groups.map(\.name))
        let name = (1...).lazy.map { $0 == 1 ? "Group" : "Group \($0)" }.first { !taken.contains($0) }!
        arrange { $0.insert(TabGroup(name: name, color: $0.nextColor), around: [other.id, document.id], order: &$1) }
        prompt = group(of: other).map(Prompt.renameGroup)
    }

    func update(_ group: TabGroup, _ change: (inout TabGroup) -> Void) { arrange { groups, _ in groups.update(group.id, change) } }

    func ungroup(_ group: TabGroup) { arrange { groups, _ in groups.dissolve(group.id) } }

    /// Closes every tab of a group, unless the user cancels at one with unsaved changes.
    func close(_ group: TabGroup) {
        let closing = documents.filter { self.group(of: $0)?.id == group.id }
        if confirmClose(closing) { closing.forEach(remove) }
    }

    func close(_ document: Document) {
        if confirmClose([document]) { remove(document) }
    }

    private func remove(_ document: Document) {
        retire(document)
        takeOut(document)
    }

    /// Asks about unsaved changes. Returns false if the user cancels.
    func confirmClose(_ closing: [Document]) -> Bool {
        for document in closing where document.isDirty {
            show(document)
            let alert = NSAlert()
            alert.messageText = "Save changes to “\(document.name)”?"
            alert.informativeText = "Your changes will be lost if you don’t save them."
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Don’t Save").hasDestructiveAction = true
            switch alert.runModal() {
            case .alertFirstButtonReturn: if !save(document) { return false }
            case .alertThirdButtonReturn: continue
            default: return false
            }
        }
        return true
    }

    @discardableResult
    func save(_ document: Document, as newLocation: Bool = false) -> Bool {
        // A picture or recording is never changed here, so there is nothing to write.
        if document.viewer != nil || document.media != nil { return true }
        // Text being typed into the page counts as part of the file.
        document.pdf?.pane.finishTyping()
        var destination = document.url
        if destination == nil || newLocation {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = document.url?.lastPathComponent ?? (document.graph == nil ? "untitled.py" : "untitled.graph")
            panel.directoryURL = document.url?.deletingLastPathComponent() ?? folder
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let chosen = panel.url else { return false }
            destination = chosen.standardizedFileURL
            // Two tabs on one file would overwrite each other.
            if let held = workspace?.holder(of: chosen.standardizedFileURL), held.document !== document {
                alert("“\(held.document.name)” is open in another tab", "Close that tab first, or choose another name.")
                return false
            }
        } else if document.changedOnDisk {
            let alert = NSAlert()
            alert.messageText = "“\(document.name)” was changed by another program"
            alert.informativeText = "Saving will replace those changes with yours."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }
        do {
            try document.write(to: destination!)
            rememberFiles()
            updateChoice(document)
            if document.pdf == nil { scheduleCheck(document, delay: .zero) }
            return true
        } catch {
            self.alert("Could not save “\(document.name)”", error.localizedDescription)
            return false
        }
    }

    func setLanguage(_ language: Language, for document: Document) {
        document.language = language
        document.editor.languageChanged()
        if language != .python { python.detach(document) }
        updateChoice(document)
    }

    func changeFontSize(by delta: CGFloat?) {
        // On a picture the same keys zoom.
        if let viewer = active?.viewer {
            return delta.map { $0 > 0 ? viewer.zoomIn() : viewer.zoomOut() } ?? viewer.fit()
        }
        if active?.media != nil { return }
        if let pdf = active?.pdf {
            return delta.map { $0 > 0 ? pdf.zoomIn() : pdf.zoomOut() } ?? pdf.fit()
        }
        if let graph = active?.graph {
            return delta.map { graph.zoom($0 > 0 ? 1.5 : 1 / 1.5) } ?? graph.reset()
        }
        preferences.fontSize = delta.map { min(32, max(9, preferences.fontSize + $0)) } ?? 13
        active?.editor.setFontSize(preferences.fontSize)
        active?.notebook?.setFontSize(preferences.fontSize)
    }

    func alert(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    // MARK: Python environments

    /// The choice the toolbar shows: the active Python file's, otherwise the folder's.
    var currentChoice: EnvironmentChoice {
        if let active, active.language == .python { return active.choice }
        return folderChoice
    }

    /// Keep Python controls out of the way while working on other files.
    var showsEnvironment: Bool {
        guard let active else { return folderChoice != .none }
        return active.language == .python
    }

    private func loadInterpreters() async {
        guard let uv = tools.uv else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let command = Command(uv, ["python", "list", "--only-installed", "--output-format", "json"], in: home)
        guard let result = await Shell.capture(command) else { return }
        interpreters = Interpreter.parse(result.output)
        documents.forEach { scheduleCheck($0, delay: .zero) }
    }

    /// The folder a manual choice applies to, so each project remembers its own.
    private func scope(for location: URL?) -> URL? {
        guard let location else { return folder }
        let directory = (try? location.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? location : location.deletingLastPathComponent()
        if let project = EnvironmentDiscovery.project(containing: directory) { return project.environmentRoot }
        if let folder, location.path == folder.path || location.path.hasPrefix(folder.path + "/") { return folder }
        return directory
    }

    private var currentLocation: URL? {
        if let active, active.language == .python, let url = active.url { return url }
        return folder
    }

    private func resolve(_ location: URL, text: String?) -> EnvironmentChoice {
        let automatic = EnvironmentDiscovery.automaticChoice(for: location, text: text)
        if automatic == .script { return .script }
        if let scope = scope(for: location), let path = preferences.manualEnvironments[scope.path],
           let environment = PythonEnvironment(at: URL(filePath: path)) { return .manual(environment) }
        return automatic
    }

    private func updateChoice(_ document: Document) {
        guard document.language == .python else { return }
        let choice = (document.url ?? folder).map { resolve($0, text: document.editor.text) } ?? .none
        if choice != document.choice {
            document.choice = choice
            scheduleCheck(document, delay: .zero)
        }
    }

    func refreshEnvironments() {
        documents.forEach(updateChoice)
        let choice = folder.map { resolve($0, text: nil) } ?? .none
        if choice != folderChoice { folderChoice = choice }
        environmentScan?.cancel()
        environmentScan = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let folder else { return }
            let found = await Self.scan(folder)
            if !Task.isCancelled, found != environments { environments = found }
        }
    }

    @concurrent
    private nonisolated static func scan(_ folder: URL) async -> [PythonEnvironment] {
        EnvironmentDiscovery.environments(under: folder)
    }

    /// Passing nil goes back to automatic.
    func selectEnvironment(_ environment: PythonEnvironment?) {
        guard let scope = scope(for: currentLocation) else { return }
        preferences.manualEnvironments[scope.path] = environment?.root.path
        refreshEnvironments()
    }

    func chooseEnvironment() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = folder
        panel.message = "Choose a virtual environment folder, such as .venv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let environment = PythonEnvironment(at: url) ?? PythonEnvironment(at: url.appending(path: ".venv")) {
            selectEnvironment(environment)
        } else {
            alert("No environment there", "“\(url.lastPathComponent)” does not contain a Python virtual environment.")
        }
    }

    var isAutomatic: Bool {
        if case .manual = currentChoice { return false }
        return true
    }

    private func runUV(_ steps: [[String]], in directory: URL, title: String) {
        guard let uv = tools.uv else {
            return alert("uv was not found", "Install it from docs.astral.sh/uv, then reopen Tern.")
        }
        showsOutput = true
        Task {
            _ = await runner.run(steps.map { Command(uv, $0, in: directory) }, title: title)
            environmentsMayHaveChanged()
        }
    }

    private func environmentsMayHaveChanged() {
        refreshEnvironments()
        for document in documents where document.language == .python { scheduleCheck(document, delay: .zero) }
    }

    func sync() {
        if currentChoice == .script, let active, let url = active.url {
            guard !active.isDirty || save(active) else { return }
            return runUV([["sync", "--script", url.path]], in: url.deletingLastPathComponent(), title: "Script environment")
        }
        guard case .project(let project, _) = currentChoice else { return }
        runUV([["sync"]], in: project.root, title: "uv sync")
    }

    /// Creates an environment, or moves a project to another Python version.
    func usePython(_ interpreter: Interpreter) {
        if case .project(let project, _) = currentChoice {
            runUV([["python", "pin", interpreter.minorVersion], ["sync"]], in: project.environmentRoot, title: "Python \(interpreter.minorVersion)")
        } else if let scope = scope(for: currentLocation) {
            runUV([["venv", "--python", interpreter.version]], in: scope, title: "New environment")
        }
    }

    private func addPackages(_ names: [String]) {
        switch currentChoice {
        case .project(let project, _):
            runUV([["add"] + names], in: project.root, title: "Add package")
        case .script:
            guard let active, let url = active.url, save(active) else { return }
            runUV([["add", "--script", url.path] + names], in: url.deletingLastPathComponent(), title: "Add package")
        case .manual(let environment), .folder(let environment):
            runUV([["pip", "install", "--python", environment.python.path] + names],
                  in: environment.root.deletingLastPathComponent(), title: "Install package")
        case .none:
            alert("No environment yet", "Create an environment first, from the Python menu in the toolbar.")
        }
    }

    // MARK: Running

    var canRun: Bool { active.map { RunPlan.canRun($0.language) } ?? false }

    /// A notebook runs in its own kernel, beside whatever the output panel runs.
    var isRunning: Bool { active?.notebook.map(\.isBusy) ?? runner.isRunning }

    func stop() {
        if let notebook = active?.notebook { notebook.stop() } else { runner.stop() }
    }

    func run() {
        if let notebook = active?.notebook { return notebook.runAll() }
        guard let document = active, canRun, !runner.isRunning else { return }
        if document.isDirty || document.url == nil { guard save(document) else { return } }
        guard let url = document.url else { return }
        updateChoice(document)
        switch RunPlan.make(file: url, language: document.language, choice: document.choice, tools: tools) {
        case .openInBrowser(let url):
            // Asking for https picks the browser even when an editor owns .html files.
            let browser = URL(string: "https://example.com").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
            if let browser {
                NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.open(url)
            }
        case .unavailable(let reason):
            alert("Cannot run “\(document.name)”", reason)
        case .command(let command):
            showsOutput = true
            Task {
                _ = await runner.run([command], title: document.name)
                environmentsMayHaveChanged()
            }
        }
    }

    // MARK: Checking

    func scheduleCheck(_ document: Document, delay: Duration = .milliseconds(450)) {
        checks[document.id]?.cancel()
        // Cells are not checked yet.
        guard document.notebook == nil, document.graph == nil, document.media == nil else { return }
        checks[document.id] = Task { [weak self, weak document] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            // A half-typed name is not a mistake yet.
            while !Task.isCancelled, document?.editor.assist.isCompleting == true { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled, let self, let document else { return }
            // Inline script metadata may have been typed or removed.
            updateChoice(document)
            let version = document.editor.version
            let problems = Lint.visible(await problems(for: document), in: document.editor.text)
            guard !Task.isCancelled, version == document.editor.version else { return }
            document.problems = problems
            document.editor.problemsChanged()
        }
    }

    private func problems(for document: Document) async -> [Problem] {
        let (text, language) = (document.editor.text, document.language)
        guard language == .python else { return await Self.check(text, language) }
        if document.choice == .script { await findScriptEnvironment(document) }
        // Installed packages are for reading; their problems are not the user's.
        let isInstalled = document.url.map { $0.path.contains("/site-packages/") || $0.path.contains("/.cache/") } ?? false
        async let lint = lintProblems(for: document, text: text)
        let version = document.editor.version
        let checked: [Problem]
        if let problems = await serverProblems(for: document) {
            checked = problems
        } else {
            checked = await parserProblems(for: document, text: text)
        }
        let found = await lint
        if isInstalled { return [] }
        if let found { document.editor.addUnused(found.unused, version: version) }
        return Lint.merge(checked, found?.problems ?? [], text: text)
    }

    /// What Ruff says, or nil if it cannot run. Ruff only reads the code.
    private func lintProblems(for document: Document, text: String) async -> (problems: [Problem], unused: [NSRange])? {
        guard let uv = tools.uv else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        var arguments = ["tool", "run", "ruff", "check", "--output-format", "json", "--exit-zero", "--no-fix", "--no-cache",
                         "--stdin-filename", document.url?.path ?? "untitled.py"]
        if !Lint.isConfigured(at: document.url?.deletingLastPathComponent() ?? home) { arguments += ["--select", Lint.defaultRules, "--ignore", Lint.layoutRules] }
        // Started from the home folder, like the server, for the same reason.
        guard let result = await Shell.capture(Command(uv, arguments + ["-"], in: home), input: text), result.status == 0 else { return nil }
        return Lint.problems(from: result.output, text: text)
    }

    /// Everything the language server knows about a file, or nil if there is no server.
    private func serverProblems(for document: Document) async -> [Problem]? {
        attachServer(document)
        guard let server = document.server, await server.isReady(), document.server === server else { return nil }
        let (version, lines) = (document.editor.version, document.editor.lines)
        let parameters: JSON = ["textDocument": server.sync(document)]
        async let report = server.request("textDocument/diagnostic", parameters)
        async let colors = server.request("textDocument/semanticTokens/full", parameters)
        guard let report = await report else { return nil }
        let result = LSP.diagnostics(report, lines, environmentKnown: environment(for: document) != nil)
        if let colors = await colors {
            document.editor.setSemantics(LSP.semanticTokens(colors, legend: server.tokenLegend, lines), unused: result.unused, version: version)
        }
        return result.problems
    }

    /// The environment Python code in this file runs in, if it exists yet.
    func environment(for document: Document) -> PythonEnvironment? {
        if document.choice == .script { return document.url.flatMap { scriptEnvironments[$0.path] } }
        return document.choice.environment
    }

    private func attachServer(_ document: Document) {
        guard let uv = tools.uv else { return }
        let environment = environment(for: document)
        let python = environment?.root ?? interpreters.first.map { URL(filePath: $0.path) }
        let installed = environment?.sitePackages.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
        self.python.attach(document, root: serverRoot(for: document), python: python, installed: installed, uv: uv)
    }

    private func serverRoot(for document: Document) -> URL {
        guard let url = document.url else { return folder ?? FileManager.default.temporaryDirectory }
        let parent = url.deletingLastPathComponent()
        if case .project(let project, _) = document.choice { return project.root }
        // The whole home folder is too much to read for one file.
        if let folder, url.path.hasPrefix(folder.path + "/"), folder.path != FileManager.default.homeDirectoryForCurrentUser.path { return folder }
        return parent
    }

    /// Asks uv where a script's environment is. It only exists after the script has run or been synced.
    private func findScriptEnvironment(_ document: Document) async {
        guard let uv = tools.uv, let url = document.url else { return }
        let command = Command(uv, ["python", "find", "--script", url.path], in: FileManager.default.homeDirectoryForCurrentUser)
        guard let result = await Shell.capture(command), result.status == 0 else { return }
        let path = String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // Without an environment uv names a plain interpreter instead.
        let root = URL(filePath: path).deletingLastPathComponent().deletingLastPathComponent()
        let environment = PythonEnvironment(at: root)
        if scriptEnvironments[url.path] != environment { scriptEnvironments[url.path] = environment }
    }

    /// Syntax and imports only, for when the language server is unavailable.
    private func parserProblems(for document: Document, text: String) async -> [Problem] {
        // Parse with an installed Python of the same version, never with the folder's own
        // interpreter: opening a file must not run code that came with it.
        let environment = environment(for: document)
        guard let interpreter = interpreters.first(where: { $0.minorVersion == environment?.minorVersion }) ?? interpreters.first else { return [] }
        let command = Command(URL(filePath: interpreter.path), ["-I", "-c", PythonChecker.script], in: URL(filePath: "/"))
        guard let result = await Shell.capture(command, input: text),
              let report = try? JSONDecoder().decode(PythonChecker.Report.self, from: result.output) else { return [] }

        var available: Set<String>?
        if let environment {
            var local = [document.url?.deletingLastPathComponent(), folder].compactMap(\.self)
            if case .project(let project, _) = document.choice { local += [project.root, project.root.appending(path: "src")] }
            let modules = await Self.modules(environment, local)
            document.editor.importableModules = modules.union(report.stdlib)
            available = modules
        } else {
            document.editor.importableModules = Set(report.stdlib)
        }
        return PythonChecker.problems(from: report, text: text, available: available)
    }

    @concurrent
    private nonisolated static func check(_ text: String, _ language: Language) async -> [Problem] {
        Checker.problems(in: text, language: language)
    }

    @concurrent
    private nonisolated static func modules(_ environment: PythonEnvironment, _ folders: [URL]) async -> Set<String> {
        folders.reduce(into: environment.importableModules()) { $0.formUnion(PythonEnvironment.modules(in: $1)) }
    }

    func apply(_ fix: Problem.Fix, in document: Document) {
        switch fix {
        case .declarePrefix(let name, let iri):
            let view = document.editor.textView
            let selection = view.selectedRange()
            let edit = Editing.declarePrefix(name, iri: iri, in: document.editor.text, language: document.language,
                                             before: document.problems.first { $0.fix == fix }?.range.location)
            view.apply(edit)
            // Stay where the user was working.
            if selection.location >= edit.range.location {
                view.setSelectedRange(NSRange(location: selection.location + edit.replacement.utf16.count, length: selection.length))
            }
        case .addPackage(let name):
            prompt = .addPackage(name)
        }
    }

    // MARK: Navigation

    private func ask(_ method: String, _ extra: [String: JSON] = [:], beeps: Bool = true) async -> (document: Document, answer: JSON)? {
        guard let document = active, document.language == .python, let server = document.server, server.state == .ready else {
            if beeps { NSSound.beep() }
            return nil
        }
        var parameters: [String: JSON] = ["textDocument": server.sync(document), "position": document.editor.position(of: document.editor.textView.selectedRange().location)]
        parameters.merge(extra) { $1 }
        guard let answer = await server.request(method, .object(parameters)) else { return nil }
        return (document, answer)
    }

    func go(to location: LSP.Location) {
        if let active, let url = active.url { history.append(.init(url: url, line: active.line, column: active.column)) }
        jump(to: location)
    }

    private func jump(to location: LSP.Location) {
        let shown = open(location.url)
        guard shown.active?.url?.path == location.url.standardizedFileURL.path else { return }
        shown.active?.editor.goTo(line: location.line, column: location.column)
    }

    func goBack() {
        guard let last = history.popLast() else { return NSSound.beep() }
        jump(to: last)
    }

    func goToDefinition() {
        Task {
            var found: [LSP.Location] = []
            if let (document, answer) = await ask("textDocument/definition", beeps: false) {
                found = LSP.locations(answer)
                // On the definition itself, show where it is used instead.
                if found.count == 1, found[0].url.standardizedFileURL.path == document.url?.path, found[0].line == document.line { return findUsages() }
            }
            if found.isEmpty { found = await importedDefinitions() }
            switch found.count {
            case 0: NSSound.beep()
            case 1: go(to: found[0])
            default: palette = .locations("Definitions", found)
            }
        }
    }

    /// Looks in the project for the module an import names, for when the language server does not know it.
    private func importedDefinitions() async -> [LSP.Location] {
        guard let document = active, document.language == .python, let url = document.url else { return [] }
        let view = document.editor.textView, code = view.string as NSString
        let word = view.wordRange(at: view.selectedRange().location)
        let line = code.substring(with: code.lineRange(for: word))
        guard word.length > 0, let target = ImportLookup.target(of: code.substring(with: word), onLine: line, in: view.string) else { return [] }
        let root = folder ?? url.deletingLastPathComponent()
        let paths = await Self.files(under: root)
        return ImportLookup.files(for: target, among: paths).map { path in
            let file = root.appending(path: path)
            let line = target.member.flatMap { member in (try? String(contentsOf: file, encoding: .utf8)).flatMap { ImportLookup.line(of: member, in: $0) } }
            return LSP.Location(url: file, line: line ?? 1, column: 1)
        }
    }

    func findUsages() {
        Task {
            guard let (_, answer) = await ask("textDocument/references", ["context": ["includeDeclaration": false]]) else { return }
            let found = LSP.locations(answer)
            if found.isEmpty { NSSound.beep() } else { palette = .locations("Usages", found) }
        }
    }

    func showSymbols() {
        Task {
            guard let (document, answer) = await ask("textDocument/documentSymbol"), document.url != nil else { return }
            palette = .symbols(LSP.symbols(answer))
        }
    }

    func startRename() {
        guard let view = active?.editor.textView else { return }
        let range = view.wordRange(at: view.selectedRange().location)
        guard range.length > 0 else { return NSSound.beep() }
        prompt = .renameSymbol((view.string as NSString).substring(with: range))
    }

    func renameSymbol(to name: String) async {
        // The answer counts lines and columns in the text the server has, so it needs what every tab holds now,
        // and those places are only right while nothing is typed.
        let tabs = (workspace?.all ?? [self]).flatMap(\.allDocuments)
        var versions: [UUID: Int] = [:]
        if let server = active?.server, server.state == .ready {
            for document in tabs where document.server === server {
                _ = server.sync(document)
                versions[document.id] = document.editor.version
            }
        }
        guard let (origin, answer) = await ask("textDocument/rename", ["newName": .string(name)]) else {
            return alert("Could not rename", "Python does not allow that name, or there is nothing to rename here.")
        }
        let changes = LSP.workspaceEdit(answer)
        guard !changes.isEmpty else { return alert("Nothing to rename", "Put the caret on a name defined in your own code.") }
        guard !changes.keys.contains(where: { $0.path.contains("/site-packages/") || $0.path.contains("/.cache/") }) else {
            return alert("Could not rename", "That name is defined in an installed package.")
        }
        let touched = tabs.filter { document in changes.keys.contains { $0.absoluteString == document.serverURI || $0.standardizedFileURL.path == document.url?.path } }
        // A tab the server does not follow is known to it only as the file on disk.
        guard touched.allSatisfy({ document in versions[document.id].map { $0 == document.editor.version } ?? !document.isDirty }) else {
            return alert("Nothing was renamed", "The text changed in the meantime, or another tab with this name has unsaved changes. Save, then try again.")
        }
        // Other files open as unsaved tabs, so every change can be seen and undone.
        for (url, edits) in changes {
            if url.absoluteString == origin.serverURI {
                origin.editor.apply(LSP.edits(edits, origin.editor.lines))
            } else if let held = workspace?.holder(of: url.standardizedFileURL), held.model !== self {
                held.document.editor.apply(LSP.edits(edits, held.document.editor.lines))
            } else {
                open(url)
                if let document = active, document.url?.path == url.standardizedFileURL.path { document.editor.apply(LSP.edits(edits, document.editor.lines)) }
            }
        }
        activate(origin)
    }

    private func highlightOccurrences(in document: Document) {
        guard document.language == .python else { return }
        highlight?.cancel()
        highlight = Task {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let server = document.server, server.state == .ready else { return }
            let (editor, version) = (document.editor, document.editor.version)
            let selection = editor.textView.selectedRange()
            var ranges: [NSRange] = []
            if selection.length == 0, editor.textView.wordRange(at: selection.location).length > 0 {
                let answer = await server.request("textDocument/documentHighlight", ["textDocument": server.sync(document), "position": editor.position(of: selection.location)])
                ranges = LSP.ranges(answer ?? .null, editor.lines)
            }
            guard !Task.isCancelled, version == editor.version else { return }
            editor.setOccurrences(ranges.count > 1 ? ranges : [])
        }
    }

    func format() {
        guard let document = active, document.language == .python, let uv = tools.uv else { return NSSound.beep() }
        Task {
            let (text, version) = (document.editor.text, document.editor.version)
            let name = document.url?.path ?? "untitled.py"
            let command = Command(uv, ["tool", "run", "ruff", "format", "--stdin-filename", name, "-"], in: FileManager.default.homeDirectoryForCurrentUser)
            guard let result = await Shell.capture(command, input: text), result.status == 0 else {
                return alert("Could not format “\(document.name)”", "Fix its syntax errors first. The first time, uv also needs the internet to fetch Ruff.")
            }
            guard version == document.editor.version else { return }
            let view = document.editor.textView
            let formatted = String(decoding: result.output, as: UTF8.self)
            if let edit = Editing.difference(from: text as NSString, to: formatted as NSString, caret: view.selectedRange().location) { view.apply(edit) }
        }
    }

    // MARK: Quick open

    /// The selected word or words, to start a search with.
    var searchSeed: String {
        guard let view = active?.editor.textView else { return "" }
        let selected = (view.string as NSString).substring(with: view.selectedRange())
        return selected.contains("\n") || selected.count > 80 ? "" : selected
    }

    /// Every line in the project's files that holds the text, unsaved changes included.
    func searchProject(_ query: String) async -> [PaletteItem] {
        guard let folder, query.count >= 2 else { return [] }
        var open: [String: String] = [:]
        for document in (workspace?.others.flatMap(\.allDocuments) ?? []) + allDocuments { if let url = document.url { open[url.path] = document.content } }
        let found = await Self.search(for: query, under: folder, open: open)
        return found.map { path, match in
            PaletteItem(id: "\(path):\(match.line)", title: match.text, subtitle: "\(path):\(match.line)", icon: .symbol(.word), search: match.text,
                        location: .init(url: folder.appending(path: path), line: match.line, column: match.column))
        }
    }

    @concurrent
    nonisolated private static func search(for query: String, under folder: URL, open: [String: String]) async -> [(String, ProjectSearch.Match)] {
        var result: [(String, ProjectSearch.Match)] = []
        for path in await files(under: folder).sorted() {
            guard result.count < 300, !Task.isCancelled else { break }
            let url = folder.appending(path: path)
            guard let text = open[url.path] ?? ProjectSearch.text(at: url) else { continue }
            result += ProjectSearch.matches(of: query, in: text, limit: 300 - result.count).map { (path, $0) }
        }
        return result
    }

    func paletteItems(_ palette: Palette) async -> [PaletteItem] {
        switch palette {
        case .search: return []
        case .files:
            guard let folder else { return [] }
            return await Self.files(under: folder).map { path in
                PaletteItem(id: path, title: (path as NSString).lastPathComponent, subtitle: (path as NSString).deletingLastPathComponent, icon: .file, search: path,
                            location: .init(url: folder.appending(path: path), line: 0, column: 0))
            }
        case .symbols(let symbols):
            guard let url = active?.url else { return [] }
            return symbols.enumerated().map { i, symbol in
                PaletteItem(id: "\(i)", title: symbol.name, subtitle: symbol.container ?? "", icon: .symbol(symbol.kind), search: symbol.name,
                            location: .init(url: url, line: symbol.line, column: symbol.column))
            }
        case .locations(_, let locations):
            var texts: [URL: [Substring]] = [:]
            return locations.enumerated().map { i, location in
                let lines = texts[location.url] ?? {
                    let open = documents.first { $0.url?.path == location.url.standardizedFileURL.path }?.editor.text
                    return (open ?? (try? String(contentsOf: location.url, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: false)
                }()
                texts[location.url] = lines
                let line = lines.indices.contains(location.line - 1) ? lines[location.line - 1].trimmingCharacters(in: .whitespaces) : location.url.lastPathComponent
                let place = "\(displayPath(location.url.standardizedFileURL)):\(location.line)"
                return PaletteItem(id: "\(i)", title: line, subtitle: place, icon: .symbol(.word), search: "\(line) \(place)", location: location)
            }
        }
    }

    func choose(_ item: PaletteItem) {
        palette = nil
        if item.location.line == 0 { open(item.location.url) } else { go(to: item.location) }
    }

    /// Paths relative to the folder, so they stay right when it is reached through a symlink.
    @concurrent
    nonisolated static func files(under folder: URL) async -> [String] {
        let skipped = hiddenNames.union([".venv", "venv", "node_modules", "dist", "build", ".build", ".idea", ".vscode"])
        guard let walker = FileManager.default.enumerator(atPath: folder.path) else { return [] }
        var result: [String] = []
        while let path = walker.nextObject() as? String, result.count < 50_000, !Task.isCancelled {
            let isFolder = walker.fileAttributes?[.type] as? FileAttributeType == .typeDirectory
            if skipped.contains((path as NSString).lastPathComponent) {
                if isFolder { walker.skipDescendants() }
            } else if !isFolder {
                result.append(path)
            }
        }
        return result
    }
}

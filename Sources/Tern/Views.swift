import AppKit
import SwiftUI
import TernCore

struct ContentView: View {
    @Bindable var model: AppModel
    @State private var outputHeight: CGFloat = 200
    @State private var columns: NavigationSplitViewVisibility
    /// The sidebar went by itself, for lack of room, and comes back by itself.
    @State private var gaveWay = false
    @Environment(\.openWindow) private var openWindow

    init(model: AppModel) {
        self.model = model
        _columns = State(initialValue: .automatic)
    }

    var body: some View {
        Group {
            if model.isMain {
                NavigationSplitView(columnVisibility: $columns) {
                    Sidebar(model: model)
                        .navigationSplitViewColumnWidth(min: 170, ideal: 232, max: 420)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxX } action: { model.sidebarWidth = max(0, $0) }
                } detail: {
                    detail
                }
            } else {
                // A window dragged out holds its files and their tools, not the project's tree.
                detail
            }
        }
        .navigationTitle(model.isMain ? model.folder?.lastPathComponent ?? "Tern" : model.active?.name ?? "Tern")
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .tint(Paint.accent)
        .overlay(alignment: .topLeading) {
            if model.isFullScreen {
                FullScreenButtons(model: model) { withAnimation { columns = columns == .detailOnly ? .all : .detailOnly } }
                    .padding(.top, model.menuBarOverlap)
                    .ignoresSafeArea(.container, edges: .top)
            }
        }
        .overlay(alignment: .top) {
            Group {
                if let palette = model.palette {
                    PaletteView(model: model, palette: palette).id(palette.title)
                } else if let prompt = model.prompt {
                    PromptView(model: model, prompt: prompt).id(prompt.id)
                }
            }
            .padding(.top, 20)
        }
        .background(WindowSetup(model: model))
        // Half a screen, beside another app, is too narrow for the files, the pages and their tools together.
        .onGeometryChange(for: Bool.self) { $0.size.width < 820 } action: { isNarrow in
            if isNarrow, columns != .detailOnly {
                (columns, gaveWay) = (.detailOnly, true)
            } else if !isNarrow, gaveWay {
                (columns, gaveWay) = (.all, false)
            }
        }
        .onAppear { if model.isMain { model.workspace?.openWindow = { openWindow(id: "file", value: $0) } } }
    }

    private var detail: some View {
            VStack(spacing: 0) {
                // The window buttons take the start of the row: alone, or with the sidebar button when the sidebar is hidden.
                // In full screen `FullScreenButtons` stand there instead.
                TopBar(model: model)
                    .padding(.leading, model.isMain ? (columns == .detailOnly ? 124 : 0) : 78)
                    .padding(.top, model.menuBarOverlap)
                if let viewer = model.active?.viewer {
                    PaneHost(pane: viewer.pane, focus: viewer.pane) { model.active?.viewer === viewer }
                } else if let media = model.active?.media {
                    PaneHost(pane: media.pane, focus: media.pane) { model.active?.media === media }
                        .overlay { MediaOverlay(viewer: media) }
                    MediaControls(viewer: media).id(ObjectIdentifier(media))
                } else if let pdf = model.active?.pdf {
                    PDFToolbar(viewer: pdf)
                    Paint.border.frame(height: 1)
                    PaneHost(pane: pdf.pane, focus: pdf.pane.view) { model.active?.pdf === pdf }
                } else if let notebook = model.active?.notebook {
                    NotebookView(viewer: notebook).id(ObjectIdentifier(notebook))
                } else if let graph = model.active?.graph {
                    GraphView(viewer: graph).id(ObjectIdentifier(graph))
                } else if let document = model.active {
                    HStack(spacing: 0) {
                        PaneHost(pane: document.editor.pane) { model.active === document }.frame(maxWidth: .infinity)
                        if document.showsPreview, document.language == .markdown {
                            Paint.border.frame(width: 1)
                            MarkdownPreview(model: model, document: document, version: document.textVersion).frame(maxWidth: .infinity)
                        } else if document.showsPreview, RDFGraph.reads(document.language) {
                            Paint.border.frame(width: 1)
                            RDFGraphView(document: document) { model.active === document }.id(document.id).frame(maxWidth: .infinity)
                        }
                    }
                } else {
                    Welcome(model: model)
                }
                if let panel = model.panel {
                    BottomPanel(model: model, panel: panel, height: $outputHeight)
                }
                if let viewer = model.active?.viewer {
                    ImageBar(viewer: viewer)
                } else if let pdf = model.active?.pdf {
                    PDFBar(viewer: pdf)
                } else if let graph = model.active?.graph {
                    GraphBar(viewer: graph).id(ObjectIdentifier(graph))
                } else if let document = model.active, document.notebook == nil, document.media == nil {
                    StatusBar(model: model, document: document)
                }
            }
            .background(Paint.background)
            .ignoresSafeArea(.container, edges: .top)
    }
}

/// Tabs and the run controls share the row of the window buttons.
private struct TopBar: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            if model.documents.isEmpty { Spacer() } else { TabStrip(model: model) }
            if model.showsEnvironment { EnvironmentMenu(model: model) }
            if model.isRunning {
                BarButton(title: "Stop", symbol: "stop.fill", isProminent: true) { model.stop() }.help("Stop (⌘.)")
            } else {
                BarButton(title: "Run", symbol: "play.fill", isProminent: model.canRun) { model.run() }
                    .disabled(!model.canRun)
                    .help("Run the current file (⌘R)")
            }
            if model.canPreview {
                let isRDF = model.active?.language != .markdown
                BarButton(title: isRDF ? "Graph" : "Preview", symbol: isRDF ? "point.3.connected.trianglepath.dotted" : "rectangle.righthalf.inset.filled",
                          isOn: model.active?.showsPreview == true) { model.togglePreview() }
                    .help(isRDF ? "Show or hide the graph of this file (⇧⌘M)" : "Show or hide the Markdown preview (⇧⌘M)")
            }
            if let document = model.active {
                BarButton(title: "Share", symbol: "square.and.arrow.up") { model.share(document, under: model.shareAnchor) }
                    .background(ShareAnchor(model: model))
                    .help("Share this file, or send it with AirDrop (⌥⌘A)")
            }
            BarButton(title: "Panel", symbol: "rectangle.bottomthird.inset.filled", isOn: model.panel != nil) {
                if model.panel == nil { model.panel = .output } else { model.hidePanel() }
            }
            .help("Show or hide the output (⌘J) and the terminal (⌘T)")
        }
        .padding(.horizontal, 12)
        .frame(height: 52)
    }
}

private struct BarButton: View {
    let title: String
    let symbol: String
    var isProminent = false
    var isOn = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: isProminent || !isEnabled ? 11 : 13))
                .foregroundStyle(isProminent ? Paint.onAccent : !isEnabled ? Paint.tertiary : isOn ? Paint.accent : isHovered ? Paint.text : Paint.secondary)
                .frame(width: 28, height: 28)
                .background(background, in: .rect(cornerRadius: 8))
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { isHovered = $0 }
        .animation(.hover, value: isHovered)
        .animation(.hover, value: isOn)
        .accessibilityLabel(title)
    }

    private var background: Color {
        if isProminent { return Paint.accent.opacity(isHovered ? 0.85 : 1) }
        return isOn || isHovered || !isEnabled ? Paint.hover : .clear
    }
}

/// Ties the model to its window: which one the menus act on, and what closing it does.
/// The main window's close button quits, so unsaved files are always asked about first.
private struct WindowSetup: NSViewRepresentable {
    let model: AppModel

    final class Probe: NSView {
        var model: AppModel?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window, let model else { return }
            model.window = window
            if let spot = model.spot {
                model.spot = nil
                // Under the pointer, where the tab was let go. After SwiftUI has placed the window itself.
                DispatchQueue.main.async { window.setFrameTopLeftPoint(NSPoint(x: spot.x - 160, y: spot.y + 20)) }
            }
            if let button = window.standardWindowButton(.closeButton) {
                button.target = model.isMain ? NSApp : self
                button.action = model.isMain ? #selector(NSApplication.terminate(_:)) : #selector(closeDetached)
            }
            observe(NSWindow.didBecomeKeyNotification, window) { model in model.workspace?.front = model }
            observe(NSWindow.willCloseNotification, window) { model in model.workspace?.windowClosed(model) }
            // Once it is done: macOS can still refuse it, and does not say so here.
            observe(NSWindow.willEnterFullScreenNotification, window) { [weak self] in $0.buttonPlaces = self?.buttonPlaces() ?? [] }
            observe(NSWindow.didEnterFullScreenNotification, window) { [weak self] in
                $0.isFullScreen = true
                self?.showTitleBar(false)
                self?.followMenuBar()
            }
            observe(MenuBarWatch.changed, nil) { [weak self] _ in self?.followMenuBar() }
            MenuBarWatch.start()
            observe(NSWindow.willExitFullScreenNotification, window) { [weak self] _ in self?.showTitleBar(true) }
            observe(NSWindow.didExitFullScreenNotification, window) {
                $0.isFullScreen = false
                $0.menuBarOverlap = 0
            }
            if window.isKeyWindow { model.workspace?.front = model }
        }

        private func observe(_ name: Notification.Name, _ window: NSWindow?, _ action: @escaping @MainActor @Sendable (AppModel) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let model = self?.model { action(model) } }
            })
        }

        /// In full screen macOS moves the title bar to a window of its own, an opaque strip over the tabs.
        /// Asking for it to hide by itself (`windowToolbarFullScreenVisibility`) does not always work.
        private func showTitleBar(_ shows: Bool) {
            guard let window, let bar = window.standardWindowButton(.closeButton) else { return }
            // All the strip holds: beside the bar macOS shows frosted panels in it when the pointer comes to the top.
            // The strip itself is clear, but macOS keeps setting how clear.
            guard let strip = bar.window, strip !== window else { return }
            strip.contentView?.isHidden = !shows
            strip.ignoresMouseEvents = !shows
        }

        /// Moves the tabs, and what is under them, below the menu bar for as long as it is there.
        private func followMenuBar() {
            guard let model, model.isFullScreen, let window else { return }
            // The strip comes along with the menu bar, and may have been drawn anew.
            showTitleBar(false)
            let overlap = MenuBarWatch.overlap(with: window)
            if overlap != model.menuBarOverlap { withAnimation(.easeOut(duration: 0.2)) { model.menuBarOverlap = overlap } }
        }

        /// Where the red, yellow and green buttons are, from the top left of the window.
        private func buttonPlaces() -> [CGRect] {
            guard let window else { return [] }
            return [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { type in
                guard let button = window.standardWindowButton(type), button.window === window else { return nil }
                let place = button.convert(button.bounds, to: nil)
                return CGRect(x: place.minX, y: window.frame.height - place.maxY, width: place.width, height: place.height)
            }
        }

        @objc private func closeDetached() {
            if let model { model.workspace?.close(model) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.model = model
        return probe
    }

    func updateNSView(_ view: Probe, context: Context) {}
}

/// Shows the pane of the active document. Each document keeps its own, with its scroll position and undo.
struct PaneHost: NSViewRepresentable {
    let pane: NSView
    /// What takes the keyboard when the pane appears.
    var focus: NSView?

    /// Whether the pane still belongs in this window. A window that a tab just left is drawn once more,
    /// and would otherwise take the pane back and close with it.
    let isCurrent: () -> Bool

    /// A pane moves between windows with its tab. SwiftUI also builds hosts it never shows, so one
    /// only takes the pane from another once it is on screen itself.
    final class Host: NSView {
        var pane: NSView?
        var focus: NSView?
        var isCurrent: () -> Bool = { false }

        private static let hosts = NSHashTable<Host>.weakObjects()

        override init(frame: NSRect) {
            super.init(frame: frame)
            Self.hosts.add(self)
        }

        required init?(coder: NSCoder) { fatalError("Not made from a file") }

        /// Has a right to its pane, and somewhere to show it.
        private var isEntitled: Bool { window != nil && pane != nil && isCurrent() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { adopt() }
            Self.settle()
        }

        /// Sized by hand: a pane put in before the window had a size would never learn it from resizing.
        override func layout() {
            super.layout()
            if let pane, pane.superview === self { pane.frame = bounds }
        }

        func adopt() {
            guard let pane, pane.superview !== self, isEntitled else { return }
            subviews.forEach { $0.removeFromSuperview() }
            pane.frame = bounds
            pane.autoresizingMask = []
            addSubview(pane)
            needsLayout = true
            if let focus { DispatchQueue.main.async { focus.window?.makeFirstResponder(focus) } }
        }

        /// Once SwiftUI is done moving things around, no pane may be left in a host that is going away.
        static func settle() {
            DispatchQueue.main.async {
                for host in hosts.allObjects where host.isEntitled {
                    if let holder = host.pane?.superview as? Host, holder.isEntitled { continue }
                    host.adopt()
                }
            }
        }
    }

    func makeNSView(context: Context) -> Host { Host() }

    func updateNSView(_ host: Host, context: Context) {
        (host.pane, host.focus, host.isCurrent) = (pane, focus, isCurrent)
        host.adopt()
        Host.settle()
    }

    static func dismantleNSView(_ host: Host, coordinator: ()) {
        host.isCurrent = { false }
        Host.settle()
    }
}

// MARK: Sidebar

private struct Sidebar: View {
    let model: AppModel
    @State private var selection: String?
    /// What macOS keeps free above the list by itself.
    @State private var safeTop: CGFloat = 52

    /// The plugin in place of the file tree, unless it was hidden meanwhile.
    private var plugin: Plugin? { model.plugins.selected.flatMap { model.plugins.isShown($0, in: model.folder) ? $0 : nil } }

    var body: some View {
        VStack(spacing: 0) {
            if let plugin { PluginPanel(model: model, plugin: plugin) } else { files }
            if !model.plugins.shown(in: model.folder).isEmpty || plugin != nil { PluginStrip(model: model) }
            if !model.projects.isEmpty { ProjectSwitcher(model: model) }
        }
        // In full screen the title bar may no longer hold the row of the window buttons free.
        .padding(.top, model.isFullScreen ? max(0, 52 + model.menuBarOverlap - safeTop) : 0)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { safeTop = $0 }
    }

    private var files: some View {
        List(selection: $selection) {
            if let folder = model.folder {
                Section(folder.lastPathComponent) {
                    ForEach(model.rows) { row in
                        FileRow(row: row, isSelected: row.id == selection)
                            .contentShape(.rect)
                            .simultaneousGesture(TapGesture().onEnded { model.activateRow(row) })
                            .modifier(FileDrag { point in
                                if !row.isFolder { model.workspace?.drop(row.url, from: model, at: point) }
                            })
                            .contextMenu { menu(for: row) }
                            .listRowSeparator(.hidden)
                    }
                }
                .collapsible(false)
            }
        }
        .listStyle(.sidebar)
        .onKeyPress(.return) {
            guard let row = selected else { return .ignored }
            model.activateRow(row)
            return .handled
        }
        .onKeyPress(.rightArrow) { expand(true) }
        .onKeyPress(.leftArrow) { expand(false) }
        .onChange(of: model.active?.url) { _, url in if let url { selection = url.path } }
        .overlay {
            if model.folder == nil {
                Button("Open Folder…") { model.openPanel() }
            }
        }
        .contextMenu {
            if let folder = model.folder {
                Button("New File…") { model.prompt = .newFile(folder) }
                Button("New Folder…") { model.prompt = .newFolder(folder) }
            }
        }
    }

    private var selected: TreeRow? { model.rows.first { $0.id == selection } }

    private func expand(_ value: Bool) -> KeyPress.Result {
        guard let row = selected, row.isFolder, row.isExpanded != value else { return .ignored }
        model.setExpanded(row.url, value)
        return .handled
    }

    @ViewBuilder
    private func menu(for row: TreeRow) -> some View {
        let parent = row.isFolder ? row.url : row.url.deletingLastPathComponent()
        if !row.isFolder {
            Button("Open in New Window") { model.workspace?.openInNewWindow(row.url, from: model) }
            Divider()
            Button("Share…") { model.share(row.url) }
            Button("AirDrop…") { model.airDrop(row.url) }
            Divider()
        }
        Button("New File…") { model.prompt = .newFile(parent) }
        Button("New Folder…") { model.prompt = .newFolder(parent) }
        Divider()
        Button("Rename…") { model.prompt = .rename(row.url) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.url]) }
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(row.url.path, forType: .string)
        }
        Divider()
        Button("Move to Trash", role: .destructive) { model.trash(row.url) }
    }
}

/// Bottom of the sidebar: the project in front, and a list of the others one click away.
private struct ProjectSwitcher: View {
    @Bindable var model: AppModel
    @State private var isHovered = false

    var body: some View {
        Button { model.showsProjects.toggle() } label: {
            HStack(spacing: 9) {
                ProjectTile(project: model.project)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.project.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Paint.text)
                    Text(subtitle).font(.system(size: 10.5)).foregroundStyle(Paint.secondary)
                }
                .lineLimit(1)
                .truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(isHovered ? Paint.secondary : Paint.tertiary)
            }
            .padding(.horizontal, 8)
            .frame(height: 42)
            .background(isHovered || model.showsProjects ? Paint.hover : .clear, in: .rect(cornerRadius: 9))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.hover, value: isHovered)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Paint.border.frame(height: 1) }
        .accessibilityLabel("Projects, \(model.project.name) in front")
        .popover(isPresented: $model.showsProjects, arrowEdge: .top) { ProjectList(model: model) }
    }

    private var subtitle: String {
        let others = model.projects.count - (model.folder == nil ? 0 : 1)
        if model.folder == nil { return "\(others) open" }
        return others == 0 ? model.project.path : "\(others) more open"
    }
}

private struct ProjectList: View {
    let model: AppModel
    @State private var opensHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Projects").font(.system(size: 11, weight: .medium)).foregroundStyle(Paint.secondary)
                .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 3)
            ForEach(model.projects) { project in
                Row(model: model, project: project)
            }
            Paint.border.frame(height: 1).padding(.vertical, 4)
            Button {
                model.showsProjects = false
                model.openPanel()
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(Paint.secondary)
                        .frame(width: 24, height: 24)
                        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Paint.strongBorder, style: .init(lineWidth: 1, dash: [3, 2])) }
                    Text("Open Project…").font(.system(size: 12))
                    Spacer()
                    Keycap("⌘O")
                }
                .padding(.horizontal, 8)
                .frame(height: 36)
                .background(opensHovered ? Paint.hover : .clear, in: .rect(cornerRadius: 8))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { opensHovered = $0 }
            .animation(.hover, value: opensHovered)
        }
        .padding(6)
        .frame(width: 280)
    }

    private struct Row: View {
        let model: AppModel
        let project: Project
        @State private var isHovered = false

        private var isInFront: Bool { project === model.project }

        var body: some View {
            HStack(spacing: 9) {
                ProjectTile(project: project)
                VStack(alignment: .leading, spacing: 1) {
                    Text(project.name).font(.system(size: 12, weight: isInFront ? .semibold : .regular)).foregroundStyle(Paint.text)
                    Text(project.path).font(.system(size: 10.5)).foregroundStyle(Paint.secondary)
                }
                .lineLimit(1)
                .truncationMode(.middle)
                Spacer(minLength: 4)
                if isHovered {
                    IconButton(title: "Close \(project.name)", symbol: "xmark", symbolSize: 8.5, weight: .bold) { model.close(project) }
                } else if project.hasUnsavedChanges {
                    Circle().fill(Paint.secondary).frame(width: 6, height: 6).frame(width: 20).help("Unsaved changes")
                } else if isInFront {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Paint.accent).frame(width: 20)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 42)
            .background(isInFront ? Paint.selected : isHovered ? Paint.hover : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
            .onTapGesture { model.switchTo(project) }
            .onHover { isHovered = $0 }
            .animation(.hover, value: isHovered)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isInFront ? [.isButton, .isSelected] : .isButton)
        }
    }
}

/// A project's initial on its own quiet color, so projects are told apart at a glance.
private struct ProjectTile: View {
    let project: Project

    private static let hues = [Theme.accent, Theme.terminal[4], Theme.terminal[5], Theme.terminal[3], Theme.terminal[2], Theme.terminal[1]]

    private var color: Color {
        let sum = project.name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 9973 }
        return Color(nsColor: Self.hues[sum % Self.hues.count])
    }

    var body: some View {
        Text(project.name.first.map { String($0).uppercased() } ?? "·")
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(color)
            .frame(width: 24, height: 24)
            .background(color.opacity(0.16), in: .rect(cornerRadius: 7))
            .accessibilityHidden(true)
    }
}

private struct FileRow: View {
    let row: TreeRow
    var isSelected = false

    private var isDimmed: Bool { row.url.lastPathComponent.hasPrefix(".") || row.url.lastPathComponent == "node_modules" }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Paint.tertiary)
                .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                .animation(.snappy(duration: 0.16), value: row.isExpanded)
                .opacity(row.isFolder ? 1 : 0)
                .frame(width: 10)
            FileIcon(name: row.url.lastPathComponent, isFolder: row.isFolder, isOpen: row.isExpanded, tint: isSelected ? Paint.accent : nil)
                .font(.system(size: 12))
            Text(row.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
        }
        .opacity(isDimmed ? 0.55 : 1)
        .padding(.leading, CGFloat(row.depth) * 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// A file's kind at a glance: a symbol in the quiet color of its language.
private struct FileIcon: View {
    let name: String
    var isFolder = false
    var isOpen = false
    /// Overrides the kind's own color, for the selected row.
    var tint: Color?

    var body: some View {
        let look = isFolder ? Look(isOpen ? "folder.fill" : "folder", Paint.secondary) : Self.look(for: name)
        Group {
            if let letters = look.letters {
                Text(letters).font(.system(size: 8, weight: .heavy, design: .rounded)).kerning(-0.2)
            } else {
                Image(systemName: look.symbol).symbolRenderingMode(.monochrome)
            }
        }
        .foregroundStyle(tint ?? look.color)
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }

    private struct Look {
        var symbol = "doc"
        var letters: String?
        var color: Color

        init(_ symbol: String, _ color: Color) { (self.symbol, self.color) = (symbol, color) }
        init(letters: String, _ color: Color) { (self.letters, self.color) = (letters, color) }
    }

    private static let red = Color(nsColor: Theme.terminal[1]), green = Color(nsColor: Theme.terminal[2]), amber = Color(nsColor: Theme.terminal[3])
    private static let blue = Color(nsColor: Theme.terminal[4]), purple = Color(nsColor: Theme.terminal[5]), teal = Color(nsColor: Theme.terminal[6])

    private static func look(for name: String) -> Look {
        let lower = name.lowercased()
        let kind = lower.split(separator: ".").count > 1 || lower.hasPrefix(".") ? String(lower.split(separator: ".").last ?? "") : ""
        // Names that say more than their extension.
        switch lower {
        case "dockerfile", "compose.yaml", "compose.yml", "docker-compose.yml", "docker-compose.yaml": return Look("shippingbox", blue)
        case "license", "licence", "license.md", "license.txt": return Look("checkmark.seal", amber)
        case "readme.md", "readme": return Look("book", blue)
        case "package.swift", "package.json", "pyproject.toml", "cargo.toml": return Look("shippingbox", amber)
        case "makefile", "build.sh": return Look("hammer", Paint.secondary)
        default: break
        }
        if lower.hasPrefix(".env") { return Look("key", amber) }
        if lower.hasPrefix(".git") { return Look("arrow.triangle.branch", red) }
        switch kind {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "icns", "ico", "tiff", "bmp": return Look("photo", purple)
        case _ where ["mp4", "m4v", "mov", "qt", "mpg", "mpeg", "3gp", "3g2", "mkv", "webm", "avi", "wmv", "flv", "ogv"].contains(kind): return Look("film", purple)
        case _ where MediaViewer.playable.contains(kind) || MediaViewer.foreign.contains(kind): return Look("waveform", teal)
        case "srt", "vtt": return Look("captions.bubble", Paint.secondary)
        case "svg": return Look("scribble.variable", amber)
        case "pdf": return Look("doc.richtext", red)
        case "zip", "tar", "gz", "tgz", "dmg": return Look("archivebox", Paint.secondary)
        case "lock": return Look("lock", Paint.tertiary)
        case "swift": return Look("swift", amber)
        case "csv", "tsv": return Look("tablecells", green)
        case "sql", "db", "sqlite": return Look("cylinder.split.1x2", blue)
        case "txt", "log": return Look("doc.text", Paint.secondary)
        case "ipynb": return Look("book.pages", amber)
        default: break
        }
        return switch Language.detect(filename: name, content: "") {
        case .python: Look("chevron.left.forwardslash.chevron.right", blue)
        case .javascript: Look(letters: "JS", amber)
        case .typescript: Look(letters: "TS", blue)
        case .json: Look("curlybraces", amber)
        case .html: Look("globe", red)
        case .css: Look("paintbrush.pointed", purple)
        case .turtle, .trig, .ntriples, .notation3, .xml: Look("point.3.connected.trianglepath.dotted", teal)
        case .sparql: Look("magnifyingglass", teal)
        case .markdown: Look("text.alignleft", blue)
        case .yaml, .toml: Look("gearshape", Paint.secondary)
        case .shell: Look("terminal", green)
        case .plain: Look("doc", Paint.secondary)
        }
    }
}

// MARK: Tabs

private struct TabStrip: View {
    let model: AppModel
    @State private var row = CGRect.zero
    /// What is being dragged, and what letting go would do now.
    @State private var dragged: UUID?
    @State private var landing: Landing?

    private struct Landing: Equatable {
        enum Action: Equatable { case move(TabGroups<UUID>.Spot), merge(UUID) }
        /// Where it shows: a line at one side of an item, or all of the item lit.
        enum Mark { case before, after, whole }

        let action: Action
        let item: UUID
        let mark: Mark
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    ForEach(model.tabItems) { item in
                        Group {
                            switch item {
                            case .label(let group, let count): label(group, count)
                            case .tab(let document, let group): tab(document, in: group)
                            }
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.tabPlaces[item.id] = $0 }
                        .opacity(dragged == item.id ? 0.45 : 1)
                        .overlay { if let landing, landing.item == item.id { LandingMark(mark: landing.mark) } }
                        .id(item.id)
                    }
                }
            }
            .scrollIndicators(.never)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { row = $0 }
            .onChange(of: model.active?.id) { _, id in if let id { proxy.scrollTo(id) } }
            // A window made narrower must not leave the tab in front out of sight. Once the row has its new size.
            .onChange(of: row.width) { DispatchQueue.main.async { if let id = model.active?.id { proxy.scrollTo(id) } } }
        }
        .frame(height: 28)
    }

    private func tab(_ document: Document, in group: TabGroup?) -> some View {
        Tab(document: document, isActive: document === model.active) {
            model.activate(document)
        } close: {
            model.close(document)
        }
        .modifier(GroupLine(color: group?.color))
        .modifier(TearOff(title: document.name) { point, place in
            follow(document.id, to: isInRow(point) ? landing(of: document, at: place.x) : nil)
        } drop: { point, place in
            follow(nil, to: nil)
            model.workspace?.drop(document, from: model, at: point) {
                switch landing(of: document, at: place.x)?.action {
                case .move(let spot): model.move(document, to: spot)
                case .merge(let id): model.documents.first { $0.id == id }.map { model.merge(document, onto: $0) }
                case nil: break
                }
            }
        })
        .contextMenu {
            TabGroupMenu(model: model, document: document)
            Divider()
            Button("Move to New Window") { model.workspace?.moveToNewWindow(document) }
            Divider()
            Button("Share…") { model.share(document) }
            Button("AirDrop…") { model.airDrop(document) }
        }
    }

    private func label(_ group: TabGroup, _ count: Int) -> some View {
        GroupLabel(model: model, group: group, count: count)
            .modifier(TearOff(title: group.name) { point, place in
                follow(group.id, to: isInRow(point) ? landing(of: group, at: place.x) : nil)
            } drop: { point, place in
                follow(nil, to: nil)
                if isInRow(point), case .move(let spot) = landing(of: group, at: place.x)?.action { model.move(group, to: spot) }
            })
    }

    // MARK: Dragging along the row

    private func follow(_ id: UUID?, to place: Landing?) {
        if dragged != id { dragged = id }
        if landing != place { landing = place }
    }

    private func isInRow(_ point: NSPoint) -> Bool {
        if case .stay = model.workspace?.target(at: point, from: model) { true } else { false }
    }

    /// The item under the pointer and how far along it the pointer is, from 0 to 1.
    private func item(at x: CGFloat) -> (item: AppModel.TabItem, along: CGFloat)? {
        for item in model.tabItems {
            // Half the gap to its neighbors counts too.
            if let place = model.tabPlaces[item.id], place.minX - 1...place.maxX + 1 ~= x { return (item, (x - place.minX) / max(1, place.width)) }
        }
        return nil
    }

    /// Behind the last tab, where the row is empty.
    private func end(at x: CGFloat) -> Landing? {
        guard let last = model.tabItems.last, let place = model.tabPlaces[last.id], x > place.maxX, x <= row.maxX else { return nil }
        return Landing(action: .move(.end), item: last.id, mark: .after)
    }

    /// In the middle of another tab the two become a group; at its sides, and anywhere within a group, the tab goes in between.
    private func landing(of document: Document, at x: CGFloat) -> Landing? {
        guard row.minX...row.maxX ~= x else { return nil }
        guard let (item, along) = item(at: x) else { return end(at: x) }
        switch item {
        case .label(let group, _):
            return along < 0.25 ? Landing(action: .move(.around(group.id, after: false)), item: group.id, mark: .before)
                : Landing(action: .move(.into(group.id)), item: group.id, mark: .whole)
        case .tab(let other, _) where other === document: return nil
        case .tab(let other, nil) where 0.25...0.75 ~= along: return Landing(action: .merge(other.id), item: other.id, mark: .whole)
        case .tab(let other, _): return Landing(action: .move(.beside(other.id, after: along >= 0.5)), item: other.id, mark: along >= 0.5 ? .after : .before)
        }
    }

    /// A group goes between tabs and other groups, never into one.
    private func landing(of group: TabGroup, at x: CGFloat) -> Landing? {
        guard row.minX...row.maxX ~= x else { return nil }
        guard let (item, along) = item(at: x) else { return end(at: x) }
        let other: TabGroup
        switch item {
        case .tab(let document, nil): return Landing(action: .move(.beside(document.id, after: along >= 0.5)), item: document.id, mark: along >= 0.5 ? .after : .before)
        case .tab(_, let holder?): other = holder
        case .label(let holder, _): other = holder
        }
        guard other.id != group.id else { return nil }
        let last = model.tabItems.last { if case .tab(_, let holder) = $0 { holder?.id == other.id } else { false } }?.id ?? other.id
        guard let start = model.tabPlaces[other.id]?.minX, let stop = model.tabPlaces[last]?.maxX else { return nil }
        let after = x >= (start + stop) / 2
        return Landing(action: .move(.around(other.id, after: after)), item: after ? last : other.id, mark: after ? .after : .before)
    }

    /// Shows where a dragged tab will go.
    private struct LandingMark: View {
        let mark: Landing.Mark

        var body: some View {
            Group {
                if mark == .whole {
                    RoundedRectangle(cornerRadius: 7).fill(Paint.accent.opacity(0.18)).strokeBorder(Paint.accent, lineWidth: 1.5)
                } else {
                    Capsule().fill(Paint.accent).frame(width: 2.5, height: 22)
                        .frame(maxWidth: .infinity, alignment: mark == .before ? .leading : .trailing)
                        // In the middle of the gap, but at the ends of the row still within it.
                        .padding(.horizontal, -1)
                }
            }
            .allowsHitTesting(false)
        }
    }

    /// The colored line under everything that belongs to a group.
    private struct GroupLine: ViewModifier {
        let color: TabGroup.Color?

        func body(content: Content) -> some View {
            content.overlay(alignment: .bottom) {
                // Reaches over the gap to the next tab, so the line runs on.
                if let color { color.paint.frame(height: 2).padding(.horizontal, -1).allowsHitTesting(false) }
            }
        }
    }

    /// The name of a group in front of its tabs. A click folds them away or brings them back.
    private struct GroupLabel: View {
        let model: AppModel
        let group: TabGroup
        let count: Int
        @State private var isHovered = false

        var body: some View {
            Button { model.update(group) { $0.isCollapsed.toggle() } } label: {
                HStack(spacing: 5) {
                    Text(group.name).font(.system(size: 11, weight: .semibold)).lineLimit(1).truncationMode(.tail).frame(maxWidth: 160)
                    if group.isCollapsed { Text("\(count)").font(.system(size: 11).monospacedDigit()).opacity(0.75) }
                }
                .fixedSize()
                .foregroundStyle(group.color.paint)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(group.color.paint.opacity(isHovered ? 0.24 : 0.15), in: .rect(cornerRadius: 6))
                .padding(.horizontal, 2)
                .frame(height: 28)
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .modifier(GroupLine(color: group.isCollapsed ? nil : group.color))
            .onHover { isHovered = $0 }
            .animation(.hover, value: isHovered)
            .contextMenu {
                Button(group.isCollapsed ? "Expand" : "Collapse") { model.update(group) { $0.isCollapsed.toggle() } }
                Button("Rename…") { model.prompt = .renameGroup(group) }
                Picker("Color", selection: Binding { group.color } set: { color in model.update(group) { $0.color = color } }) {
                    ForEach(TabGroup.Color.allCases, id: \.self) { Text($0.rawValue.capitalized) }
                }
                Divider()
                Button("Ungroup") { model.ungroup(group) }
                Button("Close Group") { model.close(group) }
            }
            .help(group.isCollapsed ? "Show the \(count) tabs of \(group.name)" : "Fold \(group.name) away")
            .accessibilityLabel("Group \(group.name), \(count) tabs")
            .accessibilityValue(group.isCollapsed ? "Collapsed" : "Expanded")
        }
    }

    private struct Tab: View {
        let document: Document
        let isActive: Bool
        let select: () -> Void
        let close: () -> Void
        @State private var isHovered = false

        @State private var closeHovered = false

        private var showsDot: Bool { document.isDirty && !isHovered }

        var body: some View {
            HStack(spacing: 4) {
                Button(action: select) {
                    HStack(spacing: 6) {
                        Group {
                            // Shows which tab the sound comes from.
                            if document.media?.isPlaying == true { Image(systemName: "speaker.wave.2.fill").foregroundStyle(Paint.accent).frame(width: 16) } else { FileIcon(name: document.name) }
                        }
                        .font(.system(size: 11))
                            .saturation(isActive || isHovered ? 1 : 0.6)
                            .opacity(isActive || isHovered ? 1 : 0.8)
                        Text(document.name).font(.system(size: 12)).foregroundStyle(isActive || isHovered ? Paint.text : Paint.secondary)
                    }
                    .padding(.leading, 9)
                    .frame(height: 28)
                    .contentShape(.rect)
                }
                .accessibilityAddTraits(isActive ? .isSelected : [])
                Button(action: close) {
                    ZStack {
                        Circle().fill(Paint.secondary).frame(width: 6, height: 6)
                            .scaleEffect(showsDot ? 1 : 0.4).opacity(showsDot ? 1 : 0)
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            .foregroundStyle(closeHovered ? Paint.text : Paint.secondary)
                            .scaleEffect(showsDot ? 0.6 : 1).opacity(showsDot ? 0 : 1)
                    }
                    .frame(width: 18, height: 18)
                    .background(closeHovered ? Paint.press : .clear, in: .rect(cornerRadius: 5))
                    .frame(width: 20, height: 28)
                    .contentShape(.rect)
                }
                .onHover { closeHovered = $0 }
                .opacity(isHovered || isActive || document.isDirty ? 1 : 0)
                .accessibilityLabel(document.isDirty ? "Close \(document.name), unsaved" : "Close \(document.name)")
            }
            .buttonStyle(.plain)
            .padding(.trailing, 4)
            .background(isActive ? Paint.hover : isHovered ? Paint.hover.opacity(0.6) : .clear, in: .rect(cornerRadius: 7))
            .onHover { isHovered = $0 }
            .animation(.hover, value: isHovered)
            .animation(.hover, value: closeHovered)
            .animation(.hover, value: isActive)
            .animation(.hover, value: document.isDirty)
            .help(document.url?.path ?? "Not saved yet")
        }
    }
}

/// Puts a tab in a group or takes it out, from its right-click menu and the menu bar.
struct TabGroupMenu: View {
    let model: AppModel
    let document: Document

    var body: some View {
        let current = model.group(of: document)
        let others = model.groups.filter { $0.id != current?.id }
        Button("New Group with Tab…") { model.prompt = .newGroup(document) }
        if !others.isEmpty {
            Menu("Add to Group") {
                ForEach(others) { group in Button(group.name) { model.move(document, to: group) } }
            }
        }
        if current != nil { Button("Remove from Group") { model.move(document, to: nil) } }
    }
}

extension TabGroup.Color {
    var paint: Color {
        let index = switch self {
        case .red: 1
        case .green: 2
        case .amber: 3
        case .blue: 4
        case .purple: 5
        case .teal: 6
        }
        return Color(nsColor: Theme.terminal[index])
    }
}

// MARK: Environment

private struct EnvironmentMenu: View {
    let model: AppModel
    @State private var isHovered = false

    var body: some View {
        Menu {
            Button { model.selectEnvironment(nil) } label: {
                if model.isAutomatic { Label("Automatic", systemImage: "checkmark") } else { Text("Automatic") }
            }
            if !model.environments.isEmpty {
                Section("Environments") {
                    ForEach(model.environments) { environment in
                        Button { model.selectEnvironment(environment) } label: {
                            let title = "\(environment.name) · \(environment.version) — \(model.displayPath(environment.root))"
                            if !model.isAutomatic, model.currentChoice.environment == environment {
                                Label(title, systemImage: "checkmark")
                            } else {
                                Text(title)
                            }
                        }
                    }
                }
            }
            Button("Choose Other…") { model.chooseEnvironment() }
            Divider()
            if case .project = model.currentChoice {
                Button("Sync Project") { model.sync() }
            }
            if model.currentChoice == .script {
                Button("Prepare Script Environment") { model.sync() }
            }
            Button("Add Package…") { model.prompt = .addPackage("") }
                .disabled(model.currentChoice == .none)
            if let title = versionMenuTitle, !model.interpreters.isEmpty {
                Menu(title) {
                    ForEach(model.interpreters) { interpreter in
                        Button("Python \(interpreter.version)") { model.usePython(interpreter) }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11))
                Text(title).font(.system(size: 12)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Paint.tertiary)
            }
            .foregroundStyle(Paint.secondary)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(isHovered ? Paint.hover : .clear, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(isHovered ? Paint.strongBorder : Paint.border) }
        .onHover { isHovered = $0 }
        .animation(.hover, value: isHovered)
        .disabled(model.runner.isRunning || (model.folder == nil && model.active?.language != .python))
        .help(help)
    }

    private var scriptEnvironment: PythonEnvironment? { model.active.flatMap(model.environment(for:)) }

    private var versionMenuTitle: String? {
        switch model.currentChoice {
        case .project: "Change Python Version"
        case .none: "Create Environment"
        case .script, .manual, .folder: nil
        }
    }

    private var title: String {
        switch model.currentChoice {
        case .script: scriptEnvironment.map { "Script · \($0.version)" } ?? "Script · not prepared"
        case .project(let project, nil): "\(project.name) · not synced"
        case .project(let project, let environment?): "\(project.name) · \(environment.version)"
        case .manual(let environment), .folder(let environment): "\(environment.name) · \(environment.version)"
        case .none: "No environment"
        }
    }

    private var symbol: String {
        switch model.currentChoice {
        case .project(_, nil), .none: "shippingbox"
        case .script where scriptEnvironment == nil: "shippingbox"
        default: "shippingbox.fill"
        }
    }

    private var help: String {
        switch model.currentChoice {
        case .script: "This script lists its own dependencies. uv gives it its own environment when you run or prepare it"
        case .project(_, nil): "uv creates the environment on the first run or sync"
        case .manual(let environment): "Chosen by hand: \(environment.root.path)"
        case .project(_, let environment?), .folder(let environment): "Chosen automatically: \(environment.root.path)"
        case .none: "No Python environment found for this file"
        }
    }
}

// MARK: Status bar

/// Under a picture: what it is, the pixel under the pointer, and how it is shown.
private struct ImageBar: View {
    @Bindable var viewer: ImageViewer

    var body: some View {
        HStack(spacing: 10) {
            if let pixels = viewer.pixels {
                Text(verbatim: "\(Int(pixels.width)) × \(Int(pixels.height))").monospacedDigit()
                Text(viewer.bytes.formatted(.byteCount(style: .file))).foregroundStyle(Paint.tertiary)
                if viewer.frames > 1 { Text("\(viewer.frames) frames").foregroundStyle(Paint.tertiary) }
            }
            if let probe = viewer.probe {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3).fill(Color(hex: probe.color)).frame(width: 11, height: 11)
                        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Paint.strongBorder) }
                    Text(probe.color).font(.system(size: 11, design: .monospaced))
                    Text(verbatim: "\(probe.x), \(probe.y)").monospacedDigit().foregroundStyle(Paint.tertiary)
                }
                .padding(.leading, 6)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Color under the pointer: \(probe.color)")
            }
            Spacer()
            Menu {
                Picker("Background", selection: $viewer.backdrop) {
                    ForEach(ImageViewer.Backdrop.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "checkerboard.rectangle").padding(.horizontal, 6).frame(height: 20).contentShape(.rect).modifier(HoverLift(plate: true))
            }
            .help("Background behind see-through pictures")
            .accessibilityLabel("Background")
            Menu {
                Button("Zoom to Fit") { viewer.fit() }.keyboardShortcut("0")
                Divider()
                ForEach([0.25, 0.5, 1, 2, 4, 8, 16], id: \.self) { scale in
                    Button("\(Int(scale * 100))%") { viewer.zoom(to: scale) }
                }
            } label: {
                Text(viewer.zoom, format: .percent.precision(.fractionLength(0))).monospacedDigit().padding(.horizontal, 6).frame(height: 20).contentShape(.rect)
                    .modifier(HoverLift(plate: true))
            }
            .help("Zoom: ⌘+ and ⌘−, pinch, or ⌘ with the scroll wheel. Double-click for actual size")
            .accessibilityLabel("Zoom")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .font(.system(size: 11))
        .foregroundStyle(Paint.secondary)
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: 30)
    }
}

private extension Color {
    /// A web color such as #1A2B3C, with two more digits for see-through.
    init(hex: String) {
        let digits = hex.dropFirst(), value = UInt64(digits, radix: 16) ?? 0
        let rgb = digits.count == 8 ? value >> 8 : value, alpha = digits.count == 8 ? Double(value & 0xFF) / 255 : 1
        self.init(.sRGB, red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255, opacity: alpha)
    }
}

private struct StatusBar: View {
    let model: AppModel
    let document: Document
    @State private var showsProblems = false

    var body: some View {
        HStack(spacing: 10) {
            if let first = document.problems.first {
                Button { showsProblems.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: first.severity.symbol).foregroundStyle(first.severity.color)
                        Text(document.problems.count == 1 ? first.message : "\(document.problems.count) problems").lineLimit(1)
                    }
                }
                .popover(isPresented: $showsProblems, arrowEdge: .top) { ProblemList(model: model, document: document) }
            } else {
                Label("No problems", systemImage: "checkmark.circle").labelStyle(.titleAndIcon).foregroundStyle(Paint.tertiary)
            }
            if document.language == .python, model.python.isStarting {
                Text("Starting Python support…")
            } else if document.language == .python, model.python.hasFailed {
                Button("Python support is unavailable. Try again") {
                    model.python.retry()
                    model.scheduleCheck(document, delay: .zero)
                }
                .help("uv could not start the ty language server. The first time, it needs the internet")
            }
            Spacer()
            Button { model.prompt = .goToLine } label: {
                Text("Ln \(document.line), Col \(document.column)").monospacedDigit().padding(.horizontal, 6).frame(height: 20).contentShape(.rect)
                    .modifier(HoverLift(plate: true))
            }
            .help("Go to line (⌘L)")
            Menu {
                ForEach(Language.allCases) { language in
                    Button(language.displayName) { model.setLanguage(language, for: document) }
                }
            } label: {
                Text(document.language.displayName).padding(.horizontal, 6).frame(height: 20).contentShape(.rect)
                    .modifier(HoverLift(plate: true))
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Change the language of this file")
        }
        .buttonStyle(.plain)
        .font(.system(size: 11))
        .foregroundStyle(Paint.secondary)
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: 30)
    }
}

private struct ProblemList: View {
    let model: AppModel
    let document: Document

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(document.problems) { problem in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: problem.severity.symbol).font(.system(size: 11)).foregroundStyle(problem.severity.color)
                        Button(problem.message) { document.editor.select(problem.range) }
                            .buttonStyle(.plain)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 12)
                        if let fix = problem.fix {
                            Button { model.apply(fix, in: document) } label: {
                                Text(title(of: fix)).font(.system(size: 11)).padding(.horizontal, 9).frame(height: 24)
                                    .background(Paint.hover, in: .rect(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .font(.system(size: 12))
            .padding(14)
        }
        .frame(width: 400)
        .frame(maxHeight: 280)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func title(of fix: Problem.Fix) -> String {
        switch fix {
        case .declarePrefix(let name, _): "Declare \(name):"
        case .addPackage: "Add Package…"
        }
    }
}

// MARK: Output

/// The program's output and the terminal share the space under the editor.
private struct BottomPanel: View {
    let model: AppModel
    let panel: AppModel.Panel
    @Binding var height: CGFloat
    @State private var dragStart: CGFloat?
    @State private var input = ""

    var body: some View {
        VStack(spacing: 0) {
            Paint.border.frame(height: 1)
                .overlay {
                    Color.clear.frame(height: 9).contentShape(.rect)
                        .pointerStyle(.rowResize)
                        .gesture(DragGesture(coordinateSpace: .global)
                            .onChanged { value in
                                let start = dragStart ?? height
                                dragStart = start
                                height = min(700, max(90, start - value.translation.height))
                            }
                            .onEnded { _ in dragStart = nil })
                }
            HStack(spacing: 4) {
                tab(model.runner.title.isEmpty ? "Output" : model.runner.title, .output)
                tab("Terminal", .terminal)
                if model.runner.isRunning { ProgressView().controlSize(.mini).padding(.leading, 4) }
                Spacer()
                if panel == .output { IconButton(title: "Clear the output", symbol: "trash", size: 22, weight: .regular) { model.runner.output.clear() } }
                IconButton(title: "Hide the panel", symbol: "xmark", size: 22, symbolSize: 9, weight: .bold) { model.hidePanel() }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(Paint.secondary)
            .padding(.leading, 8)
            .padding(.trailing, 10)
            .frame(height: 34)
            if panel == .terminal {
                Host(view: model.terminal.view).id(model.project.id).onAppear { model.startTerminal() }
            } else {
                Host(view: model.runner.output.scrollView)
            }
            if panel == .output, model.runner.isRunning {
                TextField("Type input for the program, then press Return", text: $input)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .padding(.horizontal, 16)
                    .frame(height: 30)
                    .onSubmit {
                        model.runner.send(input)
                        input = ""
                    }
            }
        }
        .frame(height: height)
    }

    private func tab(_ title: String, _ kind: AppModel.Panel) -> some View {
        Button {
            if kind == .terminal { model.showTerminal() } else { model.panel = .output }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: panel == kind ? .semibold : .regular))
                .foregroundStyle(panel == kind ? Paint.text : Paint.secondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(panel == kind ? Paint.hover : .clear, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
                .modifier(TabHover(isOn: panel == kind))
        }
        .accessibilityAddTraits(panel == kind ? .isSelected : [])
    }

    private struct Host: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}

// MARK: Palette

private struct PaletteView: View {
    let model: AppModel
    let palette: Palette
    @State private var query = ""
    @State private var items: [PaletteItem] = []
    @State private var matches: [PaletteItem] = []
    @State private var index = 0
    @State private var search: Task<Void, Never>?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(Paint.tertiary).frame(width: 20)
                TextField(palette.title, text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($isFocused)
                    .onSubmit(chooseSelected)
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onKeyPress(.escape) { dismiss(); return .handled }
            }
            .padding(.leading, 14)
            .padding(.trailing, 16)
            .frame(height: 52)
            if !matches.isEmpty {
                Paint.border.frame(height: 1)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(Array(matches.enumerated()), id: \.offset) { i, item in
                                row(item, isSelected: i == index).id(i).onTapGesture { model.choose(item) }
                            }
                        }
                        .padding(6)
                    }
                    .frame(height: CGFloat(min(matches.count, 10)) * 33 + 11)
                    .onChange(of: index) { _, index in proxy.scrollTo(index) }
                }
            }
        }
        .frame(width: 600)
        .modifier(PanelSurface(radius: 14))
        .shadow(color: .black.opacity(0.18), radius: 20, y: 12)
        .onAppear { isFocused = true }
        .onChange(of: isFocused) { _, focused in if !focused { dismiss() } }
        .onChange(of: query) { update() }
        .task {
            if palette == .search { return query = model.searchSeed }
            items = await model.paletteItems(palette)
            update()
        }
    }

    private func row(_ item: PaletteItem, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            switch item.icon {
            case .file: FileIcon(name: item.title, tint: isSelected ? Paint.accent : Paint.secondary)
            case .symbol(let kind): KindIcon(kind: kind)
            }
            Text(item.title).foregroundStyle(Paint.text).lineLimit(1)
            Text(item.subtitle).foregroundStyle(Paint.secondary).font(.system(size: 11)).lineLimit(1).truncationMode(.head)
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(isSelected ? Paint.selected : .clear, in: .rect(cornerRadius: 7))
        .contentShape(.rect)
    }

    private func update() {
        if palette == .search {
            // Searching reads the files again for every query, so wait until typing pauses.
            search?.cancel()
            search = Task {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                let found = await model.searchProject(query)
                guard !Task.isCancelled else { return }
                matches = found
                index = 0
            }
            return
        }
        index = 0
        guard !query.isEmpty else { return matches = Array(items.prefix(300)) }
        matches = items.compactMap { item in FuzzyMatch.score(query, path: item.search).map { ($0, item) } }
            .sorted { ($1.0, $0.1.search) < ($0.0, $1.1.search) }
            .prefix(60).map(\.1)
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        if !matches.isEmpty { index = (index + offset + matches.count) % matches.count }
        return .handled
    }

    private func chooseSelected() {
        if matches.indices.contains(index) { model.choose(matches[index]) }
    }

    private func dismiss() { if model.palette == palette { model.palette = nil } }
}

// MARK: Prompts and empty state

/// Asks for one line of text in the same place as the palette. Return confirms, Escape cancels.
private struct PromptView: View {
    let model: AppModel
    let prompt: AppModel.Prompt
    @State private var text: String
    @FocusState private var isFocused: Bool

    init(model: AppModel, prompt: AppModel.Prompt) {
        self.model = model
        self.prompt = prompt
        let initial = switch prompt {
        case .rename(let url): url.lastPathComponent
        case .addPackage(let name), .renameSymbol(let name): name
        case .renameGroup(let group): group.name
        default: ""
        }
        _text = State(initialValue: initial)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(Paint.tertiary).frame(width: 20)
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($isFocused)
                    .onSubmit(submit)
                    .onKeyPress(.escape) { dismiss(); return .handled }
            }
            .padding(.leading, 14)
            .padding(.trailing, 16)
            .frame(height: 52)
            Paint.border.frame(height: 1)
            HStack(spacing: 6) {
                Text(note).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                Keycap("return").padding(.leading, 10)
                Text(action)
            }
            .font(.system(size: 11))
            .foregroundStyle(Paint.secondary)
            .padding(.leading, 16)
            .padding(.trailing, 14)
            .padding(.vertical, 10)
        }
        .frame(width: 480)
        .modifier(PanelSurface(radius: 14))
        .shadow(color: .black.opacity(0.18), radius: 20, y: 12)
        .onAppear { isFocused = true }
        .onChange(of: isFocused) { _, focused in if !focused { dismiss() } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(note)
    }

    private func submit() {
        dismiss()
        model.submit(prompt, text)
    }

    private func dismiss() {
        guard model.prompt?.id == prompt.id else { return }
        model.prompt = nil
        // Give the keyboard back to the code.
        if let view = model.active?.editor.textView { DispatchQueue.main.async { view.window?.makeFirstResponder(view) } }
    }

    private var symbol: String {
        switch prompt {
        case .newFile: "doc.badge.plus"
        case .newFolder: "folder.badge.plus"
        case .rename: "pencil"
        case .renameSymbol: "character.cursor.ibeam"
        case .goToLine: "arrow.right.to.line"
        case .addPackage: "shippingbox"
        case .newGroup, .renameGroup: "rectangle.stack"
        }
    }

    private var note: String {
        switch prompt {
        case .newFile(let parent): "New file in \(parent.lastPathComponent)"
        case .newFolder(let parent): "New folder in \(parent.lastPathComponent)"
        case .rename(let url): "Rename \(url.lastPathComponent)"
        case .renameSymbol(let name): "Rename “\(name)” everywhere"
        case .goToLine: "Go to line"
        case .newGroup(let document): "New tab group with \(document.name)"
        case .renameGroup(let group): "Rename the group “\(group.name)”"
        case .addPackage: "uv will download and install this from PyPI. Check the name before adding it."
        }
    }

    private var placeholder: String {
        switch prompt {
        case .addPackage: "Package name"
        case .goToLine: "Line number"
        default: "Name"
        }
    }

    private var action: String {
        switch prompt {
        case .newFile, .newFolder, .newGroup: "Create"
        case .rename, .renameSymbol, .renameGroup: "Rename"
        case .addPackage: "Add"
        case .goToLine: "Go"
        }
    }
}

private struct Keycap: View {
    let keys: String

    init(_ keys: String) { self.keys = keys }

    var body: some View {
        Text(keys)
            .font(.system(size: 11))
            .foregroundStyle(Paint.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Paint.panel, in: .rect(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Paint.strongBorder) }
    }
}

private struct Welcome: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 28) {
            Image(systemName: "bird").font(.system(size: 40, weight: .light)).foregroundStyle(Paint.tertiary)
            if model.folder == nil {
                VStack(spacing: 10) {
                    Button("Open a folder or file…") { model.openPanel() }
                    Text("Tern finds the uv environment for each Python file by itself.").foregroundStyle(Paint.secondary)
                }
            } else {
                VStack(spacing: 2) {
                    shortcut("Open file by name", "⌘P") { model.palette = .files }
                    shortcut("New file", "⌘N") { model.newDocument() }
                    shortcut("New graph", "⌥⌘G") { model.newGraph() }
                    shortcut("Open another folder", "⌘O") { model.openPanel() }
                }
            }
        }
        .padding(.bottom, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func shortcut(_ title: String, _ keys: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                Keycap(keys)
            }
            .padding(.horizontal, 10)
            .frame(width: 260, height: 30)
            .contentShape(.rect)
            .modifier(HoverLift(plate: true, radius: 8))
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .combine)
    }
}

/// An unselected tab of the bottom panel shows it can be clicked.
private struct TabHover: ViewModifier {
    let isOn: Bool
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background(!isOn && isHovered ? Paint.hover.opacity(0.6) : .clear, in: .rect(cornerRadius: 6))
            .onHover { isHovered = $0 }
            .animation(.hover, value: isHovered)
    }
}

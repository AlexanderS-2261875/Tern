import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Bindable var library: Library
    @State private var reader: Reader?
    /// Hidden on the start screen, which has the folders itself.
    @State private var columns = NavigationSplitViewVisibility.detailOnly
    /// The folders gone into in the sidebar.
    @State private var path: [Library.Item] = []
    @State private var recent: [Library.Item] = []
    @State private var isChoosing = false
    /// A folder just picked that is only a part of the Tern folder.
    @State private var refused: String?
    /// The PDF that was open before, while the last of what was written is kept.
    @State private var closing: Task<Void, Never>?
    @State private var isSyncing = false
    @State private var problem: String?
    /// PDFs that the Mac changed as well.
    @State private var undecided: [String] = []
    private let drafts = Drafts.shared
    @State private var query = ""
    @State private var found: [Library.Item] = []
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar.navigationTitle("Tern")
        } detail: {
            NavigationStack {
                if let reader {
                    ReaderView(reader: reader).id(reader.url)
                } else if let root = library.root, path.isEmpty {
                    StartView(root: root, changes: library.changes, recent: recent, choose: { isChoosing = true }, open: open) { folder in
                        path = [folder]
                        columns = .all
                    }
                    .toolbar { syncButton }
                } else if library.root == nil {
                    ConnectView(part: library.tooDeep?.lastPathComponent) { isChoosing = true }
                } else {
                    ContentUnavailableView("Choose a PDF", systemImage: "pencil.and.scribble", description: Text("What you write goes to your Mac when you tap Sync."))
                }
            }
        }
        .task(id: [String(library.changes), library.root?.path ?? ""] + library.recent) {
            guard let root = library.root else { return recent = [] }
            let found = await Library.existing(library.recent, in: root)
            if !Task.isCancelled { recent = found }
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            if library.choose(folder) { showStart() } else { refused = folder.lastPathComponent }
        }
        .fileDialogDefaultDirectory(library.suggestion)
        .alert("Choose the whole Tern folder", isPresented: Binding { refused != nil } set: { if !$0 { refused = nil } }) {
            Button("Choose Again") { isChoosing = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("“\(refused ?? "")” is one of the folders in it. Tap Open while you are in the Tern folder itself; then Tern shows all your folders, and you pick the one to work in.")
        }
        .alert("Changed on the Mac too", isPresented: Binding { !undecided.isEmpty } set: { if !$0 { undecided = [] } }) {
            Button("Keep Both") { syncAll(.both) }
            Button("Use the Mac’s Version", role: .destructive) { syncAll(.mac) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(undecided.formatted()): keep both puts what you wrote into the Mac’s version. Using the Mac’s version deletes what you wrote on the iPad since the last sync.")
        }
        .alert("Not everything is synced", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK") {}
        } message: {
            Text("What you wrote is still on this iPad. \(problem ?? "")")
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active:
                library.watch()
                reader?.resume()
            case .background:
                library.stopWatching()
                reader?.pause()
            default: reader?.saveSoon(after: 0)
            }
        }
    }

    private func putAway() {
        guard let previous = reader else { return }
        closing = Task { [closing] in
            await closing?.value
            await previous.close()
        }
    }

    private func syncAll(_ choice: Drafts.Choice? = nil) {
        isSyncing = true
        Task {
            await closing?.value
            await reader?.sync()
            let result = await drafts.syncAll(except: reader?.url, choice: choice)
            problem = result.problem ?? reader?.problem
            // The open PDF asks for itself; one question at a time.
            if problem == nil, reader?.isAsking != true { undecided = result.undecided }
            library.lookAgain()
            isSyncing = false
        }
    }

    /// For all PDFs with something new, also those that are closed.
    @ViewBuilder private var syncButton: some View {
        if isSyncing {
            ProgressView().accessibilityLabel("Syncing")
        } else if !drafts.names.isEmpty {
            SyncButton(title: "Sync \(drafts.names.count) \(drafts.names.count == 1 ? "PDF" : "PDFs")", action: { syncAll() })
        }
    }

    private func showStart() {
        putAway()
        reader = nil
        path = []
        columns = .detailOnly
    }

    private func open(_ url: URL) {
        columns = .detailOnly
        guard url != reader?.url else { return }
        putAway()
        library.opened(url)
        reader = Reader(url: url, path: library.path(of: url), after: closing)
    }

    @ViewBuilder private var sidebar: some View {
        if let root = library.root {
            NavigationStack(path: $path) {
                FolderList(folder: root, changes: library.changes, current: reader?.url, choose: { isChoosing = true }, open: open) {
                    if query.isEmpty, !recent.isEmpty {
                        Section("Recent") {
                            ForEach(recent) { item in
                                PDFRow(item: item, detail: item.url.deletingLastPathComponent().lastPathComponent, isOpen: item.url == reader?.url) { open(item.url) }
                            }
                        }
                    }
                }
                .overlay {
                    if !query.isEmpty {
                        List(found) { item in
                            PDFRow(item: item, detail: item.url.deletingLastPathComponent().lastPathComponent, isOpen: item.url == reader?.url) { open(item.url) }
                        }
                        .overlay { if found.isEmpty { ContentUnavailableView.search(text: query) } }
                    }
                }
                .navigationTitle("PDFs")
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search PDFs")
                .task(id: query) {
                    guard !query.isEmpty else { return found = [] }
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled else { return }
                    let result = await Library.search(query, in: root)
                    if !Task.isCancelled { found = result }
                }
                .toolbar {
                    syncButton
                    Button("Start Screen", systemImage: "house", action: showStart)
                    Menu("More", systemImage: "ellipsis") {
                        Button("Choose Another Folder…", systemImage: "folder") { isChoosing = true }
                    }
                }
                .navigationDestination(for: Library.Item.self) { item in
                    FolderList(folder: item.url, changes: library.changes, current: reader?.url, choose: { isChoosing = true }, open: open) {}
                        .navigationTitle(item.name)
                        .toolbar {
                            syncButton
                            Button("Start Screen", systemImage: "house", action: showStart)
                        }
                }
            }
        } else {
            ContentUnavailableView("No Folder Yet", systemImage: "folder", description: Text("Choose the Tern folder first."))
        }
    }
}

private struct FolderList<Header: View>: View {
    let folder: URL
    /// Changes when something in the library did.
    let changes: Int
    let current: URL?
    let choose: () -> Void
    let open: (URL) -> Void
    @ViewBuilder let header: Header
    @State private var items: [Library.Item]?
    @State private var problem: String?

    var body: some View {
        List {
            header
            Section {
                ForEach(items ?? []) { item in
                    if item.isFolder {
                        NavigationLink(value: item) { Label(item.name, systemImage: "folder") }
                    } else {
                        PDFRow(item: item, isOpen: item.url == current) { open(item.url) }
                    }
                }
            }
        }
        .overlay {
            if let problem {
                note("Could not read “\(folder.lastPathComponent)”", "exclamationmark.triangle", problem)
            } else if items == nil {
                ProgressView()
            } else if items?.isEmpty == true {
                note("No PDFs in “\(folder.lastPathComponent)”", "doc", "They appear here by themselves once iCloud has brought them. This should be the Tern folder in iCloud Drive.")
            }
        }
        .following(folder, changes, items: $items, problem: $problem)
    }

    private func note(_ title: String, _ symbol: String, _ text: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(text)
        } actions: {
            Button("Choose Another Folder…", action: choose)
        }
    }
}

private struct PDFRow: View {
    let item: Library.Item
    var detail: String?
    var isOpen = false
    let open: () -> Void

    var body: some View {
        Button(action: open) { label }
            .foregroundStyle(.primary)
            .listRowBackground(isOpen ? Color.accentColor.opacity(0.15) : nil)
            .accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    private var label: some View {
        HStack {
            Label {
                VStack(alignment: .leading) {
                    Text(item.name).lineLimit(2)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
            } icon: { Image(systemName: "doc.richtext") }
            if Drafts.shared.holds(item.url) {
                Spacer()
                Image(systemName: "icloud.and.arrow.up").foregroundStyle(.tint).accessibilityLabel("Not synced")
            } else if !item.isDownloaded {
                Spacer()
                Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary).accessibilityLabel("In iCloud")
            }
        }
    }
}

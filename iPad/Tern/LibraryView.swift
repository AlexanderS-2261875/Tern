import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Bindable var library: Library
    @State private var reader: Reader?
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var isChoosing = false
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
                } else {
                    ContentUnavailableView("Choose a PDF", systemImage: "pencil.and.scribble", description: Text("What you write is saved into the PDF on your Mac."))
                }
            }
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) { result in
            if case .success(let folder) = result { library.choose(folder) }
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active: reader?.resume()
            case .background: reader?.pause()
            default: reader?.saveSoon(after: 0)
            }
        }
    }

    private func open(_ url: URL) {
        columns = .detailOnly
        guard url != reader?.url else { return }
        let previous = reader
        Task { await previous?.close() }
        library.opened(url)
        reader = Reader(url: url, path: library.path(of: url))
    }

    @ViewBuilder private var sidebar: some View {
        if let root = library.root {
            NavigationStack {
                FolderList(folder: root, current: reader?.url, open: open) {
                    if query.isEmpty, !library.recent.isEmpty {
                        Section("Recent") {
                            ForEach(library.recent, id: \.self) { path in
                                let url = root.appending(path: path)
                                PDFRow(item: .init(url: url, isFolder: false, isDownloaded: true), detail: url.deletingLastPathComponent().lastPathComponent, isOpen: url == reader?.url) { open(url) }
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
                    Menu("More", systemImage: "ellipsis") {
                        Button("Choose Another Folder…", systemImage: "folder") { isChoosing = true }
                    }
                }
                .navigationDestination(for: Library.Item.self) { item in
                    FolderList(folder: item.url, current: reader?.url, open: open) {}.navigationTitle(item.name)
                }
            }
        } else {
            ContentUnavailableView {
                Label("Your PDFs from the Mac", systemImage: "folder")
            } description: {
                Text("On the Mac, choose File › iPad in Tern and pick a folder. Then choose the Tern folder in iCloud Drive here.")
            } actions: {
                Button("Choose Folder…") { isChoosing = true }.buttonStyle(.borderedProminent)
            }
        }
    }
}

private struct FolderList<Header: View>: View {
    let folder: URL
    let current: URL?
    let open: (URL) -> Void
    @ViewBuilder let header: Header
    @State private var items: [Library.Item]?
    @Environment(\.scenePhase) private var phase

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
            if items == nil { ProgressView() } else if items?.isEmpty == true { ContentUnavailableView("No PDFs yet", systemImage: "doc", description: Text("They appear here once the Mac has copied them to iCloud Drive.")) }
        }
        .refreshable { items = await Library.contents(of: folder) }
        .task(id: phase) { if phase == .active || items == nil { items = await Library.contents(of: folder) } }
        .task(id: folder) { items = await Library.contents(of: folder) }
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
            if !item.isDownloaded {
                Spacer()
                Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary).accessibilityLabel("In iCloud")
            }
        }
    }
}

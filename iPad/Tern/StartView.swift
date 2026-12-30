import SwiftUI

/// The first screen: the folders from the Mac, the one worked in last in front.
struct StartView: View {
    let root: URL
    let changes: Int
    let recent: [Library.Item]
    let choose: () -> Void
    let open: (URL) -> Void
    let enter: (Library.Item) -> Void
    @State private var items: [Library.Item]?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if let last = recent.first { section("Continue") { card(last, detail: last.url.deletingLastPathComponent().lastPathComponent, symbol: "pencil.and.scribble") } }
                if let items, !items.isEmpty {
                    section("Folders") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 16)], spacing: 16) {
                            ForEach(sorted(items)) { item in
                                card(item, detail: item.isFolder ? lastOpened(in: item).map { "Last: \($0.name)" } : nil, symbol: item.isFolder ? "folder.fill" : "doc.richtext")
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 860, alignment: .leading)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .overlay {
            if let problem {
                note("Could not read “\(root.lastPathComponent)”", "exclamationmark.triangle", problem)
            } else if items == nil {
                ProgressView()
            } else if items?.isEmpty == true {
                note("No PDFs yet", "folder", "On the Mac, choose File › iPad in Tern and pick a folder. It appears here by itself.")
            }
        }
        .navigationTitle("What do you want to work on?")
        .toolbar { Menu("More", systemImage: "ellipsis") { Button("Choose Another Folder…", systemImage: "folder", action: choose) } }
        .following(root, changes, items: $items, problem: $problem)
    }

    private func lastOpened(in folder: Library.Item) -> Library.Item? {
        recent.first { $0.url.path.hasPrefix(folder.url.path + "/") }
    }

    /// Folders worked in lately come first; the others keep their order.
    private func sorted(_ items: [Library.Item]) -> [Library.Item] {
        let lately = recent.compactMap { file in items.first { $0.isFolder && file.url.path.hasPrefix($0.url.path + "/") } }
        var seen = Set<URL>()
        return (lately + items).filter { seen.insert($0.url).inserted }
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func card(_ item: Library.Item, detail: String?, symbol: String) -> some View {
        Button { item.isFolder ? enter(item) : open(item.url) } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                    if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 76)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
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

/// Once, at the very first start: iPadOS lets an app see a folder in iCloud Drive only after the person picks it.
struct ConnectView: View {
    /// The folder chosen before, when that was only a part of the Tern folder.
    var part: String?
    let choose: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(part == nil ? "Find your PDFs" : "Open the whole Tern folder", systemImage: "folder.badge.plus")
        } description: {
            Text(part.map { "So far Tern sees only “\($0)”. Tap the button, go to iCloud Drive, then Tern, and tap Open there. After that Tern starts with all your folders, and you pick the one to work in." }
                ?? "Tap the button, go to iCloud Drive, then Tern, and tap Open. The iPad asks this only once.\n\nNo Tern folder there? On the Mac, choose File › iPad in Tern and pick a folder first.")
        } actions: {
            Button("Choose the Tern Folder…", action: choose).buttonStyle(.borderedProminent).controlSize(.large)
        }
    }
}

extension View {
    /// Keeps `items` the same as what is in the folder for as long as this is on the screen.
    func following(_ folder: URL, _ changes: Int, items: Binding<[Library.Item]?>, problem: Binding<String?>) -> some View {
        modifier(Following(folder: folder, changes: changes, items: items, problem: problem))
    }
}

private struct Following: ViewModifier {
    let folder: URL
    let changes: Int
    @Binding var items: [Library.Item]?
    @Binding var problem: String?
    @Environment(\.scenePhase) private var phase

    private struct Moment: Equatable {
        let folder: URL, changes: Int, isActive: Bool
    }

    func body(content: Content) -> some View {
        content
            .refreshable { await look() }
            .task(id: Moment(folder: folder, changes: changes, isActive: phase == .active)) {
                // Changes come in bursts.
                if items != nil { try? await Task.sleep(for: .milliseconds(300)) }
                // Only when something is reported, on coming back to the app, or by pulling down: looking all the time costs battery.
                if !Task.isCancelled { await look() }
            }
    }

    private func look() async {
        do {
            let found = try await Library.contents(of: folder)
            guard !Task.isCancelled else { return }
            if found != items { items = found }
            problem = nil
        } catch {
            if !Task.isCancelled { (items, problem) = ([], error.localizedDescription) }
        }
    }
}

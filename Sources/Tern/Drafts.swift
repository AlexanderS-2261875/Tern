import Foundation
import TernCore

/// Where unsaved text waits in case Tern does not get to quit properly. A normal quit asks about every change and leaves nothing here.
enum Drafts {
    /// Builds without a bundle, such as the smoke test, stay away from the installed app's drafts.
    private static let store = DraftStore(folder: URL.applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "local.tern.editor.debug").appending(path: "Drafts"))
    /// In order, so that a draft on its way to disk cannot arrive after its removal.
    private static let queue = DispatchQueue(label: "tern.drafts", qos: .utility)

    static func save(_ draft: Draft) { queue.async { [store] in try? store.save(draft) } }
    static func remove(_ id: UUID) { queue.async { [store] in store.remove(id) } }
    static func all() -> [Draft] { queue.sync { [store] in store.all() } }
    /// Waits for what is under way, before the app ends.
    static func finish() { queue.sync {} }
}

import AppKit
import SwiftUI

/// Hands files to AirDrop and the system's share menu.
enum Sharing {
    /// Copies of files with unsaved changes. The receiving side may read them late, so they stay until the next start.
    private static let copies = FileManager.default.temporaryDirectory
        .appending(path: "\(Bundle.main.bundleIdentifier ?? "local.tern.editor.debug").shared")
    /// Kept while its menu is open.
    private static var picker: NSSharingServicePicker?

    static func removeCopies() { try? FileManager.default.removeItem(at: copies) }

    /// Each copy gets a folder of its own, so it can keep the file's name.
    fileprivate static func place(for name: String) throws -> URL {
        let folder = copies.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder.appending(path: name)
    }

    /// Opens the AirDrop window. Returns false when this Mac cannot use AirDrop now.
    static func airDrop(_ file: URL) -> Bool {
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: [file]) else { return false }
        service.perform(withItems: [file])
        return true
    }

    /// Opens the share menu under a view, or at the pointer.
    static func showMenu(for file: URL, under anchor: NSView?, in window: NSWindow?) {
        let picker = NSSharingServicePicker(items: [file])
        self.picker = picker
        if let anchor, anchor.window != nil {
            picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        } else if let window, let content = window.contentView {
            let point = content.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            picker.show(relativeTo: NSRect(x: point.x, y: point.y, width: 1, height: 1), of: content, preferredEdge: .minY)
        }
    }
}

extension Document {
    /// The file to send: the one on disk, or a copy of what is on screen when that is not saved. Nothing here saves the document.
    func fileToShare() throws -> URL {
        if let pdf {
            pdf.pane.finishTyping()
            pdf.reportDirty()
        }
        if let url, !isDirty, FileManager.default.fileExists(atPath: url.path) { return url.resolvingSymlinksInPath() }
        // A picture or recording has no unsaved form to fall back on.
        if viewer != nil || media != nil { throw CocoaError(.fileNoSuchFile) }
        let copy = try Sharing.place(for: url?.lastPathComponent ?? "\(name).\(newExtension)")
        try currentData().write(to: copy, options: .atomic)
        return copy
    }

    private var newExtension: String {
        if graph != nil { return "graph" }
        return switch language {
        case .python: "py"
        case .markdown: "md"
        default: "txt"
        }
    }
}

extension AppModel {
    func airDrop(_ document: Document) { send(document.name) { try document.fileToShare() } deliver: { self.airDrop(file: $0) } }

    func share(_ document: Document, under anchor: NSView? = nil) {
        send(document.name) { try document.fileToShare() } deliver: { Sharing.showMenu(for: $0, under: anchor, in: self.window) }
    }

    /// A file from the tree. If it is open somewhere, its unsaved changes come along.
    func airDrop(_ url: URL) { send(url.lastPathComponent) { try self.fileToShare(url) } deliver: { self.airDrop(file: $0) } }

    func share(_ url: URL) {
        send(url.lastPathComponent) { try self.fileToShare(url) } deliver: { Sharing.showMenu(for: $0, under: nil, in: self.window) }
    }

    func fileToShare(_ url: URL) throws -> URL {
        try workspace?.holder(of: url.standardizedFileURL)?.document.fileToShare() ?? url.resolvingSymlinksInPath()
    }

    private func airDrop(file: URL) {
        if !Sharing.airDrop(file) { alert("AirDrop is not available", "Turn on Wi-Fi and Bluetooth on this Mac, then try again.") }
    }

    private func send(_ name: String, _ prepare: () throws -> URL, deliver: @escaping (URL) -> Void) {
        do {
            let file = try prepare()
            // Once the menu this was chosen from is gone.
            DispatchQueue.main.async { deliver(file) }
        } catch {
            alert("Could not share “\(name)”", error.localizedDescription)
        }
    }
}

/// Tells the model where its Share button is, for the menu to open under.
struct ShareAnchor: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { model.shareAnchor = view }
}

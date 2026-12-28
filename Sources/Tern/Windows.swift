import AppKit
import Observation
import SwiftUI
import TernCore

/// Every Tern window: the main one, and one for each file dragged out of it. Each has its own tabs,
/// panels and output; a file is open in only one of them at a time.
@Observable
final class Workspace {
    let main: AppModel
    private(set) var others: [AppModel] = []
    /// The window the menus act on.
    var front: AppModel

    @ObservationIgnored let python = PythonSupport()
    /// PDFs that are also on the iPad.
    @ObservationIgnored private(set) lazy var pad = PadSync(workspace: self)
    /// Opens the window of a new model. SwiftUI only hands this out to views.
    @ObservationIgnored var openWindow: (UUID) -> Void = { _ in }

    var all: [AppModel] { [main] + others }

    init() {
        let main = AppModel(python: python)
        self.main = main
        front = main
        main.workspace = self
    }

    func model(_ id: UUID) -> AppModel? { others.first { $0.id == id } }

    /// The window that has this file open, in any of its projects.
    func holder(of url: URL) -> (model: AppModel, document: Document)? {
        for model in all {
            if let document = model.allDocuments.first(where: { $0.url?.path == url.path }) { return (model, document) }
        }
        return nil
    }

    private func holder(of document: Document) -> AppModel? {
        all.first { $0.allDocuments.contains { $0 === document } }
    }

    /// Gives a file a window of its own, with its top left corner near the given point on screen.
    func moveToNewWindow(_ document: Document, at point: NSPoint? = nil) {
        guard let source = holder(of: document) else { return }
        // A window with only this file is already what was asked for.
        if !source.isMain, source.allDocuments.count == 1 {
            if let point { source.window?.setFrameTopLeftPoint(NSPoint(x: point.x - 160, y: point.y + 20)) }
            return
        }
        let model = AppModel(python: python, isMain: false)
        model.workspace = self
        model.spot = point
        model.adopt(folder: source.folder)
        others.append(model)
        source.release(document)
        model.receive(document)
        openWindow(model.id)
    }

    /// Opens a file from the tree in a window of its own.
    func openInNewWindow(_ url: URL, from source: AppModel, at point: NSPoint? = nil) {
        let url = url.standardizedFileURL
        if holder(of: url) == nil { source.open(url) }
        if let held = holder(of: url) { moveToNewWindow(held.document, at: point) }
    }

    /// Moves a tab into another window that is already open.
    func move(_ document: Document, to target: AppModel) {
        guard let source = holder(of: document), source !== target else { return }
        source.release(document)
        target.receive(document)
        target.window?.makeKeyAndOrderFront(nil)
    }

    func closeIfEmpty(_ model: AppModel) {
        guard !model.isMain, model.allDocuments.isEmpty else { return }
        forget(model)
        model.window?.close()
    }

    /// The close button of a detached window.
    func close(_ model: AppModel) {
        guard model.confirmQuit() else { return }
        model.discardAll()
        forget(model)
        model.window?.close()
    }

    /// A window that went away some other way: its files go back to the main one, so nothing is lost.
    func windowClosed(_ model: AppModel) {
        guard others.contains(where: { $0 === model }) else { return }
        for document in model.allDocuments {
            model.release(document)
            main.receive(document)
        }
        forget(model)
    }

    private func forget(_ model: AppModel) {
        model.shutDown()
        others.removeAll { $0 === model }
        if front === model { front = main }
    }

    /// Asks about unsaved changes in every window. Returns false if the user cancels.
    func confirmQuit() -> Bool { all.allSatisfy { $0.confirmQuit() } }

    func diskChanged() { all.forEach { $0.diskChanged() } }

    func stop() {
        all.forEach { $0.shutDown() }
        python.stopAll()
    }
}

/// The content of a detached window.
struct DetachedWindow: View {
    let workspace: Workspace
    let id: UUID?

    var body: some View {
        if let id, let model = workspace.model(id) {
            ContentView(model: model).frame(minWidth: 480, minHeight: 320)
        }
    }
}

// MARK: Dragging out

/// Lets a tab be dragged out into a window of its own, onto another window, or along the row of tabs.
struct TearOff: ViewModifier {
    let title: String
    /// Called along the way and at the end, with where it is: on the screen, and in the window it came from.
    let moved: (NSPoint, CGPoint) -> Void
    let drop: (NSPoint, CGPoint) -> Void
    @State private var ghost: DragGhost?

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 12, coordinateSpace: .global)
                .onChanged { drag in
                    guard let point = Self.pointer else { return }
                    if ghost == nil { ghost = DragGhost(title: title) }
                    ghost?.move(to: point)
                    moved(point, drag.location)
                }
                .onEnded { drag in
                    ghost?.close()
                    ghost = nil
                    if let point = Self.pointer { drop(point, drag.location) }
                }
        )
        .onDisappear { ghost?.close() }
    }

    /// Where the drag is on screen.
    private static var pointer: NSPoint? {
        guard let event = NSApp.currentEvent else { return nil }
        return event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
    }
}

extension Workspace {
    /// Where a dragged file was let go.
    enum Target {
        /// Nothing should happen: it was put back where it came from.
        case stay
        case window(AppModel)
        case newWindow
    }

    /// The row of tabs, which shares the top of the window with its buttons.
    static let barHeight: CGFloat = 52

    func target(at point: NSPoint, from source: AppModel) -> Target {
        let shown = all.filter { $0.window?.isVisible == true }
        let order = NSApp.orderedWindows
        let under = shown.filter { $0.window!.frame.contains(point) }
            .min { order.firstIndex(of: $0.window!) ?? .max < order.firstIndex(of: $1.window!) ?? .max }
        guard let under else { return .newWindow }
        if under !== source { return .window(under) }
        return point.y > under.window!.frame.maxY - Self.barHeight ? .stay : .newWindow
    }

    /// `stay` is called when the tab was let go in the row it came from.
    func drop(_ document: Document, from source: AppModel, at point: NSPoint, stay: () -> Void) {
        switch target(at: point, from: source) {
        case .stay: stay()
        case .window(let model): move(document, to: model)
        case .newWindow: moveToNewWindow(document, at: point)
        }
    }

    /// A file from the tree: dropped on the content of a window it opens there, outside in a new one.
    func drop(_ url: URL, from source: AppModel, at point: NSPoint) {
        guard let window = source.window else { return }
        // Let go over the tree itself, it was not dragged anywhere.
        let local = window.convertPoint(fromScreen: point)
        if window.frame.contains(point), local.x < source.sidebarWidth { return }
        if case .window(let model) = target(at: point, from: source) {
            if let held = holder(of: url.standardizedFileURL) { move(held.document, to: model) } else { model.open(url) }
        } else {
            openInNewWindow(url, from: source, at: point)
        }
    }
}

/// The same for a file in the tree. A list takes the mouse for itself, so this uses the system's drag
/// and waits for the button to come up to learn where the file was let go.
struct FileDrag: ViewModifier {
    let drop: (NSPoint) -> Void

    func body(content: Content) -> some View {
        content.onDrag {
            Task {
                while NSEvent.pressedMouseButtons & 1 != 0 { try? await Task.sleep(for: .milliseconds(40)) }
                drop(NSEvent.mouseLocation)
            }
            // A type only Tern knows, so letting go over the Finder never copies or moves the file.
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: "local.tern.editor.row", visibility: .ownProcess) { done in
                done(Data(), nil)
                return nil
            }
            return provider
        }
    }
}

/// The name of the file, following the pointer while it is dragged.
private final class DragGhost {
    private let panel: NSPanel

    init(title: String) {
        let label = NSHostingView(rootView: Text(title)
            .font(.system(size: 12))
            .foregroundStyle(Paint.text)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .modifier(PanelSurface(radius: 8))
            .fixedSize())
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: label.fittingSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.contentView = label
    }

    func move(to point: NSPoint) {
        panel.setFrameOrigin(NSPoint(x: point.x + 8, y: point.y - panel.frame.height - 4))
        panel.orderFront(nil)
    }

    func close() { panel.close() }
}

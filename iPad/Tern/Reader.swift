import Observation
import PDFKit
import PencilKit
import TernInk
import UIKit

/// One open PDF: its pages, a canvas over each of them, and saving what was written into the file.
@Observable
final class Reader: NSObject {
    enum State: Equatable { case loading, ready, failed(String) }

    let url: URL
    private(set) var state = State.loading
    private(set) var isProtected = false
    private(set) var isSaved = true
    private(set) var problem: String?
    private(set) var pageCount = 0
    var page = 1 { didSet { if state == .ready { UserDefaults.standard.set(page, forKey: pageKey) } } }
    var isWriting = true { didSet { controller.writingChanged() } }
    private(set) var canUndo = false
    private(set) var canRedo = false

    @ObservationIgnored let undoManager = UndoManager()
    @ObservationIgnored private(set) lazy var controller = PagesController(reader: self)
    @ObservationIgnored private(set) var document: PDFDocument?
    @ObservationIgnored private let pageKey: String
    @ObservationIgnored private var sheets: [Int: Sheet] = [:]
    /// What the file held when it was last read or written here.
    @ObservationIgnored private var data = Data()
    @ObservationIgnored private var presenter: FileWatch?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?

    init(url: URL, path: String) {
        self.url = url
        pageKey = "page:" + path
        super.init()
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(historyChanged), name: name, object: undoManager)
        }
        Task { await load() }
    }

    // MARK: Reading

    private func load() async {
        do {
            let data = try await FileAccess.read(url, presenter: presenter)
            try show(data)
            state = .ready
            page = min(max(UserDefaults.standard.integer(forKey: pageKey), 1), max(pageCount, 1))
            controller.show(page: page)
            resume()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func show(_ data: Data) throws {
        guard let document = PDFDocument(data: data), document.pageCount > 0 || document.isLocked else { throw InkFile.Failure.unreadable }
        guard !document.isLocked else { throw InkFile.Failure.locked }
        self.data = data
        isProtected = document.isEncrypted
        sheets = [:]
        if !isProtected {
            for (index, strokes) in InkFile.lift(from: document) { sheets[index] = Sheet(strokes) }
        }
        self.document = document
        pageCount = document.pageCount
        undoManager.removeAllActions()
        historyChanged()
    }

    /// The Mac, or iCloud, put another version in place.
    private func fileChanged() async {
        guard state == .ready, isSaved, saving == nil, let now = try? await FileAccess.read(url, presenter: presenter), now != data else { return }
        // Something may have been written while the file was read; saving merges the two.
        guard isSaved, saving == nil else { return }
        guard !controller.isDrawing else { return lookAgain() }
        reload(now)
    }

    /// New pages would cut off the stroke being drawn.
    private func lookAgain() {
        Task {
            try? await Task.sleep(for: .seconds(1))
            await fileChanged()
        }
    }

    private func reload(_ data: Data) {
        let place = controller.place
        guard (try? show(data)) != nil else { return }
        controller.show(page: min(page, pageCount), at: place)
    }

    func resume() {
        guard presenter == nil, state == .ready else { return }
        presenter = FileWatch(url) { [weak self] in Task { await self?.fileChanged() } }
        Task { await fileChanged() }
    }

    func pause() {
        presenter?.stop()
        presenter = nil
        let task = UIApplication.shared.beginBackgroundTask()
        Task {
            await save()
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    func close() async {
        await save()
        presenter?.stop()
        presenter = nil
    }

    // MARK: Writing

    /// The strokes of one page as the file has them, and the canvas once the page was seen.
    private final class Sheet {
        var saved: [InkStroke]
        var ids: [Mark: UUID] = [:]
        var canvas: PKCanvasView?
        var isTouched = false
        init(_ strokes: [InkStroke] = []) { saved = strokes }
    }

    /// PencilKit gives strokes no name, so they are told apart by what they are made of.
    private struct Mark: Hashable {
        let seed: UInt32, count: Int, place: [Float]

        init(_ stroke: PKStroke) {
            seed = stroke.randomSeed
            count = stroke.path.count
            let (first, t) = (stroke.path.first?.location ?? .zero, stroke.transform)
            let parts: [CGFloat] = [first.x, first.y, t.a, t.b, t.c, t.d, t.tx, t.ty]
            place = parts.map { Float(($0 * 100).rounded()) }
        }
    }

    /// Leads from a canvas, which counts from the top left, to its page. PDFKit turns the canvas along with a turned page.
    private func toPage(_ page: PDFPage) -> CGAffineTransform {
        let box = page.bounds(for: .cropBox)
        return CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: box.minX, ty: box.maxY)
    }

    func canvas(for page: PDFPage) -> PKCanvasView? {
        guard !isProtected, let index = document?.index(for: page), index != NSNotFound else { return nil }
        let sheet = sheets[index] ?? Sheet()
        sheets[index] = sheet
        if let canvas = sheet.canvas { return canvas }
        let canvas = PKCanvasView()
        canvas.isOpaque = false
        canvas.backgroundColor = .clear
        // Paper is white whatever the iPad looks like.
        canvas.overrideUserInterfaceStyle = .light
        canvas.isScrollEnabled = false
        canvas.drawingPolicy = .default
        let transform = toPage(page).inverted()
        let strokes = sheet.saved.map { ($0.id, $0.pencilStroke(transform: transform)) }
        canvas.drawing = PKDrawing(strokes: strokes.map(\.1))
        for (id, stroke) in zip(strokes.map(\.0), canvas.drawing.strokes) { sheet.ids[Mark(stroke)] = id }
        canvas.tag = index
        canvas.delegate = self
        sheet.canvas = canvas
        return canvas
    }

    private func strokes(on sheet: Sheet, _ page: PDFPage) -> [InkStroke] {
        guard let canvas = sheet.canvas, sheet.isTouched else { return sheet.saved }
        let transform = toPage(page)
        return canvas.drawing.strokes.compactMap { stroke in
            let mark = Mark(stroke)
            let id = sheet.ids[mark] ?? UUID()
            sheet.ids[mark] = id
            return InkStroke(stroke, id: id, transform: transform)
        }
    }

    func saveSoon(after seconds: Double = 2.5) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { await self?.save() }
        }
    }

    /// Puts only what changed into the file as it is now, so marks made on the Mac meanwhile stay.
    func save() async {
        timer?.cancel()
        while let saving { await saving.value }
        guard !isSaved, let document else { return }
        var (added, removed): ([Int: [InkStroke]], Set<UUID>) = ([:], [])
        var written: [(Sheet, [InkStroke])] = []
        for (index, sheet) in sheets where sheet.isTouched {
            guard let page = document.page(at: index) else { continue }
            let now = strokes(on: sheet, page)
            let (before, after) = (Set(sheet.saved.map(\.id)), Set(now.map(\.id)))
            removed.formUnion(before.subtracting(after))
            let new = now.filter { !before.contains($0.id) }
            if !new.isEmpty { added[index] = new }
            written.append((sheet, now))
            sheet.isTouched = false
        }
        isSaved = true
        let task = Task { [added, removed] in
            do {
                let result = try await FileAccess.merge(url, known: data, removing: removed, adding: added, presenter: presenter)
                for (sheet, strokes) in written { sheet.saved = strokes }
                problem = nil
                data = result.data
                // Marks from elsewhere came along: show them, unless there is new handwriting to save first.
                if result.isMerged {
                    if isSaved, !controller.isDrawing { reload(result.data) } else {
                        data = Data()
                        lookAgain()
                    }
                }
            } catch {
                written.forEach { $0.0.isTouched = true }
                isSaved = false
                problem = error.localizedDescription
            }
        }
        saving = task
        await task.value
        saving = nil
    }

    // MARK: History

    func undo() { undoManager.undo() }
    func redo() { undoManager.redo() }
    @objc private func historyChanged() { (canUndo, canRedo) = (undoManager.canUndo, undoManager.canRedo) }
}

extension Reader: PKCanvasViewDelegate {
    func canvasViewDrawingDidChange(_ canvas: PKCanvasView) {
        guard let sheet = sheets[canvas.tag], sheet.canvas === canvas else { return }
        sheet.isTouched = true
        isSaved = false
        historyChanged()
        saveSoon()
    }
}

/// Reading and writing with iCloud told about it, away from the main thread.
private nonisolated enum FileAccess {
    static func read(_ url: URL, presenter: FileWatch?) async throws -> Data {
        try await Task.detached(priority: .userInitiated) { try readNow(url, presenter) }.value
    }

    /// `isMerged` when the file was not as `known` any more.
    static func merge(_ url: URL, known: Data, removing removed: Set<UUID>, adding added: [Int: [InkStroke]], presenter: FileWatch?) async throws -> (data: Data, isMerged: Bool) {
        try await Task.detached(priority: .userInitiated) {
            // A file that was taken away comes back rather than losing what was written on it.
            let current = FileManager.default.fileExists(atPath: url.path) || known.isEmpty ? try readNow(url, presenter) : known
            let isMerged = current != known
            guard !added.isEmpty || !removed.isEmpty else { return (current, isMerged) }
            let data = try InkFile.data(current, removing: removed, adding: added)
            var (problem, result): (NSError?, Result<Void, Error>?)
            NSFileCoordinator(filePresenter: presenter).coordinate(writingItemAt: url, options: .forReplacing, error: &problem) { place in
                result = Result { try data.write(to: place, options: .atomic) }
            }
            if let problem { throw problem }
            try result?.get()
            return (data, isMerged)
        }.value
    }

    private static func readNow(_ url: URL, _ presenter: FileWatch?) throws -> Data {
        var (problem, result): (NSError?, Result<Data, Error>?)
        NSFileCoordinator(filePresenter: presenter).coordinate(readingItemAt: url, options: [], error: &problem) { place in
            result = Result { try Data(contentsOf: place) }
        }
        if let problem { throw problem }
        return try result?.get() ?? { throw CocoaError(.fileReadUnknown) }()
    }
}

/// Says when something else changed the file.
private nonisolated final class FileWatch: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let onChange: @MainActor () -> Void

    init(_ url: URL, onChange: @escaping @MainActor () -> Void) {
        presentedItemURL = url
        self.onChange = onChange
        super.init()
        NSFileCoordinator.addFilePresenter(self)
    }

    func stop() { NSFileCoordinator.removeFilePresenter(self) }

    func presentedItemDidChange() { Task { @MainActor [onChange] in onChange() } }
}

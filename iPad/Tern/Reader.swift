import Observation
import PDFKit
import PencilKit
import TernInk
import UIKit

/// One open PDF: its pages and a canvas over each of them. What is written is kept on this iPad, and goes into the
/// file in iCloud when the person taps Sync.
@Observable
final class Reader: NSObject {
    enum State: Equatable { case loading, ready, failed(String) }

    let url: URL
    private(set) var state = State.loading
    private(set) var isProtected = false
    /// Kept on this iPad.
    private(set) var isSaved = true
    private(set) var isSyncing = false
    /// What is not in iCloud yet.
    private var draft: InkDraft?
    var needsSync: Bool { draft != nil || !isSaved }
    private(set) var problem: String?
    private(set) var pageCount = 0
    var page = 1 { didSet { if state == .ready { UserDefaults.standard.set(page, forKey: pageKey) } } }
    var isWriting: Bool { marks.tool == .write && !isProtected }
    private(set) var canUndo = false
    private(set) var canRedo = false

    @ObservationIgnored let undoManager = UndoManager()
    @ObservationIgnored private(set) lazy var marks = Marks(reader: self)
    @ObservationIgnored private(set) lazy var controller = PagesController(reader: self)
    @ObservationIgnored private(set) var document: PDFDocument?
    @ObservationIgnored private let pageKey: String
    @ObservationIgnored private var sheets: [Int: Sheet] = [:]
    /// The PDF with all that was kept here.
    @ObservationIgnored private var data = Data()
    /// The file in iCloud as it was last read or written here, by its content.
    @ObservationIgnored private var base = ""
    @ObservationIgnored private var presenter: FileWatch?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?

    /// `closing` is a PDF that is still being put away, perhaps this same one.
    init(url: URL, path: String, after closing: Task<Void, Never>? = nil) {
        self.url = url
        pageKey = Library.pagePrefix + path
        super.init()
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(historyChanged), name: name, object: undoManager)
        }
        Task {
            await closing?.value
            await load()
        }
    }

    // MARK: Reading

    private func load() async {
        do {
            guard Drafts.shared.claim(url, for: self) else {
                return state = .failed("It is open in another window of Tern.")
            }
            if let kept = try await Drafts.shared.draft(of: url) {
                try show(kept.written)
                (draft, base) = (kept.changes, kept.changes.base)
            } else {
                let data = try await FileAccess.read(url, presenter: presenter)
                try show(data)
                base = InkDraft.hash(data)
            }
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
        marks.load(document)
        self.document = document
        pageCount = document.pageCount
        undoManager.removeAllActions()
        historyChanged()
    }

    /// The Mac, or iCloud, put another version in place.
    private func fileChanged() async {
        // With something of its own to sync, that is when the two come together.
        guard state == .ready, !needsSync, saving == nil, let now = try? await FileAccess.read(url, presenter: presenter), InkDraft.hash(now) != base else { return }
        guard !needsSync, saving == nil else { return }
        guard !controller.isDrawing, marks.typing == nil else { return lookAgain() }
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
        base = InkDraft.hash(data)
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
        Drafts.shared.release(url, by: self)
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

    func saveSoon(after seconds: Double = 6) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { await self?.save() }
        }
    }

    /// Keeps what was written on this iPad.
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
        let (changes, names) = marks.takeChanges(of: document)
        isSaved = true
        guard !added.isEmpty || !removed.isEmpty || !changes.isEmpty else { return }
        let task = Task { [added, removed] in
            do {
                let new = try await FileAccess.written(data, removing: removed, adding: added, marks: changes)
                var now = draft ?? InkDraft(base: base)
                now.note(removing: removed, adding: added, marks: changes)
                if now.isEmpty { try Drafts.shared.drop(url) } else { try await Drafts.shared.keep(now, new, of: url) }
                draft = now.isEmpty ? nil : now
                data = new
                marks.didSave(names)
                for (sheet, strokes) in written { sheet.saved = strokes }
                problem = nil
            } catch {
                written.forEach { $0.0.isTouched = true }
                if !changes.isEmpty { marks.saveFailed() }
                isSaved = false
                problem = error.localizedDescription
            }
        }
        saving = task
        await task.value
        saving = nil
    }

    /// The Mac changed the PDF as well, and the person has to say what should happen.
    var isAsking = false

    /// Puts what was written into the file in iCloud, and shows what came from the Mac.
    func sync(keepingBoth: Bool = false) async {
        guard state == .ready, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        await save()
        while let saving { await saving.value }
        guard isSaved else { return }
        guard let draft else {
            problem = nil
            return await fileChanged()
        }
        let task = Task { [data] in
            do {
                if !keepingBoth, try await FileAccess.isChanged(url, since: draft, presenter: presenter) { return isAsking = true }
                let result = try await FileAccess.sync(draft, data, to: url, presenter: presenter)
                try Drafts.shared.drop(url)
                self.draft = nil
                self.data = result.data
                base = InkDraft.hash(result.data)
                problem = nil
                guard result.isMerged else { return }
                // Marks from the Mac came along: show them, unless something is being written.
                if isSaved, !controller.isDrawing, marks.typing == nil { reload(result.data) } else {
                    base = ""
                    lookAgain()
                }
            } catch { problem = error.localizedDescription }
        }
        saving = task
        await task.value
        saving = nil
    }

    /// Lets go of what was written here since the last sync, and shows the PDF as it is in iCloud.
    func useMacVersion() async {
        guard state == .ready, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        timer?.cancel()
        while let saving { await saving.value }
        let task = Task {
            do {
                let now = try await FileAccess.read(url, presenter: presenter)
                timer?.cancel()
                let place = controller.place
                // Only when that can be shown is the other let go.
                try show(now)
                (isSaved, draft, base, problem) = (true, nil, InkDraft.hash(now), nil)
                controller.show(page: min(page, pageCount), at: place)
                try Drafts.shared.drop(url)
            } catch { problem = error.localizedDescription }
        }
        saving = task
        await task.value
        saving = nil
    }

    func marksChanged() {
        isSaved = false
        historyChanged()
        saveSoon()
    }

    /// Takes away the strokes that come near a place on the page.
    func eraseInk(at place: CGPoint, within reach: CGFloat, on page: PDFPage) {
        guard let index = document?.index(for: page), let canvas = sheets[index]?.canvas else { return }
        let point = place.applying(toPage(page).inverted())
        let old = canvas.drawing
        let left = old.strokes.filter { stroke in
            guard stroke.renderBounds.insetBy(dx: -reach, dy: -reach).contains(point) else { return true }
            return !stroke.path.interpolatedPoints(by: .distance(2)).contains {
                let at = $0.location.applying(stroke.transform)
                return hypot(at.x - point.x, at.y - point.y) < reach + $0.size.width / 2
            }
        }
        if left.count < old.strokes.count { set(PKDrawing(strokes: left), on: canvas) }
    }

    private func set(_ drawing: PKDrawing, on canvas: PKCanvasView) {
        let old = canvas.drawing
        undoManager.registerUndo(withTarget: self) { $0.set(old, on: canvas) }
        canvas.drawing = drawing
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
nonisolated enum FileAccess {
    static func read(_ url: URL, presenter: FileWatch?) async throws -> Data {
        try await Task.detached(priority: .userInitiated) { try readNow(url, presenter) }.value
    }

    /// Whether the file is another than the one that was written on.
    static func isChanged(_ url: URL, since draft: InkDraft, presenter: FileWatch?) async throws -> Bool {
        try await Task.detached(priority: .userInitiated) {
            try isThere(url) && InkDraft.hash(readNow(url, presenter)) != draft.base
        }.value
    }

    private static func isThere(_ url: URL) -> Bool {
        let stub = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
        return [url, stub].contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func written(_ data: Data, removing removed: Set<UUID>, adding added: [Int: [InkStroke]], marks: MarkFile.Changes) async throws -> Data {
        try await Task.detached(priority: .userInitiated) { try InkFile.data(data, removing: removed, adding: added, marks: marks) }.value
    }

    /// Puts only what changed into the file as it is now, so marks made on the Mac meanwhile stay.
    /// `isMerged` when there were any, or something else in the file was new.
    static func sync(_ draft: InkDraft, _ written: Data, to url: URL, presenter: FileWatch?) async throws -> (data: Data, isMerged: Bool) {
        try await Task.detached(priority: .userInitiated) {
            // A file that was taken away comes back rather than losing what was written on it.
            let current = isThere(url) ? try readNow(url, presenter) : nil
            let data = try current.map { try draft.merged(written, into: $0) } ?? written
            var (problem, result): (NSError?, Result<Void, Error>?)
            NSFileCoordinator(filePresenter: presenter).coordinate(writingItemAt: url, options: .forReplacing, error: &problem) { place in
                result = Result { try data.write(to: place, options: .atomic) }
            }
            if let problem { throw problem }
            try result?.get()
            return (data, data != written)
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
nonisolated final class FileWatch: NSObject, NSFilePresenter, @unchecked Sendable {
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

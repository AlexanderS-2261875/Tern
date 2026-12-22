import AppKit
import Observation
import TernCore

/// One open notebook: its cells, the editor of each, and the kernel that runs them.
@Observable
final class NotebookViewer {
    enum KernelState: Equatable { case off, starting, ready, failed(String) }

    private(set) var notebook: Notebook
    /// The cell the commands act on.
    var selected: UUID?
    /// Markdown cells shown as text to edit instead of as a page.
    private(set) var editing: Set<UUID> = []
    private(set) var kernel = KernelState.off
    /// Cells waiting to run or running, the running one first.
    private(set) var queue: [UUID] = []
    private(set) var deleted: [(cell: Notebook.Cell, index: Int)] = []
    /// Goes up when the view should bring the selected cell on screen.
    private(set) var reveal = 0
    private(set) var fontSize = Preferences.shared.fontSize

    /// Where the file is now; pictures beside it are found from here.
    var url: URL
    @ObservationIgnored var onDirtyChange: (Bool) -> Void = { _ in }
    /// The command that starts the kernel, asked each time, since the environment can change.
    @ObservationIgnored var makeCommand: () -> Command? = { nil }
    @ObservationIgnored private var saved: Notebook
    @ObservationIgnored private var process: NotebookProcess?
    @ObservationIgnored private var editors: [UUID: CellEditor] = [:]
    @ObservationIgnored private var pages: [UUID: HTMLPage] = [:]
    /// Outputs to drop as soon as the next one arrives.
    @ObservationIgnored private var clearing: Set<UUID> = []

    init(url: URL, text: String) throws {
        self.url = url
        let loaded = try Notebook(text)
        notebook = loaded
        saved = loaded
        selected = loaded.cells.first?.id
    }

    var isBusy: Bool { !queue.isEmpty }
    var cells: [Notebook.Cell] { notebook.cells }

    private func index(_ id: UUID?) -> Int? { notebook.cells.firstIndex { $0.id == id } }

    private func changed() { onDirtyChange(notebook != saved) }

    // MARK: File

    var text: String { notebook.text }

    func markSaved() {
        saved = notebook
        changed()
    }

    /// Another program, Jupyter perhaps, rewrote the file.
    /// Returns false if the text is not a notebook. An unsaved draft is loaded without counting as what is on disk.
    @discardableResult
    func load(_ text: String, isSaved: Bool = true) -> Bool {
        guard let loaded = try? Notebook(text) else { return false }
        guard loaded != notebook else { return true }
        stop()
        notebook = loaded
        if isSaved { saved = loaded }
        (editors, pages, editing, deleted) = ([:], [:], [], [])
        selected = notebook.cells.first?.id
        changed()
        return true
    }

    // MARK: Editing

    func editor(for cell: Notebook.Cell) -> CellEditor {
        if let editor = editors[cell.id], editor.kind == cell.kind { return editor }
        let editor = CellEditor(cell: cell, language: language(of: cell.kind), fontSize: fontSize)
        let id = cell.id
        editor.onChange = { [weak self] text in
            guard let self, let index = index(id) else { return }
            notebook.cells[index].setSource(text)
            changed()
        }
        editor.onFocus = { [weak self] in if self?.selected != id { self?.selected = id } }
        editor.onRun = { [weak self] advance in self?.run(id, advance: advance) }
        editors[id] = editor
        return editor
    }

    private func language(of kind: Notebook.Kind) -> Language {
        switch kind {
        case .code: Language.detect(filename: notebook.language == "python" ? "cell.py" : "cell.\(notebook.language)", content: "")
        case .markdown: .markdown
        case .raw: .plain
        }
    }

    func page(for id: UUID) -> HTMLPage {
        if let page = pages[id] { return page }
        let page = HTMLPage()
        pages[id] = page
        return page
    }

    func setFontSize(_ size: CGFloat) {
        guard size != fontSize else { return }
        fontSize = size
        editors.values.forEach { $0.setFontSize(size) }
    }

    func isEditing(_ cell: Notebook.Cell) -> Bool {
        cell.kind != .markdown || editing.contains(cell.id) || cell.source.isEmpty
    }

    func edit(_ id: UUID) {
        guard let index = index(id) else { return }
        selected = id
        if notebook.cells[index].kind == .markdown { editing.insert(id) }
        focus(notebook.cells[index])
    }

    /// The view may not be in the window yet.
    private func focus(_ cell: Notebook.Cell) {
        let view = editor(for: cell).textView
        DispatchQueue.main.async { DispatchQueue.main.async { view.window?.makeFirstResponder(view) } }
    }

    func focusSelected() {
        guard let index = index(selected), isEditing(notebook.cells[index]) else { return }
        focus(notebook.cells[index])
    }

    func insert(_ kind: Notebook.Kind, at position: Int) {
        let cell = notebook.newCell(kind)
        notebook.cells.insert(cell, at: min(position, notebook.cells.count))
        changed()
        selected = cell.id
        reveal += 1
        edit(cell.id)
    }

    func insertBelow(_ kind: Notebook.Kind) { insert(kind, at: index(selected).map { $0 + 1 } ?? notebook.cells.count) }

    func delete(_ id: UUID) {
        guard let index = index(id) else { return }
        queue.removeAll { $0 == id && $0 != queue.first }
        deleted.append((notebook.cells.remove(at: index), index))
        if selected == id { selected = notebook.cells.isEmpty ? nil : notebook.cells[min(index, notebook.cells.count - 1)].id }
        changed()
    }

    func undoDelete() {
        guard let last = deleted.popLast() else { return NSSound.beep() }
        notebook.cells.insert(last.cell, at: min(last.index, notebook.cells.count))
        selected = last.cell.id
        reveal += 1
        changed()
    }

    func move(_ id: UUID, by offset: Int) {
        guard let index = index(id), notebook.cells.indices.contains(index + offset) else { return }
        notebook.cells.swapAt(index, index + offset)
        changed()
        reveal += 1
    }

    func convert(_ id: UUID, to kind: Notebook.Kind) {
        guard let index = index(id), notebook.cells[index].kind != kind, !queue.contains(id) else { return }
        notebook.cells[index] = notebook.converted(notebook.cells[index], to: kind)
        editors[id] = nil
        editing.remove(id)
        changed()
    }

    func clearOutputs() {
        for index in notebook.cells.indices where !queue.contains(notebook.cells[index].id) { notebook.cells[index].clearOutputs() }
        changed()
    }

    // MARK: Running

    /// Runs one cell; a Markdown cell is only shown as a page again.
    func run(_ id: UUID?, advance: Bool = false) {
        guard let id, let index = index(id) else { return NSSound.beep() }
        let cell = notebook.cells[index]
        if cell.kind == .markdown {
            editing.remove(id)
            NSApp.keyWindow?.makeFirstResponder(nil)
        } else if cell.kind == .code {
            enqueue([id])
        }
        guard advance else { return }
        if index + 1 < notebook.cells.count {
            let next = notebook.cells[index + 1]
            selected = next.id
            reveal += 1
            if next.kind == .code { focus(next) }
        } else {
            insert(.code, at: index + 1)
        }
    }

    func runAll() {
        editing = []
        enqueue(notebook.cells.filter { $0.kind == .code }.map(\.id))
    }

    private func enqueue(_ ids: [UUID]) {
        let added = ids.filter { id in !queue.contains(id) && index(id).map { !notebook.cells[$0].source.allSatisfy(\.isWhitespace) } == true }
        guard !added.isEmpty else { return }
        let wasIdle = queue.isEmpty
        queue += added
        // Another environment was chosen since the kernel started, so it starts again.
        if let process, process.command != makeCommand(), wasIdle { shutDown() }
        if process == nil { start() } else if wasIdle { sendNext() }
    }

    private func start() {
        guard let command = makeCommand() else {
            queue = []
            kernel = .failed("uv was not found. Install it from docs.astral.sh/uv, then reopen Tern.")
            return
        }
        kernel = .starting
        let process = NotebookProcess(command)
        process.onEvent = { [weak self, weak process] event in
            if let self, self.process === process { handle(event) }
        }
        process.onExit = { [weak self, weak process] message in
            guard let self, self.process === process else { return }
            self.process = nil
            queue = []
            kernel = .failed(message)
        }
        self.process = process
        process.start()
    }

    private func sendNext() {
        guard kernel == .ready else { return }
        while let id = queue.first {
            guard let index = index(id) else { queue.removeFirst(); continue }
            notebook.cells[index].clearOutputs()
            changed()
            process?.send(["do": "run", "cell": .string(id.uuidString), "code": .string(notebook.cells[index].source)])
            return
        }
    }

    private func handle(_ event: NotebookValue) {
        let id = event["cell"].string.flatMap(UUID.init)
        let index = index(id)
        switch event["event"].string {
        case "ready":
            kernel = .ready
            sendNext()
        case "count":
            guard let index else { return }
            notebook.cells[index].setExecutionCount(event["count"].int)
        case "output":
            guard let index, let id else { return }
            if clearing.remove(id) != nil { notebook.cells[index].clearOutputs() }
            notebook.cells[index].append(event["output"])
        case "clear":
            guard let index, let id else { return }
            if event["wait"] == .bool(true) {
                clearing.insert(id)
            } else {
                let count = notebook.cells[index].executionCount
                notebook.cells[index].clearOutputs()
                notebook.cells[index].setExecutionCount(count)
            }
        case "done":
            if let id { clearing.remove(id) }
            if queue.first == id, !queue.isEmpty { queue.removeFirst() }
            // Like Jupyter, an error stops the cells that were waiting.
            if event["status"].string != "ok" { queue = [] }
            sendNext()
        case "died":
            queue = []
            kernel = .failed("The kernel died. Running a cell starts a new one.")
            shutDown(keepingState: true)
        default:
            break
        }
        changed()
    }

    /// Stops the running cell and forgets the waiting ones.
    func stop() {
        guard isBusy else { return }
        if kernel == .ready {
            queue = Array(queue.prefix(1))
            process?.send(["do": "interrupt"])
        } else {
            shutDown()
        }
    }

    func restart() {
        shutDown()
        start()
    }

    /// Ends the kernel; its variables are gone.
    func shutDown(keepingState: Bool = false) {
        process?.close()
        process = nil
        queue = []
        clearing = []
        if !keepingState { kernel = .off }
    }
}

/// The bridge to one kernel: lines of JSON in both directions.
final class NotebookProcess {
    let command: Command
    var onEvent: (NotebookValue) -> Void = { _ in }
    var onExit: (String) -> Void = { _ in }

    private let process = Process()
    private let input = Pipe()

    init(_ command: Command) { self.command = command }

    func start() {
        // Writing to a kernel that has just died must fail, not end the app.
        signal(SIGPIPE, SIG_IGN)
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.currentDirectoryURL = command.directory
        process.environment = Tools.childEnvironment
        process.standardInput = input
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let reader = LineReader(), log = LineReader()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            let events = reader.lines(adding: data).compactMap { NotebookValue(parsing: $0) }
            guard !events.isEmpty else { return }
            DispatchQueue.main.async { events.forEach { self?.onEvent($0) } }
        }
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            log.keep(data)
        }
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            // Let the last of the error text arrive.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                let tail = log.tail.split(separator: "\n").suffix(6).joined(separator: "\n")
                self?.onExit("The kernel stopped with code \(status).\n\(tail)")
            }
        }
        do { try process.run() } catch {
            DispatchQueue.main.async { self.onExit("Could not start: \(error.localizedDescription)") }
        }
    }

    func send(_ request: [String: JSON]) {
        try? input.fileHandleForWriting.write(contentsOf: JSON.object(request).data + Data("\n".utf8))
    }

    /// The bridge shuts its kernel down when its input ends, which also happens if Tern quits.
    func close() {
        onEvent = { _ in }
        onExit = { _ in }
        try? input.fileHandleForWriting.close()
    }
}

/// Splits what arrives into lines. Each pipe calls from one thread at a time.
private nonisolated final class LineReader: @unchecked Sendable {
    private var buffer = Data()

    func lines(adding data: Data) -> [String] {
        buffer += data
        guard let end = buffer.lastIndex(of: 10) else { return [] }
        let complete = buffer[..<end]
        buffer = Data(buffer[buffer.index(after: end)...])
        return complete.split(separator: 10).map { String(decoding: $0, as: UTF8.self) }
    }

    func keep(_ data: Data) { buffer = Data((buffer + data).suffix(4000)) }
    var tail: String { String(decoding: buffer, as: UTF8.self) }
}

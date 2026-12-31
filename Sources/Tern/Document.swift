import AppKit
import Observation
import TernCore

/// One open file. The text itself lives in the editor's text storage.
@Observable
final class Document: Identifiable {
    enum LoadError: LocalizedError {
        case tooLarge, notText
        var errorDescription: String? {
            switch self {
            case .tooLarge: "This file is larger than 50 MB."
            case .notText: "This does not look like a text file."
            }
        }
    }

    let id = UUID()
    var url: URL?
    var language: Language
    var isDirty = false {
        didSet { if !isDirty { discardDraft() } }
    }
    var problems: [Problem] = []
    var line = 1
    var column = 1
    var choice = EnvironmentChoice.none
    /// Markdown files can show how they will read, and RDF files their graph, beside the text.
    var showsPreview = false
    /// Goes up with every change to the text, for views that follow it.
    var textVersion = 0

    /// Understands the Python in this file, once it has started.
    @ObservationIgnored var server: LanguageServer?
    @ObservationIgnored private(set) var savedText: String
    @ObservationIgnored private var encoding = String.Encoding.utf8
    @ObservationIgnored private var usesCRLF = false
    @ObservationIgnored private var hasBOM = false
    @ObservationIgnored private var diskDate: Date?
    /// The folder of the project this tab is in, for a draft to come back to.
    @ObservationIgnored var projectPath: String?
    @ObservationIgnored private var draftID = UUID()
    @ObservationIgnored private var draft: Task<Void, Never>?
    @ObservationIgnored private(set) lazy var editor = EditorController(document: self)
    /// The graph an RDF file describes, once it is asked for.
    @ObservationIgnored private(set) lazy var rdf = RDFGraphViewer()
    /// Set for a picture, which is looked at instead of edited.
    @ObservationIgnored private(set) var viewer: ImageViewer?

    /// Set for a video or a sound, which is played.
    @ObservationIgnored private(set) var media: MediaViewer?

    /// Set for a PDF, which is read and marked up in its own view.
    @ObservationIgnored private(set) var pdf: PDFViewer?

    /// Set for a Jupyter notebook, which is shown as cells.
    @ObservationIgnored private(set) var notebook: NotebookViewer?

    /// Set for a graph, which is shown as formulas and their curves.
    @ObservationIgnored private(set) var graph: GraphViewer?
    /// What a graph calls itself in a draft, where other files name their language.
    static let graphKind = "graph"

    var name: String { url?.lastPathComponent ?? (graph == nil ? "Untitled" : "Untitled Graph") }

    /// Unsaved files need a name too, so the server can tell them apart.
    var serverURI: String {
        (url ?? FileManager.default.temporaryDirectory.appending(path: "Untitled-\(id.uuidString).py")).absoluteString
    }

    init() {
        savedText = ""
        language = .python
    }

    /// A new graph, not in a file yet.
    init(graph: GraphViewer) {
        savedText = ""
        language = .plain
        show(graph)
    }

    private func show(_ graph: GraphViewer) {
        graph.onDirtyChange = { [weak self] dirty in
            if self?.isDirty != dirty { self?.isDirty = dirty }
            self?.keepDraft()
        }
        self.graph = graph
    }

    init(contentsOf url: URL) throws {
        self.url = url
        savedText = ""
        language = .plain
        if PDFViewer.opens(url) {
            guard FileManager.default.isReadableFile(atPath: url.path) else { throw CocoaError(.fileReadNoPermission) }
            diskDate = Self.modificationDate(of: url)
            let pdf = PDFViewer(url: url)
            pdf.load()
            pdf.onDirtyChange = { [weak self] dirty in
                if self?.isDirty != dirty { self?.isDirty = dirty }
            }
            self.pdf = pdf
            return
        }
        if ImageViewer.opens(url) {
            guard FileManager.default.isReadableFile(atPath: url.path) else { throw CocoaError(.fileReadNoPermission) }
            diskDate = Self.modificationDate(of: url)
            let viewer = ImageViewer(url: url)
            viewer.load()
            self.viewer = viewer
            return
        }
        if MediaViewer.opens(url) {
            guard FileManager.default.isReadableFile(atPath: url.path) else { throw CocoaError(.fileReadNoPermission) }
            diskDate = Self.modificationDate(of: url)
            let media = MediaViewer(url: url)
            media.load()
            self.media = media
            return
        }
        savedText = try read(url)
        language = .detect(filename: url.lastPathComponent, content: savedText)
        // A notebook Tern cannot read is still a text file.
        if url.pathExtension.lowercased() == "ipynb", let notebook = try? NotebookViewer(url: url, text: savedText) {
            notebook.onDirtyChange = { [weak self] dirty in
                if self?.isDirty != dirty { self?.isDirty = dirty }
                self?.keepDraft()
            }
            self.notebook = notebook
            savedText = ""
            // The environment and Run belong to its Python cells.
            language = .python
        }
        // Another program's .graph file may be anything; one this long was not made here.
        if url.pathExtension.lowercased() == "graph", savedText.utf8.count < 50_000 {
            show(GraphViewer(text: savedText))
            savedText = ""
            language = .plain
        }
    }

    private func read(_ url: URL) throws -> String {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size < 50_000_000 else { throw LoadError.tooLarge }
        let date = Self.modificationDate(of: url)
        var data = try Data(contentsOf: url)
        // Remembered only once the file turns out to be text: a failed reload must not change how this one is saved.
        let hasBOM = data.starts(with: [0xEF, 0xBB, 0xBF])
        if hasBOM { data = Data(data.dropFirst(3)) }
        let text: String, encoding: String.Encoding
        if let utf8 = String(data: data, encoding: .utf8) {
            guard !data.prefix(8000).contains(0) else { throw LoadError.notText }
            (text, encoding) = (utf8, .utf8)
        } else if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let utf16 = String(data: data, encoding: .utf16) {
            (text, encoding) = (utf16, .utf16)
        } else if !data.prefix(8000).contains(0), let latin = String(data: data, encoding: .isoLatin1) {
            (text, encoding) = (latin, .isoLatin1)
        } else {
            throw LoadError.notText
        }
        (self.hasBOM, self.encoding, diskDate) = (hasBOM, encoding, date)
        usesCRLF = TextFile.usesCRLF(text)
        return text.utf8.contains(13) ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
    }

    func write(to destination: URL) throws {
        if let pdf {
            try pdf.write(to: destination)
            url = destination
            diskDate = Self.modificationDate(of: destination)
            return
        }
        let text = content
        let data: Data
        (data, encoding) = try encoded(text)
        // Write through a symlink instead of replacing it.
        try TextFile.write(data, to: destination.resolvingSymlinksInPath())
        if let notebook {
            url = destination
            notebook.url = destination
            diskDate = Self.modificationDate(of: destination)
            notebook.markSaved()
            return
        }
        if let graph {
            url = destination
            diskDate = Self.modificationDate(of: destination)
            graph.markSaved()
            return
        }
        if url != destination {
            url = destination
            let detected = Language.detect(filename: destination.lastPathComponent, content: text)
            if detected != language {
                language = detected
                editor.languageChanged()
            }
        }
        diskDate = Self.modificationDate(of: destination)
        savedText = text
        isDirty = false
        editor.markSaved()
    }

    private func encoded(_ text: String) throws -> (Data, String.Encoding) {
        let output = usesCRLF ? text.replacingOccurrences(of: "\n", with: "\r\n") : text
        // Text typed into a Latin-1 file may no longer fit in it.
        let encoding = output.canBeConverted(to: encoding) ? encoding : .utf8
        guard let data = output.data(using: encoding) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        return (hasBOM ? Data([0xEF, 0xBB, 0xBF]) + data : data, encoding)
    }

    /// What saving would write now, without saving.
    func currentData() throws -> Data { try pdf?.data() ?? encoded(content).0 }

    /// The text of the file as it is now, whichever way it is shown.
    var content: String { notebook?.text ?? graph?.text ?? editor.text }

    func updateDirty(_ text: String) {
        // A literal comparison: Swift's == would treat differently composed accents as equal.
        let dirty = !(text as NSString).isEqual(to: savedText)
        if dirty != isDirty { isDirty = dirty }
    }

    var changedOnDisk: Bool {
        guard let url, let diskDate, let current = Self.modificationDate(of: url) else { return false }
        return current != diskDate
    }

    func reloadIfChanged() {
        if let viewer {
            guard changedOnDisk, let url else { return }
            diskDate = Self.modificationDate(of: url)
            return viewer.load()
        }
        if let media {
            guard changedOnDisk, let url else { return }
            diskDate = Self.modificationDate(of: url)
            return media.load()
        }
        if let pdf {
            // Unsaved marks win over what another program wrote; saving asks first.
            guard changedOnDisk, !isDirty, let url else { return }
            diskDate = Self.modificationDate(of: url)
            return pdf.load()
        }
        let known = diskDate
        guard changedOnDisk, !isDirty, let url, let text = try? read(url) else { return }
        if let notebook {
            // Half written, perhaps. Saving still has to ask before it replaces what is there.
            if !notebook.load(text) { diskDate = known }
            return
        }
        if let graph { return graph.load(text) }
        savedText = text
        editor.replaceAll(with: text)
    }

    /// The file was renamed or moved, along with what shows it.
    func moved(to url: URL) {
        self.url = url
        viewer?.url = url
        media?.url = url
        pdf?.url = url
        notebook?.url = url
    }

    // MARK: Drafts

    /// Puts unsaved text aside, at most every few seconds however fast it changes.
    func keepDraft() {
        guard isDirty, draft == nil, pdf == nil, viewer == nil, media == nil else { return }
        draft = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            draft = nil
            guard isDirty else { return }
            Drafts.save(Draft(id: draftID, path: url?.path, project: projectPath, language: graph == nil ? language.rawValue : Self.graphKind,
                              text: content, diskDate: diskDate))
        }
    }

    /// The text was saved, or the user chose to lose it.
    func discardDraft() {
        draft?.cancel()
        draft = nil
        Drafts.remove(draftID)
    }

    /// Shows a draft as unsaved changes, under the same name so that saving clears it.
    func recover(_ found: Draft) {
        draftID = found.id
        // If the file changed since, saving asks first, as it would have.
        if url != nil { diskDate = found.diskDate }
        if let notebook {
            notebook.load(found.text, isSaved: false)
        } else if let graph {
            graph.load(found.text, isSaved: false)
        } else {
            if url == nil, let language = Language(rawValue: found.language), language != self.language {
                self.language = language
                editor.languageChanged()
            }
            editor.replaceAll(with: found.text)
        }
        // The file already holds this text.
        if !isDirty { discardDraft() }
    }

    private static func modificationDate(of url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)[.modificationDate] as? Date
    }
}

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
    var isDirty = false
    var problems: [Problem] = []
    var line = 1
    var column = 1
    var choice = EnvironmentChoice.none
    /// Markdown files can show how they will read, beside the text.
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
    @ObservationIgnored private(set) lazy var editor = EditorController(document: self)
    /// Set for a picture, which is looked at instead of edited.
    @ObservationIgnored private(set) var viewer: ImageViewer?

    var name: String { url?.lastPathComponent ?? "Untitled" }

    /// Unsaved files need a name too, so the server can tell them apart.
    var serverURI: String {
        (url ?? FileManager.default.temporaryDirectory.appending(path: "Untitled-\(id.uuidString).py")).absoluteString
    }

    init() {
        savedText = ""
        language = .python
    }

    init(contentsOf url: URL) throws {
        self.url = url
        savedText = ""
        language = .plain
        if ImageViewer.opens(url) {
            guard FileManager.default.isReadableFile(atPath: url.path) else { throw CocoaError(.fileReadNoPermission) }
            diskDate = Self.modificationDate(of: url)
            let viewer = ImageViewer(url: url)
            viewer.load()
            self.viewer = viewer
            return
        }
        savedText = try read(url)
        language = .detect(filename: url.lastPathComponent, content: savedText)
    }

    private func read(_ url: URL) throws -> String {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size < 50_000_000 else { throw LoadError.tooLarge }
        let date = Self.modificationDate(of: url)
        var data = try Data(contentsOf: url)
        hasBOM = data.starts(with: [0xEF, 0xBB, 0xBF])
        if hasBOM { data = Data(data.dropFirst(3)) }
        let text: String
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
        diskDate = date
        usesCRLF = text.utf8.contains(13) && text.contains("\r\n")
        return usesCRLF ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
    }

    func write(to destination: URL) throws {
        let text = editor.text
        let output = usesCRLF ? text.replacingOccurrences(of: "\n", with: "\r\n") : text
        // Text typed into a Latin-1 file may no longer fit in it.
        if !output.canBeConverted(to: encoding) { encoding = .utf8 }
        guard var data = output.data(using: encoding) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        if hasBOM { data = Data([0xEF, 0xBB, 0xBF]) + data }
        // Write through a symlink instead of replacing it.
        try data.write(to: destination.resolvingSymlinksInPath(), options: .atomic)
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
        guard changedOnDisk, !isDirty, let url, let text = try? read(url) else { return }
        savedText = text
        editor.replaceAll(with: text)
    }

    private static func modificationDate(of url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)[.modificationDate] as? Date
    }
}

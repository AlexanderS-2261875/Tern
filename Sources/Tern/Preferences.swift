import Foundation
import Observation
import TernCore

@Observable
final class Preferences {
    static let shared = Preferences()

    @ObservationIgnored private let defaults = UserDefaults.standard

    /// Whether PDF pages are shown light on dark. Only the view changes, never the file.
    var pdfDark: Bool { didSet { defaults.set(pdfDark, forKey: "pdfDark") } }

    var fontSize: CGFloat { didSet { defaults.set(Double(fontSize), forKey: "fontSize") } }

    /// How fast and loud recordings play, and whether they show subtitles.
    var mediaRate: Float { didSet { defaults.set(mediaRate, forKey: "mediaRate") } }
    var mediaVolume: Float { didSet { defaults.set(mediaVolume, forKey: "mediaVolume") } }
    var mediaCaptions: Bool { didSet { defaults.set(mediaCaptions, forKey: "mediaCaptions") } }

    /// Where each recording was stopped.
    @ObservationIgnored var mediaPositions: MediaPositions {
        didSet { defaults.set(try? JSONEncoder().encode(mediaPositions), forKey: "mediaPositions") }
    }

    /// The tabs a project had open. Loose files are kept under the empty path.
    struct Session: Codable {
        var files: [String] = []
        var active: String?
        /// Missing in what versions before 1.7 stored.
        var groups: [Group]?

        struct Group: Codable {
            var group: TabGroup
            var files: [String]
        }
    }

    /// Folder paths of the open projects, in order.
    var projects: [String] {
        get { defaults.stringArray(forKey: "projects") ?? defaults.string(forKey: "folder").map { [$0] } ?? [] }
        set { defaults.set(newValue, forKey: "projects") }
    }

    var currentProject: String? {
        get { defaults.string(forKey: "currentProject") ?? defaults.string(forKey: "folder") }
        set { defaults.set(newValue, forKey: "currentProject") }
    }

    var sessions: [String: Session] {
        get {
            if let data = defaults.data(forKey: "sessions"), let stored = try? JSONDecoder().decode([String: Session].self, from: data) { return stored }
            // Before there were projects, one list of files belonged to the one folder.
            let files = defaults.stringArray(forKey: "openFiles") ?? []
            return files.isEmpty ? [:] : [defaults.string(forKey: "folder") ?? "": Session(files: files, active: defaults.string(forKey: "activeFile"))]
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "sessions") }
    }

    /// Environments picked by hand, by the folder they were picked for.
    var manualEnvironments: [String: String] {
        get { defaults.dictionary(forKey: "manualEnvironments") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "manualEnvironments") }
    }

    /// Plugins shown or hidden by hand, by name.
    var plugins: [String: Bool] {
        get { defaults.dictionary(forKey: "plugins") as? [String: Bool] ?? [:] }
        set { defaults.set(newValue, forKey: "plugins") }
    }

    private init() {
        let stored = defaults.double(forKey: "fontSize")
        fontSize = stored > 0 ? stored : 13
        pdfDark = defaults.bool(forKey: "pdfDark")
        let rate = defaults.float(forKey: "mediaRate")
        mediaRate = MediaViewer.speeds.contains(rate) ? rate : 1
        mediaVolume = defaults.object(forKey: "mediaVolume") == nil ? 1 : min(1, max(0, defaults.float(forKey: "mediaVolume")))
        mediaCaptions = defaults.object(forKey: "mediaCaptions") as? Bool ?? true
        mediaPositions = defaults.data(forKey: "mediaPositions").flatMap { try? JSONDecoder().decode(MediaPositions.self, from: $0) } ?? MediaPositions()
    }
}

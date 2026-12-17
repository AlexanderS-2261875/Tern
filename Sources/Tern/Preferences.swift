import Foundation
import Observation

@Observable
final class Preferences {
    static let shared = Preferences()

    @ObservationIgnored private let defaults = UserDefaults.standard

    var fontSize: CGFloat { didSet { defaults.set(Double(fontSize), forKey: "fontSize") } }

    var folder: URL? {
        get { defaults.string(forKey: "folder").map { URL(filePath: $0, directoryHint: .isDirectory) } }
        set { defaults.set(newValue?.path, forKey: "folder") }
    }

    var openFiles: [String] {
        get { defaults.stringArray(forKey: "openFiles") ?? [] }
        set { defaults.set(newValue, forKey: "openFiles") }
    }

    var activeFile: String? {
        get { defaults.string(forKey: "activeFile") }
        set { defaults.set(newValue, forKey: "activeFile") }
    }

    /// Environments picked by hand, by the folder they were picked for.
    var manualEnvironments: [String: String] {
        get { defaults.dictionary(forKey: "manualEnvironments") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "manualEnvironments") }
    }

    private init() {
        let stored = defaults.double(forKey: "fontSize")
        fontSize = stored > 0 ? stored : 13
    }
}

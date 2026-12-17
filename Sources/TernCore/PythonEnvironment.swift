import Foundation

/// A virtual environment on disk. It is described by reading files, never by running them, so
/// opening an untrusted folder cannot execute anything.
public struct PythonEnvironment: Sendable, Hashable, Identifiable {
    public let root: URL
    public let version: String

    public var id: String { root.path }
    public var python: URL { root.appending(path: "bin/python") }

    /// ".venv" says nothing, so name an environment after the folder that holds it.
    public var name: String {
        let own = root.lastPathComponent
        let generic = [".venv", "venv", "env", ".env"]
        return generic.contains(own) ? root.deletingLastPathComponent().lastPathComponent : own
    }

    public init?(at folder: URL) {
        let files = FileManager.default
        guard let config = try? String(contentsOf: folder.appending(path: "pyvenv.cfg"), encoding: .utf8),
              files.fileExists(atPath: folder.appending(path: "bin/python").path) else { return nil }
        var values: [String: String] = [:]
        for line in config.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { values[parts[0].lowercased()] = parts[1] }
        }
        root = folder.standardizedFileURL
        version = values["version_info"] ?? values["version"] ?? "?"
    }

    /// "3.13" for "3.13.2".
    public var minorVersion: String { version.split(separator: ".").prefix(2).joined(separator: ".") }

    public var sitePackages: URL? {
        let lib = root.appending(path: "lib")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: lib.path)) ?? []
        return names.filter { $0.hasPrefix("python") }.sorted().first.map { lib.appending(path: "\($0)/site-packages") }
    }

    /// Top-level names that `import` would find in this environment.
    public func importableModules() -> Set<String> {
        guard let sitePackages else { return [] }
        var modules = Self.modules(in: sitePackages)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: sitePackages.path)) ?? []
        for file in files {
            let url = sitePackages.appending(path: file)
            if file.hasSuffix(".pth"), let content = try? String(contentsOf: url, encoding: .utf8) {
                // Editable installs point at their source folder from here.
                for line in content.split(whereSeparator: \.isNewline) where !line.hasPrefix("import") && !line.hasPrefix("#") {
                    modules.formUnion(Self.modules(in: URL(filePath: String(line), relativeTo: sitePackages)))
                }
            } else if file.hasPrefix("__editable__"), file.hasSuffix(".py"),
                      let content = try? String(contentsOf: url, encoding: .utf8) {
                for match in content.matches(of: /'(\w+)': '\//) { modules.insert(String(match.1)) }
            }
        }
        return modules
    }

    public static func modules(in folder: URL) -> Set<String> {
        var modules: Set<String> = []
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for entry in entries {
            let name = entry.lastPathComponent
            let isFolder = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isFolder || ["py", "so"].contains(entry.pathExtension) {
                let module = String(name.prefix { $0 != "." })
                if !module.isEmpty, !name.hasSuffix("-info"), module != "__pycache__" { modules.insert(module) }
            }
        }
        return modules
    }
}

/// The uv project a file belongs to.
public struct UVProject: Sendable, Equatable {
    /// The folder with the nearest pyproject.toml.
    public let root: URL
    /// Where uv keeps `.venv`: the workspace root for workspace members, otherwise `root`.
    public let environmentRoot: URL
    public let name: String
}

/// What the editor should use for one file, and why.
public enum EnvironmentChoice: Sendable, Equatable {
    /// The file declares its own dependencies (PEP 723); uv builds an environment just for it.
    case script
    case manual(PythonEnvironment)
    /// The environment is nil until the project has been synced.
    case project(UVProject, PythonEnvironment?)
    case folder(PythonEnvironment)
    case none

    public var environment: PythonEnvironment? {
        switch self {
        case .manual(let environment), .folder(let environment): environment
        case .project(_, let environment): environment
        case .script, .none: nil
        }
    }
}

public enum EnvironmentDiscovery {
    static let environmentNames = [".venv", "venv", "env"]
    static let skippedFolders: Set<String> = ["node_modules", ".git", "__pycache__", "site-packages", "dist", "build", "Library"]

    /// Finds the environment for a file the way uv does: nearest project first, then nearest `.venv`.
    public static func automaticChoice(for file: URL, text: String?) -> EnvironmentChoice {
        if let text, isScript(text) { return .script }
        let folder = isDirectory(file) ? file : file.deletingLastPathComponent()
        if let project = project(containing: folder) {
            return .project(project, environment(directlyIn: project.environmentRoot))
        }
        for parent in ancestors(of: folder) {
            if let environment = environment(directlyIn: parent) { return .folder(environment) }
        }
        return .none
    }

    /// PEP 723 inline metadata.
    public static func isScript(_ text: String) -> Bool {
        text.range(of: #"(?m)^# /// script[ \t]*\r?$[\s\S]*?^# ///[ \t]*\r?$"#, options: .regularExpression) != nil
    }

    static func environment(directlyIn folder: URL) -> PythonEnvironment? {
        environmentNames.lazy.compactMap { PythonEnvironment(at: folder.appending(path: $0)) }.first
    }

    public static func project(containing folder: URL) -> UVProject? {
        let parents = ancestors(of: folder)
        for (i, root) in parents.enumerated() {
            // Without a [project] table it only configures tools, and uv ignores it as a project.
            guard let manifest = manifest(in: root), let project = table("project", in: manifest) else { continue }
            let name = stringValue("name", in: project) ?? root.lastPathComponent
            var environmentRoot = root
            if table("tool.uv.workspace", in: manifest) == nil {
                for candidate in parents.dropFirst(i + 1) {
                    if let outer = self.manifest(in: candidate), let workspace = table("tool.uv.workspace", in: outer) {
                        if isMember(root, of: candidate, workspace: workspace) { environmentRoot = candidate }
                        break
                    }
                }
            }
            return UVProject(root: root, environmentRoot: environmentRoot, name: name)
        }
        return nil
    }

    /// Every environment under a folder, for the picker.
    public static func environments(under folder: URL, maxDepth: Int = 4) -> [PythonEnvironment] {
        var found: [PythonEnvironment] = []
        var queue = [(folder, 0)]
        while let (current, depth) = queue.popLast() {
            if let environment = PythonEnvironment(at: current) {
                found.append(environment)
                continue
            }
            guard depth < maxDepth else { continue }
            let children = (try? FileManager.default.contentsOfDirectory(
                at: current, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
            for child in children where !skippedFolders.contains(child.lastPathComponent) {
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isDirectory == true, values?.isSymbolicLink != true { queue.append((child, depth + 1)) }
            }
        }
        return found.sorted { $0.root.path.localizedStandardCompare($1.root.path) == .orderedAscending }
    }

    // MARK: Helpers

    static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    static func ancestors(of folder: URL) -> [URL] {
        var result: [URL] = []
        var path = folder.standardizedFileURL.path
        while true {
            result.append(URL(filePath: path, directoryHint: .isDirectory))
            let parent = (path as NSString).deletingLastPathComponent
            if parent == path || parent.isEmpty { return result }
            path = parent
        }
    }

    private static func manifest(in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: "pyproject.toml"), encoding: .utf8)
    }

    /// The body of one TOML table. Enough TOML for the few keys needed here.
    static func table(_ name: String, in toml: String) -> String? {
        var body: [Substring]?
        for line in toml.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let trimmed = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]"), !trimmed.contains("\""), !trimmed.contains(",") {
                if body != nil { break }
                if trimmed == "[\(name)]" { body = [] }
            } else {
                body?.append(line)
            }
        }
        return body?.joined(separator: "\n")
    }

    static func stringValue(_ key: String, in table: String) -> String? {
        guard let regex = try? Regex("(?m)^\\s*\(key)\\s*=\\s*[\"']([^\"'\\n]+)[\"']", as: (Substring, Substring).self) else { return nil }
        return table.firstMatch(of: regex).map { String($0.1) }
    }

    static func stringArray(_ key: String, in table: String) -> [String] {
        guard let start = table.range(of: "(?m)^\\s*\(key)\\s*=\\s*\\[", options: .regularExpression) else { return [] }
        // Globs may contain brackets inside quotes, so collect strings rather than cutting at the first "]".
        let rest = table[start.upperBound...]
        var values: [String] = []
        var index = rest.startIndex
        while index < rest.endIndex, rest[index] != "]" {
            let character = rest[index]
            if character == "\"" || character == "'" {
                let open = rest.index(after: index)
                guard let close = rest[open...].firstIndex(of: character) else { break }
                values.append(String(rest[open..<close]))
                index = close
            } else if character == "#" {
                index = rest[index...].firstIndex(where: \.isNewline) ?? rest.endIndex
                continue
            }
            index = rest.index(after: index)
        }
        return values
    }

    private static func isMember(_ member: URL, of root: URL, workspace: String) -> Bool {
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard member.path.hasPrefix(prefix) else { return false }
        let relative = String(member.path.dropFirst(prefix.count))
        func matches(_ glob: String) -> Bool {
            let trimmed = glob.hasSuffix("/") ? String(glob.dropLast()) : glob
            return fnmatch(trimmed, relative, FNM_PATHNAME) == 0
        }
        return stringArray("members", in: workspace).contains(where: matches)
            && !stringArray("exclude", in: workspace).contains(where: matches)
    }
}

/// An interpreter reported by `uv python list`.
public struct Interpreter: Sendable, Equatable, Decodable, Identifiable {
    public let version: String
    public let path: String
    public let implementation: String

    public var id: String { path }
    public var minorVersion: String { version.split(separator: ".").prefix(2).joined(separator: ".") }

    /// Parses `uv python list --only-installed --output-format json`, keeping one entry per version.
    public static func parse(_ json: Data) -> [Interpreter] {
        let all = (try? JSONDecoder().decode([Interpreter].self, from: json)) ?? []
        var seen: Set<String> = []
        return all.filter { $0.implementation == "cpython" && seen.insert($0.version).inserted }
    }
}

import Foundation

public struct Command: Sendable, Equatable {
    public var executable: URL
    public var arguments: [String]
    public var directory: URL

    public init(_ executable: URL, _ arguments: [String], in directory: URL) {
        self.executable = executable
        self.arguments = arguments
        self.directory = directory
    }

    /// For showing above the output, not for pasting into a shell.
    public var summary: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path + "/"
        return ([executable.lastPathComponent] + arguments)
            .map { $0.hasPrefix(home) ? "~/" + $0.dropFirst(home.count) : $0 }
            .joined(separator: " ")
    }
}

public enum RunPlan: Sendable, Equatable {
    case command(Command)
    case openInBrowser(URL)
    case unavailable(String)

    public static func canRun(_ language: Language) -> Bool {
        [.python, .javascript, .typescript, .html, .shell].contains(language)
    }

    public static func make(file: URL, language: Language, choice: EnvironmentChoice, tools: Tools) -> RunPlan {
        let folder = file.deletingLastPathComponent()
        switch language {
        case .python:
            return python(file: file, folder: folder, choice: choice, tools: tools)
        case .html:
            return .openInBrowser(file)
        case .javascript, .typescript:
            guard let node = tools.node else { return .unavailable("Node.js was not found.") }
            return .command(Command(node, [file.path], in: folder))
        case .shell:
            return .command(Command(URL(filePath: "/bin/zsh"), [file.path], in: folder))
        default:
            return .unavailable("\(language.displayName) files cannot be run.")
        }
    }

    private static func python(file: URL, folder: URL, choice: EnvironmentChoice, tools: Tools) -> RunPlan {
        let missingUV = "uv was not found. Install it from docs.astral.sh/uv, then try again."
        switch choice {
        case .script:
            guard let uv = tools.uv else { return .unavailable(missingUV) }
            return .command(Command(uv, ["run", "--script", file.path], in: folder))
        case .manual(let environment):
            return .command(Command(environment.python, [file.path], in: EnvironmentDiscovery.project(containing: folder)?.root ?? folder))
        case .project(let project, let environment):
            // Going through uv keeps the environment in step with pyproject.toml.
            if let uv = tools.uv { return .command(Command(uv, ["run", "python", file.path], in: project.root)) }
            if let environment { return .command(Command(environment.python, [file.path], in: project.root)) }
            return .unavailable(missingUV)
        case .folder(let environment):
            return .command(Command(environment.python, [file.path], in: folder))
        case .none:
            guard let uv = tools.uv else { return .unavailable(missingUV) }
            return .command(Command(uv, ["run", "--no-project", "python", file.path], in: folder))
        }
    }
}

/// Command line tools. Apps opened from Finder do not inherit the shell's PATH, so look in the
/// places these tools are normally installed.
public struct Tools: Sendable, Equatable {
    public var uv: URL?
    public var node: URL?

    public init(uv: URL?, node: URL?) {
        self.uv = uv
        self.node = node
    }

    public static var searchPath: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let inherited = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen: Set<String> = []
        return (["\(home)/.local/bin", "\(home)/.cargo/bin", "/opt/homebrew/bin", "/usr/local/bin"] + inherited
            + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).filter { seen.insert($0).inserted }
    }

    public static func locate() -> Tools {
        func find(_ name: String) -> URL? {
            searchPath.map { URL(filePath: $0).appending(path: name) }
                .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        }
        return Tools(uv: find("uv"), node: find("node"))
    }

    /// The environment for child processes.
    public static var childEnvironment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = searchPath.joined(separator: ":")
        environment["PYTHONUNBUFFERED"] = "1"
        environment["PYTHONIOENCODING"] = "utf-8"
        environment["LANG"] = environment["LANG"] ?? "en_US.UTF-8"
        // Leftovers from the launching shell would override the environment chosen here.
        for key in ["VIRTUAL_ENV", "PYTHONHOME", "PYTHONPATH", "CONDA_PREFIX"] { environment[key] = nil }
        return environment
    }
}

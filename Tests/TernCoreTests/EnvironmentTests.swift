import Foundation
import Testing
@testable import TernCore

/// Uses the real uv, because agreeing with uv is the whole point.
@Suite(.enabled(if: Tools.locate().uv != nil))
final class EnvironmentTests {
    let root: URL
    let tools = Tools.locate()

    init() throws {
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        root = temporary.appending(path: "tern tests \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    private func run(_ command: Command, input: String? = nil) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.currentDirectoryURL = command.directory
        process.environment = Tools.childEnvironment
        let output = Pipe(), stdin = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = stdin
        try process.run()
        if let input { try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
        try stdin.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func uv(_ arguments: String..., in folder: URL) throws {
        let result = try run(Command(tools.uv!, arguments, in: folder))
        try #require(result.status == 0, "uv \(arguments) failed")
    }

    private func write(_ path: String, _ text: String) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private let manifest = "[project]\nname = \"NAME\"\nversion = \"0\"\nrequires-python = \">=3.9\"\n"
    private let printPrefix = "import sys\nprint(sys.prefix)\n"

    /// Runs a file as the editor would and returns the environment Python reports.
    private func prefixWhenRun(_ file: URL) throws -> String {
        let choice = EnvironmentDiscovery.automaticChoice(for: file, text: try String(contentsOf: file, encoding: .utf8))
        guard case .command(let command) = RunPlan.make(file: file, language: .python, choice: choice, tools: tools) else {
            Issue.record("Not runnable")
            return ""
        }
        let output = try run(command).output.trimmingCharacters(in: .whitespacesAndNewlines)
        // Python reports /private/var for what Foundation calls /var.
        return output.hasPrefix("/private/var/") ? String(output.dropFirst("/private".count)) : output
    }

    @Test func switchesBetweenProjects() throws {
        for name in ["one", "two"] {
            _ = try write("\(name)/pyproject.toml", manifest.replacing("NAME", with: name))
            let file = try write("\(name)/src/main.py", printPrefix)
            guard case .project(let project, nil) = EnvironmentDiscovery.automaticChoice(for: file, text: nil) else {
                Issue.record("Expected an unsynced project")
                return
            }
            #expect(project.name == name)
            // Running creates the environment, and the editor must then agree with uv about where it is.
            let prefix = try prefixWhenRun(file)
            let found = EnvironmentDiscovery.automaticChoice(for: file, text: nil).environment
            #expect(found?.root.path == prefix)
            #expect(found?.name == name)
            #expect(found?.version.hasPrefix("3.") == true)
        }
        #expect(EnvironmentDiscovery.environments(under: root).map(\.name) == ["one", "two"])
    }

    @Test func workspaceMembersShareTheRootEnvironment() throws {
        _ = try write("pyproject.toml", manifest.replacing("NAME", with: "root")
            + "[tool.uv.workspace]\nmembers = [\n  \"packages/*\", # all\n]\nexclude = [\"packages/alone\"]\n")
        _ = try write("packages/member/pyproject.toml", manifest.replacing("NAME", with: "member"))
        _ = try write("packages/alone/pyproject.toml", manifest.replacing("NAME", with: "alone"))
        let member = try write("packages/member/a.py", printPrefix)
        let alone = try write("packages/alone/a.py", printPrefix)
        for (file, folder) in [(member, root), (alone, root.appending(path: "packages/alone"))] {
            #expect(try prefixWhenRun(file) == folder.appending(path: ".venv").path)
            #expect(EnvironmentDiscovery.automaticChoice(for: file, text: nil).environment?.root.path == folder.appending(path: ".venv").path)
        }
    }

    @Test func plainFoldersAndScripts() throws {
        // A pyproject.toml that only configures tools does not make a project.
        _ = try write("pyproject.toml", "[tool.ruff]\nline-length = 100\n")
        let file = try write("deep/er/a.py", printPrefix)
        try uv("venv", in: root)
        guard case .folder(let environment) = EnvironmentDiscovery.automaticChoice(for: file, text: nil) else {
            Issue.record("Expected a folder environment")
            return
        }
        #expect(try prefixWhenRun(file) == environment.root.path)

        let script = try write("s.py", "# /// script\n# dependencies = []\n# ///\nprint('ran')\n")
        #expect(EnvironmentDiscovery.automaticChoice(for: script, text: try String(contentsOf: script, encoding: .utf8)) == .script)
        #expect(try prefixWhenRun(script) == "ran")
    }

    @Test func checksSyntaxAndImports() throws {
        let list = try run(Command(tools.uv!, ["python", "list", "--only-installed", "--output-format", "json"], in: root))
        let python = try #require(Interpreter.parse(Data(list.output.utf8)).first)
        func check(_ source: String) throws -> [Problem] {
            let output = try run(Command(URL(filePath: python.path), ["-I", "-c", PythonChecker.script], in: root), input: source).output
            let report = try JSONDecoder().decode(PythonChecker.Report.self, from: Data(output.utf8))
            return PythonChecker.problems(from: report, text: source, available: ["local"])
        }
        #expect(try check("import os.path, local\ntry:\n    import rare\nexcept ImportError: pass\n").isEmpty)
        #expect(try check("import os\nfrom yaml import x\n").map(\.fix) == [.addPackage("pyyaml")])
        let broken = try check("x = 1\ndef f(:\n  pass\n")
        #expect(broken.count == 1)
        #expect(broken[0].severity == .error)
        #expect(broken[0].range.location > 5)
    }
}

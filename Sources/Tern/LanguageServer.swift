import Foundation
import Observation
import Synchronization
import TernCore

/// One running language server, spoken to over stdin and stdout.
final class LanguageServer {
    enum State { case starting, ready, stopped }

    let key: String
    private(set) var state = State.starting
    private(set) var tokenLegend: [String] = []
    var onStateChange: () -> Void = {}

    private let settings: JSON
    private let process = Process()
    private let writer = DispatchQueue(label: "tern.language-server.write")
    private let stdin = Pipe()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSON?, Never>] = [:]
    private var waiting: [CheckedContinuation<Bool, Never>] = []
    private var opened: [UUID: (uri: String, version: Int)] = [:]

    var isIdle: Bool { opened.isEmpty }

    init(key: String, command: Command, root: URL, settings: JSON) {
        self.key = key
        self.settings = settings
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.currentDirectoryURL = command.directory
        process.environment = Tools.childEnvironment
        process.standardInput = stdin
        process.standardError = FileHandle.nullDevice
        let stdout = Pipe()
        process.standardOutput = stdout

        let (messages, continuation) = AsyncStream.makeStream(of: JSON.self)
        let framer = Mutex(LSP.Framer())
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return continuation.finish()
            }
            for message in framer.withLock({ $0.append(data) }) {
                if let json = JSON(data: message) { continuation.yield(json) }
            }
        }
        Task { [weak self] in
            for await message in messages { self?.receive(message) }
            self?.didStop()
        }
        do { try process.run() } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            continuation.finish()
            return
        }
        Task { await initialize(root) }
    }

    private func initialize(_ root: URL) async {
        let uri = JSON.string(root.absoluteString)
        let text: JSON = [
            "completion": ["completionItem": ["snippetSupport": false, "documentationFormat": ["plaintext"], "labelDetailsSupport": true]],
            "hover": ["contentFormat": ["plaintext"]],
            "signatureHelp": ["signatureInformation": ["documentationFormat": ["plaintext"], "activeParameterSupport": true]],
            "documentSymbol": ["hierarchicalDocumentSymbolSupport": true],
            "diagnostic": [:], "definition": [:], "references": [:], "rename": [:], "documentHighlight": [:],
            "semanticTokens": ["requests": ["full": true], "formats": ["relative"], "tokenTypes": [], "tokenModifiers": []],
        ]
        let result = await send(request: "initialize", [
            "processId": .number(Double(ProcessInfo.processInfo.processIdentifier)),
            "rootUri": uri,
            "workspaceFolders": [["uri": uri, "name": .string(root.lastPathComponent)]],
            "initializationOptions": settings,
            "capabilities": ["workspace": ["configuration": true, "workspaceFolders": true], "textDocument": text],
        ])
        guard let result, state == .starting else { return stop() }
        tokenLegend = result["capabilities"]["semanticTokensProvider"]["legend"]["tokenTypes"].array?.compactMap(\.string) ?? []
        notify("initialized", [:])
        state = .ready
        waiting.forEach { $0.resume(returning: true) }
        waiting = []
        onStateChange()
    }

    /// Waits for startup; false if the server could not start.
    func isReady() async -> Bool {
        switch state {
        case .ready: true
        case .stopped: false
        case .starting: await withCheckedContinuation { waiting.append($0) }
        }
    }

    func request(_ method: String, _ parameters: JSON) async -> JSON? {
        guard state == .ready else { return nil }
        return await send(request: method, parameters)
    }

    private func send(request method: String, _ parameters: JSON) async -> JSON? {
        guard state != .stopped else { return nil }
        let id = nextID
        nextID += 1
        return await withCheckedContinuation { continuation in
            pending[id] = continuation
            write(["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": parameters])
        }
    }

    func notify(_ method: String, _ parameters: JSON) {
        write(["jsonrpc": "2.0", "method": .string(method), "params": parameters])
    }

    private func write(_ message: JSON) {
        let handle = stdin.fileHandleForWriting
        // Off the main thread, because a busy server may not read for a while.
        writer.async { try? handle.write(contentsOf: LSP.frame(message)) }
    }

    private func receive(_ message: JSON) {
        if message["method"].string != nil {
            guard message.object?["id"] != nil else { return }
            // The server asks for settings; other requests get an empty answer so it does not wait.
            let items = message["params"]["items"].array
            let result: JSON = message["method"].string == "workspace/configuration" ? .array((items ?? []).map { _ in settings }) : nil
            write(["jsonrpc": "2.0", "id": message["id"], "result": result])
        } else if let id = message["id"].int, let continuation = pending.removeValue(forKey: id) {
            continuation.resume(returning: message.object?["error"] == nil ? message["result"] : nil)
        }
    }

    func stop() {
        guard state != .stopped else { return }
        if process.isRunning { process.terminate() }
        didStop()
    }

    private func didStop() {
        guard state != .stopped else { return }
        state = .stopped
        pending.values.forEach { $0.resume(returning: nil) }
        pending = [:]
        waiting.forEach { $0.resume(returning: false) }
        waiting = []
        opened = [:]
        onStateChange()
    }

    // MARK: Documents

    /// Sends the document's current text if the server does not have it yet, and returns its identifier.
    func sync(_ document: Document) -> JSON {
        let uri = document.serverURI
        let version = document.editor.version
        if let known = opened[document.id], known.uri != uri { close(document) }
        if let known = opened[document.id] {
            if known.version != version {
                notify("textDocument/didChange", ["textDocument": ["uri": .string(uri), "version": .number(Double(version))],
                                                  "contentChanges": [["text": .string(document.editor.text)]]])
            }
        } else {
            notify("textDocument/didOpen", ["textDocument": ["uri": .string(uri), "languageId": "python", "version": .number(Double(version)),
                                                             "text": .string(document.editor.text)]])
        }
        opened[document.id] = (uri, version)
        return ["uri": .string(uri)]
    }

    func close(_ document: Document) {
        guard let known = opened.removeValue(forKey: document.id) else { return }
        notify("textDocument/didClose", ["textDocument": ["uri": .string(known.uri)]])
    }

    func filesChanged(_ urls: [URL]) {
        guard state == .ready, !urls.isEmpty else { return }
        notify("workspace/didChangeWatchedFiles", ["changes": .array(urls.map { url in
            ["uri": .string(url.absoluteString), "type": FileManager.default.fileExists(atPath: url.path) ? 2 : 3]
        })])
    }
}

/// Starts one server per project and environment, and drops it when its last file closes.
@Observable
final class PythonSupport {
    private(set) var isStarting = false
    private(set) var hasFailed = false
    @ObservationIgnored private var servers: [String: LanguageServer] = [:]
    @ObservationIgnored private var failures = 0

    /// Gives the document the server for this project and environment.
    func attach(_ document: Document, root: URL, python: URL?, installed: Date?, uv: URL) {
        // New packages change `installed`, which brings up a fresh server that sees them.
        let key = "\(root.path)|\(python?.path ?? "")|\(installed?.timeIntervalSince1970 ?? 0)"
        if let current = document.server, current.key == key, current.state != .stopped { return }
        detach(document)
        if let running = servers[key], running.state != .stopped {
            document.server = running
            return
        }
        guard failures < 3 else { return }
        var settings: [String: JSON] = ["completions": ["autoImport": true]]
        if let python { settings["configuration"] = ["environment": ["python": .string(python.path)]] }
        // Started from the home folder so that a project's own uv settings cannot change what is downloaded.
        let command = Command(uv, ["tool", "run", "ty", "server"], in: FileManager.default.homeDirectoryForCurrentUser)
        let server = LanguageServer(key: key, command: command, root: root, settings: .object(settings))
        server.onStateChange = { [weak self, weak server] in
            guard let self, let server else { return }
            if server.state == .ready { failures = 0 }
            // Servers we stop ourselves are removed first, so this one ended unexpectedly.
            if server.state == .stopped, servers[server.key] === server {
                servers[server.key] = nil
                failures += 1
            }
            update()
        }
        servers[key] = server
        document.server = server
        update()
    }

    func detach(_ document: Document) {
        guard let server = document.server else { return }
        document.server = nil
        server.close(document)
        if server.isIdle {
            servers[server.key] = nil
            server.stop()
        }
        update()
    }

    func filesChanged(_ urls: [URL]) { servers.values.forEach { $0.filesChanged(urls) } }

    func retry() {
        failures = 0
        update()
    }

    func stopAll() {
        let all = servers.values
        servers = [:]
        all.forEach { $0.stop() }
    }

    private func update() {
        let starting = servers.values.contains { $0.state == .starting }
        if starting != isStarting { isStarting = starting }
        if hasFailed != (failures >= 3) { hasFailed = failures >= 3 }
    }
}

import Foundation

/// A built-in panel for a tool that lives beside the code. Each one asks the tool's own
/// command line program how things stand and offers the everyday actions.
public enum Plugin: String, CaseIterable, Sendable, Identifiable {
    case docker, supabase, vercel, tailscale

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .docker: "Docker"
        case .supabase: "Supabase"
        case .vercel: "Vercel"
        case .tailscale: "Tailscale"
        }
    }

    /// The command line program, which is also its name on the PATH.
    public var tool: String { rawValue }

    /// How to get the program when it is missing: a command for the terminal, or a page to visit.
    public var install: PluginAction {
        switch self {
        case .docker: .init("Get Docker Desktop", "arrow.down.circle", .open(URL(string: "https://www.docker.com/products/docker-desktop/")!))
        case .supabase: .init("Install with Homebrew", "arrow.down.circle", .terminal("brew install supabase/tap/supabase"))
        case .vercel: .init("Install with npm", "arrow.down.circle", .terminal("npm install --global vercel"))
        case .tailscale: .init("Get Tailscale", "arrow.down.circle", .open(URL(string: "https://tailscale.com/download")!))
        }
    }

    /// Whether the project in this folder uses the tool. Tailscale belongs to the Mac, not to a project.
    public func isUsed(in folder: URL) -> Bool {
        let names: [String] = switch self {
        case .docker: ["Dockerfile", "compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml", ".devcontainer"]
        case .supabase: ["supabase/config.toml"]
        case .vercel: ["vercel.json", ".vercel"]
        case .tailscale: []
        }
        return names.contains { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
    }

    /// What to ask the program for its state.
    public var statusArguments: [String] {
        switch self {
        case .docker: ["ps", "--all", "--no-trunc", "--format", "{{json .}}"]
        case .supabase: ["status", "--output", "json"]
        case .vercel: ["whoami"]
        case .tailscale: ["status", "--json"]
        }
    }

    /// Turns the program's answer into what the panel shows.
    public func status(output: String, succeeded: Bool, folder: URL?) -> PluginStatus {
        switch self {
        case .docker: Self.docker(output, succeeded, folder)
        case .supabase: Self.supabase(output, succeeded)
        case .vercel: Self.vercel(output, succeeded, folder)
        case .tailscale: Self.tailscale(output, succeeded)
        }
    }
}

public struct PluginAction: Sendable, Equatable, Identifiable {
    public enum Effect: Sendable, Equatable {
        /// Runs the tool quietly with these arguments, then looks again.
        case run([String])
        /// Types a command into the project's terminal, where its progress and questions show.
        case terminal(String)
        case open(URL)
        case copy(String)
        /// Starts an app by name.
        case launch(String)
    }

    public var title: String
    public var symbol: String
    public var effect: Effect
    public var id: String { title }

    public init(_ title: String, _ symbol: String, _ effect: Effect) {
        self.title = title
        self.symbol = symbol
        self.effect = effect
    }
}

public struct PluginStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable { case on, off, problem }

    public struct Item: Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String
        public var detail: String
        public var state: State?
        public var actions: [PluginAction] = []
    }

    public struct Section: Sendable, Equatable, Identifiable {
        public var title: String
        public var items: [Item]
        public var id: String { title }
    }

    /// One line above everything else, such as why there is nothing to show.
    public var note: String?
    public var actions: [PluginAction] = []
    public var sections: [Section] = []

    public init(note: String? = nil, actions: [PluginAction] = [], sections: [Section] = []) {
        self.note = note
        self.actions = actions
        self.sections = sections
    }
}

// MARK: Docker

extension Plugin {
    private static func docker(_ output: String, _ succeeded: Bool, _ folder: URL?) -> PluginStatus {
        guard succeeded else {
            return PluginStatus(note: "Docker is not running.", actions: [.init("Start Docker", "play", .launch("Docker"))])
        }
        var status = PluginStatus()
        if let folder, ["compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml"].contains(where: { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }) {
            status.actions = [.init("Up", "play", .terminal("docker compose up --detach")), .init("Down", "stop", .terminal("docker compose down"))]
        }
        var groups: [(title: String, items: [PluginStatus.Item])] = []
        for line in output.split(separator: "\n") {
            guard let container = JSON(data: Data(line.utf8)), let name = container["Names"].string else { continue }
            let labels = Dictionary(
                (container["Labels"].string ?? "").split(separator: ",").compactMap { pair -> (String, String)? in
                    let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                    return parts.count == 2 ? (parts[0], parts[1]) : nil
                }, uniquingKeysWith: { first, _ in first })
            let isRunning = container["State"].string == "running"
            let ports = hostPorts(container["Ports"].string ?? "")
            let quoted = shellQuoted(name)
            var actions: [PluginAction] = []
            if isRunning {
                actions += ports.prefix(3).map { .init("Open localhost:\($0)", "safari", .open(URL(string: "http://localhost:\($0)")!)) }
                actions += [.init("Follow Logs", "text.alignleft", .terminal("docker logs --follow --tail 200 \(quoted)")),
                            .init("Open Shell", "terminal", .terminal("docker exec --interactive --tty \(quoted) sh")),
                            .init("Restart", "arrow.clockwise", .run(["restart", name])),
                            .init("Stop", "stop", .run(["stop", name]))]
            } else {
                actions += [.init("Start", "play", .run(["start", name])),
                            .init("Show Logs", "text.alignleft", .terminal("docker logs --tail 200 \(quoted)"))]
            }
            let detail = [container["Status"].string, container["Image"].string].compactMap(\.self).joined(separator: " · ")
            let item = PluginStatus.Item(id: container["ID"].string ?? name, title: name, detail: detail,
                                         state: isRunning ? .on : container["State"].string == "exited" ? .off : .problem, actions: actions)
            // Docker reports the real path; the folder may have been opened through a link.
            let workingFolder = labels["com.docker.compose.project.working_dir"].map { URL(filePath: $0).resolvingSymlinksInPath().path }
            let here = folder?.resolvingSymlinksInPath().path
            let isHere = here.map { workingFolder == $0 || workingFolder?.hasPrefix($0 + "/") == true } ?? false
            let title = isHere ? "This project" : labels["com.docker.compose.project"] ?? "Other containers"
            if let index = groups.firstIndex(where: { $0.title == title }) { groups[index].items.append(item) } else { groups.append((title, [item])) }
        }
        // This project first, loose containers last, the rest by name.
        func rank(_ title: String) -> Int { title == "This project" ? 0 : title == "Other containers" ? 2 : 1 }
        groups.sort { (rank($0.title), $0.title) < (rank($1.title), $1.title) }
        status.sections = groups.map { group in
            .init(title: group.title, items: group.items.sorted { ($0.state != .on ? 1 : 0, $0.title) < ($1.state != .on ? 1 : 0, $1.title) })
        }
        if status.sections.isEmpty { status.note = "No containers yet." }
        return status
    }

    /// The ports reachable from this Mac in a list such as `0.0.0.0:5432->5432/tcp, [::]:5432->5432/tcp`.
    static func hostPorts(_ ports: String) -> [Int] {
        var found: [Int] = []
        for part in ports.split(separator: ",") {
            guard let arrow = part.range(of: "->"), let colon = part[..<arrow.lowerBound].lastIndex(of: ":"),
                  let port = Int(part[part.index(after: colon)..<arrow.lowerBound]), !found.contains(port) else { continue }
            found.append(port)
        }
        return found
    }

    static func shellQuoted(_ text: String) -> String {
        text.allSatisfy { $0.isLetter || $0.isNumber || "-_./:@".contains($0) } && !text.isEmpty ? text : "'" + text.replacing("'", with: "'\\''") + "'"
    }
}

// MARK: Supabase

extension Plugin {
    private static func supabase(_ output: String, _ succeeded: Bool) -> PluginStatus {
        guard succeeded, let start = output.firstIndex(of: "{"), let values = JSON(data: Data(output[start...].utf8))?.object else {
            return PluginStatus(note: "The local Supabase stack is not running.", actions: [.init("Start", "play", .terminal("supabase start"))])
        }
        var services: [PluginStatus.Item] = [], keys: [PluginStatus.Item] = []
        for (key, value) in values.sorted(by: { $0.key < $1.key }) {
            guard let text = value.string, !text.isEmpty else { continue }
            let title = key.replacing("_", with: " ").capitalized
                .replacing("Url", with: "URL").replacing("Api", with: "API").replacing("Db", with: "Database").replacing("Jwt", with: "JWT")
            let copy = PluginAction("Copy", "doc.on.doc", .copy(text))
            if key.hasSuffix("_URL") {
                let name = String(title.dropLast(4))
                let web = text.hasPrefix("http") ? URL(string: text) : nil
                services.append(.init(id: key, title: name, detail: text, state: .on,
                                      actions: (web.map { [PluginAction("Open in Browser", "safari", .open($0))] } ?? []) + [copy]))
            } else {
                // Keys are for pasting, not for reading over a shoulder.
                keys.append(.init(id: key, title: title, detail: String(text.prefix(6)) + "…", state: nil, actions: [copy]))
            }
        }
        var status = PluginStatus(actions: [.init("Stop", "stop", .terminal("supabase stop"))])
        if let studio = values["STUDIO_URL"]?.string.flatMap(URL.init(string:)) { status.actions.insert(.init("Studio", "safari", .open(studio)), at: 0) }
        if !services.isEmpty { status.sections.append(.init(title: "Services", items: services)) }
        if !keys.isEmpty { status.sections.append(.init(title: "Keys", items: keys)) }
        return status
    }
}

// MARK: Vercel

extension Plugin {
    private static func vercel(_ output: String, _ succeeded: Bool, _ folder: URL?) -> PluginStatus {
        let user = output.split(separator: "\n").last.map(String.init)?.trimmingCharacters(in: .whitespaces)
        guard succeeded, let user, !user.isEmpty else {
            return PluginStatus(note: "Not signed in to Vercel.", actions: [.init("Sign In", "person.crop.circle", .terminal("vercel login"))])
        }
        var status = PluginStatus()
        let link = folder.flatMap { try? Data(contentsOf: $0.appending(path: ".vercel/project.json")) }.flatMap(JSON.init(data:))
        var project = PluginStatus.Item(id: "project", title: "Not linked", detail: "This folder is not tied to a Vercel project yet.", state: .off,
                                        actions: [.init("Link Project", "link", .terminal("vercel link"))])
        if let link, link["projectId"].string != nil {
            project = .init(id: "project", title: link["projectName"].string ?? folder?.lastPathComponent ?? "Project", detail: "Linked to this folder", state: .on,
                            actions: [.init("List Deployments", "list.bullet", .terminal("vercel list")),
                                      .init("Pull Environment Variables", "arrow.down.doc", .terminal("vercel env pull")),
                                      .init("Show Latest Logs", "text.alignleft", .terminal("vercel logs"))])
            status.actions = [.init("Preview", "arrow.up.circle", .terminal("vercel deploy")),
                              .init("Production", "arrow.up.circle.fill", .terminal("vercel deploy --prod"))]
        }
        status.sections = [.init(title: "Project", items: [project]),
                           .init(title: "Account", items: [.init(id: "account", title: user, detail: "Signed in", state: nil,
                                                                actions: [.init("Open Dashboard", "safari", .open(URL(string: "https://vercel.com/dashboard")!))])])]
        return status
    }
}

// MARK: Tailscale

extension Plugin {
    private static func tailscale(_ output: String, _ succeeded: Bool) -> PluginStatus {
        guard succeeded, let state = JSON(data: Data(output.utf8)), state["BackendState"].string == "Running" else {
            return PluginStatus(note: "Tailscale is not connected.", actions: [.init("Open Tailscale", "play", .launch("Tailscale"))])
        }
        func item(_ device: JSON, isSelf: Bool) -> PluginStatus.Item? {
            guard let host = device["HostName"].string else { return nil }
            let address = device["TailscaleIPs"].array?.compactMap(\.string).first { !$0.contains(":") }
            let name = (device["DNSName"].string ?? "").trimmingCharacters(in: ["."])
            let isOnline = isSelf || device["Online"].bool == true
            var actions: [PluginAction] = []
            if let address { actions.append(.init("Copy Address", "doc.on.doc", .copy(address))) }
            if !name.isEmpty { actions.append(.init("Copy Name", "doc.on.doc", .copy(name))) }
            if isOnline, !isSelf, let target = name.isEmpty ? address : name { actions.append(.init("Connect with SSH", "terminal", .terminal("ssh \(shellQuoted(target))"))) }
            return .init(id: device["ID"].string ?? host, title: host, detail: [address, device["OS"].string].compactMap(\.self).joined(separator: " · "),
                         state: isOnline ? .on : .off, actions: actions)
        }
        var status = PluginStatus()
        if let own = item(state["Self"], isSelf: true) { status.sections.append(.init(title: "This Mac", items: [own])) }
        let peers = (state["Peer"].object ?? [:]).values.compactMap { item($0, isSelf: false) }
            .sorted { ($0.state != .on ? 1 : 0, $0.title.lowercased()) < ($1.state != .on ? 1 : 0, $1.title.lowercased()) }
        if !peers.isEmpty { status.sections.append(.init(title: "Devices", items: peers)) }
        return status
    }
}

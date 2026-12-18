import AppKit
import Observation
import SwiftUI
import TernCore

/// Keeps what each plugin last reported, and which one the sidebar shows.
@Observable
final class PluginCenter {
    /// The plugin shown in place of the file tree, if any.
    var selected: Plugin?
    private(set) var statuses: [Plugin: PluginStatus] = [:]
    private(set) var busy: Set<Plugin> = []
    /// Shown or hidden by hand; a plugin without an entry decides for itself.
    private(set) var choices: [String: Bool] = Preferences.shared.plugins
    @ObservationIgnored private var located: [Plugin: URL] = [:]

    func executable(_ plugin: Plugin) -> URL? {
        if let known = located[plugin], FileManager.default.isExecutableFile(atPath: known.path) { return known }
        let found = Tools.searchPath.map { URL(filePath: $0).appending(path: plugin.tool) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
        located[plugin] = found
        return found
    }

    /// A plugin shows up by itself when the project uses its tool; Tailscale when it is installed.
    func isShown(_ plugin: Plugin, in folder: URL?) -> Bool { choices[plugin.id] ?? showsByItself(plugin, in: folder) }

    private func showsByItself(_ plugin: Plugin, in folder: URL?) -> Bool {
        if plugin == .tailscale { return executable(plugin) != nil }
        return folder.map(plugin.isUsed) ?? false
    }

    func shown(in folder: URL?) -> [Plugin] { Plugin.allCases.filter { isShown($0, in: folder) } }

    func toggle(_ plugin: Plugin, in folder: URL?) {
        let wanted = !isShown(plugin, in: folder)
        // Back to what it would do by itself means there is nothing to remember.
        choices[plugin.id] = wanted == showsByItself(plugin, in: folder) ? nil : wanted
        Preferences.shared.plugins = choices
        if choices[plugin.id] == false, selected == plugin { selected = nil }
    }

    func refresh(_ plugin: Plugin, in folder: URL?) async {
        guard let tool = executable(plugin) else {
            statuses[plugin] = PluginStatus(note: "\(plugin.title) is not installed on this Mac.", actions: [plugin.install])
            return
        }
        busy.insert(plugin)
        let directory = folder ?? FileManager.default.homeDirectoryForCurrentUser
        let result = await Shell.capture(Command(tool, plugin.statusArguments, in: directory))
        let status = plugin.status(output: String(decoding: result?.output ?? Data(), as: UTF8.self), succeeded: result?.status == 0, folder: folder)
        if statuses[plugin] != status { statuses[plugin] = status }
        busy.remove(plugin)
    }

    #if DEBUG
    /// Lets the smoke test show a panel without the real tool running.
    func preview(_ status: PluginStatus, for plugin: Plugin) { statuses[plugin] = status }
    #endif

    /// Runs the tool quietly. Returns false if it reported a failure.
    func run(_ plugin: Plugin, _ arguments: [String], in folder: URL?) async -> Bool {
        guard let tool = executable(plugin) else { return false }
        busy.insert(plugin)
        let result = await Shell.capture(Command(tool, arguments, in: folder ?? FileManager.default.homeDirectoryForCurrentUser))
        await refresh(plugin, in: folder)
        return result?.status == 0
    }
}

extension Plugin {
    var symbol: String {
        switch self {
        case .docker: "shippingbox"
        case .supabase: "bolt"
        case .vercel: "triangle"
        case .tailscale: "circle.grid.3x3"
        }
    }
}

extension AppModel {
    func perform(_ action: PluginAction, for plugin: Plugin) {
        switch action.effect {
        case .open(let url):
            NSWorkspace.shared.open(url)
        case .copy(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case .launch(let app):
            Task {
                _ = await Shell.capture(Command(URL(filePath: "/usr/bin/open"), ["-a", app], in: FileManager.default.homeDirectoryForCurrentUser))
                try? await Task.sleep(for: .seconds(3))
                await plugins.refresh(plugin, in: folder)
            }
        case .run(let arguments):
            Task {
                if await !plugins.run(plugin, arguments, in: folder) { NSSound.beep() }
            }
        case .terminal(let command):
            let wasRunning = terminal.isRunning
            let terminal = terminal
            showTerminal()
            Task {
                // A shell that just started reads its setup first.
                if !wasRunning { try? await Task.sleep(for: .milliseconds(700)) }
                terminal.send(command + "\r")
            }
        }
    }
}

// MARK: Views

/// The row above the project switcher: files, then one button per plugin.
struct PluginStrip: View {
    let model: AppModel

    var body: some View {
        let shown = model.plugins.shown(in: model.folder)
        HStack(spacing: 2) {
            StripButton(title: "Files", symbol: "folder", isOn: model.plugins.selected == nil) { model.plugins.selected = nil }
            ForEach(shown) { plugin in
                StripButton(title: plugin.title, symbol: plugin.symbol, isOn: model.plugins.selected == plugin) {
                    model.plugins.selected = model.plugins.selected == plugin ? nil : plugin
                }
            }
            Spacer(minLength: 0)
            Menu {
                ForEach(Plugin.allCases) { plugin in
                    Toggle(plugin.title, isOn: Binding { model.plugins.isShown(plugin, in: model.folder) } set: { _ in model.plugins.toggle(plugin, in: model.folder) })
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12)).foregroundStyle(Paint.secondary).frame(width: 26, height: 26).contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Choose which plugins to show")
            .accessibilityLabel("Plugins")
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
        .overlay(alignment: .top) { Paint.border.frame(height: 1) }
    }

    private struct StripButton: View {
        let title: String
        let symbol: String
        let isOn: Bool
        let action: () -> Void
        @State private var isHovered = false

        var body: some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .symbolVariant(isOn ? .fill : .none)
                    .font(.system(size: 12.5))
                    .foregroundStyle(isOn ? Paint.accent : isHovered ? Paint.text : Paint.secondary)
                    .frame(width: 30, height: 26)
                    .background(isOn ? Paint.selected : isHovered ? Paint.hover : .clear, in: .rect(cornerRadius: 7))
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .onHover { isHovered = $0 }
            .animation(.hover, value: isHovered)
            .animation(.hover, value: isOn)
            .help(title)
            .accessibilityLabel(title)
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }
}

/// One plugin in the sidebar: what its tool reports, with the everyday actions beside it.
struct PluginPanel: View {
    let model: AppModel
    let plugin: Plugin

    private var status: PluginStatus? { model.plugins.statuses[plugin] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(plugin.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Paint.secondary)
                    if model.plugins.busy.contains(plugin), status == nil { ProgressView().controlSize(.mini) }
                    Spacer()
                    IconButton(title: "Refresh", symbol: "arrow.clockwise", tint: Paint.tertiary) { Task { await model.plugins.refresh(plugin, in: model.folder) } }
                }
                .padding(.leading, 6)
                .padding(.trailing, 1)
                .padding(.bottom, 6)
                if let status {
                    if let note = status.note {
                        Text(note).font(.system(size: 12)).foregroundStyle(Paint.secondary).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 6).padding(.bottom, 8)
                    }
                    if !status.actions.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(status.actions) { action in
                                Button { model.perform(action, for: plugin) } label: {
                                    Label(action.title, systemImage: action.symbol).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                                        .padding(.horizontal, 9).frame(height: 24)
                                        .background(Paint.hover, in: .rect(cornerRadius: 7))
                                        .contentShape(.rect)
                                }
                                .buttonStyle(PressStyle())
                                .help(Self.explanation(action))
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.bottom, 10)
                    }
                    ForEach(status.sections) { section in
                        Text(section.title).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Paint.tertiary)
                            .padding(.horizontal, 6).padding(.top, 6).padding(.bottom, 3)
                        ForEach(section.items) { item in Row(model: model, plugin: plugin, item: item) }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // A scroll view that reaches the title bar draws its rows lower than where they take the pointer.
        .padding(.top, 1)
        // Looks again every few seconds while the panel is in view.
        .task(id: "\(plugin.id) \(model.folder?.path ?? "")") {
            while !Task.isCancelled {
                await model.plugins.refresh(plugin, in: model.folder)
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    static func explanation(_ action: PluginAction) -> String {
        switch action.effect {
        case .terminal(let command): "Runs “\(command)” in the terminal"
        case .run(let arguments): "Runs “\(arguments.joined(separator: " "))”"
        case .open(let url): "Opens \(url.absoluteString)"
        case .copy: "Copies to the clipboard"
        case .launch(let app): "Opens \(app)"
        }
    }

    private struct Row: View {
        let model: AppModel
        let plugin: Plugin
        let item: PluginStatus.Item
        @State private var isHovered = false

        var body: some View {
            Group {
                if item.actions.isEmpty {
                    content
                } else {
                    // The whole row opens its actions, not only the dots at the end.
                    Menu { actions } label: { content }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .accessibilityLabel("Actions for \(item.title)")
                }
            }
            .onHover { isHovered = $0 }
            .animation(.hover, value: isHovered)
            .contextMenu { actions }
            .help(item.detail)
        }

        private var content: some View {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 7, height: 7).opacity(item.state == nil ? 0 : 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.system(size: 12)).foregroundStyle(Paint.text)
                    if !item.detail.isEmpty { Text(item.detail).font(.system(size: 10.5)).foregroundStyle(Paint.secondary) }
                }
                .lineLimit(1)
                .truncationMode(.middle)
                Spacer(minLength: 2)
                if !item.actions.isEmpty {
                    Image(systemName: "ellipsis").font(.system(size: 11)).foregroundStyle(Paint.secondary).frame(width: 22, height: 22)
                        .opacity(isHovered ? 1 : 0.45)
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(isHovered ? Paint.hover : .clear, in: .rect(cornerRadius: 7))
            .contentShape(.rect)
        }

        @ViewBuilder private var actions: some View {
            ForEach(item.actions) { action in
                Button(action.title, systemImage: action.symbol) { model.perform(action, for: plugin) }
            }
        }

        private var color: Color {
            switch item.state {
            case .on: Paint.accent
            case .problem: Paint.warning
            default: Paint.tertiary
            }
        }
    }
}

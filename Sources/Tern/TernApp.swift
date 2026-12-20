import AppKit
import SwiftUI
import TernCore

@main
struct TernApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Tern", id: "main") {
            ContentView(model: delegate.model)
                .frame(minWidth: 640, minHeight: 400)
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            SidebarCommands()
            EditorCommands(model: delegate.model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Writing to a program that already quit must not take the editor down.
        signal(SIGPIPE, SIG_IGN)
        NSWindow.allowsAutomaticWindowTabbing = false
        model.restore()
    }

    #if DEBUG
    func applicationDidFinishLaunching(_ notification: Notification) { SmokeTest.startIfRequested(model) }
    #endif

    func application(_ application: NSApplication, open urls: [URL]) { urls.forEach(model.open) }

    func applicationDidBecomeActive(_ notification: Notification) { model.diskChanged() }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.confirmQuit() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) { 
        model.runner.stop()
        model.stopTerminals()
        model.python.stopAll()
    }
}

private struct EditorCommands: Commands {
    @Bindable var model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New File") { model.newDocument() }.keyboardShortcut("n")
            Button("Open…") { model.openPanel() }.keyboardShortcut("o")
            Button("Open by Name…") { model.palette = .files }.keyboardShortcut("p").disabled(model.folder == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close Tab") { model.active.map(model.close) }.keyboardShortcut("w").disabled(model.active == nil)
            Button("Save") { model.active.map { _ = model.save($0) } }.keyboardShortcut("s").disabled(model.active == nil)
            Button("Save As…") { model.active.map { _ = model.save($0, as: true) } }
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(model.active == nil)
        }
        CommandGroup(replacing: .printItem) {}
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find…") {
                if let pdf = model.active?.pdf { pdf.askForSearch() } else { find(.showFindInterface) }
            }.keyboardShortcut("f")
            Button("Find in Files…") { model.palette = .search }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(model.folder == nil)
            Button("Find and Replace…") { find(.showReplaceInterface) }.keyboardShortcut("f", modifiers: [.command, .option])
            Button("Find Next") {
                if let pdf = model.active?.pdf { pdf.find() } else { find(.nextMatch) }
            }.keyboardShortcut("g")
            Button("Find Previous") {
                if let pdf = model.active?.pdf { pdf.find(backwards: true) } else { find(.previousMatch) }
            }.keyboardShortcut("g", modifiers: [.command, .shift])
            Button("Go to Line…") { model.prompt = .goToLine }.keyboardShortcut("l").disabled(model.active == nil)
            Divider()
            Button("Toggle Comment") { send(#selector(CodeTextView.toggleComment)) }.keyboardShortcut("/")
            Button("Indent") { send(#selector(CodeTextView.indentSelection)) }.keyboardShortcut("]")
            Button("Outdent") { send(#selector(CodeTextView.outdentSelection)) }.keyboardShortcut("[")
            Button("Complete") { send(#selector(NSTextView.complete)) }.keyboardShortcut(.space, modifiers: .control)
        }
        CommandGroup(replacing: .help) {}
        CommandGroup(before: .sidebar) {
            Button("Output") { model.showsOutput.toggle() }.keyboardShortcut("j")
            Button("Terminal") { model.toggleTerminal() }.keyboardShortcut("t")
            Button("Markdown Preview") { model.togglePreview() }.keyboardShortcut("m", modifiers: [.command, .shift]).disabled(!model.canPreview)
            Button("Wrap Lines") { model.active.map { $0.editor.setWraps(!$0.editor.wraps) } }
                .keyboardShortcut("z", modifiers: .option).disabled(model.active == nil)
            Divider()
            Button("Bigger Text") { model.changeFontSize(by: 1) }.keyboardShortcut("+")
            Button("Smaller Text") { model.changeFontSize(by: -1) }.keyboardShortcut("-")
            Button("Default Text Size") { model.changeFontSize(by: nil) }.keyboardShortcut("0")
            Divider()
            Button("Next Tab") { model.activateNeighbor(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Tab") { model.activateNeighbor(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            Divider()
            Menu("Plugins") {
                ForEach(Plugin.allCases) { plugin in
                    Toggle(plugin.title, isOn: Binding { model.plugins.isShown(plugin, in: model.folder) } set: { _ in model.plugins.toggle(plugin, in: model.folder) })
                }
            }
            Button("Projects…") { model.showsProjects.toggle() }.keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Next Project") { model.switchToNeighbor(1) }.keyboardShortcut("]", modifiers: [.command, .option]).disabled(model.projects.count < 2)
            Button("Previous Project") { model.switchToNeighbor(-1) }.keyboardShortcut("[", modifiers: [.command, .option]).disabled(model.projects.count < 2)
            Button("Close Project") { model.close(model.project) }.disabled(model.folder == nil)
            Divider()
        }
        CommandMenu("Code") {
            Button("Go to Definition") { model.goToDefinition() }.keyboardShortcut("b").disabled(!isPython)
            Button("Find Usages") { model.findUsages() }.keyboardShortcut("b", modifiers: [.command, .shift]).disabled(!isPython)
            Button("Go to Symbol…") { model.showSymbols() }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(!isPython)
            Button("Go Back") { model.goBack() }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Divider()
            Button("Rename…") { model.startRename() }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(!isPython)
            Button("Format File") { model.format() }.keyboardShortcut("l", modifiers: [.command, .option]).disabled(!isPython)
        }
        // Greyed out, and their keys free, unless a PDF is in front.
        CommandMenu("PDF") {
            ForEach(PDFViewer.Tool.allCases) { tool in
                if let key = tool.key {
                    Button(tool.title) { model.active?.pdf?.toggle(tool) }
                        .keyboardShortcut(KeyEquivalent(key), modifiers: tool.isMarkup ? [.command, .control] : [.command, .shift])
                        .disabled(model.active?.pdf.map(\.isProtected) ?? true)
                }
            }
        }
        CommandMenu("Run") {
            Button("Run File") { model.run() }.keyboardShortcut("r").disabled(!model.canRun || model.runner.isRunning)
            Button("Stop") { model.runner.stop() }.keyboardShortcut(".").disabled(!model.runner.isRunning)
            Divider()
            Button("Sync Project") { model.sync() }.disabled(model.runner.isRunning)
            Button("Add Package…") { model.prompt = .addPackage("") }.disabled(model.currentChoice == .none || model.runner.isRunning)
        }
    }

    private var isPython: Bool { model.active?.language == .python }

    private func send(_ action: Selector) { NSApp.sendAction(action, to: nil, from: nil) }

    private func find(_ action: NSTextFinder.Action) {
        // The text finder reads what to do from the sender's tag.
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: sender)
    }
}

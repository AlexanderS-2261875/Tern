import AppKit
import SwiftUI
import TernCore

@main
struct TernApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Tern", id: "main") {
            ContentView(model: delegate.workspace.main)
                .frame(minWidth: 640, minHeight: 400)
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            SidebarCommands()
            EditorCommands(workspace: delegate.workspace)
        }
        // One window for each file dragged out.
        WindowGroup("Tern", id: "file", for: UUID.self) { id in
            DetachedWindow(workspace: delegate.workspace, id: id.wrappedValue)
        }
        .defaultSize(width: 900, height: 680)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .commandsRemoved()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let workspace = Workspace()
    private var model: AppModel { workspace.main }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Writing to a program that already quit must not take the editor down.
        signal(SIGPIPE, SIG_IGN)
        NSWindow.allowsAutomaticWindowTabbing = false
        Sharing.removeCopies()
        model.restore()
        workspace.pad.start()
    }

    #if DEBUG
    func applicationDidFinishLaunching(_ notification: Notification) { SmokeTest.startIfRequested(model) }
    #endif

    func application(_ application: NSApplication, open urls: [URL]) { urls.forEach { workspace.front.open($0) } }

    func applicationDidBecomeActive(_ notification: Notification) {
        workspace.diskChanged()
        workspace.pad.syncSoon()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        workspace.confirmQuit() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) { 
        workspace.stop()
        // Everything unsaved was asked about, so nothing is left to bring back.
        workspace.all.flatMap(\.allDocuments).forEach { $0.discardDraft() }
        Drafts.finish()
    }
}

private struct EditorCommands: Commands {
    let workspace: Workspace
    /// The window in front.
    private var model: AppModel { workspace.front }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Tern") { showAbout() }
        }
        CommandGroup(replacing: .newItem) {
            Button("New File") { model.newDocument() }.keyboardShortcut("n")
            Button("New Graph") { model.newGraph() }.keyboardShortcut("g", modifiers: [.command, .option])
            Button("Open…") { model.openPanel() }.keyboardShortcut("o")
            Button("Open by Name…") { model.palette = .files }.keyboardShortcut("p").disabled(model.folder == nil)
            Button("Move Tab to New Window") { model.active.map { workspace.moveToNewWindow($0) } }
                .keyboardShortcut("n", modifiers: [.command, .option]).disabled(model.active == nil || (!model.isMain && model.allDocuments.count == 1))
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close Tab") { model.active.map(model.close) }.keyboardShortcut("w").disabled(model.active == nil)
            Button("Save") { model.active.map { _ = model.save($0) } }.keyboardShortcut("s").disabled(model.active == nil)
            Button("Save As…") { model.active.map { _ = model.save($0, as: true) } }
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(model.active == nil)
        }
        CommandGroup(replacing: .printItem) {
            Button("Share…") { model.active.map { model.share($0, under: model.shareAnchor) } }.disabled(model.active == nil)
            Button("AirDrop…") { model.active.map { model.airDrop($0) } }
                .keyboardShortcut("a", modifiers: [.command, .option]).disabled(model.active == nil)
            PadMenu(pad: workspace.pad, folder: model.folder)
        }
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
            Button(model.active.map { RDFGraph.reads($0.language) } == true ? "RDF Graph" : "Markdown Preview") { model.togglePreview() }.keyboardShortcut("m", modifiers: [.command, .shift]).disabled(!model.canPreview)
            Button("Wrap Lines") { model.active.map { $0.editor.setWraps(!$0.editor.wraps) } }
                .keyboardShortcut("z", modifiers: .option).disabled(model.active == nil)
            Divider()
            Button("Bigger Text") { model.changeFontSize(by: 1) }.keyboardShortcut("+")
            Button("Smaller Text") { model.changeFontSize(by: -1) }.keyboardShortcut("-")
            Button("Default Text Size") { model.changeFontSize(by: nil) }.keyboardShortcut("0")
            Divider()
            Button("Next Tab") { model.activateNeighbor(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Tab") { model.activateNeighbor(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            Button("New Tab Group…") { model.active.map { model.prompt = .newGroup($0) } }
                .keyboardShortcut("g", modifiers: [.command, .control]).disabled(model.active == nil)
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
            Button("Find Usages") { model.findUsages() }.keyboardShortcut(notebook == nil ? KeyboardShortcut("b", modifiers: [.command, .shift]) : nil).disabled(!isPython)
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
            Divider()
            Toggle("Dark Pages", isOn: Binding { Preferences.shared.pdfDark } set: { _ in model.active?.pdf?.toggleDark() })
                .keyboardShortcut("i", modifiers: [.command, .option]).disabled(model.active?.pdf == nil)
        }
        // Greyed out unless a notebook is in front. Return runs a cell from inside its text.
        CommandMenu("Notebook") {
            Group {
                Button("Run Cell") { notebook?.run(notebook?.selected) }
                Button("Run Cell and Move On") { notebook?.run(notebook?.selected, advance: true) }
                Button("Run All Cells") { notebook?.runAll() }
                Button("Restart Kernel") { notebook?.restart() }
                Divider()
                Button("New Code Cell Below") { notebook?.insertBelow(.code) }.keyboardShortcut(notebook == nil ? nil : KeyboardShortcut("b", modifiers: [.command, .shift]))
                Button("New Markdown Cell Below") { notebook?.insertBelow(.markdown) }
                Button("Delete Cell") { if let id = notebook?.selected { notebook?.delete(id) } }
                Button("Undo Delete Cell") { notebook?.undoDelete() }.disabled(notebook?.deleted.isEmpty ?? true)
                Button("Clear All Outputs") { notebook?.clearOutputs() }
            }
            .disabled(notebook == nil)
        }
        // Also from another tab, so a lecture can be paused while writing about it. In its own tab single keys do more.
        CommandMenu("Playback") {
            Group {
                Button(model.playback?.isPlaying == true ? "Pause" : "Play") { model.playback?.toggle() }.keyboardShortcut("p", modifiers: [.command, .option])
                Button("Back 10 Seconds") { model.playback?.skip(-10) }.keyboardShortcut(.leftArrow, modifiers: [.command, .control])
                Button("Forward 10 Seconds") { model.playback?.skip(10) }.keyboardShortcut(.rightArrow, modifiers: [.command, .control])
                Button("Faster") { model.playback?.changeRate(faster: true) }
                Button("Slower") { model.playback?.changeRate(faster: false) }
            }
            .disabled(model.playback == nil)
            Divider()
            Button("Insert Current Time in Text") { model.insertTime() }.keyboardShortcut("t", modifiers: [.command, .control]).disabled(!model.canInsertTime)
            Divider()
            Group {
                Button("Copy Frame") { model.active?.media?.copyFrame() }
                Button("Picture in Picture") { model.active?.media?.togglePictureInPicture() }
                Button("Full Screen Video") { model.active?.media?.toggleFullScreen() }
            }
            .disabled(model.active?.media?.hasVideo != true)
        }
        CommandMenu("Run") {
            Button("Run File") { model.run() }.keyboardShortcut("r").disabled(!model.canRun || model.isRunning)
            Button("Stop") { model.stop() }.keyboardShortcut(".").disabled(!model.isRunning)
            Divider()
            Button("Sync Project") { model.sync() }.disabled(model.runner.isRunning)
            Button("Add Package…") { model.prompt = .addPackage("") }.disabled(model.currentChoice == .none || model.runner.isRunning)
        }
    }

    private var notebook: NotebookViewer? { model.active?.notebook }

    /// Not for notebooks: their cells have no language server yet.
    private var isPython: Bool { model.active?.language == .python && notebook == nil }

    private func showAbout() {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        centered.paragraphSpacing = 6
        let credits = NSAttributedString(
            string: "Alexander Schmitt 2026\n“Our common enemy is time, and if you waste mine, then you are my enemy.”",
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: centered])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate()
    }

    private func send(_ action: Selector) { NSApp.sendAction(action, to: nil, from: nil) }

    private func find(_ action: NSTextFinder.Action) {
        // The text finder reads what to do from the sender's tag.
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: sender)
    }
}

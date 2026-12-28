import AppKit
import SwiftUI
import TernCore
import WebKit

// MARK: Cell editor

/// The text of one cell. It is as tall as its text, so only the notebook scrolls.
final class CellEditor: NSObject, NSTextViewDelegate {
    let textView: CellTextView
    let kind: Notebook.Kind
    var onChange: (String) -> Void = { _ in }
    var onFocus: () -> Void = {}
    /// Shift-Return moves on to the next cell; Command-Return stays.
    var onRun: (_ advance: Bool) -> Void = { _ in }

    private let storage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
    private let undo = UndoManager()
    private let language: Language

    init(cell: Notebook.Cell, language: Language, fontSize: CGFloat) {
        kind = cell.kind
        self.language = language
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        textView = CellTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 20), textContainer: container)
        super.init()
        textView.delegate = self
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFontPanel = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.inlinePredictionType = .no
        textView.drawsBackground = false
        textView.insertionPointColor = Theme.accent
        textView.textContainerInset = NSSize(width: 4, height: 8)
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        container.widthTracksTextView = true
        textView.language = language
        textView.unit = Editing.indentUnit(of: cell.source, language: language)
        textView.string = cell.source
        textView.onFocus = { [weak self] in self?.onFocus() }
        textView.onKey = { [weak self] event in
            guard let self, event.keyCode == 36 || event.keyCode == 76 else { return false }
            let modifiers = event.modifierFlags.intersection([.shift, .command, .control, .option])
            guard modifiers == .shift || modifiers == .command || modifiers == .control else { return false }
            onRun(modifiers == .shift)
            return true
        }
        setFontSize(fontSize)
    }

    func setFontSize(_ size: CGFloat) {
        let font = Theme.font(size: size)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = (size * 0.28).rounded()
        style.tabStops = []
        style.defaultTabInterval = ("    " as NSString).size(withAttributes: [.font: font]).width
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: style, .foregroundColor: Theme.text]
        storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        textView.typingAttributes = attributes
        paint()
        textView.invalidateIntrinsicContentSize()
    }

    func height(for width: CGFloat) -> CGFloat {
        if textView.frame.width != width { textView.setFrameSize(NSSize(width: width, height: textView.frame.height)) }
        container.size = NSSize(width: max(0, width - 8), height: CGFloat.greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        let line = layoutManager.defaultLineHeight(for: textView.font ?? Theme.font(size: 13))
        return ceil(max(layoutManager.usedRect(for: container).height, line)) + 16
    }

    private func paint() {
        let all = NSRange(location: 0, length: storage.length)
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        guard storage.length < 100_000 else { return }
        for token in Highlighter.tokens(for: textView.string, language: language) where NSMaxRange(token.range) <= storage.length {
            layoutManager.addTemporaryAttribute(.foregroundColor, value: Theme.color(for: token.kind), forCharacterRange: token.range)
        }
    }

    func textDidChange(_ notification: Notification) {
        paint()
        textView.invalidateIntrinsicContentSize()
        onChange(textView.string)
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }
}

final class CellTextView: CodeTextView {
    var onFocus: () -> Void = {}

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        // Not while SwiftUI is in the middle of updating.
        if accepted { DispatchQueue.main.async { [weak self] in self?.onFocus() } }
        return accepted
    }
}

private struct CellText: NSViewRepresentable {
    let editor: CellEditor
    /// Changes with the text and its size, which is what makes SwiftUI measure again.
    let source: String
    let fontSize: CGFloat

    func makeNSView(context: Context) -> NSView {
        let host = NSView()
        adopt(into: host)
        return host
    }

    func updateNSView(_ host: NSView, context: Context) { adopt(into: host) }

    private func adopt(into host: NSView) {
        guard editor.textView.superview !== host else { return }
        host.subviews.forEach { $0.removeFromSuperview() }
        editor.textView.frame = host.bounds
        editor.textView.autoresizingMask = [.width, .height]
        host.addSubview(editor.textView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        let width = proposal.width.map { $0.isFinite && $0 > 0 ? $0 : 600 } ?? 600
        return CGSize(width: width, height: editor.height(for: width))
    }
}

// MARK: Pages

/// Rendered Markdown or an HTML output. Nothing in it can run scripts.
final class HTMLPage: NSObject, WKNavigationDelegate {
    final class View: WKWebView {
        var onDoubleClick: () -> Void = {}
        var onClick: () -> Void = {}
        var onWidthChange: () -> Void = {}
        private var width: CGFloat = 0

        /// The notebook scrolls, not the page; sideways stays for wide tables.
        override func scrollWheel(with event: NSEvent) {
            if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) { super.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
        }

        override func mouseDown(with event: NSEvent) {
            onClick()
            if event.clickCount == 2 { onDoubleClick() } else { super.mouseDown(with: event) }
        }

        override func layout() {
            super.layout()
            if bounds.width != width {
                width = bounds.width
                onWidthChange()
            }
        }
    }

    let view: View
    var onHeight: (CGFloat) -> Void = { _ in }
    private(set) var height: CGFloat = 24
    private var shown: String?
    private var folder: URL?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        view = View(frame: NSRect(x: 0, y: 0, width: 600, height: 24), configuration: configuration)
        super.init()
        view.navigationDelegate = self
        view.underPageBackgroundColor = Theme.background
        view.onWidthChange = { [weak self] in self?.measure() }
    }

    func show(_ body: String, folder: URL) {
        guard body != shown else { return }
        shown = body
        self.folder = folder
        let style = MarkdownPreview.Coordinator.style + "\nmain { max-width: none; margin: 0; padding: 4px 8px; } html { overflow-y: hidden; } table { border: 0; }"
        view.loadHTMLString("<!doctype html><html><head><meta charset=\"utf-8\"><style>\(style)</style></head><body><main id=\"content\">\(body)</main></body></html>",
                            baseURL: folder)
    }

    private func measure() {
        Task {
            let result = try? await view.callAsyncJavaScript("return document.getElementById('content')?.offsetHeight", contentWorld: .page)
            guard let measured = (result as? NSNumber)?.doubleValue, measured > 0 else { return }
            let height = min(CGFloat(measured), 4000)
            if height != self.height {
                self.height = height
                onHeight(height)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { measure() }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.navigationType == .linkActivated, let url = action.request.url else { return MarkdownPreview.Coordinator.policy(for: action, folder: folder) }
        if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
        return .cancel
    }
}

private struct HTMLBlock: View {
    let page: HTMLPage
    let html: String
    let folder: URL
    var onClick: () -> Void = {}
    var onDoubleClick: () -> Void = {}
    @State private var height: CGFloat?

    var body: some View {
        Host(page: page, html: html, folder: folder)
            .frame(height: height ?? page.height)
            .onAppear {
                page.onHeight = { height = $0 }
                (page.view.onClick, page.view.onDoubleClick) = (onClick, onDoubleClick)
            }
    }

    private struct Host: NSViewRepresentable {
        let page: HTMLPage
        let html: String
        let folder: URL

        func makeNSView(context: Context) -> NSView {
            let host = NSView()
            updateNSView(host, context: context)
            return host
        }

        func updateNSView(_ host: NSView, context: Context) {
            if page.view.superview !== host {
                host.subviews.forEach { $0.removeFromSuperview() }
                page.view.frame = host.bounds
                page.view.autoresizingMask = [.width, .height]
                host.addSubview(page.view)
            }
            page.show(html, folder: folder)
        }
    }
}

// MARK: Notebook

struct NotebookView: View {
    let viewer: NotebookViewer

    var body: some View {
        VStack(spacing: 0) {
            NotebookToolbar(viewer: viewer)
            Paint.border.frame(height: 1)
            if case .failed(let message) = viewer.kernel {
                Text(message)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Paint.error)
                    .textSelection(.enabled)
                    .lineLimit(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                Paint.border.frame(height: 1)
            }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(viewer.cells) { cell in
                            CellView(viewer: viewer, cell: cell).id(cell.id)
                        }
                        if viewer.cells.isEmpty {
                            Button("Add a code cell") { viewer.insert(.code, at: 0) }
                        }
                    }
                    .padding(.vertical, 16)
                    .padding(.horizontal, 14)
                }
                .onChange(of: viewer.reveal) { if let id = viewer.selected { scroll.scrollTo(id) } }
            }
        }
        .onAppear { viewer.focusSelected() }
    }
}

private struct NotebookToolbar: View {
    let viewer: NotebookViewer

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row
            // In a narrow window the signs alone; what they do shows under the pointer.
            row.labelStyle(.iconOnly)
        }
        .frame(height: 34)
    }

    private var row: some View {
        HStack(spacing: 4) {
            button("Code", "plus", "Add a code cell below (⇧⌘B)") { viewer.insertBelow(.code) }
            button("Markdown", "text.badge.plus", "Add a Markdown cell below") { viewer.insertBelow(.markdown) }
            Paint.border.frame(width: 1, height: 16).padding(.horizontal, 4)
            button("Run All", "forward.fill", "Run every code cell (⌘R)") { viewer.runAll() }
            button("Restart", "arrow.clockwise", "Start the kernel again, forgetting its variables") { viewer.restart() }
            button("Clear Outputs", "eraser", "Remove all outputs") { viewer.clearOutputs() }
            if !viewer.deleted.isEmpty { button("Undo Delete", "arrow.uturn.backward", "Bring back the last deleted cell") { viewer.undoDelete() } }
            Spacer()
            if viewer.kernel == .starting || viewer.isBusy { ProgressView().controlSize(.small) }
            Text(status).font(.system(size: 11)).foregroundStyle(Paint.secondary).lineLimit(1)
        }
        .padding(.horizontal, 12)
    }

    private var status: String {
        switch viewer.kernel {
        case .off: "Kernel not started"
        case .starting: "Starting kernel…"
        case .ready: viewer.isBusy ? "Running" : "Kernel ready"
        case .failed: "Kernel stopped"
        }
    }

    private func button(_ title: String, _ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12)).padding(.horizontal, 7).frame(height: 24).contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .modifier(HoverLift(plate: true))
        .help(help)
    }
}

private struct CellView: View {
    let viewer: NotebookViewer
    let cell: Notebook.Cell
    @State private var isHovered = false

    private var isSelected: Bool { viewer.selected == cell.id }
    private var folder: URL { viewer.url.deletingLastPathComponent() }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5).fill(isSelected ? Paint.accent : .clear).frame(width: 3)
            gutter.frame(width: 44)
            VStack(alignment: .leading, spacing: 4) {
                if viewer.isEditing(cell) {
                    CellText(editor: viewer.editor(for: cell), source: cell.source, fontSize: viewer.fontSize)
                        .background(cell.kind == .code ? Color(nsColor: Theme.currentLine) : .clear, in: .rect(cornerRadius: 7))
                        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(isSelected ? Paint.strongBorder : Paint.border) }
                } else {
                    HTMLBlock(page: viewer.page(for: cell.id), html: markdown, folder: folder,
                              onClick: { viewer.selected = cell.id }, onDoubleClick: { viewer.edit(cell.id) })
                }
                ForEach(Array(cell.outputs.enumerated()), id: \.offset) { _, output in
                    OutputBlock(output: output, folder: folder)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .topTrailing) { if isHovered { actions.offset(y: -10) } }
        .contentShape(.rect)
        .onTapGesture { viewer.selected = cell.id }
        .onHover { isHovered = $0 }
    }

    private var markdown: String {
        var source = cell.source
        for match in cell.source.matches(of: /\(attachment:([^)\s]+)\)/) {
            if let data = cell.attachment(String(match.1)) { source = source.replacingOccurrences(of: String(match.0), with: "(\(data))") }
        }
        return MarkdownPreview.Coordinator.embedImages(in: Markdown.html(source), folder: folder)
    }

    @ViewBuilder private var gutter: some View {
        if cell.kind == .code {
            VStack(spacing: 2) {
                if viewer.queue.first == cell.id {
                    IconButton(title: "Stop", symbol: "stop.fill") { viewer.stop() }
                } else {
                    IconButton(title: "Run cell (⇧↩)", symbol: "play.fill", tint: isSelected || isHovered ? Paint.accent : Paint.tertiary) {
                        viewer.selected = cell.id
                        viewer.run(cell.id)
                    }
                }
                Text(viewer.queue.contains(cell.id) ? "[*]" : "[\(cell.executionCount.map(String.init) ?? " ")]")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Paint.tertiary)
            }
            .padding(.top, 4)
        } else if !viewer.isEditing(cell) {
            Color.clear.frame(height: 1)
        } else {
            Text(cell.kind == .markdown ? "MD" : "Raw").font(.system(size: 10)).foregroundStyle(Paint.tertiary).padding(.top, 9)
        }
    }

    private var actions: some View {
        HStack(spacing: 1) {
            if cell.kind == .markdown {
                if viewer.isEditing(cell) {
                    IconButton(title: "Show as page", symbol: "eye") { viewer.run(cell.id) }
                } else {
                    IconButton(title: "Edit", symbol: "pencil") { viewer.edit(cell.id) }
                }
            }
            IconButton(title: cell.kind == .code ? "Make Markdown" : "Make code", symbol: cell.kind == .code ? "text.alignleft" : "chevron.left.forwardslash.chevron.right") {
                viewer.convert(cell.id, to: cell.kind == .code ? .markdown : .code)
            }
            IconButton(title: "Move up", symbol: "arrow.up") { viewer.move(cell.id, by: -1) }
            IconButton(title: "Move down", symbol: "arrow.down") { viewer.move(cell.id, by: 1) }
            IconButton(title: "Delete cell", symbol: "trash") { viewer.delete(cell.id) }
        }
        .padding(2)
        .modifier(PanelSurface(radius: 7))
    }
}

// MARK: Outputs

private struct OutputBlock: View {
    let output: NotebookValue
    let folder: URL
    @State private var page = HTMLPage()

    var body: some View {
        let data = output["data"]
        switch output["output_type"].string {
        case "stream":
            plain(output["text"].text, color: output["name"].string == "stderr" ? Paint.warning : Paint.text)
        case "error":
            plain(output["traceback"].array?.compactMap(\.string).joined(separator: "\n") ?? output["evalue"].string ?? "", color: Paint.error)
        default:
            if let image = picture(data) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: image.size.width, maxHeight: image.size.height, alignment: .leading)
            } else if data["text/html"] != .null {
                HTMLBlock(page: page, html: data["text/html"].text, folder: folder)
            } else if data["text/markdown"] != .null {
                HTMLBlock(page: page, html: Markdown.html(data["text/markdown"].text), folder: folder)
            } else {
                plain(data["text/plain"].text, color: Paint.text)
            }
        }
    }

    private func picture(_ data: NotebookValue) -> NSImage? {
        for type in ["image/png", "image/jpeg"] where data[type] != .null {
            return Data(base64Encoded: data[type].text, options: .ignoreUnknownCharacters).flatMap { NSImage(data: $0) }
        }
        return data["image/svg+xml"] == .null ? nil : NSImage(data: Data(data["image/svg+xml"].text.utf8))
    }

    private static let shownLimit = 20_000

    private func plain(_ raw: String, color: Color) -> some View {
        // Colors meant for a terminal, and very long output, stay in the file but not on screen.
        // Cut before anything else: this runs on every redraw, and searching megabytes for color codes takes seconds.
        let isLong = raw.utf8.count > Self.shownLimit
        var text = (isLong ? String(raw.prefix(Self.shownLimit)) : raw).replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "").replacing("\r", with: "")
        while text.hasSuffix("\n") { text.removeLast() }
        if isLong { text += "\n… the rest of this output is in the file" }
        return Text(text)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(color)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
    }
}

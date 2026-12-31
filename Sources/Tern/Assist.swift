import AppKit
import Observation
import SwiftUI
import TernCore

/// Completion, argument hints and hover information for one editor.
final class Assist {
    private unowned let editor: EditorController
    private unowned let document: Document
    private let list = CompletionList()
    private lazy var listPanel = FloatingPanel(CompletionView(list: list) { [weak self] in self?.accept() })
    private lazy var hintPanel = FloatingPanel(EmptyView())
    private lazy var hoverPanel = FloatingPanel(EmptyView())
    private var completion: Task<Void, Never>?
    private var hint: Task<Void, Never>?
    private var hover: Task<Void, Never>?
    private var candidates: [LSP.Completion] = []
    private var start = 0
    private var hoverRange: NSRange?
    /// Closes the hover popup once the pointer is neither on its word nor on the popup.
    private var leaving: Task<Void, Never>?
    private var hoveredOffset: Int?
    /// Where the pointer is on screen; the smoke test moves it.
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }

    private var view: CodeTextView { editor.textView }
    private var code: NSString { view.string as NSString }
    private var caret: Int { view.selectedRange().location }

    init(editor: EditorController, document: Document) {
        self.editor = editor
        self.document = document
        view.onType = { [weak self] in self?.typed($0) }
        view.onPaste = { [weak self] in self?.declarePrefixes(in: $0) }
        view.onKey = { [weak self] in self?.handle($0) ?? false }
        view.onHover = { [weak self] in self?.hovered($0) }
    }

    var isCompleting: Bool { listPanel.isVisible }
    var shownCompletions: [LSP.Completion] { isCompleting ? list.items : [] }
    var panels: [NSPanel] { [listPanel, hintPanel, hoverPanel].filter(\.isVisible) }

    func dismiss() {
        hideCompletion()
        hideHint()
        hideHover()
    }

    /// Waiting work may outlast its tab, so it keeps the editor and document alive until it ends.
    private func task(_ work: @escaping () async -> Void) -> Task<Void, Never> {
        Task { [editor, document] in
            await work()
            withExtendedLifetime((editor, document)) {}
        }
    }

    // MARK: Events

    private var completesWhileTyping: Bool {
        switch document.language {
        case .python, .javascript, .typescript, .html, .css, .turtle, .trig, .notation3, .sparql: true
        default: false
        }
    }

    private func typed(_ text: String) {
        hideHover()
        if document.language == .python, text == "(" || text == "," { showHint() }
        if text == ":", completePrefix() { return }
        guard completesWhileTyping, !isCompleting, let character = text.last else { return }
        let range = view.rangeForUserCompletion
        let isMember = text == "." && document.server != nil
        let opensName = character.isLetter || character == "_" || (text == ":" && range.length > 1) || (text == "@" && document.language.isTurtleFamily)
        guard isMember || opensName, isCode(at: caret - 1) else { return }
        if !isMember {
            let first = Unicode.Scalar(code.character(at: range.location))
            if first.map(CharacterSet.decimalDigits.contains) == true { return }
            if document.server == nil, range.length < 2 { return }
        }
        complete()
    }

    /// After the colon of `rdfs:`, writes its declaration if there is none. Returns whether that was all there was to complete.
    private func completePrefix() -> Bool {
        if let ending = Prefixes.ending(at: caret, in: view.string, language: document.language) {
            hideCompletion()
            view.apply(.init(range: NSRange(location: caret, length: 0), replacement: ending, selection: NSRange(location: caret + ending.utf16.count, length: 0)))
            return true
        }
        declarePrefixes(in: view.rangeForUserCompletion)
        return false
    }

    /// Declares the well-known prefixes used in a part of the text, above it, and leaves the caret where it is.
    private func declarePrefixes(in range: NSRange) {
        guard let edit = Prefixes.declarations(for: range, in: view.string, language: document.language) else { return }
        view.insertAbove(edit)
    }

    private func isCode(at offset: Int) -> Bool {
        let kind = editor.tokenKind(at: offset)
        return kind != .comment && (kind != .string || document.language == .html) && kind != .iri
    }

    func textChanged() {
        if isCompleting { refilter() }
        if hintPanel.isVisible { showHint() }
    }

    func selectionChanged() {
        hideHover()
        if isCompleting, caret < start || caret > NSMaxRange(code.lineRange(for: NSRange(location: min(start, code.length), length: 0))) { hideCompletion() }
        if hintPanel.isVisible { showHint() }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 53, hintPanel.isVisible || hoverPanel.isVisible, !isCompleting {
            hideHint()
            hideHover()
            return true
        }
        guard isCompleting, modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 125: list.move(1)
        case 126: list.move(-1)
        case 121: list.move(8)
        case 116: list.move(-8)
        case 53: hideCompletion()
        case 36, 76:
            // When the word is already complete, Return means a new line.
            if list.current?.insertion == list.typed {
                hideCompletion()
                return false
            }
            accept()
        case 48: accept()
        default: return false
        }
        return true
    }

    // MARK: Completion

    func complete() {
        let range = view.rangeForUserCompletion
        start = range.location
        completion?.cancel()
        let version = editor.version
        completion = task { [self] in
            let found = await fetch()
            guard !Task.isCancelled, version == editor.version, view.window?.firstResponder === view else { return }
            candidates = found
            show()
        }
    }

    private func fetch() async -> [LSP.Completion] {
        guard document.language == .python, let server = document.server, server.state == .ready else { return editor.words(excluding: view.rangeForUserCompletion) }
        let parameters: JSON = ["textDocument": server.sync(document), "position": editor.position(of: caret)]
        guard let result = await server.request("textDocument/completion", parameters) else { return [] }
        return LSP.completions(result, editor.lines)
    }

    private func refilter() {
        let range = view.rangeForUserCompletion
        guard range.location == start, caret >= start else {
            // A dot after the word starts over; typed(_:) asks again.
            return hideCompletion()
        }
        show()
        // Servers shorten long lists, so ask again as the word grows.
        if document.server?.state == .ready { complete() }
    }

    private func show() {
        let typed = code.substring(with: NSRange(location: start, length: max(0, caret - start)))
        // A prefix alone, once it is typed, is nothing to choose.
        let items = CompletionRanking.rank(candidates, typed: typed).filter { !($0.insertion == typed && typed.hasSuffix(":")) }
        guard !items.isEmpty, !(items.count == 1 && items[0].insertion == typed && items[0].additional.isEmpty) else { return hideCompletion(cancel: false) }
        list.update(items, typed: typed)
        hideHover()
        listPanel.show(at: editor.screenRect(of: NSRange(location: start, length: 0)), size: list.size, over: view.window, above: false)
    }

    func accept() {
        guard isCompleting, let item = list.current else { return }
        let range = NSRange(location: start, length: caret - start)
        hideCompletion()
        var text = item.insertion
        var offset = text.utf16.count
        let calls = item.kind == .function && document.language == .python && wantsCall(at: range)
        if calls {
            text += "()"
            let takesNothing = item.detail?.contains("\(item.label)()") ?? false
            offset += takesNothing ? 2 : 1
        }
        var additional = item.additional
        if Prefixes.areDeclared(in: document.language) {
            // Judged by the text as it will be, with the word in place.
            let after = code.replacingCharacters(in: range, with: text), end = range.location + text.utf16.count
            if let ending = Prefixes.ending(at: end, in: after, language: document.language) {
                text += ending
                offset = text.utf16.count
            } else if let edit = Prefixes.declarations(for: NSRange(location: range.location, length: text.utf16.count), in: after, language: document.language) {
                additional.append(edit)
            }
        }
        let edits = [LSP.TextEdit(range: range, text: text)] + additional
        // Merging checks that the edits fit the text and says where the caret ends up.
        guard let merged = Editing.merge(edits, in: code, caret: offset) else { return }
        // Last in the text first, so that each range still holds; at one spot the word goes in before the import.
        let ordered = edits.enumerated().sorted { ($0.element.range.location, $1.offset) > ($1.element.range.location, $0.offset) }
        view.apply(ordered.map(\.element), selection: merged.selection)
        if calls, offset < text.utf16.count { showHint() }
    }

    private func wantsCall(at range: NSRange) -> Bool {
        let end = NSMaxRange(range)
        if end < code.length, code.character(at: end) == 40 { return false }
        let line = code.substring(with: code.lineRange(for: range))
        return line.range(of: #"^\s*(import|from|@)"#, options: .regularExpression) == nil
    }

    private func hideCompletion(cancel: Bool = true) {
        if cancel { completion?.cancel() }
        listPanel.hide()
    }

    // MARK: Argument hints

    func showHint() {
        hint?.cancel()
        guard let server = document.server, server.state == .ready else { return }
        hint = task { [self] in
            // Let the keystroke that caused this finish first.
            await Task.yield()
            guard !Task.isCancelled else { return }
            let version = editor.version
            let parameters: JSON = ["textDocument": server.sync(document), "position": editor.position(of: caret)]
            let result = await server.request("textDocument/signatureHelp", parameters)
            guard !Task.isCancelled, version == editor.version else { return }
            guard let signature = result.flatMap(LSP.signature), view.window?.firstResponder === view else { return hideHint() }
            hintPanel.replace(SignatureView(signature: signature))
            hintPanel.show(at: editor.screenRect(of: NSRange(location: caret, length: 0)), size: nil, over: view.window, above: true)
        }
    }

    private func hideHint() {
        hint?.cancel()
        hintPanel.hide()
    }

    // MARK: Hover

    private func hovered(_ offset: Int?) {
        hoveredOffset = offset
        if let offset, let hoverRange, hoverRange.contains(offset) {
            leaving?.cancel()
            leaving = nil
            return
        }
        // An open popup waits, so that the pointer can travel to it across other text.
        if hoverPanel.isVisible { return closeHoverWhenLeft() }
        hideHover()
        guard let offset else { return }
        hover = task { [self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, !isCompleting else { return }
            await showHover(at: offset)
        }
    }

    private func closeHoverWhenLeft() {
        guard leaving == nil else { return }
        leaving = task { [self] in
            repeat {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
            } while isPointerOnHover
            hideHover()
            // The pointer may have come to rest on something else.
            hovered(hoveredOffset)
        }
    }

    private var isPointerOnHover: Bool {
        guard hoverPanel.isVisible, let hoverRange else { return false }
        let point = pointer()
        return hoverPanel.frame.insetBy(dx: -8, dy: -8).contains(point) || editor.screenRect(of: hoverRange).insetBy(dx: -4, dy: -4).contains(point)
    }

    func showHover(at offset: Int) async {
        let problems = document.problems.filter { $0.range.contains(offset) || ($0.range.location == offset) }
        var text: String?
        var range = problems.first?.range ?? NSRange(location: offset, length: 1)
        if let server = document.server, server.state == .ready, isCode(at: offset) {
            let version = editor.version
            let result = await server.request("textDocument/hover", ["textDocument": server.sync(document), "position": editor.position(of: offset)])
            guard !Task.isCancelled, version == editor.version else { return }
            text = result.flatMap(LSP.hover)
            if text != nil { range = view.wordRange(at: offset) }
        }
        guard text != nil || !problems.isEmpty else { return }
        hoverRange = range
        hoverPanel.replace(HoverView(text: text, problems: problems))
        hoverPanel.show(at: editor.screenRect(of: range), size: nil, over: view.window, above: false)
    }

    private func hideHover() {
        hover?.cancel()
        leaving?.cancel()
        leaving = nil
        hoverRange = nil
        hoverPanel.hide()
    }
}

/// A borderless window that floats by the text without taking the keyboard.
private final class FloatingPanel: NSPanel {
    private let host: NSHostingView<AnyView>

    init(_ content: some View) {
        host = NSHostingView(rootView: AnyView(content))
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        host.sizingOptions = []
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        contentView = host
    }

    override var canBecomeKey: Bool { false }

    func replace(_ content: some View) { host.rootView = AnyView(content) }

    func show(at anchor: NSRect, size: NSSize?, over window: NSWindow?, above: Bool) {
        guard let window, let screen = window.screen?.visibleFrame else { return }
        let size = size ?? measure(maxWidth: 620)
        let below = anchor.minY - size.height - 4
        let over = anchor.maxY + 4
        var y = above ? over : below
        if y < screen.minY { y = over }
        if y + size.height > screen.maxY { y = below }
        let x = max(screen.minX + 4, min(anchor.minX - 8, screen.maxX - size.width - 4))
        setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height), display: true)
        if parent !== window { window.addChildWindow(self, ordered: .above) }
        if !isVisible { orderFront(nil) }
        invalidateShadow()
    }

    /// As wide as the content wants, up to a limit, and then as tall as the wrapped text needs.
    private func measure(maxWidth: CGFloat) -> NSSize {
        let sizer = NSHostingController(rootView: host.rootView)
        let unlimited = CGFloat(10_000)
        let width = min(sizer.sizeThatFits(in: NSSize(width: unlimited, height: unlimited)).width.rounded(.up), maxWidth)
        let wrapped = sizer.sizeThatFits(in: NSSize(width: width, height: unlimited))
        return NSSize(width: wrapped.width.rounded(.up), height: wrapped.height.rounded(.up))
    }

    func hide() {
        guard isVisible else { return }
        parent?.removeChildWindow(self)
        orderOut(nil)
    }
}

@Observable
private final class CompletionList {
    private(set) var items: [LSP.Completion] = []
    private(set) var typed = ""
    var index = 0

    static let rowHeight: CGFloat = 26
    static let detailHeight: CGFloat = 78

    var current: LSP.Completion? { items.indices.contains(index) ? items[index] : nil }
    var hasDetails: Bool { items.contains { $0.detail != nil } }
    var size: NSSize {
        NSSize(width: hasDetails ? 520 : 300, height: CGFloat(min(items.count, 9)) * Self.rowHeight + 10 + (hasDetails ? Self.detailHeight : 0))
    }

    func update(_ new: [LSP.Completion], typed: String) {
        // Keep the choice made with the arrow keys while results refresh for the same word.
        let kept = typed == self.typed && index > 0 ? new.firstIndex { $0.id == current?.id } : nil
        items = new
        self.typed = typed
        index = kept ?? 0
    }

    func move(_ offset: Int) {
        guard !items.isEmpty else { return }
        index = abs(offset) == 1 ? (index + offset + items.count) % items.count : min(max(index + offset, 0), items.count - 1)
    }
}

struct KindIcon: View {
    let kind: LSP.Completion.Kind

    var body: some View {
        Image(systemName: symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(Color(nsColor: color)).frame(width: 18)
    }

    private var symbol: String {
        switch kind {
        case .function: "function"
        case .type: "cube"
        case .module: "shippingbox"
        case .variable: "x.squareroot"
        case .property: "tag"
        case .keyword: "textformat"
        case .word: "text.alignleft"
        }
    }

    private var color: NSColor {
        switch kind {
        case .function: Theme.color(for: .function)
        case .type: Theme.color(for: .type)
        case .module: Theme.color(for: .number)
        case .property: Theme.color(for: .member)
        case .keyword: Theme.color(for: .keyword)
        case .variable, .word: Theme.secondary
        }
    }
}

private struct CompletionView: View {
    let list: CompletionList
    let accept: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(list.items.enumerated()), id: \.offset) { i, item in
                            row(item, isSelected: i == list.index)
                                .id(i)
                                .onTapGesture {
                                    list.index = i
                                    accept()
                                }
                        }
                    }
                    .padding(5)
                }
                .onChange(of: list.index) { _, index in proxy.scrollTo(index) }
                .onChange(of: list.typed) { proxy.scrollTo(list.index) }
            }
            if list.hasDetails {
                Paint.border.frame(height: 1)
                details.frame(height: CompletionList.detailHeight - 1)
            }
        }
        .modifier(PanelSurface())
    }

    private func row(_ item: LSP.Completion, isSelected: Bool) -> some View {
        HStack(spacing: 6) {
            KindIcon(kind: item.kind)
            Text(highlighted(item.label)).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Paint.text).lineLimit(1)
            Spacer(minLength: 12)
            if let source = item.source {
                Text("import from \(source)").font(.system(size: 11)).foregroundStyle(Paint.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: CompletionList.rowHeight)
        .background(isSelected ? Paint.selected : .clear, in: .rect(cornerRadius: 6))
        .contentShape(.rect)
    }

    /// Bold for the letters typed so far.
    private func highlighted(_ label: String) -> AttributedString {
        var text = AttributedString(label)
        if !list.typed.isEmpty, let range = text.range(of: list.typed, options: .caseInsensitive) { text[range].font = .system(size: 12.5, weight: .bold, design: .monospaced) }
        return text
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let detail = list.current?.detail {
                Text(CodeText.colored(detail)).font(.system(size: 11, design: .monospaced)).lineLimit(2)
            }
            if let documentation = list.current?.documentation {
                Text(documentation).font(.system(size: 11)).foregroundStyle(Paint.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private enum CodeText {
    static func colored(_ code: String) -> AttributedString {
        let text = NSMutableAttributedString(string: code, attributes: [.foregroundColor: Theme.text])
        for token in Highlighter.tokens(for: code, language: .python) {
            text.addAttribute(.foregroundColor, value: Theme.color(for: token.kind), range: token.range)
        }
        return (try? AttributedString(text, including: \.appKit)) ?? AttributedString(code)
    }
}

private struct SignatureView: View {
    let signature: LSP.Signature

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12, design: .monospaced))
            if let documentation = signature.documentation {
                Text(documentation).font(.system(size: 11)).foregroundStyle(Paint.secondary).lineLimit(2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .modifier(PanelSurface())
    }

    private var label: AttributedString {
        let text = NSMutableAttributedString(string: signature.label, attributes: [.foregroundColor: Theme.secondary])
        if let active = signature.active, NSMaxRange(active) <= text.length {
            text.addAttributes([.foregroundColor: Theme.text, .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)], range: active)
        }
        return (try? AttributedString(text, including: \.appKit)) ?? AttributedString(signature.label)
    }
}

private struct HoverView: View {
    let text: String?
    let problems: [Problem]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(problems) { problem in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: problem.severity.symbol).foregroundStyle(problem.severity.color)
                    Text(problem.message).foregroundStyle(Paint.text)
                }
                .font(.system(size: 12))
            }
            if let parts {
                Text(CodeText.colored(parts.code)).font(.system(size: 12, design: .monospaced)).lineLimit(14)
                if !parts.documentation.isEmpty {
                    Text(parts.documentation).font(.system(size: 12)).foregroundStyle(Paint.secondary).lineLimit(12)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .modifier(PanelSurface())
    }

    /// The server separates the signature from its documentation with a line of dashes.
    private var parts: (code: String, documentation: String)? {
        guard let text else { return nil }
        guard let rule = text.range(of: #"\n-{5,}\n"#, options: .regularExpression) else { return (text, "") }
        return (String(text[..<rule.lowerBound]), text[rule.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

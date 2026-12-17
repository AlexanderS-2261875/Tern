import AppKit
import Observation
import Synchronization
import TernCore

/// Starts a shell on a pseudo-terminal, so it behaves as it does in Terminal: a prompt, colors, job control.
private nonisolated enum PseudoTerminal {
    private static let setWindowSize: UInt = 0x8008_7467

    static func start(shell: String, directory: URL, environment: [String: String], columns: Int, rows: Int) -> (process: pid_t, descriptor: Int32)? {
        let descriptor = posix_openpt(O_RDWR | O_NOCTTY)
        guard descriptor >= 0 else { return nil }
        guard grantpt(descriptor) == 0, unlockpt(descriptor) == 0, let name = ptsname(descriptor) else {
            close(descriptor)
            return nil
        }
        resize(descriptor, columns: columns, rows: rows)
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        // A new session that opens the terminal first makes it the shell's own terminal.
        posix_spawn_file_actions_addopen(&actions, 0, name, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, 0, 1)
        posix_spawn_file_actions_adddup2(&actions, 0, 2)
        posix_spawn_file_actions_addchdir_np(&actions, directory.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // The app ignores SIGPIPE; the shell must not inherit that.
        var defaults = sigset_t(), mask = sigset_t()
        sigfillset(&defaults)
        sigemptyset(&mask)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &mask)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))

        // A leading dash asks for a login shell, which reads the user's profile.
        let arguments: [UnsafeMutablePointer<CChar>?] = [strdup("-" + (shell as NSString).lastPathComponent), nil]
        let variables: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (arguments + variables).forEach { free($0) } }
        var process: pid_t = 0
        guard posix_spawn(&process, shell, &actions, &attributes, arguments, variables) == 0 else {
            close(descriptor)
            return nil
        }
        return (process, descriptor)
    }

    static func resize(_ descriptor: Int32, columns: Int, rows: Int) {
        var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: columns), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(descriptor, setWindowSize, &size)
    }

    /// Reads on a thread of its own until the shell ends. Waits when the app falls behind, so the shell slows down instead.
    static func read(_ descriptor: Int32, process: pid_t, into buffer: TerminalBuffer, wake: @escaping @Sendable () -> Void) {
        Thread.detachNewThread {
            var bytes = [UInt8](repeating: 0, count: 65_536)
            while true {
                let count = Darwin.read(descriptor, &bytes, bytes.count)
                if count < 0, errno == EINTR { continue }
                if count <= 0 { break }
                while buffer.append(bytes[..<count]) > 1_000_000 { usleep(5000) }
                wake()
            }
            var status: Int32 = 0
            waitpid(process, &status, 0)
            buffer.end()
            wake()
        }
    }
}

private nonisolated final class TerminalBuffer: Sendable {
    private let state = Mutex((bytes: [UInt8](), hasEnded: false))

    /// Returns how much is waiting.
    func append(_ bytes: ArraySlice<UInt8>) -> Int {
        state.withLock {
            $0.bytes += bytes
            return $0.bytes.count
        }
    }

    func end() { state.withLock { $0.hasEnded = true } }

    func take() -> (bytes: [UInt8], hasEnded: Bool) {
        state.withLock {
            defer { $0.bytes = [] }
            return $0
        }
    }
}

/// One shell and the screen it draws on.
@Observable
final class TerminalSession {
    private(set) var isRunning = false

    @ObservationIgnored let view = TerminalView()
    @ObservationIgnored private(set) var screen = TerminalScreen(columns: 80, rows: 24)
    @ObservationIgnored var onExit: () -> Void = {}
    @ObservationIgnored private var descriptor: Int32 = -1
    @ObservationIgnored private var process: pid_t = 0
    @ObservationIgnored private var buffer = TerminalBuffer()

    init() { view.session = self }

    func start(in directory: URL) {
        guard !isRunning else { return }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("TERN_") }
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "Tern"
        if environment["LANG"] == nil, environment["LC_ALL"] == nil { environment["LANG"] = "en_US.UTF-8" }
        screen = TerminalScreen(columns: screen.columns, rows: screen.rows)
        guard let started = PseudoTerminal.start(shell: shell, directory: directory, environment: environment, columns: screen.columns, rows: screen.rows) else {
            screen.feed("Could not start \(shell).\r\n")
            return view.screenChanged()
        }
        (process, descriptor) = started
        isRunning = true
        let buffer = TerminalBuffer()
        self.buffer = buffer
        PseudoTerminal.read(descriptor, process: process, into: buffer) { [weak self] in
            Task { @MainActor in self?.drain(buffer) }
        }
        view.screenChanged()
    }

    private func drain(_ source: TerminalBuffer) {
        // A shell that was replaced may still report its end.
        guard source === buffer else { return }
        let (bytes, hasEnded) = source.take()
        if !bytes.isEmpty {
            screen.feed(bytes)
            send(screen.takeReplies())
            view.screenChanged()
        }
        if hasEnded, isRunning {
            close(descriptor)
            descriptor = -1
            isRunning = false
            onExit()
        }
    }

    func send(_ bytes: [UInt8]) {
        guard isRunning, !bytes.isEmpty else { return }
        var rest = bytes[...]
        while !rest.isEmpty {
            let written = rest.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
            if written < 0, errno == EINTR { continue }
            guard written > 0 else { return }
            rest = rest.dropFirst(written)
        }
    }

    func send(_ text: String) { send(Array(text.utf8)) }

    func resize(columns: Int, rows: Int) {
        guard columns != screen.columns || rows != screen.rows else { return }
        screen.resize(columns: columns, rows: rows)
        if isRunning { PseudoTerminal.resize(descriptor, columns: screen.columns, rows: screen.rows) }
    }

    func stop() {
        guard isRunning else { return }
        kill(process, SIGHUP)
    }
}

/// Draws the screen and turns keys into what the shell expects.
final class TerminalView: NSView, @preconcurrency NSTextInputClient {
    weak var session: TerminalSession?
    /// Take the keyboard as soon as the view is in a window.
    var wantsFocus = false

    private let font = Theme.font(size: 12)
    private let bold = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)
    private lazy var cell: NSSize = {
        let width = ("M" as NSString).size(withAttributes: [.font: font]).width
        return NSSize(width: width, height: (font.ascender - font.descender + font.leading).rounded(.up) + 2)
    }()
    private let inset = NSSize(width: 16, height: 4)
    /// Lines scrolled up from the newest.
    private var scrolled = 0
    private var wheel: CGFloat = 0
    private var anchor: TerminalScreen.Position?
    private var selection: Range<TerminalScreen.Position>?
    private var marked = ""

    private var screen: TerminalScreen { session?.screen ?? TerminalScreen(columns: 80, rows: 24) }
    private var firstLine: Int { max(0, screen.scrollback.count - scrolled) }
    private var isFocused: Bool { window?.firstResponder === self && window?.isKeyWindow == true }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("Terminal")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityValue() -> Any? { screen.visibleText }

    func screenChanged() {
        scrolled = min(scrolled, screen.scrollback.count)
        needsDisplay = true
    }

    func focus() {
        wantsFocus = true
        if let window { window.makeFirstResponder(self) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard wantsFocus, let window else { return }
        // After SwiftUI has finished placing views, or it may move the focus again.
        DispatchQueue.main.async { window.makeFirstResponder(self) }
    }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        wantsFocus = false
        needsDisplay = true
        return true
    }

    override func layout() {
        super.layout()
        let columns = Int((bounds.width - inset.width * 2) / cell.width), rows = Int((bounds.height - inset.height * 2) / cell.height)
        guard columns >= 2, rows >= 1 else { return }
        session?.resize(columns: columns, rows: rows)
    }

    // MARK: Drawing

    private func color(_ color: TerminalScreen.Color, isBackground: Bool) -> NSColor {
        switch color {
        case .standard: return isBackground ? Theme.background : Theme.text
        case .rgb(let red, let green, let blue): return NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
        case .indexed(let index):
            if index < 16 { return Theme.terminal[Int(index)] }
            if index >= 232 { return NSColor(white: (CGFloat(index - 232) * 10 + 8) / 255, alpha: 1) }
            // A 6 by 6 by 6 cube of colors.
            let value = Int(index) - 16
            func level(_ step: Int) -> CGFloat { step == 0 ? 0 : CGFloat(step * 40 + 55) / 255 }
            return NSColor(srgbRed: level(value / 36), green: level(value / 6 % 6), blue: level(value % 6), alpha: 1)
        }
    }

    private func rect(row: Int, column: Int, width: Int = 1) -> NSRect {
        NSRect(x: inset.width + CGFloat(column) * cell.width, y: inset.height + CGFloat(row) * cell.height, width: CGFloat(width) * cell.width, height: cell.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill()
        bounds.fill()
        let screen = screen
        let cursor = screen.cursor
        let baseline = (cell.height - (font.ascender - font.descender)) / 2

        for row in 0..<screen.rows {
            let index = firstLine + row
            guard index < screen.lineCount, rect(row: row, column: 0, width: screen.columns).intersects(dirtyRect) else { continue }
            let cells = screen.line(at: index).cells
            var column = 0
            while column < cells.count {
                let first = cells[column]
                // Plain letters with the same look are drawn together; anything else on its own, so it stays on the grid.
                var end = column + 1
                if first.text.isASCII {
                    while end < cells.count, cells[end].style == first.style, cells[end].text.isASCII { end += 1 }
                } else if end < cells.count, cells[end].isContinuation {
                    end += 1
                }
                defer { column = end }
                let style = first.style
                var foreground = color(style.foreground, isBackground: false), background = color(style.background, isBackground: true)
                if style.isInverse { swap(&foreground, &background) }
                let area = rect(row: row, column: column, width: end - column)
                if style.isInverse || style.background != .standard {
                    background.setFill()
                    area.fill()
                }
                if let selection {
                    let from = max(column, index == selection.lowerBound.line ? selection.lowerBound.column : index > selection.lowerBound.line ? 0 : cells.count)
                    let to = min(end, index == selection.upperBound.line ? selection.upperBound.column : index < selection.upperBound.line ? cells.count : 0)
                    if from < to {
                        NSColor.selectedTextBackgroundColor.setFill()
                        rect(row: row, column: from, width: to - from).fill()
                    }
                }
                let text = String(cells[column..<end].filter { !$0.isContinuation }.map(\.text))
                guard text.contains(where: { $0 != " " }) || style.isUnderlined else { continue }
                var attributes: [NSAttributedString.Key: Any] = [.font: style.isBold ? bold : font, .foregroundColor: style.isDim ? foreground.withAlphaComponent(0.6) : foreground]
                if style.isUnderlined { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                if style.isItalic { attributes[.obliqueness] = 0.18 }
                (text as NSString).draw(at: NSPoint(x: area.minX, y: area.minY + baseline), withAttributes: attributes)
            }
        }

        guard screen.showsCursor, cursor.line >= firstLine, cursor.line - firstLine < screen.rows else { return }
        let place = rect(row: cursor.line - firstLine, column: cursor.column)
        if !marked.isEmpty {
            // A character still being composed, such as an accent waiting for its letter.
            (marked as NSString).draw(at: NSPoint(x: place.minX, y: place.minY + baseline),
                                      withAttributes: [.font: font, .foregroundColor: Theme.text, .underlineStyle: NSUnderlineStyle.single.rawValue, .backgroundColor: Theme.hover])
        } else if isFocused {
            Theme.accent.setFill()
            place.fill()
            let under = screen.line(at: cursor.line).cells[cursor.column]
            if under.text != " " {
                (String(under.text) as NSString).draw(at: NSPoint(x: place.minX, y: place.minY + baseline), withAttributes: [.font: font, .foregroundColor: Theme.onAccent])
            }
        } else {
            Theme.tertiary.setStroke()
            NSBezierPath(rect: place.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        guard let session else { return }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags.contains(.command) { return super.keyDown(with: event) }
        if !session.isRunning { return }
        if hasMarkedText(), inputContext?.handleEvent(event) == true { return }
        if let bytes = special(event, flags) {
            type(bytes)
        } else if flags.contains(.control), let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first, let code = Self.control(scalar) {
            type([code])
        } else {
            // Through the input system, so accents and other composed characters arrive whole.
            _ = inputContext?.handleEvent(event)
        }
    }

    private static func control(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar {
        case "a"..."z": UInt8(scalar.value) - 96
        case "A"..."Z": UInt8(scalar.value) - 64
        case "@", " ", "2": 0
        case "[": 27
        case "\\": 28
        case "]": 29
        case "^", "6": 30
        case "_", "-": 31
        case "?": 127
        default: nil
        }
    }

    private func special(_ event: NSEvent, _ flags: NSEvent.ModifierFlags) -> [UInt8]? {
        let escape = "\u{1B}"
        func arrow(_ letter: String, word: String? = nil) -> String {
            if flags.contains(.option), let word { return escape + word }
            return escape + (screen.usesApplicationCursorKeys ? "O" : "[") + letter
        }
        let text: String? = switch event.keyCode {
        case 36, 76: "\r"
        case 48: flags.contains(.shift) ? escape + "[Z" : "\t"
        case 51: flags.contains(.option) ? escape + "\u{7F}" : "\u{7F}"
        case 53: escape
        case 123: arrow("D", word: "b")
        case 124: arrow("C", word: "f")
        case 125: arrow("B")
        case 126: arrow("A")
        case 115: escape + "[H"
        case 119: escape + "[F"
        case 116: escape + "[5~"
        case 121: escape + "[6~"
        case 117: escape + "[3~"
        default: nil
        }
        return text.map { Array($0.utf8) }
    }

    private func type(_ bytes: [UInt8]) {
        scrolled = 0
        selection = nil
        session?.send(bytes)
        needsDisplay = true
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        marked = ""
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        type(Array(text.utf8))
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        needsDisplay = true
    }

    func unmarkText() {
        marked = ""
        needsDisplay = true
    }

    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count) }
    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { 0 }
    override func doCommand(by selector: Selector) {}

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let cursor = screen.cursor
        let place = convert(rect(row: cursor.line - firstLine, column: cursor.column), to: nil)
        return window?.convertToScreen(place) ?? .zero
    }

    // MARK: Mouse, copy and paste

    private func position(_ event: NSEvent) -> TerminalScreen.Position {
        let point = convert(event.locationInWindow, from: nil)
        let row = min(max(Int((point.y - inset.height) / cell.height), 0), screen.rows - 1)
        let column = min(max(Int(((point.x - inset.width) / cell.width).rounded()), 0), screen.columns)
        return .init(line: firstLine + row, column: column)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let place = position(event)
        anchor = place
        selection = nil
        if event.clickCount == 2 {
            // A word: everything up to the nearest spaces.
            let cells = screen.line(at: place.line).cells
            var from = min(place.column, cells.count - 1), to = from
            guard cells[from].text != " " else { return needsDisplay = true }
            while from > 0, cells[from - 1].text != " " { from -= 1 }
            while to < cells.count, cells[to].text != " " { to += 1 }
            selection = .init(line: place.line, column: from)..<(.init(line: place.line, column: to))
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let place = position(event)
        selection = place == anchor ? nil : min(anchor, place)..<max(anchor, place)
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        wheel += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / cell.height : event.scrollingDeltaY
        let lines = Int(wheel)
        guard lines != 0 else { return }
        wheel -= CGFloat(lines)
        if screen.isAlternate {
            // Full-screen programs have no history here; scroll them with the arrow keys instead.
            let key = "\u{1B}" + (screen.usesApplicationCursorKeys ? "O" : "[") + (lines > 0 ? "A" : "B")
            session?.send(String(repeating: key, count: min(abs(lines), 10)))
        } else {
            scrolled = min(max(scrolled + lines, 0), screen.scrollback.count)
            needsDisplay = true
        }
    }

    @objc func copy(_ sender: Any?) {
        guard let selection else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(screen.text(from: selection.lowerBound, to: selection.upperBound), forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        // Marked as pasted when the shell asks for it, so several lines do not run by themselves.
        type(Array((screen.usesBracketedPaste ? "\u{1B}[200~\(lines)\u{1B}[201~" : lines).utf8))
    }

    override func selectAll(_ sender: Any?) {
        selection = .init(line: 0, column: 0)..<(.init(line: screen.lineCount - 1, column: screen.columns))
        needsDisplay = true
    }
}

extension TerminalView: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): selection != nil
        case #selector(paste(_:)): session?.isRunning == true
        default: true
        }
    }
}

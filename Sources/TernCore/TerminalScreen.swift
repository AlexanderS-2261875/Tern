import Foundation

/// What a terminal program has drawn: a grid of cells, the cursor, and the lines that scrolled off the top.
/// Feed it the bytes the program writes; it understands the escape codes shells and common tools use.
public struct TerminalScreen: Sendable {
    public enum Color: Hashable, Sendable {
        case standard, indexed(UInt8), rgb(UInt8, UInt8, UInt8)
    }

    public struct Style: Hashable, Sendable {
        public var foreground = Color.standard
        public var background = Color.standard
        public var isBold = false, isDim = false, isItalic = false, isUnderlined = false, isInverse = false
        public init() {}
    }

    public struct Cell: Hashable, Sendable {
        public var text: Character = " "
        public var style = Style()
        /// The right half of a wide character, which the cell before it draws.
        public var isContinuation = false
    }

    public struct Line: Sendable {
        public var cells: [Cell]
        /// The text continues on the next line without a line break.
        public var isWrapped = false
    }

    public struct Position: Comparable, Hashable, Sendable {
        /// Counted from the oldest line of the scrollback.
        public var line: Int
        public var column: Int
        public init(line: Int, column: Int) {
            self.line = line
            self.column = column
        }
        public static func < (a: Position, b: Position) -> Bool { (a.line, a.column) < (b.line, b.column) }
    }

    public static let scrollbackLimit = 5000

    public private(set) var columns: Int
    public private(set) var rows: Int
    public private(set) var lines: [Line]
    public private(set) var scrollback: [Line] = []
    public private(set) var cursorRow = 0
    public private(set) var cursorColumn = 0
    public private(set) var showsCursor = true
    public private(set) var usesApplicationCursorKeys = false
    public private(set) var usesBracketedPaste = false
    /// A full-screen program such as an editor or pager is showing.
    public private(set) var isAlternate = false
    public private(set) var title = ""

    private var style = Style()
    private var top = 0
    private var bottom: Int
    private var wrapPending = false
    private var wraps = true
    private var saved: (row: Int, column: Int, style: Style)?
    private var mainLines: [Line]?
    private var replies: [UInt8] = []

    private enum State { case ground, escape, csi, osc, oscEscape, string, stringEscape, charset }
    private var state = State.ground
    private var sequence: [UInt8] = []
    private var pending: [UInt8] = []

    public init(columns: Int, rows: Int) {
        self.columns = max(2, columns)
        self.rows = max(1, rows)
        bottom = self.rows - 1
        lines = []
        lines = Array(repeating: blankLine, count: self.rows)
    }

    public var lineCount: Int { scrollback.count + rows }

    public func line(at index: Int) -> Line {
        index < scrollback.count ? scrollback[index] : lines[index - scrollback.count]
    }

    public var cursor: Position { Position(line: scrollback.count + cursorRow, column: cursorColumn) }

    /// Answers the program asked for, such as the cursor position. Write them back to it.
    public mutating func takeReplies() -> [UInt8] {
        defer { replies = [] }
        return replies
    }

    /// The text between two positions, the end not included, as it should be copied.
    public func text(from start: Position, to end: Position) -> String {
        guard start < end else { return "" }
        var result = ""
        for index in max(0, start.line)...min(end.line, lineCount - 1) {
            let line = line(at: index)
            let from = index == start.line ? min(start.column, line.cells.count) : 0
            let to = index == end.line ? min(end.column, line.cells.count) : line.cells.count
            var text = String(line.cells[from..<max(from, to)].filter { !$0.isContinuation }.map(\.text))
            let reachesEnd = to == line.cells.count
            if reachesEnd, !line.isWrapped { text = String(text.reversed().drop { $0 == " " }.reversed()) }
            result += text
            if index < end.line, !(line.isWrapped && reachesEnd) { result += "\n" }
        }
        return result
    }

    /// Everything on the visible screen, one row per line.
    public var visibleText: String {
        lines.map { line in
            String(String(line.cells.filter { !$0.isContinuation }.map(\.text)).reversed().drop { $0 == " " }.reversed())
        }.joined(separator: "\n")
    }

    // MARK: Size

    public mutating func resize(columns newColumns: Int, rows newRows: Int) {
        let newColumns = max(2, newColumns), newRows = max(1, newRows)
        guard newColumns != columns || newRows != rows else { return }
        func fit(_ line: Line) -> Line {
            var line = line
            if line.cells.count > newColumns { line.cells.removeLast(line.cells.count - newColumns) }
            if line.cells.count < newColumns { line.cells += Array(repeating: Cell(), count: newColumns - line.cells.count) }
            return line
        }
        columns = newColumns
        lines = lines.map(fit)
        mainLines = mainLines?.map(fit)
        if newRows < rows {
            // Keep the cursor's line: lines above it move into the scrollback, empty ones below go first.
            var extra = rows - newRows
            while extra > 0, lines.count - 1 > cursorRow {
                lines.removeLast()
                extra -= 1
            }
            for _ in 0..<extra {
                let line = lines.removeFirst()
                if !isAlternate { remember(line) }
                cursorRow -= 1
            }
            mainLines = mainLines.map { Array($0.prefix(newRows)) }
        } else {
            for _ in rows..<newRows {
                if !isAlternate, let line = scrollback.popLast() {
                    lines.insert(fit(line), at: 0)
                    cursorRow += 1
                } else {
                    lines.append(Line(cells: Array(repeating: Cell(), count: newColumns)))
                }
            }
            mainLines = mainLines.map { $0 + Array(repeating: Line(cells: Array(repeating: Cell(), count: newColumns)), count: newRows - $0.count) }
        }
        rows = newRows
        top = 0
        bottom = rows - 1
        cursorRow = min(max(cursorRow, 0), rows - 1)
        cursorColumn = min(cursorColumn, columns - 1)
        wrapPending = false
    }

    // MARK: Input

    public mutating func feed(_ bytes: some Sequence<UInt8>) {
        for byte in bytes { process(byte) }
    }

    public mutating func feed(_ text: String) { feed(Array(text.utf8)) }

    private mutating func process(_ byte: UInt8) {
        switch state {
        case .ground:
            if byte == 0x1B {
                pending = []
                state = .escape
            } else if byte < 0x20 || byte == 0x7F {
                control(byte)
            } else if byte < 0x80 {
                pending = []
                put(Character(Unicode.Scalar(byte)))
            } else {
                decode(byte)
            }
        case .escape:
            state = .ground
            switch byte {
            case UInt8(ascii: "["):
                sequence = []
                state = .csi
            case UInt8(ascii: "]"):
                sequence = []
                state = .osc
            case UInt8(ascii: "P"), UInt8(ascii: "X"), UInt8(ascii: "^"), UInt8(ascii: "_"): state = .string
            case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "*"), UInt8(ascii: "+"), UInt8(ascii: "#"), UInt8(ascii: "%"): state = .charset
            case UInt8(ascii: "7"): saved = (cursorRow, cursorColumn, style)
            case UInt8(ascii: "8"): restoreCursor()
            case UInt8(ascii: "D"): index()
            case UInt8(ascii: "E"):
                cursorColumn = 0
                index()
            case UInt8(ascii: "M"): reverseIndex()
            case UInt8(ascii: "c"): self = TerminalScreen(columns: columns, rows: rows)
            case 0x1B: state = .escape
            default: break
            }
        case .csi:
            switch byte {
            case 0x40...0x7E:
                state = .ground
                csi(byte)
            case 0x20...0x3F:
                if sequence.count < 64 { sequence.append(byte) }
            case 0x1B: state = .escape
            default: control(byte)
            }
        case .osc:
            switch byte {
            case 0x07:
                state = .ground
                finishOSC()
            case 0x1B: state = .oscEscape
            default:
                if sequence.count < 2048 { sequence.append(byte) }
            }
        case .oscEscape:
            state = .ground
            finishOSC()
        case .string:
            if byte == 0x1B { state = .stringEscape } else if byte == 0x07 { state = .ground }
        case .stringEscape, .charset:
            state = .ground
        }
    }

    /// Collects the bytes of one UTF-8 character.
    private mutating func decode(_ byte: UInt8) {
        if byte & 0xC0 != 0x80 { pending = [] }
        pending.append(byte)
        let lead = pending[0]
        let needed = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1
        guard pending.count >= needed else { return }
        for character in String(decoding: pending, as: UTF8.self) { put(character) }
        pending = []
    }

    private mutating func control(_ byte: UInt8) {
        switch byte {
        case 0x08:
            cursorColumn = max(0, cursorColumn - 1)
            wrapPending = false
        case 0x09:
            cursorColumn = min(columns - 1, (cursorColumn / 8 + 1) * 8)
        case 0x0A, 0x0B, 0x0C:
            index()
        case 0x0D:
            cursorColumn = 0
            wrapPending = false
        default: break
        }
    }

    // MARK: Writing

    private var blankCell: Cell {
        var cell = Cell()
        cell.style.background = style.background
        return cell
    }

    private var blankLine: Line { Line(cells: Array(repeating: blankCell, count: columns)) }

    private static func width(of character: Character) -> Int {
        guard let scalar = character.unicodeScalars.first else { return 0 }
        let value = scalar.value
        if value < 0x300 { return 1 }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return 0
        default: break
        }
        switch value {
        case 0xFE00...0xFE0F, 0x1F3FB...0x1F3FF, 0xE0100...0xE01EF: return 0
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
             0x1F300...0x1F64F, 0x1F680...0x1F6FF, 0x1F900...0x1F9FF, 0x1FA70...0x1FAFF, 0x20000...0x3FFFD: return 2
        default: return 1
        }
    }

    private mutating func put(_ character: Character) {
        let width = Self.width(of: character)
        let previous = wrapPending ? cursorColumn : cursorColumn - 1
        let joins = previous >= 0 && lines[cursorRow].cells[previous].text.unicodeScalars.last?.value == 0x200D
        if width == 0 || joins {
            // Accents and joined emoji belong to the character before them.
            var target = previous
            if target >= 0, lines[cursorRow].cells[target].isContinuation { target -= 1 }
            if target >= 0 { lines[cursorRow].cells[target].text = Character(String(lines[cursorRow].cells[target].text) + String(character)) }
            return
        }
        if wrapPending {
            lines[cursorRow].isWrapped = true
            cursorColumn = 0
            index()
            wrapPending = false
        }
        if width == 2, cursorColumn == columns - 1 {
            lines[cursorRow].cells[cursorColumn] = blankCell
            lines[cursorRow].isWrapped = true
            cursorColumn = 0
            index()
        }
        clearWide(at: cursorColumn)
        lines[cursorRow].cells[cursorColumn] = Cell(text: character, style: style)
        if width == 2 {
            clearWide(at: cursorColumn + 1)
            lines[cursorRow].cells[cursorColumn + 1] = Cell(text: " ", style: style, isContinuation: true)
        }
        cursorColumn += width
        if cursorColumn >= columns {
            cursorColumn = columns - 1
            wrapPending = wraps
        }
    }

    /// Writing over half of a wide character removes the other half too.
    private mutating func clearWide(at column: Int) {
        let cells = lines[cursorRow].cells
        if cells[column].isContinuation, column > 0 { lines[cursorRow].cells[column - 1] = blankCell }
        if column + 1 < columns, cells[column + 1].isContinuation, !cells[column].isContinuation { lines[cursorRow].cells[column + 1] = blankCell }
    }

    private mutating func remember(_ line: Line) {
        scrollback.append(line)
        if scrollback.count > Self.scrollbackLimit { scrollback.removeFirst(scrollback.count - Self.scrollbackLimit) }
    }

    private mutating func index() {
        if cursorRow == bottom { scrollUp(1) } else if cursorRow < rows - 1 { cursorRow += 1 }
    }

    private mutating func reverseIndex() {
        if cursorRow == top { scrollDown(1) } else if cursorRow > 0 { cursorRow -= 1 }
    }

    private mutating func scrollUp(_ count: Int) {
        for _ in 0..<min(count, bottom - top + 1) {
            let line = lines.remove(at: top)
            if top == 0, !isAlternate { remember(line) }
            lines.insert(blankLine, at: bottom)
        }
    }

    private mutating func scrollDown(_ count: Int) {
        for _ in 0..<min(count, bottom - top + 1) {
            lines.remove(at: bottom)
            lines.insert(blankLine, at: top)
        }
    }

    private mutating func erase(row: Int, _ range: Range<Int>) {
        let range = range.clamped(to: 0..<columns)
        for column in range { lines[row].cells[column] = blankCell }
        if range.upperBound == columns { lines[row].isWrapped = false }
    }

    private mutating func restoreCursor() {
        guard let saved else { return }
        cursorRow = min(saved.row, rows - 1)
        cursorColumn = min(saved.column, columns - 1)
        style = saved.style
        wrapPending = false
    }

    // MARK: Escape codes

    private mutating func csi(_ final: UInt8) {
        var body = sequence[...]
        var marker: UInt8?
        if let first = body.first, (0x3C...0x3F).contains(first) {
            marker = first
            body = body.dropFirst()
        }
        // Codes with an extra symbol before the letter, such as the cursor shape, change nothing here.
        if body.contains(where: { (0x20...0x2F).contains($0) }) { return }
        let parts = String(decoding: body, as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        let values = parts.map { Int($0.prefix { $0 != ":" }) ?? 0 }
        func value(_ index: Int, _ fallback: Int) -> Int { index < values.count && values[index] > 0 ? values[index] : fallback }
        let count = value(0, 1)
        if final != UInt8(ascii: "m"), final != UInt8(ascii: "h"), final != UInt8(ascii: "l"), final != UInt8(ascii: "n"), final != UInt8(ascii: "c") { wrapPending = false }

        switch Character(Unicode.Scalar(final)) {
        case "A": cursorRow = max(cursorRow - count, cursorRow >= top ? top : 0)
        case "B", "e": cursorRow = min(cursorRow + count, cursorRow <= bottom ? bottom : rows - 1)
        case "C", "a": cursorColumn = min(columns - 1, cursorColumn + count)
        case "D": cursorColumn = max(0, cursorColumn - count)
        case "E":
            cursorRow = min(cursorRow + count, rows - 1)
            cursorColumn = 0
        case "F":
            cursorRow = max(cursorRow - count, 0)
            cursorColumn = 0
        case "G", "`": cursorColumn = min(columns, count) - 1
        case "H", "f":
            cursorRow = min(rows, count) - 1
            cursorColumn = min(columns, value(1, 1)) - 1
        case "d": cursorRow = min(rows, count) - 1
        case "J":
            switch value(0, 0) {
            case 0:
                erase(row: cursorRow, cursorColumn..<columns)
                for row in (cursorRow + 1)..<max(rows, cursorRow + 1) { erase(row: row, 0..<columns) }
            case 1:
                for row in 0..<cursorRow { erase(row: row, 0..<columns) }
                erase(row: cursorRow, 0..<(cursorColumn + 1))
            case 2:
                for row in 0..<rows { erase(row: row, 0..<columns) }
            case 3: scrollback = []
            default: break
            }
        case "K":
            switch value(0, 0) {
            case 0: erase(row: cursorRow, cursorColumn..<columns)
            case 1: erase(row: cursorRow, 0..<(cursorColumn + 1))
            case 2: erase(row: cursorRow, 0..<columns)
            default: break
            }
        case "L":
            guard (top...bottom).contains(cursorRow) else { break }
            for _ in 0..<min(count, bottom - cursorRow + 1) {
                lines.remove(at: bottom)
                lines.insert(blankLine, at: cursorRow)
            }
            cursorColumn = 0
        case "M":
            guard (top...bottom).contains(cursorRow) else { break }
            for _ in 0..<min(count, bottom - cursorRow + 1) {
                lines.remove(at: cursorRow)
                lines.insert(blankLine, at: bottom)
            }
            cursorColumn = 0
        case "P":
            let removed = min(count, columns - cursorColumn)
            lines[cursorRow].cells.removeSubrange(cursorColumn..<(cursorColumn + removed))
            lines[cursorRow].cells += Array(repeating: blankCell, count: removed)
        case "@":
            let added = min(count, columns - cursorColumn)
            lines[cursorRow].cells.insert(contentsOf: Array(repeating: blankCell, count: added), at: cursorColumn)
            lines[cursorRow].cells.removeLast(added)
        case "X": erase(row: cursorRow, cursorColumn..<(cursorColumn + count))
        case "S" where marker == nil: scrollUp(count)
        case "T" where marker == nil: scrollDown(count)
        case "m" where marker == nil: color(parts)
        case "r" where marker == nil:
            let first = value(0, 1) - 1, last = value(1, rows) - 1
            (top, bottom) = first < last && last < rows ? (first, last) : (0, rows - 1)
            cursorRow = 0
            cursorColumn = 0
        case "h" where marker == UInt8(ascii: "?"): values.forEach { set(mode: $0, true) }
        case "l" where marker == UInt8(ascii: "?"): values.forEach { set(mode: $0, false) }
        case "n" where marker == nil:
            if values.first == 6 { replies += Array("\u{1B}[\(cursorRow + 1);\(cursorColumn + 1)R".utf8) }
            if values.first == 5 { replies += Array("\u{1B}[0n".utf8) }
        case "c":
            if marker == nil { replies += Array("\u{1B}[?1;2c".utf8) }
            if marker == UInt8(ascii: ">") { replies += Array("\u{1B}[>0;276;0c".utf8) }
        case "s" where marker == nil: saved = (cursorRow, cursorColumn, style)
        case "u" where marker == nil: restoreCursor()
        default: break
        }
    }

    private mutating func set(mode: Int, _ isOn: Bool) {
        switch mode {
        case 1: usesApplicationCursorKeys = isOn
        case 7: wraps = isOn
        case 25: showsCursor = isOn
        case 47, 1047: showAlternate(isOn)
        case 1048:
            if isOn { saved = (cursorRow, cursorColumn, style) } else { restoreCursor() }
        case 1049:
            if isOn { saved = (cursorRow, cursorColumn, style) }
            showAlternate(isOn)
            if !isOn { restoreCursor() }
        case 2004: usesBracketedPaste = isOn
        default: break
        }
    }

    private mutating func showAlternate(_ isOn: Bool) {
        guard isOn != isAlternate else { return }
        if isOn {
            mainLines = lines
            lines = Array(repeating: Line(cells: Array(repeating: Cell(), count: columns)), count: rows)
        } else if let mainLines {
            lines = mainLines
            self.mainLines = nil
        }
        isAlternate = isOn
        top = 0
        bottom = rows - 1
        wrapPending = false
    }

    /// Colors and text styles.
    private mutating func color(_ parts: [String]) {
        var index = 0
        func number(_ offset: Int) -> Int { index + offset < parts.count ? Int(parts[index + offset]) ?? 0 : 0 }
        func byte(_ value: Int) -> UInt8 { UInt8(clamping: value) }
        while index < parts.count {
            let fields = parts[index].split(separator: ":", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
            let code = fields.first ?? 0
            var chosen: Color?
            if code == 38 || code == 48 {
                if fields.count > 1 {
                    // 38:5:n and 38:2::r:g:b keep everything in one field.
                    if fields[1] == 5, fields.count > 2 { chosen = .indexed(byte(fields[2])) }
                    if fields[1] == 2, fields.count > 4 { chosen = .rgb(byte(fields[fields.count - 3]), byte(fields[fields.count - 2]), byte(fields[fields.count - 1])) }
                } else if number(1) == 5 {
                    chosen = .indexed(byte(number(2)))
                    index += 2
                } else if number(1) == 2 {
                    chosen = .rgb(byte(number(2)), byte(number(3)), byte(number(4)))
                    index += 4
                }
                if let chosen {
                    if code == 38 { style.foreground = chosen } else { style.background = chosen }
                }
            } else {
                switch code {
                case 0: style = Style()
                case 1: style.isBold = true
                case 2: style.isDim = true
                case 3: style.isItalic = true
                case 4: style.isUnderlined = fields.count < 2 || fields[1] != 0
                case 7: style.isInverse = true
                case 22: (style.isBold, style.isDim) = (false, false)
                case 23: style.isItalic = false
                case 24: style.isUnderlined = false
                case 27: style.isInverse = false
                case 30...37: style.foreground = .indexed(byte(code - 30))
                case 39: style.foreground = .standard
                case 40...47: style.background = .indexed(byte(code - 40))
                case 49: style.background = .standard
                case 90...97: style.foreground = .indexed(byte(code - 90 + 8))
                case 100...107: style.background = .indexed(byte(code - 100 + 8))
                default: break
                }
            }
            index += 1
        }
    }

    private mutating func finishOSC() {
        let text = String(decoding: sequence, as: UTF8.self)
        if text.hasPrefix("0;") || text.hasPrefix("2;") { title = String(text.dropFirst(2)) }
    }
}

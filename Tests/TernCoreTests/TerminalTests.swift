import Foundation
import Testing
@testable import TernCore

struct TerminalTests {
    private func screen(_ text: String, columns: Int = 20, rows: Int = 4) -> TerminalScreen {
        var screen = TerminalScreen(columns: columns, rows: rows)
        screen.feed(text)
        return screen
    }

    private let escape = "\u{1B}"

    @Test func plainText() {
        let result = screen("hello\r\nworld")
        #expect(result.visibleText == "hello\nworld\n\n")
        #expect(result.cursorRow == 1 && result.cursorColumn == 5)
    }

    @Test func wrapsAndScrolls() {
        var result = screen("abcdefgh", columns: 4, rows: 2)
        #expect(result.visibleText == "abcd\nefgh")
        #expect(result.lines[0].isWrapped)
        result.feed("\r\nij")
        #expect(result.visibleText == "efgh\nij")
        #expect(result.scrollback.count == 1)
        // Copying a wrapped line gives it back in one piece.
        let all = result.text(from: .init(line: 0, column: 0), to: .init(line: 2, column: 4))
        #expect(all == "abcdefgh\nij")
    }

    @Test func cursorAndErase() {
        var result = screen("12345\(escape)[2D\(escape)[Kab")
        #expect(result.visibleText.hasPrefix("123ab"))
        result.feed("\(escape)[2;3Hx\(escape)[H\(escape)[2K")
        #expect(result.visibleText == "\n  x\n\n")
        result.feed("\(escape)[2J")
        #expect(result.visibleText == "\n\n\n")
    }

    @Test func insertAndDelete() {
        var result = screen("abcdef\r\(escape)[2Pxy")
        #expect(result.visibleText.hasPrefix("xyef"))
        result.feed("\r\(escape)[2@")
        #expect(result.visibleText.hasPrefix("  xyef"))
        result.feed("\r\n1\r\n2\(escape)[2;1H\(escape)[L")
        #expect(result.visibleText == "  xyef\n\n1\n2")
        result.feed("\(escape)[M")
        #expect(result.visibleText == "  xyef\n1\n2\n")
    }

    @Test func colors() {
        let result = screen("\(escape)[1;31mR\(escape)[38;5;200mI\(escape)[48;2;1;2;3mT\(escape)[0mN\(escape)[38:2::9:8:7mC")
        let cells = result.lines[0].cells
        #expect(cells[0].style.isBold && cells[0].style.foreground == .indexed(1))
        #expect(cells[1].style.foreground == .indexed(200))
        #expect(cells[2].style.background == .rgb(1, 2, 3))
        #expect(cells[3].style == TerminalScreen.Style())
        #expect(cells[4].style.foreground == .rgb(9, 8, 7))
    }

    @Test func scrollRegion() {
        var result = screen("a\r\nb\r\nc\r\nd\(escape)[2;3r\(escape)[3;1H\n")
        #expect(result.visibleText == "a\nc\n\nd")
        #expect(result.scrollback.isEmpty)
        result.feed("\(escape)[2;1H\(escape)M")
        #expect(result.visibleText == "a\n\nc\nd")
    }

    @Test func alternateScreen() {
        var result = screen("shell\(escape)[?1049h\(escape)[Hvim")
        #expect(result.isAlternate && result.visibleText.hasPrefix("vim"))
        result.feed("\(escape)[?1049l")
        #expect(!result.isAlternate && result.visibleText.hasPrefix("shell"))
        #expect(result.cursorColumn == 5)
    }

    @Test func modesAndReplies() {
        var result = screen("ab\(escape)[6n\(escape)[?1h\(escape)[?2004h\(escape)[?25l\(escape)]0;zsh\u{07}")
        #expect(String(decoding: result.takeReplies(), as: UTF8.self) == "\(escape)[1;3R")
        #expect(result.takeReplies().isEmpty)
        #expect(result.usesApplicationCursorKeys && result.usesBracketedPaste && !result.showsCursor)
        #expect(result.title == "zsh")
    }

    @Test func unicode() {
        var result = TerminalScreen(columns: 10, rows: 2)
        // A character split over two reads still arrives whole.
        let bytes = Array("é漢e\u{301}".utf8)
        result.feed(bytes.prefix(1))
        result.feed(bytes.dropFirst())
        let cells = result.lines[0].cells
        #expect(cells[0].text == "é")
        #expect(cells[1].text == "漢" && cells[2].isContinuation)
        #expect(cells[3].text == "e\u{301}")
        #expect(result.cursorColumn == 4)
        #expect(result.visibleText == "é漢e\u{301}\n")
    }

    @Test func resizing() {
        var result = screen("1\r\n2\r\n3\r\n4\r\n5", columns: 6, rows: 3)
        #expect(result.visibleText == "3\n4\n5" && result.scrollback.count == 2)
        result.resize(columns: 6, rows: 2)
        #expect(result.visibleText == "4\n5" && result.scrollback.count == 3 && result.cursorRow == 1)
        result.resize(columns: 3, rows: 4)
        #expect(result.visibleText == "2\n3\n4\n5" && result.scrollback.count == 1 && result.cursorRow == 3)
        #expect(result.lines.allSatisfy { $0.cells.count == 3 })
    }

    @Test func ignoresWhatItDoesNotKnow() {
        let result = screen("a\(escape)[5 q\(escape)P1$r\(escape)\\\(escape)(B\(escape)[?1004h\(escape)[>4;2mb")
        #expect(result.visibleText.hasPrefix("ab"))
    }
}

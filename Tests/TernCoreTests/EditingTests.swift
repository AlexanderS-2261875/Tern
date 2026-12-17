import Foundation
import Testing
@testable import TernCore

struct EditingTests {
    private func pressReturn(_ text: String, _ language: Language, unit: String = "    ") -> String {
        let caret = (text as NSString).range(of: "|").location
        let clean = text.replacingOccurrences(of: "|", with: "") as NSString
        let edit = Editing.newline(in: clean, selection: NSRange(location: caret, length: 0), language: language, unit: unit)
        let result = NSMutableString(string: clean.replacingCharacters(in: edit.range, with: edit.replacement))
        result.insert("|", at: edit.selection.location)
        return result as String
    }

    @Test func wordBoundaries() {
        func back(_ text: String) -> String {
            let code = text as NSString
            return code.substring(to: Editing.wordBoundary(in: code, from: code.length, forward: false))
        }
        func ahead(_ text: String) -> String {
            let code = text as NSString
            return code.substring(from: Editing.wordBoundary(in: code, from: 0, forward: true))
        }
        #expect(back("    if not url.startswith(\"https://\"): #") == "    if not url.startswith(\"https://\"): ")
        #expect(back("    if not url.startswith(\"https://\"): ") == "    if not url.startswith(\"https")
        #expect(back("url.startswith") == "url.")
        #expect(back("url.") == "url")
        #expect(back("a = snake_case2  ") == "a = ")
        #expect(back("a\n    ") == "a\n")
        #expect(back("a\n") == "a")
        #expect(back("") == "")
        #expect(ahead("  foo.bar") == ".bar")
        #expect(ahead("): x") == " x")
        #expect(ahead("\nx") == "x")
        #expect(ahead("  \nx") == "\nx")
    }

    @Test func editedLines() {
        var text = "one\ntwo\nthree\nfour" as NSString
        var edited = EditedRanges()
        func change(_ range: NSRange, _ new: String) {
            text = text.replacingCharacters(in: range, with: new) as NSString
            let length = (new as NSString).length
            edited.record(NSRange(location: range.location, length: length), delta: length - range.length, in: text)
        }
        func lines() -> [Int] { Array(edited.lines(in: LineIndex(text))) }

        change(NSRange(location: 5, length: 0), "x")            // inside "two"
        #expect(lines() == [2])
        change(NSRange(location: 0, length: 0), "new\n")        // a line above
        #expect(lines() == [1, 3])
        change(NSRange(location: 20, length: 0), "\n    ")      // Return at the end of the last line
        #expect(lines() == [1, 3, 6])
        change(NSRange(location: 25, length: 0), "five")
        #expect(lines() == [1, 3, 6])
        change(NSRange(location: 13, length: 2), "")            // delete inside "three"
        #expect(lines() == [1, 3, 4, 6])
        change(NSRange(location: 4, length: 9), "")             // delete across two marked lines
        #expect(lines() == [1, 2, 4])
        edited.clear()
        #expect(lines().isEmpty)
    }

    @Test func projectSearch() {
        let text = "import os\n\n    DESCRIPTIONS = [\n]\nprint(descriptions, Descriptions)\n"
        let found = ProjectSearch.matches(of: "descriptions", in: text)
        #expect(found.map(\.line) == [3, 5])
        #expect(found.map(\.column) == [5, 7])
        #expect(found[0].text == "DESCRIPTIONS = [")
        #expect(ProjectSearch.matches(of: "print", in: text, limit: 0).isEmpty)
        #expect(ProjectSearch.matches(of: "missing", in: text).isEmpty)
        #expect(ProjectSearch.matches(of: "]", in: "a]\r\nb]").map(\.line) == [1, 2])
        #expect(ProjectSearch.text(from: Data([0x50, 0x4B, 0, 1])) == nil)
        #expect(ProjectSearch.text(from: Data("héllo".utf8)) == "héllo")
    }

    @Test func newlines() {
        #expect(pressReturn("def f():|", .python) == "def f():\n    |")
        #expect(pressReturn("def f():  # why|", .python) == "def f():  # why\n    |")
        #expect(pressReturn("    return 1|", .python) == "    return 1\n|")
        #expect(pressReturn("f(|)", .python) == "f(\n    |\n)")
        #expect(pressReturn("  a {|}", .css, unit: "  ") == "  a {\n    |\n  }")
        #expect(pressReturn("ex:a a ex:B ;|", .turtle) == "ex:a a ex:B ;\n    |")
        #expect(pressReturn("    ex:p 1 .|", .turtle) == "    ex:p 1 .\n|")
        #expect(pressReturn("ab|cd", .plain) == "ab\n|cd")
    }

    private func apply(_ edit: Editing.Edit?, to text: String) -> String? {
        edit.map { (text as NSString).replacingCharacters(in: $0.range, with: $0.replacement) }
    }

    @Test func comments() {
        let text = "    a\n\n  b\n"
        let all = NSRange(location: 0, length: 10)
        let commented = apply(Editing.toggleComment(text as NSString, selection: all, language: .python), to: text)
        #expect(commented == "  #   a\n\n  # b\n")
        let back = NSRange(location: 0, length: (commented! as NSString).length)
        #expect(apply(Editing.toggleComment(commented! as NSString, selection: back, language: .python), to: commented!) == text)

        let html = "  <p></p>"
        let caret = NSRange(location: 3, length: 0)
        let wrapped = apply(Editing.toggleComment(html as NSString, selection: caret, language: .html), to: html)!
        #expect(wrapped == "  <!-- <p></p> -->")
        #expect(apply(Editing.toggleComment(wrapped as NSString, selection: caret, language: .html), to: wrapped) == html)
        #expect(Editing.toggleComment("{ }", selection: caret, language: .json) == nil)
    }

    @Test func indentation() {
        let text = "a\nb\nc"
        let firstTwo = NSRange(location: 0, length: 4)
        #expect(apply(Editing.indent(text as NSString, selection: firstTwo, unit: "  "), to: text) == "  a\n  b\nc")
        #expect(apply(Editing.outdent("   a", selection: NSRange(location: 4, length: 0), unit: "  "), to: "   a") == " a")
        #expect(apply(Editing.outdent("a\n", selection: NSRange(location: 2, length: 0), unit: "  "), to: "a\n") == "a\n")
        #expect(Editing.indentUnit(of: "a:\n  b:\n    c\n", language: .python) == "  ")
        #expect(Editing.indentUnit(of: "a", language: .python) == "    ")
        #expect(Editing.indentUnit(of: "a\n\tb", language: .python) == "\t")
    }

    @Test func tagsAndBrackets() {
        #expect(Editing.closingTag(after: "<div class=\"a>b\">") == "</div>")
        #expect(Editing.closingTag(after: "<br>") == nil)
        #expect(Editing.closingTag(after: "</div>") == nil)
        let text = "f(\")\", [1])"
        let tokens = Highlighter.tokens(for: text, language: .python)
        let match = Editing.matchingBracket(in: text as NSString, caret: 2, tokens: tokens)
        #expect(match?.0 == 1 && match?.1 == 10)
    }

    @Test func lineIndex() {
        let lines = LineIndex("a\n\nbcd")
        #expect(lines.count == 3)
        #expect([0, 1, 2, 3, 6].map(lines.line(at:)) == [1, 1, 2, 3, 3])
        #expect(lines.range(ofLine: 3) == NSRange(location: 3, length: 3))
        #expect(lines.range(ofLine: 99) == NSRange(location: 3, length: 3))
        #expect(LineIndex("").range(line: 1, column: 1) == NSRange(location: 0, length: 0))
    }

    @Test func fuzzy() throws {
        let name = try #require(FuzzyMatch.score("main", path: "src/main.py"))
        let folder = try #require(FuzzyMatch.score("main", path: "main/other.py"))
        #expect(name > folder)
        #expect(FuzzyMatch.score("xyz", path: "main.py") == nil)
    }
}

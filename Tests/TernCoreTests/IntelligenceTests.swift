import Foundation
import Testing
@testable import TernCore

struct InterpolationTests {
    /// Rewrites text with each token as `‹kind:text›`.
    private func marked(_ text: String, _ language: Language) -> [String] {
        Highlighter.tokens(for: text, language: language).map { "\($0.kind):\((text as NSString).substring(with: $0.range))" }
    }

    @Test func simple() {
        #expect(marked(#"f"a {call.name} b""#, .python) == ["string:f\"a ", "interpolation:{", "interpolation:}", "string: b\""])
        #expect(marked(#"f"{type(error).__name__}: {error}""#, .python)
            == ["string:f\"", "interpolation:{", "type:type", "interpolation:}", "string:: ", "interpolation:{", "interpolation:}", "string:\""])
    }

    @Test func conversionsAndFormats() {
        #expect(marked(#"f"{x!r:>{width}} {y:.2f} {a != 1}""#, .python)
            == ["string:f\"", "interpolation:{", "interpolation:!r:>", "interpolation:{", "interpolation:}", "interpolation:}", "string: ",
                "interpolation:{", "interpolation::.2f}", "string: ", "interpolation:{", "number:1", "interpolation:}", "string:\""])
    }

    @Test func nestedStringsMayReuseTheQuote() {
        #expect(marked(#"f"{d["k"]}" + "x""#, .python)
            == ["string:f\"", "interpolation:{", "string:\"k\"", "interpolation:}", "string:\"", "string:\"x\""])
        #expect(marked(#"f"{", ".join(f'{i}' for i in x)}""#, .python).contains("string:\", \""))
    }

    @Test func escapesAreNotCode() {
        #expect(marked(#"f"{{no}} \N{BULLET} \" end""#, .python) == [#"string:f"{{no}} \N{BULLET} \" end""#])
        #expect(marked(#""{plain}""#, .python) == [#"string:"{plain}""#])
        #expect(marked("rb'{x}'", .python) == ["string:rb'{x}'"])
    }

    @Test(arguments: ["f\"{", "f\"{a", "f\"{a(", "f\"{a:", "f\"{a!", "f'{\"", "f\"{x[\""])
    func unfinishedStringsStayOnTheirLine(_ start: String) {
        let tokens = marked(start + "\nreturn 1", .python)
        #expect(tokens.suffix(2) == ["keyword:return", "number:1"], "\(tokens)")
    }

    @Test func tripleQuoted() {
        #expect(marked("f'''a\n{b\n}'c' ''' 1", .python)
            == ["string:f'''a\n", "interpolation:{", "interpolation:}", "string:'c' '''", "number:1"])
    }

    @Test func templates() {
        #expect(marked("`a ${b ? `x${1}` : {k: 2}} c`", .javascript)
            == ["string:`a ", "interpolation:${", "string:`x", "interpolation:${", "number:1", "interpolation:}", "string:`", "number:2", "interpolation:}", "string: c`"])
        #expect(marked("<script>`${1}`</script>", .html).contains("number:1"))
    }

    @Test func deepNestingIsBounded() {
        let text = String(repeating: "f'{", count: 4000)
        #expect(!Highlighter.tokens(for: text, language: .python).isEmpty)
    }
}

struct LSPTests {
    @Test func framing() {
        var framer = LSP.Framer()
        let one = LSP.frame(["a": "é"]), two = LSP.frame(["b": 2])
        let all = one + two
        var found: [JSON] = []
        for byte in all { found += framer.append(Data([byte])).compactMap(JSON.init(data:)) }
        #expect(found == [["a": "é"], ["b": 2]])
        #expect(framer.append(all).count == 2)
    }

    @Test func jsonKeepsTypes() {
        let value: JSON = ["yes": true, "one": 1, "none": nil, "list": ["x"]]
        #expect(JSON(data: value.data) == value)
        #expect(String(decoding: (["n": 1] as JSON).data, as: UTF8.self) == #"{"n":1}"#)
    }

    @Test func offsetsAreClamped() {
        let lines = LineIndex("ab\n😀c\n")
        #expect(lines.offset(line: 1, character: 2) == 5)
        #expect(lines.offset(line: 1, character: 99) == 6)
        #expect(lines.offset(line: 9, character: 0) == 7)
    }

    @Test func mergingAnImportWithACompletion() throws {
        let text = "import os\nx = Pat" as NSString
        let edit = try #require(Editing.merge([
            .init(range: NSRange(location: 14, length: 3), text: "Path()"),
            .init(range: NSRange(location: 10, length: 0), text: "from pathlib import Path\n"),
        ], in: text, caret: 5))
        let result = text.replacingCharacters(in: edit.range, with: edit.replacement)
        #expect(result == "import os\nfrom pathlib import Path\nx = Path()")
        #expect((result as NSString).substring(to: edit.selection.location).hasSuffix("x = Path("))
        #expect(Editing.merge([.init(range: NSRange(location: 90, length: 1), text: "")], in: text) == nil)
    }

    @Test func differenceKeepsTheCaret() throws {
        let edit = try #require(Editing.difference(from: "x=1\ny = 2", to: "x = 1\ny = 2", caret: 6))
        #expect(edit.replacement == " = ")
        #expect(edit.selection.location == 8)
        #expect(Editing.difference(from: "a", to: "a", caret: 0) == nil)
    }

    @Test func ranking() {
        var imported = LSP.Completion(word: "path", kind: .module)
        imported.source = "os"
        let words = ["Path", "get_by_family", "pathlib", "apathy", "_path"].map { LSP.Completion(word: $0) } + [imported]
        #expect(CompletionRanking.rank(words, typed: "pat").map(\.label) == ["pathlib", "path", "Path", "_path", "apathy"])
        #expect(CompletionRanking.rank(words, typed: "gbf").map(\.label) == ["get_by_family"])
    }

    @Test func diagnostics() {
        let lines = LineIndex("import yaml\nx.")
        func item(_ code: String, _ message: String, _ severity: JSON = 1, tags: JSON = nil) -> JSON {
            ["code": .string(code), "message": .string(message), "severity": severity, "tags": tags,
             "range": ["start": ["line": 0, "character": 7], "end": ["line": 0, "character": 11]]]
        }
        let json: JSON = ["items": [item("import-not-found", "Cannot resolve imported module `yaml`\n\ninfo: Searched"), item("invalid-syntax", "Expected"),
                                    item("missing-attribute", "no attribute ``"), item("", "`n` is unused", 4, tags: [1])]]
        let result = LSP.diagnostics(json, lines, environmentKnown: true)
        #expect(result.problems.map(\.severity) == [.error, .warning])
        #expect(result.problems.last?.fix == .addPackage("pyyaml"))
        #expect(result.unused == [NSRange(location: 7, length: 4)])
        #expect(LSP.diagnostics(json, lines, environmentKnown: false).problems.count == 1)
    }

    @Test func signatureHighlightsTheArgument() throws {
        let json: JSON = ["activeParameter": 1, "signatures": [["label": "(a: int, b: str)", "parameters": [["label": "a: int"], ["label": "b: str"]]]]]
        let signature = try #require(LSP.signature(json))
        #expect(signature.active == NSRange(location: 9, length: 6))
    }
}

struct LintTests {
    @Test func readsRuffInCharacters() throws {
        let data = Data(#"[{"code":"F821","message":"Undefined name `y`","location":{"row":1,"column":6},"end_location":{"row":1,"column":7}},{"code":"F401","message":"`os` imported but unused","location":{"row":2,"column":8},"end_location":{"row":2,"column":10}}]"#.utf8)
        let result = try #require(Lint.problems(from: data, text: "\"😀\"; y\nimport os"))
        #expect(result.problems.map(\.severity) == [.error, .warning])
        #expect(result.problems[0].range == NSRange(location: 6, length: 1))
        #expect(result.unused == [NSRange(location: 15, length: 2)])
    }

    @Test func underlinesLandOnText() {
        let text = "def f(a)\n    pass\n"
        let moved = Lint.visible([Problem(.error, "Expected ':'", range: NSRange(location: 8, length: 1))], in: text)
        #expect(moved[0].range == NSRange(location: 7, length: 1))
    }

    @Test func problemsStayOnTheirText() {
        let old = LineIndex("a = x\nb = y\nc = z")
        let problems = [4, 10, 16].map { Problem(.error, "\($0)", range: NSRange(location: $0, length: 1)) }
        // Two characters typed after "b = y".
        let followed = Lint.following(problems, range: NSRange(location: 11, length: 2), delta: 2, old: old)
        #expect(followed.map(\.range.location) == [4, 18])
    }

    @Test func mergeDropsRepeats() {
        let range = NSRange(location: 0, length: 1)
        let checker = [Problem(.error, "Name 'y' used when not defined", range: range)]
        let lint = [Problem(.error, "Undefined name 'y'", range: range), Problem(.warning, "Unused", range: range)]
        #expect(Lint.merge(checker, lint, text: "y").map(\.message) == ["Name 'y' used when not defined", "Unused"])
    }
}

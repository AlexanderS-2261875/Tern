import Foundation
import Testing
@testable import TernCore

private func kinds(_ text: String, _ language: Language) -> [String: TokenKind] {
    var result: [String: TokenKind] = [:]
    for token in Highlighter.tokens(for: text, language: language) {
        result[(text as NSString).substring(with: token.range)] = token.kind
    }
    return result
}

struct HighlighterTests {
    @Test func python() {
        let found = kinds("""
            @cache
            def load(path: str) -> None:
                # it's "fine"
                return f"a # b" + 'c' + str(0x1F)
            """, .python)
        #expect(found["@cache"] == .decorator)
        #expect(found["def"] == .keyword)
        #expect(found["load"] == .function)
        #expect(found["# it's \"fine\""] == .comment)
        #expect(found["f\"a # b\""] == .string)
        #expect(found["str"] == .type)
        #expect(found["0x1F"] == .number)
    }

    @Test func tripleQuotedStringsSpanLines() {
        let tokens = Highlighter.tokens(for: "x = \"\"\"a\n\"b\" # c\n\"\"\"\ny = 1", language: .python)
        #expect(tokens.map(\.kind) == [.string, .number])
    }

    @Test func turtle() {
        let found = kinds("""
            @prefix ex: <http://ex.org/ns#> . # note
            ex:alice a ex:Person ; ex:name "Al # ice"@en-GB ; ex:age 4.5 ; ex:knows _:b1 .
            """, .turtle)
        #expect(found["@prefix"] == .keyword)
        #expect(found["<http://ex.org/ns#>"] == .iri)
        #expect(found["# note"] == .comment)
        #expect(found["ex:"] == .prefix)
        #expect(found["alice"] == .property)
        #expect(found["a"] == .keyword)
        #expect(found["\"Al # ice\""] == .string)
        #expect(found["@en-GB"] == .attribute)
        #expect(found["4.5"] == .number)
        #expect(found["_:b1"] == .variable)
    }

    @Test func sparql() {
        let found = kinds("SELECT ?s WHERE { ?s rdfs:label ?l FILTER(LANG(?l) = 'en') }", .sparql)
        #expect(found["SELECT"] == .keyword)
        #expect(found["?s"] == .variable)
        #expect(found["rdfs:"] == .prefix)
        #expect(found["label"] == .property)
        #expect(found["LANG"] == .function)
    }

    @Test func htmlWithEmbeddedLanguages() {
        let found = kinds("""
            <p class="x">it's plain</p><style>p { color: red; }</style><script>const a = "</p>";</script><br>
            """, .html)
        #expect(found["class"] == .attribute)
        #expect(found["\"x\""] == .string)
        #expect(found["color"] == .property)
        #expect(found["const"] == .keyword)
        #expect(found["\"</p>\""] == .string)
        #expect(found["br"] == .tag)
        #expect(!found.keys.contains { $0.contains("plain") })
    }

    @Test func rdfXML() {
        let found = kinds(#"<rdf:Description rdf:about="http://x/"/>"#, .xml)
        #expect(found["rdf:"] == .prefix)
        #expect(found["Description"] == .tag)
        #expect(found["rdf:about"] == .attribute)
    }

    @Test func css() {
        let found = kinds("a:hover { color: #fff; width: calc(10px + 2em) } .card {}", .css)
        #expect(found["color"] == .property)
        #expect(found["#fff"] == .number)
        #expect(found["10px"] == .number)
        #expect(found[".card"] == .type)
        #expect(found["a"] == .tag)
    }

    @Test func jsonLD() {
        let found = kinds(#"{"@context": "x", "name": 1}"#, .json)
        #expect(found["\"@context\""] == .keyword)
        #expect(found["\"name\""] == .property)
    }

    @Test(arguments: Language.allCases)
    func tokensAreOrderedAndHugeStringsAreSafe(_ language: Language) {
        let text = "é😀 \"" + String(repeating: "ab\\\" ", count: 60_000) + "\"\"\"" + String(repeating: "x\n'", count: 20_000)
        var end = 0
        for token in Highlighter.tokens(for: text, language: language) {
            #expect(token.range.location >= end)
            end = NSMaxRange(token.range)
        }
        #expect(end <= (text as NSString).length)
    }

    @Test func detection() {
        #expect(Language.detect(filename: "a.ttl", content: "") == .turtle)
        #expect(Language.detect(filename: "a.owl", content: "<?xml version='1.0'?>") == .xml)
        #expect(Language.detect(filename: "a.owl", content: "# c\n@prefix x: <y> .") == .turtle)
        #expect(Language.detect(filename: "run", content: "#!/usr/bin/env -S uv run --script\n") == .python)
    }
}

struct TurtleCheckerTests {
    let header = "@prefix ex: <http://ex.org/> .\nPREFIX xsd: <http://www.w3.org/2001/XMLSchema#>\n"

    @Test(arguments: [
        "ex:a a ex:B .",
        "ex:a ex:p 1, 2.5, -3e4, true ; ex:q \"x\"@en, 'y'^^xsd:string ; .",
        "[] a ex:B .", "[ ex:p ex:o ] .", "[ ex:p ex:o ] ex:q ex:r .",
        "ex:s ex:p ( 1 ex:a [ ex:b () ] ) .",
        "<http://x/a#b> <p> \"\"\"multi\n\"line\" \"\"\" .",
        "ex:a.b ex:p ex:c.", "ex:s ex:p ex:100%25, ex:a\\,b, ex:, _:b.1 .",
        "ex:s ex:p 5.", "ex:s a ex:C;ex:p \"\" .", "ex:prefix ex:base ex:a .", "",
    ])
    func accepts(_ body: String) {
        #expect(Checker.problems(in: header + body, language: .turtle) == [])
    }

    @Test(arguments: [
        ("ex:a a ex:B\nex:c a ex:D .", "Expected “.”"),
        ("ex:a ex:p .", "an object"), ("ex:a .", "a predicate"),
        ("ex:a ex:p \"open .", "never closed"), ("ex:a ex:p [ ex:q 1 .", "“]”"),
        ("ex:a ex:p <http://a b> .", "IRI"), ("\"x\" ex:p 1 .", "a subject"),
        ("ex:a ex:p 1", "before the end"), ("ex:a b ex:c .", "a predicate"),
    ])
    func rejects(_ body: String, _ message: String) throws {
        let problem = try #require(Checker.problems(in: header + body, language: .turtle).last)
        #expect(problem.message.contains(message), "\(problem.message)")
    }

    @Test func undeclaredPrefixOffersFix() throws {
        let text = "skos:a nope:b 1 ."
        let problems = Checker.problems(in: text, language: .turtle)
        #expect(problems.count == 2)
        #expect(problems[0].fix == .declarePrefix("skos", iri: "http://www.w3.org/2004/02/skos/core#"))
        #expect(problems[1].fix == nil)
        let edit = Editing.declarePrefix("skos", iri: "http://s#", in: text, language: .turtle)
        #expect(edit.replacement == "@prefix skos: <http://s#> .\n\n")
    }

    @Test func trigAndNQuads() {
        let trig = header + "ex:g { ex:a a ex:B . ex:c a ex:D } GRAPH <g> { } { ex:a a ex:B } ex:x a ex:Y ."
        #expect(Checker.problems(in: trig, language: .trig) == [])
        #expect(Checker.problems(in: "<s> <p> \"o\"@en <g> .\n_:a <p> <o> .", language: .ntriples) == [])
        #expect(Checker.problems(in: "<s> <p> <o>", language: .ntriples).count == 1)
    }

    @Test func sparqlPrefixes() {
        let text = "PREFIX ex: <http://x/>\nSELECT * { ?s ex:p owl:Thing }"
        #expect(Checker.problems(in: text, language: .sparql).map(\.message) == ["Prefix “owl:” is not declared"])
    }

    @Test func jsonAndXML() {
        #expect(Checker.problems(in: #"{"a": 1}"#, language: .json).isEmpty)
        #expect(Checker.problems(in: "{\"é\": 1,, }", language: .json).count == 1)
        #expect(Checker.problems(in: "<a><b/></a>", language: .xml).isEmpty)
        #expect(Checker.problems(in: "<a>\n<b></a>", language: .xml).count == 1)
    }
}

struct ImportLookupTests {
    private let code = "import sys\nfrom pathlib import Path\nfrom tools import check_site, other as renamed\nimport numpy as np, os.path\n\nresult = check_site(url)\n"

    @Test func findsWhatAnImportMeans() {
        typealias Target = ImportLookup.Target
        let line = "from tools import check_site, other as renamed  # reuse"
        #expect(ImportLookup.target(of: "tools", onLine: line, in: code) == Target(module: ["tools"], member: nil))
        #expect(ImportLookup.target(of: "check_site", onLine: line, in: code) == Target(module: ["tools"], member: "check_site"))
        #expect(ImportLookup.target(of: "check_site", onLine: "result = check_site(url)", in: code) == Target(module: ["tools"], member: "check_site"))
        #expect(ImportLookup.target(of: "renamed", onLine: "renamed()", in: code) == Target(module: ["tools"], member: "other"))
        #expect(ImportLookup.target(of: "np", onLine: "np.zeros(3)", in: code) == Target(module: ["numpy"], member: nil))
        #expect(ImportLookup.target(of: "path", onLine: "import numpy as np, os.path", in: code) == Target(module: ["os", "path"], member: nil))
        #expect(ImportLookup.target(of: "result", onLine: "result = check_site(url)", in: code) == nil)
        #expect(ImportLookup.target(of: "x", onLine: "from . import x", in: "from . import x") == nil)
    }

    @Test func findsTheFileAndLine() {
        let paths = ["learning/01-loop/tools.py", "learning/02-workflow/workflow.py", "docs/tools.md", "pkg/tools/__init__.py", "mytools.py"]
        #expect(ImportLookup.files(for: .init(module: ["tools"], member: "check_site"), among: paths) == ["learning/01-loop/tools.py", "pkg/tools/__init__.py"])
        #expect(ImportLookup.files(for: .init(module: ["pkg"], member: "tools"), among: paths) == ["pkg/tools/__init__.py"])
        let source = "import os\n\nLIMIT = 3\n\ndef helper():\n    def check_site(): pass\n\nasync def check_site(url):\n    pass\n"
        #expect(ImportLookup.line(of: "check_site", in: source) == 8)
        #expect(ImportLookup.line(of: "LIMIT", in: source) == 3)
        #expect(ImportLookup.line(of: "missing", in: source) == nil)
    }
}

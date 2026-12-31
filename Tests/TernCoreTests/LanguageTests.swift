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

struct PrefixTests {
    /// Types `text` up to the bar and returns the file as it is afterwards.
    private func declared(_ marked: String, _ language: Language = .turtle) -> String? {
        let ns = marked as NSString, caret = ns.range(of: "|").location
        let text = ns.replacingOccurrences(of: "|", with: "")
        let start = (text as NSString).substring(to: caret).lastIndex { $0.isWhitespace }.map { NSRange(...$0, in: text).length } ?? 0
        guard let edit = Prefixes.declarations(for: NSRange(location: start, length: caret - start), in: text, language: language) else { return nil }
        return (text as NSString).replacingCharacters(in: edit.range, with: edit.text)
    }

    private let rdfs = "@prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .\n"

    @Test func declaresWhatIsUsed() {
        #expect(declared("rdfs:|") == rdfs + "\nrdfs:")
        #expect(declared("@prefix ex: <http://e#> .\n\nex:a rdfs:| .") == "@prefix ex: <http://e#> .\n" + rdfs + "\nex:a rdfs: .")
        #expect(declared("SELECT * { ?s rdfs:| }", .sparql) == "PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#>\n\nSELECT * { ?s rdfs: }")
        // The comment a file starts with stays on top.
        #expect(declared("# My file\n\nex:a rdfs:|") == "# My file\n\n" + rdfs + "\nex:a rdfs:")
        // A declaration further down comes too late, and must not draw the new one there.
        #expect(declared("ex:a skos:| 1 .\n@prefix ex: <http://e#> .")?.hasPrefix("@prefix skos:") == true)
    }

    @Test(arguments: [
        "@prefix rdfs: <http://other#> .\nex:a rdfs:|", "@prefix a: <http://a#> . @prefix rdfs: <x> .\nrdfs:|", "ex:a nope:|", "# rdfs:|", "ex:a ex:p \"see rdfs:|\"",
        "ex:a ex:p \"\"\"\nsee rdfs:|\"\"\"", "<http://rdfs:|>", "@prefix rdfs:|",
    ])
    func leavesAlone(_ marked: String) { #expect(declared(marked) == nil) }

    @Test func commentedDeclarationsDoNotCount() {
        #expect(!Prefixes.isDeclared("rdfs", in: "# @prefix rdfs: <http://a#> ."))
        #expect(declared("rdfs:|", .ntriples) == nil)
    }

    @Test func pastedTextIsDeclaredTogether() throws {
        let text = "ex:a a owl:Class ; rdfs:label \"x\" ; rdfs:comment \"y\" ."
        let edit = try #require(Prefixes.declarations(for: NSRange(location: 0, length: text.utf16.count), in: text, language: .turtle))
        #expect(edit.text == "@prefix owl: <http://www.w3.org/2002/07/owl#> .\n" + rdfs + "\n")
    }

    @Test func endsDeclarations() {
        func ending(_ text: String, _ language: Language = .turtle) -> String? { Prefixes.ending(at: text.utf16.count, in: text, language: language) }
        #expect(ending("@prefix rdfs:") == " <http://www.w3.org/2000/01/rdf-schema#> .")
        #expect(ending("PREFIX rdfs:") == " <http://www.w3.org/2000/01/rdf-schema#>")
        #expect(ending("PREFIX rdfs:", .sparql) == " <http://www.w3.org/2000/01/rdf-schema#>")
        #expect(ending("@prefix mine:") == nil)
        #expect(Prefixes.ending(at: 13, in: "@prefix rdfs: <http://mine#> .", language: .turtle) == nil)
        #expect(Prefixes.isDeclaring(at: 10, in: "@prefix rd") && !Prefixes.isDeclaring(at: 4, in: "ex:a"))
    }
}

struct RDFGraphTests {
    private let header = "@prefix ex: <http://ex.org/> .\n@prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .\n"

    private func name(_ node: RDFGraph.Node) -> String { node.kind == .blank ? "[]" : node.label }
    private func links(_ graph: RDFGraph) -> Set<String> {
        Set(graph.edges.map { "\(name(graph.nodes[$0.from])) \($0.label) \(name(graph.nodes[$0.to]))" })
    }

    @Test func readsStatements() {
        let graph = RDFGraph(header + """
            ex:a a ex:Person ; rdfs:label "Ann"@en, "Anna" ; ex:knows ex:b, <http://ex.org/c> ; ex:likes ex:b .
            ex:b ex:address [ ex:city "Ghent" ] ; ex:age 4 .
            ex:c ex:list ( ex:a ex:b ) ; ex:none () ; ex:a\\,b true .
            """, language: .turtle)
        #expect(links(graph) == [
            "ex:a rdf:type ex:Person", "ex:a rdfs:label “Ann”@en", "ex:a rdfs:label “Anna”", "ex:a ex:knows ex:b", "ex:a ex:likes ex:b", "ex:a ex:knows ex:c",
            "ex:b ex:address []", "[] ex:city “Ghent”", "ex:b ex:age 4", "ex:c ex:list []", "[] rdf:first ex:a", "[] rdf:rest []", "[] rdf:first ex:b", "[] rdf:rest rdf:nil",
            "ex:c ex:none rdf:nil", "ex:c ex:a,b true",
        ])
        // One arrow for each statement, and one node for each name or value.
        #expect(graph.edges.count == 16 && graph.nodes.count == 13)
        #expect(graph.total == graph.nodes.count)
        #expect(graph.nodes.filter(\.isSchema).isEmpty)
    }

    /// The example of a simple ontology: every statement about a property is an arrow from that property.
    @Test func drawsSchemas() {
        let graph = RDFGraph(header + """
            ex:curry ex:basedOn ex:milk . ex:sebastian a ex:Allergic ; ex:eats ex:curry .
            ex:Allergic rdfs:subClassOf ex:Pitiable . ex:basedOn rdfs:domain ex:Thai ; rdfs:range ex:Nutty ; rdfs:subPropertyOf ex:hasIngredient .
            ex:hasIngredient a rdfs:ContainerMembershipProperty .
            """, language: .turtle)
        #expect(links(graph) == [
            "ex:curry ex:basedOn ex:milk", "ex:sebastian rdf:type ex:Allergic", "ex:sebastian ex:eats ex:curry", "ex:Allergic rdfs:subClassOf ex:Pitiable",
            "ex:basedOn rdfs:domain ex:Thai", "ex:basedOn rdfs:range ex:Nutty", "ex:basedOn rdfs:subPropertyOf ex:hasIngredient",
            "ex:hasIngredient rdf:type rdfs:ContainerMembershipProperty",
        ])
        #expect(Set(graph.nodes.filter(\.isSchema).map(\.label)) == ["ex:Allergic", "ex:Pitiable", "ex:basedOn", "ex:Thai", "ex:Nutty", "ex:hasIngredient", "rdfs:ContainerMembershipProperty"])
        #expect(graph.edges.filter(\.isSchema).count == 5 && graph.edges.filter(\.rises).count == 6)
    }

    @Test func namesValuesLikeTurtle() {
        let graph = RDFGraph(header + """
            @prefix xsd: <http://www.w3.org/2001/XMLSchema#> .
            ex:a ex:p "27"^^xsd:integer, "1999-08-16"^^xsd:date, "4", 4, 2.50, "Bedford"^^xsd:string, "Bedford", "x"^^<http://types.example.org/things/odd>, <http://www.example.org/staffid85740> .
            """, language: .turtle)
        #expect(graph.nodes.dropFirst().map(\.label) == [
            "“27”^^xsd:integer", "“1999-08-16”^^xsd:date", "“4”", "4", "2.50", "“Bedford”", "“x”^^\nhttp://types.example.org/things/\nodd", "http://www.example.org/\nstaffid85740",
        ])
    }

    @Test func hidesTypesAndValues() {
        let text = header + "ex:a a ex:P, ex:Q ; ex:p 1 ; ex:q ex:b ."
        let graph = RDFGraph(text, language: .turtle, showsTypes: false, showsValues: false)
        #expect(links(graph) == ["ex:a ex:q ex:b"])
        #expect(graph.nodes[0].types == ["ex:P", "ex:Q"])
    }

    /// Equal values are one node, as two films from “1999” share it. The same statement again adds nothing.
    @Test func sameValueIsOneNode() {
        let graph = RDFGraph(header + "ex:a ex:p 1 . ex:b ex:p 1 . ex:a ex:p 1 . ex:a ex:p \"1\" .", language: .turtle)
        #expect(graph.nodes.count == 4 && graph.edges.count == 3)
    }

    /// While a statement is being typed, the ones around it stay.
    @Test(arguments: ["ex:x ex:", "ex:x", "ex:x ex:p [ ex:q", "ex:x ex:p \"open", "] )"])
    func survivesMistakes(_ typed: String) {
        let graph = RDFGraph(header + "ex:a ex:p ex:b .\n\(typed) .\nex:c ex:p ex:d .", language: .turtle)
        #expect(links(graph).isSuperset(of: ["ex:a ex:p ex:b", "ex:c ex:p ex:d"]), "\(links(graph))")
    }

    @Test func readsTrigAndNQuads() {
        #expect(links(RDFGraph(header + "ex:g { ex:a ex:p ex:b } ex:c ex:p ex:d .", language: .trig)) == ["ex:a ex:p ex:b", "ex:c ex:p ex:d"])
        let quads = RDFGraph("<http://e/x/a> <http://e/x#p> \"o\\u00e9\" <http://e/g> .", language: .ntriples)
        #expect(links(quads) == ["http://e/x/a http://e/x#p “oé”"])
    }

    @Test func resolvesRelativeNames() {
        let graph = RDFGraph("@base <http://e.org/x/> . @prefix : <#> . <a> <p> :b . <http://e.org/x/a> <p> <http://é.org/b> .", language: .turtle)
        #expect(graph.nodes.map(\.detail) == ["http://e.org/x/a", "http://e.org/x/#b", "http://é.org/b"])
    }

    @Test func pointsAtTheDescription() throws {
        let text = header + "ex:a ex:p ex:b .\nex:b ex:p 1 ."
        let node = try #require(RDFGraph(text, language: .turtle).nodes.first { $0.label == "ex:b" })
        #expect(node.range == (text as NSString).range(of: "ex:b", options: .backwards))
    }

    @Test func bigFilesAreCut() {
        let text = header + (0..<900).map { "ex:n\($0) ex:p ex:n\($0 + 1) ." }.joined(separator: "\n")
        let graph = RDFGraph(text, language: .turtle, limit: 100)
        #expect(graph.nodes.count == 100 && graph.total == 901 && graph.edges.count == 99)
    }

    @Test func layoutKeepsBoxesApartAndKnownOnesInPlace() {
        let sizes = [CGSize](repeating: CGSize(width: 90, height: 28), count: 24)
        let edges = (1..<24).map { RDFLayout.Link(from: $0 / 3, to: $0, label: CGSize(width: 60, height: 12)) }
        let places = RDFLayout.places(sizes: sizes, edges: edges)
        for i in 0..<24 {
            for j in 0..<i { #expect(abs(places[i].x - places[j].x) >= 90 || abs(places[i].y - places[j].y) >= 28) }
        }
        #expect(places == RDFLayout.places(sizes: sizes, edges: edges))
        let known = Dictionary(uniqueKeysWithValues: (0..<23).map { ($0, places[$0]) })
        let after = RDFLayout.places(sizes: sizes, edges: edges, known: known)
        #expect(Array(after.prefix(23)) == Array(places.prefix(23)))
        #expect(RDFLayout.places(sizes: [], edges: []).isEmpty)
    }

    @Test func layoutRunsStraight() {
        // A lecturer with a type, a name and a course, which has a title and a type.
        let sizes = [CGSize](repeating: CGSize(width: 90, height: 28), count: 6), label = CGSize(width: 50, height: 12)
        let edges = [(0, 1), (0, 2), (0, 3), (3, 4), (3, 5)].map { RDFLayout.Link(from: $0.0, to: $0.1, label: label) }
        let places = RDFLayout.places(sizes: sizes, edges: edges)
        let areStraight = edges.allSatisfy { places[$0.from].x == places[$0.to].x || places[$0.from].y == places[$0.to].y }
        #expect(areStraight, "\(places)")
        // What is more general stands above.
        let classes = (1..<4).map { RDFLayout.Link(from: $0 - 1, to: $0, label: label, rises: true) }
        let tower = RDFLayout.places(sizes: Array(sizes.prefix(4)), edges: classes)
        #expect((1..<4).allSatisfy { tower[$0].y < tower[$0 - 1].y && tower[$0].x == tower[0].x }, "\(tower)")
        // A new node goes straight beside what it is linked to, and never on something else.
        let more = RDFLayout.places(sizes: sizes + [sizes[0]], edges: edges + [RDFLayout.Link(from: 6, to: 2, label: label)], known: Dictionary(uniqueKeysWithValues: places.enumerated().map { ($0, $1) }))
        #expect(more[6].x == more[2].x || more[6].y == more[2].y)
        #expect((0..<6).allSatisfy { abs(more[$0].x - more[6].x) >= 90 || abs(more[$0].y - more[6].y) >= 28 })
    }

    @Test func findsWhatALineRunsThrough() {
        let box = CGRect(x: 10, y: 10, width: 20, height: 10)
        #expect(RDFLayout.hits(box, CGPoint(x: 0, y: 15), CGPoint(x: 50, y: 15)) && RDFLayout.hits(box, CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 30)))
        #expect(!RDFLayout.hits(box, CGPoint(x: 0, y: 5), CGPoint(x: 50, y: 5)) && !RDFLayout.hits(box, CGPoint(x: 0, y: 15), CGPoint(x: 9, y: 15)))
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

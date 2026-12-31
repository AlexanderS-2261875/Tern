import Foundation

/// A syntax checker for Turtle, TriG, N-Triples and N-Quads. It reports the first syntax error,
/// plus every prefix that is used without being declared.
enum TurtleChecker {
    static let wellKnownPrefixes: [String: String] = [
        "rdf": "http://www.w3.org/1999/02/22-rdf-syntax-ns#",
        "rdfs": "http://www.w3.org/2000/01/rdf-schema#",
        "owl": "http://www.w3.org/2002/07/owl#",
        "xsd": "http://www.w3.org/2001/XMLSchema#",
        "skos": "http://www.w3.org/2004/02/skos/core#",
        "sh": "http://www.w3.org/ns/shacl#",
        "dct": "http://purl.org/dc/terms/",
        "dcterms": "http://purl.org/dc/terms/",
        "dc": "http://purl.org/dc/elements/1.1/",
        "dcat": "http://www.w3.org/ns/dcat#",
        "foaf": "http://xmlns.com/foaf/0.1/",
        "schema": "https://schema.org/",
        "prov": "http://www.w3.org/ns/prov#",
        "org": "http://www.w3.org/ns/org#",
        "time": "http://www.w3.org/2006/time#",
        "vann": "http://purl.org/vocab/vann/",
        "void": "http://rdfs.org/ns/void#",
        "geo": "http://www.opengis.net/ont/geosparql#",
        "sosa": "http://www.w3.org/ns/sosa/",
        "ssn": "http://www.w3.org/ns/ssn/",
        "qudt": "http://qudt.org/schema/qudt/",
        "wd": "http://www.wikidata.org/entity/",
        "wdt": "http://www.wikidata.org/prop/direct/",
        "dbo": "http://dbpedia.org/ontology/",
        "dbr": "http://dbpedia.org/resource/",
        "bibo": "http://purl.org/ontology/bibo/",
        "cc": "http://creativecommons.org/ns#",
        "doap": "http://usefulinc.com/ns/doap#",
        "ldp": "http://www.w3.org/ns/ldp#",
        "odrl": "http://www.w3.org/ns/odrl/2/",
        "qb": "http://purl.org/linked-data/cube#",
        "sioc": "http://rdfs.org/sioc/ns#",
        "swrl": "http://www.w3.org/2003/11/swrl#",
    ]

    enum Kind: Int {
        case space = 1, iri, string, langTag, datatype, blank, pname, atKeyword, number, word, punctuation, bad
    }

    struct Lexeme {
        let kind: Kind
        let range: NSRange
        let text: String
    }

    // Group order must match `Kind`.
    private static let lexer = try! NSRegularExpression(pattern: [
        #"\s++|#[^\n]*"#,
        #"<(?:[^\x00-\x20<>"{}|^`\\]++|\\[uU][0-9A-Fa-f]{4,8})*+>"#,
        #""""(?:[^"\\]++|\\[\s\S]|"(?!""))*+"""|'''(?:[^'\\]++|\\[\s\S]|'(?!''))*+'''|"(?!"")(?:[^"\\\n]++|\\.)*+"|'(?!'')(?:[^'\\\n]++|\\.)*+'"#,
        #"@(?!(?:prefix|base)\b)[A-Za-z]+(?:-[A-Za-z0-9]+)*(?:--(?:ltr|rtl))?"#,
        #"\^\^"#,
        #"_:[\p{L}\p{N}_](?:[\p{L}\p{N}_\-·]|\.(?=[\p{L}\p{N}_.\-]))*+"#,
        #"(?:\p{L}(?:[\p{L}\p{N}_\-·]|\.(?=[\p{L}\p{N}_.\-]*:))*+)?:(?:(?:[\p{L}\p{N}_:]|%[0-9A-Fa-f]{2}|\\[_~.\-!$&'()*+,;=/?#@%])(?:[\p{L}\p{N}_:\-·]|%[0-9A-Fa-f]{2}|\\[_~.\-!$&'()*+,;=/?#@%]|\.(?=[\p{L}\p{N}_:%\\.\-]))*+)?"#,
        #"@(?:prefix|base)\b"#,
        #"[+-]?(?:\d+\.\d*[eE][+-]?\d+|\.?\d+[eE][+-]?\d+|\d*\.\d+|\d+)"#,
        #"[A-Za-z]\w*"#,
        #"[.;,\[\](){}]"#,
        #"[\s\S]"#,
    ].map { "(\($0))" }.joined(separator: "|"))

    static func lex(_ text: String) -> [Lexeme] {
        let ns = text as NSString
        var result: [Lexeme] = []
        lexer.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let match else { return }
            for group in 2...12 where match.range(at: group).location != NSNotFound {
                result.append(Lexeme(kind: Kind(rawValue: group)!, range: match.range, text: ns.substring(with: match.range)))
                return
            }
        }
        return result
    }

    static func problems(in text: String, language: Language) -> [Problem] {
        var parser = Parser(tokens: lex(text), length: (text as NSString).length, language: language)
        return parser.run()
    }

    /// Every statement that can be read. One with a mistake in it is skipped from there on, so a graph stays whole while it is typed.
    static func statements(in text: String, language: Language) -> (statements: [Statement], prefixes: [String: String]) {
        var parser = Parser(tokens: lex(text), length: (text as NSString).length, language: language)
        parser.collects = true
        _ = parser.run()
        return (parser.statements, parser.prefixes)
    }

    struct Statement {
        let subject: RDFGraph.Term, predicate: RDFGraph.Term, object: RDFGraph.Term
        let subjectRange: NSRange, objectRange: NSRange
    }

    static func undeclaredPrefix(_ name: String, range: NSRange) -> Problem {
        Problem(.error, "Prefix “\(name):” is not declared", range: range,
                fix: wellKnownPrefixes[name].map { .declarePrefix(name, iri: $0) })
    }

    static func undeclaredPrefixes(inSPARQL text: String) -> [Problem] {
        let tokens = Highlighter.tokens(for: text, language: .sparql)
        let ns = text as NSString
        var declared: Set<String> = []
        var problems: [Problem] = []
        for (i, token) in tokens.enumerated() where token.kind == .prefix {
            let name = String(ns.substring(with: token.range).dropLast())
            if i > 0, tokens[i - 1].kind == .keyword,
               ns.substring(with: tokens[i - 1].range).lowercased() == "prefix" {
                declared.insert(name)
            } else if !declared.contains(name) {
                problems.append(undeclaredPrefix(name, range: token.range))
            }
        }
        return problems
    }

    private struct SyntaxError: Error {
        let message: String
        let range: NSRange
    }

    private struct Parser {
        let tokens: [Lexeme]
        let length: Int
        let language: Language
        var position = 0
        var depth = 0
        var declared: Set<String> = []
        var problems: [Problem] = []

        // Only for drawing the graph.
        var collects = false
        var statements: [Statement] = []
        var prefixes: [String: String] = [:]
        var base: String?
        var blanks = 0

        typealias Node = (term: RDFGraph.Term, range: NSRange)

        mutating func add(_ subject: Node, _ predicate: RDFGraph.Term, _ object: Node) {
            guard collects else { return }
            statements.append(Statement(subject: subject.term, predicate: predicate, object: object.term, subjectRange: subject.range, objectRange: object.range))
        }

        mutating func newBlank(_ range: NSRange) -> Node {
            blanks += 1
            // No label in a file can hold a space.
            return (.blank(" \(blanks)"), range)
        }

        func resolved(_ iri: String) -> String {
            // One with a scheme is whole already.
            guard let base, iri.prefixMatch(of: /[A-Za-z][A-Za-z0-9+.\-]*:/) == nil, let url = URL(string: iri, relativeTo: URL(string: base)) else { return iri }
            return url.absoluteString
        }

        func term(_ token: Lexeme) -> RDFGraph.Term {
            guard collects else { return .iri("") }
            switch token.kind {
            case .blank: return .blank(String(token.text.dropFirst(2)))
            case .pname:
                let name = String(token.text.prefix { $0 != ":" }), local = token.text.dropFirst(name.count + 1)
                guard let start = prefixes[name] else { return .iri(token.text) }
                return .iri(start + local.replacing(/\\(.)/) { $0.1 })
            default: return .iri(resolved(RDFText.unescaped(String(token.text.dropFirst().dropLast()))))
            }
        }

        init(tokens: [Lexeme], length: Int, language: Language) {
            self.tokens = tokens
            self.length = length
            self.language = language
        }

        var current: Lexeme? { position < tokens.count ? tokens[position] : nil }

        func isPunctuation(_ text: String) -> Bool {
            current?.kind == .punctuation && current?.text == text
        }

        func isWord(_ word: String) -> Bool {
            current?.kind == .word && current?.text.lowercased() == word
        }

        func failure(_ expected: String) -> SyntaxError {
            guard let token = current else {
                let end = tokens.last?.range ?? NSRange(location: 0, length: 0)
                return SyntaxError(message: "Expected \(expected) before the end of the file", range: end)
            }
            if token.kind == .bad {
                let message = switch token.text {
                case "\"", "'": "This string is never closed"
                case "<": "This IRI is not closed, or contains a space or an invalid character"
                default: "Unexpected character “\(token.text)”"
                }
                return SyntaxError(message: message, range: token.range)
            }
            // "Missing '.'" belongs at the end of the previous statement, not on the next one.
            if expected.contains("“.”"), position > 0 {
                return SyntaxError(message: "Expected \(expected) after this", range: tokens[position - 1].range)
            }
            return SyntaxError(message: "Expected \(expected), found “\(token.text.prefix(40))”", range: token.range)
        }

        mutating func expect(_ punctuation: String, _ description: String? = nil) throws {
            guard isPunctuation(punctuation) else { throw failure(description ?? "“\(punctuation)”") }
            position += 1
        }

        mutating func run() -> [Problem] {
            while current != nil {
                do {
                    try statement()
                } catch {
                    // Declarations after the error still count, so only judge what was parsed.
                    if let error = error as? SyntaxError { problems.append(Problem(.error, error.message, range: error.range)) }
                    guard collects else { break }
                    while current != nil, !isPunctuation(".") { position += 1 }
                    position += 1
                    depth = 0
                }
            }
            return problems
        }

        mutating func statement() throws {
            if language == .ntriples { return try line() }
            guard let token = current else { return }
            if token.kind == .atKeyword || isWord("prefix") || isWord("base") {
                return try directive(token)
            }
            if language == .trig {
                if isWord("graph") {
                    position += 1
                    try graphName()
                    return try graphBlock()
                }
                if isPunctuation("{") { return try graphBlock() }
                if position + 1 < tokens.count, tokens[position + 1].text == "{", tokens[position + 1].kind == .punctuation {
                    try graphName()
                    return try graphBlock()
                }
            }
            try triples()
            try expect(".", "“.”, “;” or “,”")
        }

        mutating func directive(_ token: Lexeme) throws {
            position += 1
            var declaring: String?
            if token.text.lowercased().hasSuffix("prefix") {
                guard let name = current, name.kind == .pname, name.text.hasSuffix(":") else {
                    throw failure("a prefix name such as “ex:”")
                }
                declaring = String(name.text.dropLast())
                declared.insert(String(name.text.dropLast()))
                position += 1
            }
            guard let iri = current, iri.kind == .iri else { throw failure("an IRI in angle brackets") }
            if collects, case .iri(let full) = term(iri) {
                if let declaring { prefixes[declaring] = full } else { base = full }
            }
            position += 1
            if token.kind == .atKeyword { try expect(".", "“.”") }
        }

        mutating func graphName() throws {
            guard let token = current, [.iri, .pname, .blank].contains(token.kind) else { throw failure("a graph name") }
            _ = use(token)
        }

        mutating func graphBlock() throws {
            try expect("{")
            while current != nil, !isPunctuation("}") {
                try triples()
                if isPunctuation("}") { break }
                try expect(".", "“.”, “;” or “,”")
            }
            try expect("}")
        }

        /// One N-Triples or N-Quads statement.
        mutating func line() throws {
            var parts: [Node] = []
            for (what, kinds) in [("a subject", [Kind.iri, .blank]), ("a predicate IRI", [.iri])] {
                guard let token = current, kinds.contains(token.kind) else { throw failure(what) }
                parts.append((term(token), token.range))
                position += 1
            }
            let object = try object()
            if let token = current, token.kind == .iri || token.kind == .blank { position += 1 }
            add(parts[0], parts[1].term, object)
            try expect(".", "“.”")
        }

        mutating func triples() throws {
            guard let token = current else { return }
            let subject: Node
            if isPunctuation("[") {
                let isEmpty = position + 1 < tokens.count && tokens[position + 1].text == "]"
                subject = try blankNodeProperties()
                if !isEmpty, isPunctuation(".") || isPunctuation("}") { return }
            } else if isPunctuation("(") {
                subject = try collection()
            } else if [.iri, .pname, .blank].contains(token.kind) {
                subject = use(token)
            } else {
                throw failure("a subject")
            }
            try predicateObjectList(of: subject)
        }

        mutating func predicateObjectList(of subject: Node) throws {
            while true {
                guard let token = current else { throw failure("a predicate") }
                let predicate: RDFGraph.Term
                if token.kind == .word, token.text == "a" {
                    position += 1
                    predicate = .iri(RDFGraph.type)
                } else if token.kind == .iri || token.kind == .pname {
                    predicate = use(token).term
                } else {
                    throw failure("a predicate")
                }
                add(subject, predicate, try object())
                while isPunctuation(",") {
                    position += 1
                    add(subject, predicate, try object())
                }
                guard isPunctuation(";") else { return }
                while isPunctuation(";") { position += 1 }
                if isPunctuation(".") || isPunctuation("]") || isPunctuation("}") { return }
            }
        }

        mutating func object() throws -> Node {
            guard let token = current else { throw failure("an object") }
            switch token.kind {
            case .iri, .pname, .blank:
                return use(token)
            case .number:
                position += 1
                let type = token.text.contains(/[eE]/) ? "double" : token.text.contains(".") ? "decimal" : "integer"
                return (.literal(token.text, note: RDFGraph.xsd + type), token.range)
            case .word where token.text == "true" || token.text == "false":
                position += 1
                return (.literal(token.text, note: RDFGraph.xsd + "boolean"), token.range)
            case .string:
                position += 1
                var note: String?
                if let tag = current, tag.kind == .langTag {
                    position += 1
                    note = tag.text
                } else if current?.kind == .datatype {
                    position += 1
                    guard let type = current, type.kind == .iri || type.kind == .pname else { throw failure("a datatype") }
                    // A text is a string whether that is written or not.
                    if case .iri(let full) = use(type).term, full != RDFGraph.xsd + "string" { note = full }
                }
                return (.literal(collects ? RDFText.content(of: token.text) : "", note: note), token.range)
            case .punctuation where token.text == "[":
                return try blankNodeProperties()
            case .punctuation where token.text == "(":
                return try collection()
            default:
                throw failure("an object")
            }
        }

        mutating func nested(_ body: (inout Parser) throws -> Node) throws -> Node {
            // Keep pathological nesting from overflowing the stack.
            guard depth < 200 else { throw failure("less deeply nested brackets") }
            depth += 1
            defer { depth -= 1 }
            return try body(&self)
        }

        mutating func blankNodeProperties() throws -> Node {
            try nested { parser in
                let node = parser.newBlank(parser.current?.range ?? NSRange(location: 0, length: 0))
                try parser.expect("[")
                if !parser.isPunctuation("]") { try parser.predicateObjectList(of: node) }
                try parser.expect("]", "“]” or “;”")
                return node
            }
        }

        mutating func collection() throws -> Node {
            try nested { parser in
                let start = parser.current?.range ?? NSRange(location: 0, length: 0)
                try parser.expect("(")
                guard !parser.isPunctuation(")") else {
                    parser.position += 1
                    return (.iri(RDFGraph.rdf + "nil"), start)
                }
                // Each member hangs on a blank node of its own, which points on to the rest.
                let rest = RDFGraph.Term.iri(RDFGraph.rdf + "rest")
                let node = parser.newBlank(start)
                var cell = node, isFirst = true
                while let token = parser.current, !parser.isPunctuation(")") {
                    if !isFirst {
                        let next = parser.newBlank(token.range)
                        parser.add(cell, rest, next)
                        cell = next
                    }
                    isFirst = false
                    parser.add(cell, .iri(RDFGraph.rdf + "first"), try parser.object())
                }
                if let end = parser.current { parser.add(cell, rest, (.iri(RDFGraph.rdf + "nil"), end.range)) }
                try parser.expect(")")
                return node
            }
        }

        mutating func use(_ token: Lexeme) -> Node {
            position += 1
            if token.kind == .pname {
                let name = String(token.text.prefix { $0 != ":" })
                if !declared.contains(name) {
                    problems.append(undeclaredPrefix(name, range: NSRange(location: token.range.location, length: name.utf16.count + 1)))
                }
            }
            return (term(token), token.range)
        }
    }
}

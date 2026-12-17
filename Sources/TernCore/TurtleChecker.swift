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
            do {
                while current != nil { try statement() }
            } catch let error as SyntaxError {
                problems.append(Problem(.error, error.message, range: error.range))
                // Declarations after the error still count, so only judge what was parsed.
            } catch {}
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
            if token.text.lowercased().hasSuffix("prefix") {
                guard let name = current, name.kind == .pname, name.text.hasSuffix(":") else {
                    throw failure("a prefix name such as “ex:”")
                }
                declared.insert(String(name.text.dropLast()))
                position += 1
            }
            guard current?.kind == .iri else { throw failure("an IRI in angle brackets") }
            position += 1
            if token.kind == .atKeyword { try expect(".", "“.”") }
        }

        mutating func graphName() throws {
            guard let token = current, [.iri, .pname, .blank].contains(token.kind) else { throw failure("a graph name") }
            use(token)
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
            for (what, kinds) in [("a subject", [Kind.iri, .blank]), ("a predicate IRI", [.iri])] {
                guard let token = current, kinds.contains(token.kind) else { throw failure(what) }
                position += 1
            }
            try object()
            if let token = current, token.kind == .iri || token.kind == .blank { position += 1 }
            try expect(".", "“.”")
        }

        mutating func triples() throws {
            guard let token = current else { return }
            if isPunctuation("[") {
                let isEmpty = position + 1 < tokens.count && tokens[position + 1].text == "]"
                try blankNodeProperties()
                if !isEmpty, isPunctuation(".") || isPunctuation("}") { return }
            } else if isPunctuation("(") {
                try collection()
            } else if [.iri, .pname, .blank].contains(token.kind) {
                use(token)
            } else {
                throw failure("a subject")
            }
            try predicateObjectList()
        }

        mutating func predicateObjectList() throws {
            while true {
                guard let token = current else { throw failure("a predicate") }
                if token.kind == .word, token.text == "a" {
                    position += 1
                } else if token.kind == .iri || token.kind == .pname {
                    use(token)
                } else {
                    throw failure("a predicate")
                }
                try object()
                while isPunctuation(",") {
                    position += 1
                    try object()
                }
                guard isPunctuation(";") else { return }
                while isPunctuation(";") { position += 1 }
                if isPunctuation(".") || isPunctuation("]") || isPunctuation("}") { return }
            }
        }

        mutating func object() throws {
            guard let token = current else { throw failure("an object") }
            switch token.kind {
            case .iri, .pname, .blank:
                use(token)
            case .number:
                position += 1
            case .word where token.text == "true" || token.text == "false":
                position += 1
            case .string:
                position += 1
                if current?.kind == .langTag {
                    position += 1
                } else if current?.kind == .datatype {
                    position += 1
                    guard let type = current, type.kind == .iri || type.kind == .pname else { throw failure("a datatype") }
                    use(type)
                }
            case .punctuation where token.text == "[":
                try blankNodeProperties()
            case .punctuation where token.text == "(":
                try collection()
            default:
                throw failure("an object")
            }
        }

        mutating func nested(_ body: (inout Parser) throws -> Void) throws {
            // Keep pathological nesting from overflowing the stack.
            guard depth < 200 else { throw failure("less deeply nested brackets") }
            depth += 1
            defer { depth -= 1 }
            try body(&self)
        }

        mutating func blankNodeProperties() throws {
            try nested { parser in
                try parser.expect("[")
                if !parser.isPunctuation("]") { try parser.predicateObjectList() }
                try parser.expect("]", "“]” or “;”")
            }
        }

        mutating func collection() throws {
            try nested { parser in
                try parser.expect("(")
                while parser.current != nil, !parser.isPunctuation(")") { try parser.object() }
                try parser.expect(")")
            }
        }

        mutating func use(_ token: Lexeme) {
            position += 1
            guard token.kind == .pname else { return }
            let name = String(token.text.prefix { $0 != ":" })
            if !declared.contains(name) {
                problems.append(undeclaredPrefix(name, range: NSRange(location: token.range.location, length: name.utf16.count + 1)))
            }
        }
    }
}

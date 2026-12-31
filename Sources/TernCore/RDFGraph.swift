import Foundation

/// The statements of an RDF file as a graph: every resource, blank node and literal is one node,
/// and every statement is one arrow from its subject to its object.
public struct RDFGraph: Sendable, Equatable {
    static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    static let rdfs = "http://www.w3.org/2000/01/rdf-schema#"
    static let owl = "http://www.w3.org/2002/07/owl#"
    static let xsd = "http://www.w3.org/2001/XMLSchema#"
    static let type = rdf + "type"

    public enum Term: Hashable, Sendable {
        case iri(String)
        case blank(String)
        /// `note` is the language tag or the IRI of the datatype. A plain text has none.
        case literal(String, note: String?)
    }

    public enum Kind: Sendable { case resource, blank, literal }

    public struct Node: Sendable, Equatable, Identifiable {
        public let id: Term
        public var kind: Kind
        /// Empty for a blank node, which has no name.
        public var label: String
        /// The whole IRI, or the whole text of a value.
        public var detail: String
        /// Classes and properties that the file describes, as opposed to the things it describes with them.
        public var isSchema = false
        /// The names of its types, for when types are not drawn as nodes.
        public var types: [String] = []
        /// Where the file describes it, or else first mentions it.
        public var range: NSRange
    }

    public struct Edge: Sendable, Equatable {
        public var from: Int
        public var to: Int
        public var label: String
        /// Says something about a class or a property.
        public var isSchema: Bool
        /// Leads to something more general, which belongs above.
        public var rises: Bool
    }

    public var nodes: [Node] = []
    public var edges: [Edge] = []
    /// How many nodes the file has. Beyond `limit` they are not all drawn.
    public var total = 0

    public init() {}

    /// Whether a file in this language can be drawn.
    public static func reads(_ language: Language) -> Bool { [.turtle, .trig, .ntriples].contains(language) }

    public init(_ text: String, language: Language, showsTypes: Bool = true, showsValues: Bool = true, limit: Int = 400) {
        let (statements, prefixes) = TurtleChecker.statements(in: text, language: language)
        let names = Names(prefixes, in: text as NSString, language), schema = Self.schema(statements)
        var places: [Term: Int] = [:], described: Set<Int> = [], seen: Set<[Term]> = []

        func place(_ term: Term, _ range: NSRange, isSubject: Bool) -> Int? {
            if let known = places[term] {
                if isSubject, known < nodes.count, described.insert(known).inserted { nodes[known].range = range }
                return known < nodes.count ? known : nil
            }
            places[term] = total
            total += 1
            guard nodes.count < limit else { return nil }
            if isSubject { described.insert(nodes.count) }
            var node = names.node(term, range)
            node.isSchema = schema.contains(term)
            nodes.append(node)
            return nodes.count - 1
        }

        // A graph is a set: a statement that is made twice counts once.
        for statement in statements where seen.insert([statement.subject, statement.predicate, statement.object]).inserted {
            let isType = statement.predicate == .iri(Self.type)
            var isValue = false
            if case .literal = statement.object { isValue = true }
            let from = place(statement.subject, statement.subjectRange, isSubject: true)
            if isType, !showsTypes {
                if let from { nodes[from].types.append(names.label(statement.object)) }
                continue
            }
            if isValue, !showsValues { continue }
            // Counted also when there is no room for it.
            let object = place(statement.object, statement.objectRange, isSubject: false)
            guard let from, let to = object else { continue }
            edges.append(Edge(from: from, to: to, label: names.label(statement.predicate), isSchema: nodes[from].isSchema,
                              rises: nodes[to].isSchema && (isType || nodes[from].isSchema)))
        }
    }

    /// Everything that is described as a class or a property.
    private static func schema(_ statements: [TurtleChecker.Statement]) -> Set<Term> {
        let links = Set((["subClassOf", "subPropertyOf", "domain", "range"].map { rdfs + $0 }
            + ["equivalentClass", "disjointWith", "equivalentProperty", "inverseOf"].map { owl + $0 }).map(Term.iri))
        let kinds = Set((["Class", "Datatype", "ContainerMembershipProperty"].map { rdfs + $0 } + [rdf + "Property"]
            + ["Class", "Restriction", "ObjectProperty", "DatatypeProperty", "AnnotationProperty", "FunctionalProperty", "InverseFunctionalProperty",
               "TransitiveProperty", "SymmetricProperty"].map { owl + $0 }).map(Term.iri))
        var found: Set<Term> = []
        for statement in statements {
            if links.contains(statement.predicate) { found.formUnion([statement.subject, statement.object]) }
            if statement.predicate == .iri(type), kinds.contains(statement.object) { found.formUnion([statement.subject, statement.object]) }
        }
        // What a class is an instance of is on that level too.
        for statement in statements where statement.predicate == .iri(type) && found.contains(statement.subject) { found.insert(statement.object) }
        return found
    }

    /// Writes names the short way the file itself does, and values the way Turtle does.
    private struct Names {
        private let prefixes: [(name: String, iri: String)]
        private let text: NSString

        init(_ prefixes: [String: String], in text: NSString, _ language: Language) {
            var prefixes = prefixes.filter { !$0.value.isEmpty }
            // “a”, lists and numbers use these without the file having to declare them. N-Triples has no short names at all.
            if language != .ntriples {
                for (name, iri) in [("rdf", RDFGraph.rdf), ("xsd", RDFGraph.xsd)] where prefixes[name] == nil && !prefixes.values.contains(iri) { prefixes[name] = iri }
            }
            // The longest match says most.
            self.prefixes = prefixes.map { ($0.key, $0.value) }.sorted { ($0.iri.count, $1.name) > ($1.iri.count, $0.name) }
            self.text = text
        }

        func label(_ term: Term) -> String {
            switch term {
            case .iri(let iri):
                for prefix in prefixes where iri.hasPrefix(prefix.iri) { return prefix.name + ":" + iri.dropFirst(prefix.iri.count) }
                // A long one goes over two lines, broken before its last part.
                guard iri.count > 32, let slash = iri.dropLast().lastIndex(of: "/"), iri[..<slash].contains("://") else { return iri }
                return iri[...slash] + "\n" + iri[iri.index(after: slash)...]
            case .blank: return ""
            case .literal(let text, let note):
                let line = "“" + text.split(whereSeparator: \.isWhitespace).joined(separator: " ") + "”"
                guard let note else { return line }
                if note.hasPrefix("@") { return line + note }
                let type = label(.iri(note))
                return line + "^^" + (type.contains("://") ? "\n" : "") + type
            }
        }

        func node(_ term: Term, _ range: NSRange) -> Node {
            switch term {
            case .iri(let iri): return Node(id: term, kind: .resource, label: label(term), detail: iri, range: range)
            case .blank(let name): return Node(id: term, kind: .blank, label: "", detail: name.hasPrefix(" ") ? "Blank node" : "Blank node _:" + name, range: range)
            case .literal(let value, let note):
                // Numbers, true and false stand in the file without quotes.
                let isBare = !["\"", "'"].contains(text.substring(with: NSRange(location: range.location, length: 1)))
                let detail = value + (note.map { $0.hasPrefix("@") ? "\n" + $0 : "\n" + label(.iri($0)).replacing("\n", with: "") } ?? "")
                return Node(id: term, kind: .literal, label: isBare ? value : label(term), detail: detail, range: range)
            }
        }
    }
}

enum RDFText {
    /// What a quoted string says, without its quotes.
    static func content(of literal: String) -> String {
        let quotes = literal.hasPrefix("\"\"\"") || literal.hasPrefix("'''") ? 3 : 1
        return unescaped(String(literal.dropFirst(quotes).dropLast(quotes)))
    }

    static func unescaped(_ text: String) -> String {
        guard text.contains("\\") else { return text }
        return text.replacing(/\\(?:u([0-9A-Fa-f]{4})|U([0-9A-Fa-f]{8})|(.))/) { match -> String in
            if let hex = match.1 ?? match.2 { return UInt32(hex, radix: 16).flatMap(Unicode.Scalar.init).map { String($0) } ?? String(match.0) }
            switch match.3 {
            case "n": return "\n"
            case "t": return "\t"
            case "r": return "\r"
            case "b", "f": return " "
            default: return match.3.map(String.init) ?? ""
            }
        }
    }
}

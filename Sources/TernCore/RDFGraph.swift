import Foundation

/// The statements of an RDF file as things and the links between them, ready to be drawn.
public struct RDFGraph: Sendable, Equatable {
    static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    static let type = rdf + "type"

    public enum Term: Hashable, Sendable {
        case iri(String)
        case blank(String)
        /// A collection such as `( 1 2 3 )`. It is drawn as one thing with numbered links, not as the chain RDF makes of it.
        case list(Int)
        /// `note` is the language tag or the IRI of the datatype.
        case literal(String, note: String?)
    }

    public enum Kind: Sendable { case resource, type, blank, literal }

    /// Two resources with the same name are one node; a value belongs to the thing it describes.
    public struct ID: Hashable, Sendable {
        let term: Term
        let owner: [Term]
    }

    public struct Node: Sendable, Equatable, Identifiable {
        public let id: ID
        public var kind: Kind
        public var label: String
        /// The whole IRI, or the whole text of a value.
        public var detail: String
        /// The names of its types, for when types are not drawn as nodes.
        public var types: [String] = []
        /// Where the file describes it, or else first mentions it.
        public var range: NSRange
    }

    public struct Edge: Sendable, Equatable {
        public var from: Int
        public var to: Int
        /// Several statements between the same two things share a line.
        public var labels: [String]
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
        let names = Names(prefixes)
        var places: [ID: Int] = [:], described: Set<Int> = [], links: [[Int]: Int] = [:], seen: Set<[Term]> = []

        func place(_ term: Term, _ range: NSRange, isSubject: Bool, owner: [Term] = []) -> Int? {
            let id = ID(term: term, owner: owner)
            if let known = places[id] {
                if isSubject, known < nodes.count, described.insert(known).inserted { nodes[known].range = range }
                return known < nodes.count ? known : nil
            }
            places[id] = total
            total += 1
            guard nodes.count < limit else { return nil }
            if isSubject { described.insert(nodes.count) }
            nodes.append(names.node(id, range))
            return nodes.count - 1
        }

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
            let object = place(statement.object, statement.objectRange, isSubject: false, owner: isValue ? [statement.subject, statement.predicate] : [])
            guard let from, let to = object else { continue }
            if isType, nodes[to].kind == .resource { nodes[to].kind = .type }
            let label = isType ? "a" : names.label(statement.predicate)
            if let link = links[[from, to]] {
                edges[link].labels.append(label)
            } else {
                links[[from, to]] = edges.count
                edges.append(Edge(from: from, to: to, labels: [label]))
            }
        }
    }

    /// Writes IRIs the short way the file itself does.
    private struct Names {
        private let prefixes: [(name: String, iri: String)]

        init(_ prefixes: [String: String]) {
            // The longest match says most.
            self.prefixes = prefixes.filter { !$0.value.isEmpty }.map { ($0.key, $0.value) }.sorted { ($0.iri.count, $1.name) > ($1.iri.count, $0.name) }
        }

        func label(_ term: Term) -> String {
            switch term {
            case .iri(let iri):
                for prefix in prefixes where iri.hasPrefix(prefix.iri) { return prefix.name + ":" + iri.dropFirst(prefix.iri.count) }
                guard iri.contains("://") else { return iri }
                let parts = iri.split(separator: /[\/#]/)
                return parts.count > 2 ? "…" + parts.last! : iri
            case .blank(let name): return name.hasPrefix(" ") ? "[ ]" : "_:" + name
            case .list: return "( )"
            case .literal(let text, let note):
                let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return line + (note.flatMap { $0.hasPrefix("@") ? " " + $0 : nil } ?? "")
            }
        }

        func node(_ id: ID, _ range: NSRange) -> Node {
            var kind = Kind.blank, detail = label(id.term)
            switch id.term {
            case .iri(let iri): (kind, detail) = (.resource, iri)
            case .literal(let text, let note): (kind, detail) = (.literal, text + (note.map { $0.hasPrefix("@") ? "\n" + $0 : "\n" + label(.iri($0)) } ?? ""))
            case .blank, .list: detail = id.term.isList ? "A list" : "A node without a name"
            }
            return Node(id: id, kind: kind, label: label(id.term), detail: detail, range: range)
        }
    }
}

private extension RDFGraph.Term {
    var isList: Bool { if case .list = self { true } else { false } }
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

/// Finds a place for every node: linked ones near each other, the others apart, and no two on top of each other.
public enum RDFLayout {
    public typealias Link = (from: Int, to: Int, length: Double)

    /// `known` are the places of nodes that were there before. They stay, so that the picture does not jump while the file is edited.
    public static func places(sizes: [CGSize], edges: [Link], known: [Int: CGPoint] = [:]) -> [CGPoint] {
        guard known.isEmpty else { return added(sizes, edges, known) }
        // Each part that hangs together gets a picture of its own, and then they are put side by side.
        var places = [CGPoint](repeating: .zero, count: sizes.count)
        var parts: [(nodes: [Int], places: [CGPoint], box: CGRect)] = []
        for (nodes, links) in split(sizes.count, edges) {
            let found = settle(nodes.map { sizes[$0] }, links, start: nodes.indices.map(spiral))
            let box = zip(nodes, found).reduce(CGRect.null) { box, node in
                let size = sizes[node.0]
                return box.union(CGRect(x: node.1.x - size.width / 2, y: node.1.y - size.height / 2, width: size.width, height: size.height))
            }
            parts.append((nodes, found, box.insetBy(dx: -30, dy: -30)))
        }
        // The biggest first, in rows about as wide as all of it is high.
        parts.sort { ($0.box.height, $1.nodes[0]) > ($1.box.height, $0.nodes[0]) }
        let width = max(parts.map(\.box.width).max() ?? 0, parts.reduce(0) { $0 + $1.box.width * $1.box.height }.squareRoot() * 1.1)
        var x = 0.0, y = 0.0, row = 0.0
        for part in parts {
            if x > 0, x + part.box.width > width { (x, y, row) = (0, y + row, 0) }
            for (node, place) in zip(part.nodes, part.places) { places[node] = CGPoint(x: place.x - part.box.minX + x, y: place.y - part.box.minY + y) }
            x += part.box.width
            row = max(row, part.box.height)
        }
        return places
    }

    private static func spiral(_ i: Int) -> CGPoint {
        let angle = Double(i) * 2.399963, radius = 90 * Double(i + 1).squareRoot()
        return CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
    }

    /// The parts of a graph that are not linked to each other, with their links renumbered.
    private static func split(_ count: Int, _ edges: [Link]) -> [(nodes: [Int], links: [Link])] {
        var root = Array(0..<count)
        func find(_ i: Int) -> Int {
            var i = i
            while root[i] != i {
                root[i] = root[root[i]]
                i = root[i]
            }
            return i
        }
        for edge in edges {
            let a = find(edge.from), b = find(edge.to)
            root[max(a, b)] = min(a, b)
        }
        var part: [Int: Int] = [:], parts: [(nodes: [Int], links: [Link])] = [], index = [Int](repeating: 0, count: count)
        for i in 0..<count {
            let top = find(i)
            if part[top] == nil {
                part[top] = parts.count
                parts.append(([], []))
            }
            index[i] = parts[part[top]!].nodes.count
            parts[part[top]!].nodes.append(i)
        }
        for edge in edges { parts[part[find(edge.from)]!].links.append((index[edge.from], index[edge.to], edge.length)) }
        return parts
    }

    /// Puts new nodes beside what they are linked to, or else below everything.
    private static func added(_ sizes: [CGSize], _ edges: [Link], _ known: [Int: CGPoint]) -> [CGPoint] {
        var neighbors = [[Int]](repeating: [], count: sizes.count)
        for edge in edges where edge.from != edge.to {
            neighbors[edge.from].append(edge.to)
            neighbors[edge.to].append(edge.from)
        }
        var places = [CGPoint?](repeating: nil, count: sizes.count)
        for (i, place) in known where i < sizes.count { places[i] = place }
        let bottom = known.values.map(\.y).max() ?? 0, left = known.values.map(\.x).min() ?? 0
        var loose = 0.0
        for i in sizes.indices where places[i] == nil {
            let angle = Double(i) * 2.399963
            if let near = neighbors[i].lazy.compactMap({ places[$0] }).first {
                places[i] = CGPoint(x: near.x + cos(angle) * 110, y: near.y + sin(angle) * 110)
            } else {
                places[i] = CGPoint(x: left + loose, y: bottom + 90)
                loose += 160
            }
        }
        return settle(sizes, edges, start: places.map { $0 ?? .zero }, fixed: Set(known.keys))
    }

    /// Lets linked nodes pull and all nodes push until they come to rest.
    private static func settle(_ sizes: [CGSize], _ edges: [Link], start: [CGPoint], fixed: Set<Int> = []) -> [CGPoint] {
        let count = sizes.count
        var x = start.map { Double($0.x) }, y = start.map { Double($0.y) }
        let isFree = (0..<count).map { !fixed.contains($0) }
        let isUpdate = !fixed.isEmpty
        let rounds = !isFree.contains(true) ? 0 : isUpdate ? 100 : count > 200 ? 200 : 400
        let push = 110.0 * 110
        var moveX = x, moveY = y
        for round in 0..<rounds {
            for i in 0..<count { (moveX[i], moveY[i]) = isUpdate ? (0, 0) : (-x[i] * 0.02, -y[i] * 0.03) }
            for i in 0..<count {
                for j in (i + 1)..<max(count, i + 1) {
                    var dx = x[i] - x[j], dy = y[i] - y[j]
                    if dx == 0, dy == 0 { (dx, dy) = (0.1 * Double(i + 1), 0.1) }
                    let force = push / (dx * dx + dy * dy)
                    moveX[i] += dx * force
                    moveY[i] += dy * force
                    moveX[j] -= dx * force
                    moveY[j] -= dy * force
                }
            }
            for edge in edges where edge.from != edge.to {
                let dx = x[edge.from] - x[edge.to], dy = y[edge.from] - y[edge.to]
                let square = dx * dx + dy * dy, distance = max(1, square.squareRoot())
                // Text runs sideways, so a link needs its full length only in that direction. Shorter than that it hardly pulls.
                let rest = (edge.length * abs(dx) + 100 * abs(dy)) / distance
                let force = distance > rest ? distance / edge.length : push * distance / (rest * rest * rest)
                moveX[edge.from] -= dx * force
                moveY[edge.from] -= dy * force
                moveX[edge.to] += dx * force
                moveY[edge.to] += dy * force
                // A node on somebody else's link would hide what is written on it.
                guard square > 1, round > rounds / 3 else { continue }
                for i in 0..<count where i != edge.from && i != edge.to {
                    let along = ((x[i] - x[edge.to]) * dx + (y[i] - y[edge.to]) * dy) / square
                    guard along > 0.05, along < 0.95 else { continue }
                    let awayX = x[i] - x[edge.to] - dx * along, awayY = y[i] - y[edge.to] - dy * along
                    let distance = max(1, (awayX * awayX + awayY * awayY).squareRoot())
                    guard distance < 50 else { continue }
                    let strength = (50 - distance) * 6 / distance
                    moveX[i] += awayX * strength
                    moveY[i] += awayY * strength
                }
            }
            let limit = (isUpdate ? 30.0 : 90) * (1 - Double(round) / Double(rounds)) + 0.5
            for i in 0..<count where isFree[i] {
                let length = (moveX[i] * moveX[i] + moveY[i] * moveY[i]).squareRoot()
                guard length > 0 else { continue }
                let step = min(length, limit) / length
                x[i] += moveX[i] * step
                y[i] += moveY[i] * step
            }
        }
        separate(&x, &y, sizes)
        return (0..<count).map { CGPoint(x: x[$0], y: y[$0]) }
    }

    /// Pushes boxes that overlap apart, along the side that needs the least.
    private static func separate(_ x: inout [Double], _ y: inout [Double], _ sizes: [CGSize]) {
        let count = sizes.count
        for _ in 0..<120 {
            var moved = false
            for i in 0..<count {
                for j in (i + 1)..<max(count, i + 1) {
                    let dx = x[j] - x[i], dy = y[j] - y[i]
                    let overX = (sizes[i].width + sizes[j].width) / 2 + 16 - abs(dx)
                    let overY = (sizes[i].height + sizes[j].height) / 2 + 16 - abs(dy)
                    guard overX > 0.01, overY > 0.01 else { continue }
                    moved = true
                    if overX < overY {
                        let half = overX / 2 * (dx < 0 ? -1 : 1)
                        x[i] -= half
                        x[j] += half
                    } else {
                        let half = overY / 2 * (dy < 0 ? -1 : 1)
                        y[i] -= half
                        y[j] += half
                    }
                }
            }
            if !moved { return }
        }
    }
}

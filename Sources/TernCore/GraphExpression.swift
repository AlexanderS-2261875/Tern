import Foundation

public struct GraphError: Error, Equatable, Sendable {
    public var message: String
    /// Names that would make the formula work once they have a value.
    public var missing: [String] = []

    init(_ message: String, missing: [String] = []) { (self.message, self.missing) = (message, missing) }
}

/// A formula as Python would read it, with a few habits of handwritten maths allowed: `2x`, `x^2` and `n!`.
public indirect enum GraphExpression: Equatable, Sendable {
    public enum Operator: Sendable { case add, subtract, multiply, divide, floorDivide, modulo, power }
    public enum Comparison: String, Sendable { case less = "<", lessEqual = "<=", greater = ">", greaterEqual = ">=", equal = "==", notEqual = "!=" }

    case number(Double)
    case name(String)
    case call(String, [GraphExpression])
    case negate(GraphExpression)
    case binary(Operator, GraphExpression, GraphExpression)
    /// Chained like in Python: 0 < x < 2.
    case compare([GraphExpression], [Comparison])
    case both(GraphExpression, GraphExpression)
    case either(GraphExpression, GraphExpression)
    case not(GraphExpression)
    /// `a if condition else b`. Without the else there is nothing to draw where the condition fails.
    case choice(GraphExpression, GraphExpression, GraphExpression?)
    case tuple([GraphExpression])
    case list([GraphExpression])
    /// `body for name in values`
    case each(GraphExpression, String, GraphExpression)

    /// The names a formula needs from outside.
    public var freeNames: Set<String> {
        switch self {
        case .number: []
        case .name(let name): [name]
        case .call("integral", let a) where a.count == 4:
            a[0].freeNames.subtracting(a[1].freeNames).union(a[2].freeNames).union(a[3].freeNames)
        case .call(_, let items), .tuple(let items), .list(let items), .compare(let items, _): items.reduce(into: []) { $0.formUnion($1.freeNames) }
        case .negate(let a), .not(let a): a.freeNames
        case .binary(_, let a, let b), .both(let a, let b), .either(let a, let b): a.freeNames.union(b.freeNames)
        case .choice(let a, let b, let c): a.freeNames.union(b.freeNames).union(c?.freeNames ?? [])
        case .each(let body, let name, let values): body.freeNames.subtracting([name]).union(values.freeNames)
        }
    }

    /// Puts formulas in the place of names.
    func replacing(_ values: [String: GraphExpression]) -> GraphExpression {
        func go(_ e: GraphExpression) -> GraphExpression { e.replacing(values) }
        switch self {
        case .number: return self
        case .name(let name): return values[name] ?? self
        case .call(let name, let a): return .call(name, a.map(go))
        case .negate(let a): return .negate(go(a))
        case .binary(let op, let a, let b): return .binary(op, go(a), go(b))
        case .compare(let a, let ops): return .compare(a.map(go), ops)
        case .both(let a, let b): return .both(go(a), go(b))
        case .either(let a, let b): return .either(go(a), go(b))
        case .not(let a): return .not(go(a))
        case .choice(let a, let b, let c): return .choice(go(a), go(b), c.map(go))
        case .tuple(let a): return .tuple(a.map(go))
        case .list(let a): return .list(a.map(go))
        case .each(let body, let name, let list): return .each(body.replacing(values.filter { $0.key != name }), name, go(list))
        }
    }
}

/// One line of a graph: an expression, or two with `=` between them, and the `for` parts behind it.
public struct GraphStatement: Equatable, Sendable {
    public struct Clause: Equatable, Sendable {
        public var name: String
        public var values: GraphExpression
    }
    public var left: GraphExpression?
    public var right: GraphExpression
    public var clauses: [Clause] = []

    /// Returns nil for a line with nothing but a comment or space.
    public init?(_ text: String, functions: Set<String> = []) throws {
        var parser = try GraphParser(text, functions: functions)
        guard !parser.isAtEnd else { return nil }
        self = try parser.statement()
    }

    init(left: GraphExpression?, right: GraphExpression, clauses: [Clause]) {
        (self.left, self.right, self.clauses) = (left, right, clauses)
    }
}

struct GraphParser {
    private enum Token: Equatable { case number(Double), name(String), word(String), symbol(String) }

    private static let keywords: Set<String> = ["for", "in", "if", "else", "and", "or", "not"]
    private static let single: [Character: String] = [
        "×": "*", "·": "*", "⋅": "*", "÷": "/", "−": "-", "≤": "<=", "≥": ">=", "≠": "!=",
    ]
    private static let letters: [Character: String] = [
        "π": "pi", "θ": "theta", "τ": "tau", "∞": "inf", "√": "sqrt", "α": "alpha", "β": "beta", "γ": "gamma", "δ": "delta", "ε": "epsilon",
        "λ": "lam", "μ": "mu", "ν": "nu", "ρ": "rho", "σ": "sigma", "φ": "phi", "ω": "omega", "Σ": "sum", "∫": "integral",
    ]
    private static let powers: [Character: Double] = ["²": 2, "³": 3]

    private var tokens: [Token] = []
    private var place = 0
    private var depth = 0
    private let functions: Set<String>

    init(_ text: String, functions: Set<String>) throws {
        self.functions = functions.union(GraphLibrary.functionNames)
        var rest = Substring(text)
        func isWord(_ c: Character) -> Bool { c == "_" || (c.isASCII && (c.isLetter || c.isNumber)) }
        while let c = rest.first {
            if c.isWhitespace { rest.removeFirst(); continue }
            if c == "#" { break }
            if c.isASCII, c.isNumber || (c == "." && rest.dropFirst().first.map { $0.isASCII && $0.isNumber } == true) {
                let match = rest.prefixMatch(of: /(\d[\d_]*)?(\.\d*)?([eE][+\-]?\d+)?/)!.output.0
                guard let value = Double(match.replacing("_", with: "")) else { throw GraphError("“\(match)” is not a number") }
                tokens.append(.number(value))
                rest = rest[match.endIndex...]
            } else if isWord(c) {
                var word = String(rest.prefix(while: isWord))
                rest = rest.dropFirst(word.count)
                // Pasted from Python, a function may come with its module.
                if ["math", "np", "numpy"].contains(word), rest.first == "." {
                    let name = String(rest.dropFirst().prefix(while: isWord))
                    if !name.isEmpty { (word, rest) = (name, rest.dropFirst(name.count + 1)) }
                }
                tokens.append(Self.keywords.contains(word) ? .word(word) : .name(GraphLibrary.aliases[word] ?? word))
            } else if let name = Self.letters[c] {
                tokens.append(.name(name))
                rest.removeFirst()
            } else if let power = Self.powers[c] {
                tokens += [.symbol("**"), .number(power)]
                rest.removeFirst()
            } else if let symbol = Self.single[c] {
                tokens.append(.symbol(symbol))
                rest.removeFirst()
            } else if let symbol = ["**", "//", "<=", ">=", "==", "!="].first(where: rest.hasPrefix) {
                tokens.append(.symbol(symbol))
                rest = rest.dropFirst(2)
            } else if "+-*/%^()[],=<>!".contains(c) {
                tokens.append(.symbol(c == "^" ? "**" : String(c)))
                rest.removeFirst()
            } else {
                throw GraphError("“\(c)” does not belong in a formula")
            }
        }
    }

    var isAtEnd: Bool { place >= tokens.count }
    private var next: Token? { isAtEnd ? nil : tokens[place] }

    private mutating func take(_ symbol: String) -> Bool {
        guard next == .symbol(symbol) || next == .word(symbol) else { return false }
        place += 1
        return true
    }

    private mutating func need(_ symbol: String) throws {
        if !take(symbol) { throw GraphError(isAtEnd ? "Add “\(symbol)”" : "“\(symbol)” is missing before “\(shown)”") }
    }

    private var shown: String {
        switch next {
        case .number(let value): GraphNumber.text(value)
        case .name(let text), .word(let text), .symbol(let text): text
        case nil: ""
        }
    }

    mutating func statement() throws -> GraphStatement {
        var left: GraphExpression?
        var right = try expression()
        if take("=") { (left, right) = (right, try expression()) }
        let (body, clauses) = try clauses(for: right)
        guard isAtEnd else { throw GraphError(next == .symbol("=") ? "Only one “=” fits in a formula" : "“\(shown)” is not expected here") }
        // [body for n in values] says the same as without the brackets.
        if clauses.isEmpty, left == nil || left == .name("y"), case .list(let items) = body, items.count == 1, case .each = items[0] {
            var (inner, found) = (items[0], [GraphStatement.Clause]())
            while case .each(let body, let name, let values) = inner {
                found.append(.init(name: name, values: values))
                inner = body
            }
            return GraphStatement(left: left, right: inner, clauses: found.reversed())
        }
        return GraphStatement(left: left, right: body, clauses: clauses)
    }

    /// `for n in values if condition`, any number of times.
    private mutating func clauses(for body: GraphExpression) throws -> (GraphExpression, [GraphStatement.Clause]) {
        var (body, found) = (body, [GraphStatement.Clause]())
        while take("for") {
            guard case .name(let name) = next else { throw GraphError("Name what changes: for x in range(10)") }
            place += 1
            try need("in")
            found.append(.init(name: name, values: try disjunction()))
            while take("if") { body = .choice(body, try disjunction(), nil) }
        }
        return (body, found)
    }

    private mutating func expression() throws -> GraphExpression {
        depth += 1
        defer { depth -= 1 }
        guard depth < 60 else { throw GraphError("Too many parentheses") }
        let value = try disjunction()
        guard take("if") else { return value }
        let condition = try disjunction()
        return .choice(value, condition, take("else") ? try expression() : nil)
    }

    private mutating func disjunction() throws -> GraphExpression {
        var a = try conjunction()
        while take("or") { a = .either(a, try conjunction()) }
        return a
    }

    private mutating func conjunction() throws -> GraphExpression {
        var a = try comparison()
        while take("and") { a = .both(a, try comparison()) }
        return a
    }

    private mutating func comparison() throws -> GraphExpression {
        if take("not") { return .not(try comparison()) }
        var (items, operators) = ([try sum()], [GraphExpression.Comparison]())
        while case .symbol(let symbol) = next, let op = GraphExpression.Comparison(rawValue: symbol) {
            place += 1
            operators.append(op)
            items.append(try sum())
        }
        return operators.isEmpty ? items[0] : .compare(items, operators)
    }

    private mutating func sum() throws -> GraphExpression {
        var a = try product()
        while true {
            if take("+") { a = .binary(.add, a, try product()) } else if take("-") { a = .binary(.subtract, a, try product()) } else { return a }
        }
    }

    private mutating func product() throws -> GraphExpression {
        var a = try factor()
        while true {
            if take("*") { a = .binary(.multiply, a, try factor()) }
            else if take("/") { a = .binary(.divide, a, try factor()) }
            else if take("//") { a = .binary(.floorDivide, a, try factor()) }
            else if take("%") { a = .binary(.modulo, a, try factor()) }
            else if case .name = next { a = .binary(.multiply, a, try factor()) }
            else if next == .symbol("(") { a = .binary(.multiply, a, try factor()) }
            else { return a }
        }
    }

    private mutating func factor() throws -> GraphExpression {
        depth += 1
        defer { depth -= 1 }
        guard depth < 60 else { throw GraphError("This formula is nested too deeply") }
        if take("-") { return .negate(try factor()) }
        if take("+") { return try factor() }
        var base = try atom()
        while take("!") { base = .call("factorial", [base]) }
        return take("**") ? .binary(.power, base, try factor()) : base
    }

    private mutating func atom() throws -> GraphExpression {
        guard let token = next else { throw GraphError("The formula is not finished") }
        place += 1
        switch token {
        case .number(let value): return .number(value)
        case .name(let name):
            guard functions.contains(name), take("(") else { return .name(name) }
            return .call(name, try items(until: ")").items)
        case .symbol("("):
            let (items, hasComma) = try items(until: ")")
            guard !items.isEmpty else { throw GraphError("The parentheses are empty") }
            return items.count == 1 && !hasComma ? items[0] : .tuple(items)
        case .symbol("["): return .list(try items(until: "]").items)
        case .word(let text), .symbol(let text):
            place -= 1
            throw GraphError("Something is missing before “\(text)”")
        }
    }

    private mutating func items(until close: String) throws -> (items: [GraphExpression], hasComma: Bool) {
        var (items, hasComma) = ([GraphExpression](), false)
        while !take(close) {
            if !items.isEmpty {
                if isAtEnd { throw GraphError("Add “\(close)”") }
                try need(",")
                hasComma = true
                if take(close) { break }
            }
            let (body, clauses) = try clauses(for: try expression())
            // The first `for` is the outermost.
            items.append(clauses.reversed().reduce(body) { .each($0, $1.name, $1.values) })
        }
        return (items, hasComma)
    }
}

public enum GraphNumber {
    /// Short, and without the noise of binary fractions.
    public static func text(_ value: Double, digits: Int = 10) -> String {
        if value.isNaN { return "undefined" }
        if value.isInfinite { return value < 0 ? "-inf" : "inf" }
        if value == 0 { return "0" }
        return String(format: "%.\(digits)g", value).replacing(/e([+-])0*(\d+)/) { "e\($0.output.1 == "-" ? "-" : "")\($0.output.2)" }
    }
}

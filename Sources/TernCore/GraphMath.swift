import Foundation

/// A formula laid out the way it is written by hand. The app draws it, and `latex` says the same as text.
public indirect enum GraphMath: Equatable, Sendable {
    /// A letter or digit; variables lean over.
    case symbol(String, latex: String, isItalic: Bool)
    /// With space on both sides: =, +, ≤
    case relation(String, latex: String)
    case row([GraphMath])
    case fraction(GraphMath, GraphMath)
    case script(GraphMath, sub: GraphMath?, sup: GraphMath?)
    case root(GraphMath, degree: String?)
    case fenced(String, GraphMath, String)
    /// ∑, ∏ and ∫ with what stands under and above them.
    case big(String, latex: String, below: GraphMath, above: GraphMath)
    /// A value and its condition on each line, behind one brace.
    case cases([[GraphMath]])
    /// In parts of the letter size.
    case space(Double)

    public var latex: String {
        switch self {
        case .symbol(_, let latex, _): latex
        case .relation(_, let latex): " \(latex) "
        case .row(let items): items.map(\.latex).reduce(into: "") { result, next in
            // \pi x, not \pix
            if let last = result.last, last.isLetter, next.first?.isLetter == true, result.wholeMatch(of: /(?s).*\\[A-Za-z]+/) != nil { result += " " }
            result += next
        }
        case .fraction(let a, let b): "\\frac{\(a.latex)}{\(b.latex)}"
        case .script(let base, let sub, let sup): "\(base.latex)\(sub.map { "_{\($0.latex)}" } ?? "")\(sup.map { "^{\($0.latex)}" } ?? "")"
        case .root(let a, let degree): "\\sqrt\(degree.map { "[\($0)]" } ?? ""){\(a.latex)}"
        case .fenced(let open, let a, let close): "\\left\(Self.fence(open))\(a.latex)\\right\(Self.fence(close))"
        case .big(_, let latex, let below, let above): "\(latex)_{\(below.latex)}^{\(above.latex)} "
        case .cases(let rows): "\\begin{cases}\(rows.map { $0.map(\.latex).joined(separator: " & ") }.joined(separator: " \\\\ "))\\end{cases}"
        case .space: "\\,"
        }
    }

    private static func fence(_ text: String) -> String {
        ["{": "\\{", "}": "\\}", "⌊": "\\lfloor ", "⌋": "\\rfloor ", "⌈": "\\lceil ", "⌉": "\\rceil "][text] ?? text
    }

    static func upright(_ text: String) -> GraphMath { .symbol(text, latex: "\\operatorname{\(text.replacing("_", with: "\\_"))}", isItalic: false) }
    static func words(_ text: String) -> GraphMath { .symbol(text, latex: "\\text{\(text)}", isItalic: false) }
    static func plain(_ text: String) -> GraphMath { .symbol(text, latex: text, isItalic: false) }

    /// Whether it opens or ends with a digit, so that 2·3 is not written as 23.
    fileprivate var startsWithDigit: Bool {
        switch self {
        case .symbol(let text, _, _): text.first?.isNumber == true || text.first == "−"
        case .row(let items): items.first?.startsWithDigit ?? false
        case .script(let base, _, _): base.startsWithDigit
        case .fraction(let a, _): a.startsWithDigit
        default: false
        }
    }
    fileprivate var isNumber: Bool { if case .symbol(let text, _, _) = self { text.first?.isNumber == true } else { false } }
    fileprivate var endsWithDigit: Bool {
        if case .row(let items) = self { return items.last?.endsWithDigit ?? false }
        return isNumber
    }
}

struct GraphTypesetter {
    var definitions = GraphDefinitions()

    private enum Level: Int { case choice, logic, comparison, sum, product, sign, power, atom }

    static let greek: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "zeta": "ζ", "eta": "η", "theta": "θ", "kappa": "κ", "lam": "λ",
        "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "rho": "ρ", "sigma": "σ", "tau": "τ", "phi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Sigma": "Σ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
    ]

    // MARK: Lines

    func math(_ statement: GraphStatement) -> GraphMath {
        var items: [GraphMath] = []
        if let left = statement.left { items = [math(left), .relation("=", latex: "=")] }
        if statement.left != nil, case .name(let name)? = statement.left, GraphDefinitions.coordinates.contains(name), statement.clauses.isEmpty,
           definitions.domains[name] == statement.right {
            return membership(name, statement.right)
        }
        items.append(math(statement.right, .choice))
        for clause in statement.clauses { items += [.plain(","), .space(0.8), membership(clause.name, clause.values)] }
        return .row(items)
    }

    /// x ∈ {0, 2, …, 8}
    private func membership(_ name: String, _ values: GraphExpression) -> GraphMath {
        .row([self.name(name), .relation("∈", latex: "\\in"), set(values)])
    }

    private func separated(_ items: [GraphMath]) -> GraphMath {
        .row(items.enumerated().flatMap { $0 == 0 ? [$1] : [.plain(","), .space(0.2), $1] })
    }

    private func set(_ e: GraphExpression) -> GraphMath {
        let dots = GraphMath.symbol("…", latex: "\\ldots", isItalic: false)
        switch e {
        case .tuple(let ends) where ends.count == 2: return .fenced("[", separated(ends.map { math($0) }), "]")
        case .call("range", let a) where (1...3).contains(a.count):
            let numbers = a.compactMap(Self.number)
            if numbers.count == a.count {
                let values = GraphCompiler.range(a.count == 1 ? 0 : numbers[0], a.count == 1 ? numbers[0] : numbers[1], a.count == 3 ? numbers[2] : 1)
                let shown = values.map { number($0) }
                return .fenced("{", separated(values.count <= 5 ? shown : [shown[0], shown[1], dots, shown.last!]), "}")
            }
            let start = a.count == 1 ? .number(0) : a[0], step = a.count == 3 ? a[2] : .number(1)
            let last = step == .number(1) ? math(Self.before(a.count == 1 ? a[0] : a[1])) : math(a[1])
            return .fenced("{", separated([math(start), math(Self.simplify(.binary(.add, start, step))), dots, last]), step == .number(1) ? "}" : ")")
        case .call("linspace", let a) where a.count == 2 || a.count == 3:
            return .row([.fenced("[", separated(a.prefix(2).map { math($0) }), "]"), .space(0.4), .words("in "), a.count == 3 ? math(a[2], .atom) : number(50), .words(" steps")])
        case .list(let items) where !items.contains(where: { if case .each = $0 { true } else { false } }):
            return .fenced("{", separated(items.map { math($0) }), "}")
        default: return math(e)
        }
    }

    private static func number(_ e: GraphExpression) -> Double? {
        switch e {
        case .number(let value): value
        case .negate(let a): number(a).map { -$0 }
        default: nil
        }
    }

    /// The last value of a range that stops before `e`.
    private static func before(_ e: GraphExpression) -> GraphExpression {
        if case .number(let value) = e { return .number(value.rounded(.up) - 1) }
        if case .binary(.add, let a, .number(1)) = e { return a }
        return .binary(.subtract, e, .number(1))
    }

    // MARK: Formulas

    private func number(_ value: Double) -> GraphMath {
        let text = GraphNumber.text(value).replacing("-", with: "−")
        guard let split = text.firstIndex(of: "e") else { return .symbol(text, latex: text.replacing("−", with: "-"), isItalic: false) }
        let (digits, power) = (String(text[..<split]), String(text[text.index(after: split)...]))
        let ten = GraphMath.script(.plain("10"), sub: nil, sup: .symbol(power, latex: power.replacing("−", with: "-"), isItalic: false))
        return .row([.symbol(digits, latex: digits.replacing("−", with: "-"), isItalic: false), .symbol("·", latex: "\\cdot ", isItalic: false), ten])
    }

    func name(_ name: String) -> GraphMath {
        if let symbol = Self.greek[name] { return .symbol(symbol, latex: name == "lam" ? "\\lambda" : "\\\(name)", isItalic: symbol != "π" && symbol.lowercased() == symbol) }
        if name == "inf" { return .symbol("∞", latex: "\\infty", isItalic: false) }
        if name.count == 1 { return .symbol(name, latex: name, isItalic: true) }
        // x1 and x_max carry the rest below the line.
        if let match = name.wholeMatch(of: /([A-Za-z]+?)_?(\d+)/) ?? name.wholeMatch(of: /([A-Za-z]+)_(\w+)/) {
            let sub = String(match.output.2)
            return .script(self.name(String(match.output.1)), sub: sub.count == 1 && !sub.first!.isNumber ? self.name(sub) : sub.first!.isNumber ? .plain(sub) : .words(sub), sup: nil)
        }
        return .symbol(name, latex: "\\mathit{\(name)}", isItalic: true)
    }

    func math(_ e: GraphExpression) -> GraphMath { math(e, .choice) }

    private func math(_ e: GraphExpression, _ needed: Level) -> GraphMath {
        let (result, level) = parts(e)
        return level.rawValue < needed.rawValue ? .fenced("(", result, ")") : result
    }

    private func parts(_ e: GraphExpression) -> (GraphMath, Level) {
        switch e {
        case .number(let value): return (number(value), value < 0 ? .sign : .atom)
        case .name(let name): return (self.name(name), .atom)
        case .negate(let a): return (.row([.symbol("−", latex: "-", isItalic: false), math(a, .product)]), .sum)
        case .binary(let op, let a, let b): return binary(op, a, b)
        case .compare(let items, let operators):
            let symbols: [GraphExpression.Comparison: (String, String)] = [.less: ("<", "<"), .lessEqual: ("≤", "\\le"), .greater: (">", ">"), .greaterEqual: ("≥", "\\ge"), .equal: ("=", "="), .notEqual: ("≠", "\\ne")]
            var row = [math(items[0], .sum)]
            for (op, item) in zip(operators, items.dropFirst()) { row += [.relation(symbols[op]!.0, latex: symbols[op]!.1), math(item, .sum)] }
            return (.row(row), .comparison)
        case .both(let a, let b): return (.row([math(a, .comparison), .words(" and "), math(b, .comparison)]), .logic)
        case .either(let a, let b): return (.row([math(a, .comparison), .words(" or "), math(b, .comparison)]), .logic)
        case .not(let a): return (.row([.words("not "), math(a, .atom)]), .logic)
        case .choice: return choice(e)
        case .tuple(let items): return (.fenced("(", separated(items.map { math($0) }), ")"), .atom)
        case .list(let items): return (.fenced("[", separated(items.map { math($0) }), "]"), .atom)
        case .each(let body, let name, let values): return (.row([math(body, .sum), .words(" for "), membership(name, values)]), .choice)
        case .call(let name, let arguments): return call(name, arguments)
        }
    }

    private func choice(_ e: GraphExpression) -> (GraphMath, Level) {
        var (rows, rest) = ([[GraphMath]](), e)
        while case .choice(let value, let condition, let otherwise) = rest {
            // One condition needs no brace.
            if rows.isEmpty, otherwise == nil { return (.row([math(value, .sum), .words("  if "), math(condition)]), .choice) }
            rows.append([math(value), .row([.words("if "), math(condition)])])
            guard let otherwise else { return (.cases(rows), .atom) }
            rest = otherwise
        }
        rows.append([math(rest), .words("otherwise")])
        return (.cases(rows), .atom)
    }

    private func binary(_ op: GraphExpression.Operator, _ a: GraphExpression, _ b: GraphExpression) -> (GraphMath, Level) {
        switch op {
        case .add:
            // Nothing follows a sum sign at the end, so it needs no parentheses there.
            var last = Level.product
            if case .call(let name, _) = b, ["sum", "prod", "integral"].contains(name) { last = .sum }
            return (.row([math(a, .sum), .relation("+", latex: "+"), math(b, last)]), .sum)
        case .subtract: return (.row([math(a, .sum), .relation("−", latex: "-"), math(b, .product)]), .sum)
        case .multiply:
            let (left, right) = (math(a, .product), math(b, .product))
            let needsDot = right.startsWithDigit && (left.endsWithDigit || !isFraction(right)) || (isFraction(left) && isFraction(right) && right.startsWithDigit)
            let dot = GraphMath.symbol("·", latex: " \\cdot ", isItalic: false)
            return (.row(needsDot ? [left, .space(0.15), dot, .space(0.15), right] : [left, .space(isBare(left) && isBare(right) ? 0.06 : 0.14), right]), .product)
        case .divide:
            // The minus goes before the line, not on top of it.
            if case .negate(let a) = a { return (.row([.symbol("−", latex: "-", isItalic: false), .fraction(math(a), math(b))]), .sum) }
            return (.fraction(math(a), math(b)), .product)
        case .floorDivide: return (.fenced("⌊", .fraction(math(a), math(b)), "⌋"), .atom)
        case .modulo: return (.row([math(a, .product), .words(" mod "), math(b, .sign)]), .sum)
        case .power:
            if b == .binary(.divide, .number(1), .number(2)) || b == .number(0.5) { return (.root(math(a), degree: nil), .atom) }
            // sin²(x)
            if case .call(let name, let arguments) = a, definitions.functions[name] == nil, Self.named[name] != nil, case .number(let n) = b, n > 0, arguments.count == 1 {
                return (.row([.script(Self.named[name]!, sub: nil, sup: math(b)), .fenced("(", math(arguments[0]), ")")]), .atom)
            }
            return (.script(math(a, .atom), sub: nil, sup: math(b)), .power)
        }
    }

    private func isFraction(_ m: GraphMath) -> Bool {
        if case .fraction = m { return true }
        if case .row(let items) = m { return items.count > 1 && items.contains { isFraction($0) } && isFraction(items[0]) }
        return false
    }

    private func isBare(_ m: GraphMath) -> Bool {
        switch m {
        case .symbol: true
        case .script(let base, _, _): isBare(base)
        default: false
        }
    }

    /// Functions that keep their name when written out.
    private static let named: [String: GraphMath] = {
        func known(_ text: String) -> GraphMath { .symbol(text, latex: "\\\(text)", isItalic: false) }
        func inverse(_ text: String) -> GraphMath { .script(known(text), sub: nil, sup: .symbol("−1", latex: "-1", isItalic: false)) }
        var found = Dictionary(uniqueKeysWithValues: ["sin", "cos", "tan", "sinh", "cosh", "tanh", "sec", "csc", "cot"].map { ($0, known($0)) })
        found["log"] = known("ln")
        return found
    }()

    private static let scripted: [String: GraphMath] = {
        func known(_ text: String) -> GraphMath { .symbol(text, latex: "\\\(text)", isItalic: false) }
        var found: [String: GraphMath] = [:]
        for name in ["sin", "cos", "tan", "sinh", "cosh", "tanh"] { found["a" + name] = .script(known(name), sub: nil, sup: .symbol("−1", latex: "-1", isItalic: false)) }
        found["log10"] = .script(known("log"), sub: .plain("10"), sup: nil)
        found["log2"] = .script(known("log"), sub: .plain("2"), sup: nil)
        found["j0"] = .script(.symbol("J", latex: "J", isItalic: true), sub: .plain("0"), sup: nil)
        found["j1"] = .script(.symbol("J", latex: "J", isItalic: true), sub: .plain("1"), sup: nil)
        found["gamma"] = .symbol("Γ", latex: "\\Gamma", isItalic: false)
        found["min"] = known("min")
        found["max"] = known("max")
        return found
    }()

    private func call(_ name: String, _ arguments: [GraphExpression]) -> (GraphMath, Level) {
        func applied(_ head: GraphMath) -> (GraphMath, Level) { (.row([head, .fenced("(", separated(arguments.map { math($0) }), ")")]), .atom) }
        // A function of the user's own keeps its name; what it means is on its own line.
        if definitions.functions[name] != nil { return applied(self.name(name)) }
        if let formula = GraphLibrary.formulas[name], let values = try? GraphCompiler.filled(name, arguments) {
            return parts(Self.simplify(formula.body.replacing(Dictionary(zip(formula.names, values)) { $1 })))
        }
        if let head = Self.named[name], arguments.count == 1 { return applied(head) }
        switch (name, arguments.count) {
        case ("exp", 1): return (.script(.symbol("e", latex: "e", isItalic: true), sub: nil, sup: math(arguments[0])), .power)
        case ("sqrt", 1): return (.root(math(arguments[0]), degree: nil), .atom)
        case ("cbrt", 1): return (.root(math(arguments[0]), degree: "3"), .atom)
        case ("abs", 1): return (.fenced("|", math(arguments[0]), "|"), .atom)
        case ("floor", 1): return (.fenced("⌊", math(arguments[0]), "⌋"), .atom)
        case ("ceil", 1): return (.fenced("⌈", math(arguments[0]), "⌉"), .atom)
        case ("factorial", 1): return (.row([math(arguments[0], .atom), .plain("!")]), .power)
        case ("pow", 2): return binary(.power, arguments[0], arguments[1])
        case ("log", 2): return (.row([.script(.symbol("log", latex: "\\log", isItalic: false), sub: math(arguments[1]), sup: nil), .fenced("(", math(arguments[0]), ")")]), .atom)
        case ("hypot", 2): return (.root(math(.binary(.add, .binary(.power, arguments[0], .number(2)), .binary(.power, arguments[1], .number(2)))), degree: nil), .atom)
        case ("diff", 2):
            let d = GraphMath.symbol("d", latex: "d", isItalic: true)
            return (.row([.fraction(d, .row([d, math(arguments[1])])), .space(0.15), math(arguments[0], .power)]), .product)
        case ("integral", 4):
            return (.row([.big("∫", latex: "\\int", below: math(arguments[2]), above: math(arguments[3])), math(arguments[0], .product), .space(0.2),
                          .symbol("d", latex: "\\,d", isItalic: true), math(arguments[1])]), .sum)
        case ("sum", 1), ("prod", 1):
            guard case .each(let body, let variable, let values) = arguments[0] else { break }
            let (symbol, latex) = name == "sum" ? ("∑", "\\sum") : ("∏", "\\prod")
            // The usual limits when it counts by one, otherwise the set.
            if case .call("range", let a) = values, a.count < 3, !a.isEmpty {
                let start = a.count == 1 ? .number(0) : a[0]
                let below = GraphMath.row([self.name(variable), .plain("="), math(start)])
                return (.row([.big(symbol, latex: latex, below: below, above: math(Self.simplify(Self.before(a[a.count - 1])))), math(body, .product)]), .sum)
            }
            return (.row([.big(symbol, latex: latex, below: membership(variable, values), above: .row([])), math(body, .product)]), .sum)
        default: break
        }
        return applied(Self.scripted[name] ?? .upright(name))
    }

    /// Drops what adds nothing once numbers are filled in, such as x − 0 and 1·x.
    static func simplify(_ e: GraphExpression) -> GraphExpression {
        switch e {
        case .binary(let op, let a, let b):
            let (a, b) = (simplify(a), simplify(b))
            switch (op, a, b) {
            case (.add, let a, .number(0)), (.subtract, let a, .number(0)), (.multiply, let a, .number(1)), (.divide, let a, .number(1)), (.power, let a, .number(1)): return a
            case (.add, .number(0), let b), (.multiply, .number(1), let b): return b
            case (.power, .number(1), _): return .number(1)
            case (.add, .number(let x), .number(let y)): return .number(x + y)
            case (.multiply, .number(0), _), (.multiply, _, .number(0)): return .number(0)
            default: return .binary(op, a, b)
            }
        case .negate(let a): return .negate(simplify(a))
        case .call(let name, let a): return .call(name, a.map(simplify))
        case .choice(let a, let b, let c): return .choice(simplify(a), simplify(b), c.map(simplify))
        case .each(let body, let name, let values): return .each(simplify(body), name, simplify(values))
        case .compare(let a, let ops): return .compare(a.map(simplify), ops)
        default: return e
        }
    }
}

extension GraphLibrary.Entry {
    public var math: GraphMath? {
        (try? GraphStatement(shows, functions: ["f"])).map {
            var definitions = GraphDefinitions()
            definitions.functions["f"] = (["x"], .name("x"))
            return GraphTypesetter(definitions: definitions).math($0)
        }
    }
}

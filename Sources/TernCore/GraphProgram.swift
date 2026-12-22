import Foundation

/// A formula made ready to be worked out thousands of times: closures over a small block of numbers.
public struct GraphProgram: Sendable {
    typealias Body = @Sendable (UnsafeMutablePointer<Double>) -> Double

    let slots: Int
    let body: Body

    /// How many rounds of sums and integrals a drawing may take, so that a sum inside a sum cannot go on for hours.
    static let budget = 40_000_000.0
    /// The slot that counts down what is left of it.
    static let left = 2

    /// Gives a function of the first two slots that keeps its memory between calls. Not to be shared between threads.
    public func evaluator() -> (Double, Double) -> Double {
        let memory = Memory(slots)
        let body = body
        return { a, b in
            memory.pointer[0] = a
            memory.pointer[1] = b
            return body(memory.pointer)
        }
    }

    private final class Memory {
        let pointer: UnsafeMutablePointer<Double>
        init(_ count: Int) {
            pointer = .allocate(capacity: count)
            pointer.initialize(repeating: 0, count: count)
            pointer[GraphProgram.left] = GraphProgram.budget
        }
        deinit { pointer.deallocate() }
    }
}

/// What the lines of a graph define for each other.
struct GraphDefinitions: Sendable {
    var values: [String: GraphExpression] = [:]
    var functions: [String: (names: [String], body: GraphExpression)] = [:]
    /// What x, t or theta runs over, when a line such as `x = range(10)` says so.
    var domains: [String: GraphExpression] = [:]

    static let coordinates: Set<String> = ["x", "y", "r", "theta", "t"]

    func isList(_ e: GraphExpression, depth: Int = 0) -> Bool {
        switch e {
        case .list: true
        case .call(let name, _): functions[name] == nil && GraphLibrary.listNames.contains(name)
        case .name(let name): depth < 20 && values[name].map { isList($0, depth: depth + 1) } == true
        default: false
        }
    }

    func missing(in e: GraphExpression, except known: Set<String>) -> [String] {
        e.freeNames.filter { !known.contains($0) && values[$0] == nil && GraphLibrary.constants[$0] == nil }.sorted()
    }
}

/// Turns formulas into programs. Names get a slot, a constant, or the formula they stand for.
struct GraphCompiler {
    typealias Body = GraphProgram.Body
    typealias ListBody = @Sendable (UnsafeMutablePointer<Double>) -> [Double]

    let definitions: GraphDefinitions
    /// Which element of each list-valued name this program is for.
    var picks: [String: Double] = [:]
    /// The list that runs along the horizontal axis: its name reads the first slot, wherever it is used.
    var axis: String?
    /// Lists met without a pick: the formula is drawn once for each of their values.
    private(set) var lists: [String: [Double]] = [:]
    private var bound: [String: Int] = [:]
    private var slots = 3
    private var expanding: [String] = []
    private var nodes = 0
    /// Whether anything compiled since it was last cleared reads a slot.
    private var readsSlot = false

    init(_ definitions: GraphDefinitions, picks: [String: Double] = [:]) { (self.definitions, self.picks) = (definitions, picks) }

    /// The first two names get the slots an evaluator fills in.
    mutating func program(_ e: GraphExpression, over names: [String], also extra: [String: Double] = [:]) throws -> GraphProgram {
        (bound, slots) = ([:], 3)
        for (index, name) in names.enumerated() { bound[name] = index }
        var given: [(Int, Double)] = []
        for (name, value) in extra { given.append((bind(name), value)) }
        let body = try compile(e)
        guard !given.isEmpty else { return GraphProgram(slots: slots, body: body) }
        let fixed = given
        return GraphProgram(slots: slots) { memory in
            for (slot, value) in fixed { memory[slot] = value }
            return body(memory)
        }
    }

    mutating func constant(_ e: GraphExpression) throws -> Double {
        let program = try program(e, over: [])
        return try withMemory(program.slots, program.body)
    }

    mutating func constantList(_ e: GraphExpression) throws -> [Double] {
        (bound, slots) = ([:], 3)
        let body = try compileList(e)
        return try withMemory(slots, body)
    }

    private func withMemory<T>(_ count: Int, _ body: (UnsafeMutablePointer<Double>) -> T) throws -> T {
        let memory = UnsafeMutablePointer<Double>.allocate(capacity: count)
        memory.initialize(repeating: 0, count: count)
        defer { memory.deallocate() }
        // This is worked out while typing, so it has to be quick.
        memory[GraphProgram.left] = 2_000_000
        let result = body(memory)
        guard memory[GraphProgram.left] >= 0 else { throw GraphError("This takes too long to work out") }
        return result
    }

    private mutating func bind(_ name: String) -> Int {
        bound[name] = slots
        slots += 1
        return slots - 1
    }

    /// Compiles with only these names in reach, as inside a function of its own.
    private mutating func inside<T>(_ definition: String, _ names: [String: Int], _ work: (inout GraphCompiler) throws -> T) throws -> T {
        guard !expanding.contains(definition) else { throw GraphError("\(definition) is defined by itself") }
        let outer = bound
        bound = names
        expanding.append(definition)
        defer {
            bound = outer
            expanding.removeLast()
        }
        return try work(&self)
    }

    private mutating func compile(_ e: GraphExpression) throws -> Body {
        nodes += 1
        guard nodes < 20_000 else { throw GraphError("This formula grows too large") }
        switch e {
        case .number(let value): return { _ in value }
        case .name(let name): return try compile(name: name)
        case .negate(let a):
            let a = try compile(a)
            return { -a($0) }
        case .binary(let op, let a, let b): return try compile(op, a, b)
        case .compare(let items, let operators):
            let parts = try items.map { try compile($0) }
            return { memory in
                var left = parts[0](memory)
                for (i, op) in operators.enumerated() {
                    let right = parts[i + 1](memory)
                    let holds = switch op {
                    case .less: left < right
                    case .lessEqual: left <= right
                    case .greater: left > right
                    case .greaterEqual: left >= right
                    case .equal: left == right
                    case .notEqual: left != right
                    }
                    if !holds { return 0 }
                    left = right
                }
                return 1
            }
        case .both(let a, let b):
            let (a, b) = (try compile(a), try compile(b))
            return { a($0) != 0 && b($0) != 0 ? 1 : 0 }
        case .either(let a, let b):
            let (a, b) = (try compile(a), try compile(b))
            return { a($0) != 0 || b($0) != 0 ? 1 : 0 }
        case .not(let a):
            let a = try compile(a)
            return { a($0) == 0 ? 1 : 0 }
        case .choice(let value, let condition, let otherwise):
            let (value, condition) = (try compile(value), try compile(condition))
            guard let otherwise = try otherwise.map({ try compile($0) }) else { return { condition($0) != 0 ? value($0) : .nan } }
            return { condition($0) != 0 ? value($0) : otherwise($0) }
        case .call(let name, let arguments): return try call(name, arguments)
        case .tuple: throw GraphError("A point cannot be part of a calculation")
        case .list, .each: throw GraphError("Use a list inside sum(…), or after “in”")
        }
    }

    private mutating func compile(name: String) throws -> Body {
        if let slot = bound[name] {
            readsSlot = true
            return { $0[slot] }
        }
        if let value = GraphLibrary.constants[name] { return { _ in value } }
        guard let definition = definitions.values[name] else {
            if definitions.functions[name] != nil || GraphLibrary.functionNames.contains(name) { throw GraphError("\(name) needs parentheses: \(name)(x)") }
            if GraphDefinitions.coordinates.contains(name) { throw GraphError("\(name) has no value here") }
            throw GraphError("\(name) has no value yet", missing: [name])
        }
        if definitions.isList(definition) {
            if name == axis {
                readsSlot = true
                return { $0[0] }
            }
            if let pick = picks[name] { return { _ in pick } }
            let list = try inside(name, [:]) { try $0.constantListInside(definition) }
            guard let first = list.first else { throw GraphError("\(name) is an empty list") }
            lists[name] = list
            return { _ in first }
        }
        return try inside(name, [:]) { try $0.compile(definition) }
    }

    private mutating func constantListInside(_ e: GraphExpression) throws -> [Double] {
        let body = try compileList(e)
        return try withMemory(slots, body)
    }

    private mutating func compile(_ op: GraphExpression.Operator, _ a: GraphExpression, _ b: GraphExpression) throws -> Body {
        // Squares are everywhere, and a multiplication is far quicker than pow.
        if op == .power, b == .number(2) {
            let a = try compile(a)
            return { let value = a($0); return value * value }
        }
        let (a, b) = (try compile(a), try compile(b))
        return switch op {
        case .add: { a($0) + b($0) }
        case .subtract: { a($0) - b($0) }
        case .multiply: { a($0) * b($0) }
        case .divide: { a($0) / b($0) }
        case .floorDivide: { (a($0) / b($0)).rounded(.down) }
        // The sign follows the divisor, as in Python.
        case .modulo: { let (x, y) = (a($0), b($0)); return x - y * (x / y).rounded(.down) }
        case .power: { pow(a($0), b($0)) }
        }
    }

    private mutating func call(_ name: String, _ arguments: [GraphExpression]) throws -> Body {
        if let function = definitions.functions[name] {
            guard arguments.count == function.names.count else { throw GraphError("\(name) takes \(function.names.count) value\(function.names.count == 1 ? "" : "s")") }
            return try expand(name, function.names, arguments, function.body)
        }
        if let formula = GraphLibrary.formulas[name] { return try expand(name, formula.names, try GraphCompiler.filled(name, arguments), formula.body) }
        switch name {
        case "diff":
            guard arguments.count == 2, case .name(let variable) = arguments[1] else { throw GraphError("Write diff(formula, x)") }
            guard let slot = bound[variable] else { throw GraphError("\(variable) does not change here") }
            readsSlot = true
            let body = try compile(arguments[0])
            return { memory in
                let x = memory[slot], h = 1e-3 * max(1, abs(x))
                func at(_ value: Double) -> Double { memory[slot] = value; return body(memory) }
                let slope = (8 * (at(x + h) - at(x - h)) - (at(x + 2 * h) - at(x - 2 * h))) / (12 * h)
                memory[slot] = x
                return slope
            }
        case "integral":
            guard arguments.count == 4, case .name(let variable) = arguments[1] else { throw GraphError("Write integral(formula, t, from, to)") }
            let (from, to) = (try compile(arguments[2]), try compile(arguments[3]))
            let outer = bound
            let slot = bind(variable)
            let body = try compile(arguments[0])
            bound = outer
            return { memory in
                GraphCompiler.integrate(from: from(memory), to: to(memory)) { value in
                    memory[GraphProgram.left] -= 1
                    guard memory[GraphProgram.left] >= 0 else { return .nan }
                    memory[slot] = value
                    return body(memory)
                }
            }
        case _ where GraphLibrary.aggregates.contains(name): return try aggregate(name, arguments)
        case _ where GraphLibrary.listNames.contains(name): throw GraphError("Use \(name)(…) after “in”, or give it a name")
        default: break
        }
        if arguments.count == 1, let function = GraphLibrary.one[name] {
            let a = try compile(arguments[0])
            return { function(a($0)) }
        }
        if arguments.count == 2, let function = GraphLibrary.two[name] {
            let (a, b) = (try compile(arguments[0]), try compile(arguments[1]))
            return { function(a($0), b($0)) }
        }
        throw GraphError(arguments.isEmpty ? "\(name) needs a value" : "\(name) does not take \(arguments.count) value\(arguments.count == 1 ? "" : "s")")
    }

    /// What was left out at the end gets its usual value.
    static func filled(_ name: String, _ arguments: [GraphExpression]) throws -> [GraphExpression] {
        guard let formula = GraphLibrary.formulas[name] else { return arguments }
        guard arguments.count <= formula.names.count else { throw GraphError("\(name) takes \(formula.names.joined(separator: ", "))") }
        return arguments + (try zip(formula.names, formula.defaults).dropFirst(arguments.count).map { parameter, value in
            guard let value else { throw GraphError("\(name) needs \(parameter)") }
            return .number(value)
        })
    }

    private mutating func expand(_ name: String, _ names: [String], _ arguments: [GraphExpression], _ body: GraphExpression) throws -> Body {
        let values = try arguments.map { try compile($0) }
        let first = slots
        slots += names.count
        let inner = Dictionary(zip(names, first...), uniquingKeysWith: { $1 })
        let body = try inside(name, inner) { try $0.compile(body) }
        return { memory in
            for (index, value) in values.enumerated() { memory[first + index] = value(memory) }
            return body(memory)
        }
    }

    // MARK: Lists

    private mutating func aggregate(_ name: String, _ arguments: [GraphExpression]) throws -> Body {
        guard !arguments.isEmpty else { throw GraphError("\(name) needs values") }
        var start = 0.0
        var step: @Sendable (Double, Double) -> Double = { $0 + $1 }
        switch name {
        case "prod": (start, step) = (1, { $0 * $1 })
        case "min": (start, step) = (.infinity, { $0.isNaN || $1.isNaN ? .nan : Swift.min($0, $1) })
        case "max": (start, step) = (-.infinity, { $0.isNaN || $1.isNaN ? .nan : Swift.max($0, $1) })
        default: break
        }
        let (first, combine) = (start, step)
        if arguments.count == 1, case .each(let body, let variable, let values) = arguments[0], name != "len", name != "mean" {
            let list = try compileList(values)
            let outer = bound
            let slot = bind(variable)
            readsSlot = true
            let (body, keeps) = try filtered(body)
            bound = outer
            return { memory in
                var total = first
                for value in list(memory) {
                    memory[GraphProgram.left] -= 1
                    guard memory[GraphProgram.left] >= 0 else { return .nan }
                    memory[slot] = value
                    if let keeps, keeps(memory) == 0 { continue }
                    let result = body(memory)
                    total = combine(total, result)
                }
                return total
            }
        }
        if arguments.count == 1, isListLike(arguments[0]) {
            let list = try compileList(arguments[0])
            if name == "len" { return { Double(list($0).count) } }
            if name == "mean" { return { let values = list($0); return values.reduce(0, +) / Double(values.count) } }
            return { list($0).reduce(first, combine) }
        }
        guard arguments.count > 1, name == "min" || name == "max" else { throw GraphError("Write \(name)(n for n in range(10))") }
        let parts = try arguments.map { try compile($0) }
        return { memory in parts.reduce(first) { combine($0, $1(memory)) } }
    }

    /// `n for n in values if condition` leaves values out, where elsewhere it leaves a gap.
    private mutating func filtered(_ e: GraphExpression) throws -> (body: Body, keeps: Body?) {
        guard case .choice(let value, let condition, nil) = e else { return (try compile(e), nil) }
        return (try compile(value), try compile(condition))
    }

    private func isListLike(_ e: GraphExpression) -> Bool {
        if case .each = e { return true }
        if case .name(let name) = e, bound[name] != nil { return false }
        return definitions.isList(e)
    }

    private mutating func compileList(_ e: GraphExpression) throws -> ListBody {
        let before = readsSlot
        readsSlot = false
        let body = try listBody(e)
        // A list that is always the same is worked out once.
        defer { readsSlot = readsSlot || before }
        guard !readsSlot else { return body }
        let list = try withMemory(slots, body)
        return { _ in list }
    }

    private mutating func listBody(_ e: GraphExpression) throws -> ListBody {
        switch e {
        case .list(let items):
            if items.count == 1, isListLike(items[0]) { return try compileList(items[0]) }
            let parts = try items.map { try compile($0) }
            return { memory in parts.map { $0(memory) } }
        case .each(let body, let variable, let values):
            let list = try compileList(values)
            let outer = bound
            let slot = bind(variable)
            let (body, keeps) = try filtered(body)
            bound = outer
            return { memory in
                list(memory).compactMap { value in
                    memory[GraphProgram.left] -= 1
                    guard memory[GraphProgram.left] >= 0 else { return nil }
                    memory[slot] = value
                    if let keeps, keeps(memory) == 0 { return nil }
                    return body(memory)
                }
            }
        case .name(let name) where bound[name] == nil:
            guard let definition = definitions.values[name] else { throw GraphError("\(name) has no value yet", missing: [name]) }
            guard definitions.isList(definition) else { throw GraphError("\(name) is a number, not a list. Try range(\(name))") }
            return try inside(name, [:]) { try $0.compileList(definition) }
        case .call("range", let arguments) where definitions.functions["range"] == nil:
            guard (1...3).contains(arguments.count) else { throw GraphError("Write range(stop), range(start, stop) or range(start, stop, step)") }
            let parts = try arguments.map { try compile($0) }
            return { memory in
                let values = parts.map { $0(memory) }
                return GraphCompiler.range(values.count == 1 ? 0 : values[0], values.count == 1 ? values[0] : values[1], values.count == 3 ? values[2] : 1)
            }
        case .call("linspace", let arguments) where definitions.functions["linspace"] == nil:
            guard (2...3).contains(arguments.count) else { throw GraphError("Write linspace(start, stop, count)") }
            let parts = try arguments.map { try compile($0) }
            return { memory in
                let (start, stop, count) = (parts[0](memory), parts[1](memory), parts.count == 3 ? parts[2](memory) : 50)
                guard start.isFinite, stop.isFinite, count.isFinite, count >= 1 else { return [] }
                let whole = Int(min(count, Double(GraphCompiler.longest)))
                return whole == 1 ? [start] : (0..<whole).map { start + (stop - start) * Double($0) / Double(whole - 1) }
            }
        default: throw GraphError("Give a list after “in”, such as range(10)")
        }
    }

    static let longest = 20_000

    /// Python's range, with fractions allowed. The stop is left out.
    static func range(_ start: Double, _ stop: Double, _ step: Double) -> [Double] {
        guard start.isFinite, stop.isFinite, step.isFinite, step != 0 else { return [] }
        // 0.1 does not fit in a binary number exactly; what is a hair too much must not add a value.
        let count = ((stop - start) / step - 1e-9).rounded(.up)
        guard count > 0 else { return [] }
        return (0..<Int(min(count, Double(longest)))).map { index in
            let value = start + Double(index) * step
            return abs(value) < abs(step) * 1e-9 ? 0 : value
        }
    }

    // MARK: Integrals

    private static let gauss: [(Double, Double)] = [
        (0, 0.5688888888888889), (-0.5384693101056831, 0.4786286704993665), (0.5384693101056831, 0.4786286704993665),
        (-0.9061798459386640, 0.2369268850561891), (0.9061798459386640, 0.2369268850561891),
    ]

    private static func integrate(from a: Double, to b: Double, _ f: (Double) -> Double) -> Double {
        guard !a.isNaN, !b.isNaN else { return .nan }
        if a == b { return 0 }
        if a > b { return -integrate(from: b, to: a, f) }
        // An endless side is folded into a finite one.
        if a.isInfinite || b.isInfinite {
            if a.isInfinite, b.isInfinite { return panels(-1, 1, 80) { u in let s = 1 - u * u; return f(u / s) * (1 + u * u) / (s * s) } }
            return b.isInfinite ? panels(0, 1, 80) { u in f(a + u / (1 - u)) / ((1 - u) * (1 - u)) } : panels(0, 1, 80) { u in f(b - u / (1 - u)) / ((1 - u) * (1 - u)) }
        }
        return panels(a, b, 24, f)
    }

    private static func panels(_ a: Double, _ b: Double, _ count: Int = 24, _ f: (Double) -> Double) -> Double {
        let half = (b - a) / Double(count) / 2
        var total = 0.0
        for panel in 0..<count {
            let middle = a + half * Double(2 * panel + 1)
            for (place, weight) in gauss { total += weight * f(middle + half * place) }
        }
        return total * half
    }
}

import CoreGraphics
import Foundation

/// One line of a graph as it is kept in the file.
public struct GraphLine: Identifiable, Equatable, Sendable {
    public struct Slider: Equatable, Sendable {
        public var low: Double, high: Double
        /// Nil slides freely.
        public var step: Double?
        public init(low: Double, high: Double, step: Double? = nil) { (self.low, self.high, self.step) = (low, high, step) }
    }

    public var id = UUID()
    public var text: String
    public var isOn = true
    public var color: Int
    public var slider: Slider?

    public init(_ text: String, color: Int, slider: Slider? = nil) { (self.text, self.color, self.slider) = (text, color, slider) }

    public var isNote: Bool { text.hasPrefix("#") }

    /// The name and number of a line such as `a = 2`, which gets a slider.
    public var number: (name: String, value: Double)? {
        guard let match = text.wholeMatch(of: /\s*([A-Za-z_]\w*)\s*=\s*(-?\s*[\d.]+(?:[eE][+\-]?\d+)?)\s*/),
              let value = Double(match.output.2.replacing(" ", with: "")), !["x", "y"].contains(match.output.1) else { return nil }
        return (String(match.output.1), value)
    }
}

/// A graph file: one formula per line, readable as text. What the window adds comes after `#:`.
public struct GraphFile: Equatable, Sendable {
    public var lines: [GraphLine]
    public var x: ClosedRange<Double>?
    public var y: ClosedRange<Double>?

    public static let colors = 7

    public init(lines: [GraphLine] = [], x: ClosedRange<Double>? = nil, y: ClosedRange<Double>? = nil) { (self.lines, self.x, self.y) = (lines, x, y) }

    public init(_ text: String) {
        lines = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var content = raw.trimmingCharacters(in: .whitespaces)
            guard !content.isEmpty else { continue }
            if content.hasPrefix("#: view") {
                let ranges = content.matches(of: /range\(([^,)]+),([^,)]+)\)/).compactMap { Self.bounds($0.output.1, $0.output.2) }
                if ranges.count == 2 { (x, y) = (ranges[0], ranges[1]) }
                continue
            }
            var line = GraphLine("", color: lines.count % Self.colors)
            if let mark = content.range(of: "#:", options: .backwards), mark.lowerBound != content.startIndex {
                let extra = content[mark.upperBound...]
                content = content[..<mark.lowerBound].trimmingCharacters(in: .whitespaces)
                line.isOn = !extra.contains("off")
                if let found = extra.firstMatch(of: /color (\d+)/), let color = Int(found.output.1) { line.color = color % Self.colors }
                if let found = extra.firstMatch(of: /range\(([^,)]+),([^,)]+)(?:,([^)]+))?\)/), let range = Self.bounds(found.output.1, found.output.2) {
                    let step = found.output.3.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                    line.slider = .init(low: range.lowerBound, high: range.upperBound, step: step.flatMap { $0 > 0 && $0.isFinite ? $0 : nil })
                }
            }
            line.text = content
            lines.append(line)
        }
    }

    private static func bounds(_ low: Substring, _ high: Substring) -> ClosedRange<Double>? {
        guard let low = Double(low.trimmingCharacters(in: .whitespaces)), let high = Double(high.trimmingCharacters(in: .whitespaces)),
              low.isFinite, high.isFinite, low < high else { return nil }
        return low...high
    }

    public var text: String {
        func number(_ value: Double) -> String { GraphNumber.text(value) }
        var result = ""
        var index = 0
        for line in lines where !line.text.trimmingCharacters(in: .whitespaces).isEmpty {
            var extra: [String] = []
            if !line.isOn { extra.append("off") }
            if line.color != index % Self.colors, line.number.map({ $0.name == "r" }) ?? true, !line.isNote { extra.append("color \(line.color)") }
            if let slider = line.slider { extra.append("range(\(number(slider.low)), \(number(slider.high))\(slider.step.map { ", " + number($0) } ?? ""))") }
            result += line.text + (extra.isEmpty ? "" : "  #: " + extra.joined(separator: ", ")) + "\n"
            index += 1
        }
        if let x, let y {
            result += "#: view range(\(number(x.lowerBound)), \(number(x.upperBound))), range(\(number(y.lowerBound)), \(number(y.upperBound)))\n"
        }
        return result
    }
}

/// Something to draw for a line. The axes decide what the numbers of its programs mean.
public struct GraphPlot: Sendable {
    public enum Domain: Sendable, Equatable {
        case interval(Double, Double)
        /// The values of a Python range: these points and no others.
        case values([Double])
    }

    enum Shape: Sendable {
        /// y from x, or x from y when it lies on its side.
        case curve(GraphProgram, Domain, isSideways: Bool)
        case polar(GraphProgram, Domain)
        case path(GraphProgram, GraphProgram, Domain)
        case points([CGPoint])
        /// Where the program is zero.
        case level(GraphProgram)
        /// Where the program is above zero.
        case region(GraphProgram, isStrict: Bool)
    }
    let shape: Shape
}

/// What became of one line.
public struct GraphResult: Sendable {
    public var plots: [GraphPlot] = []
    /// The formula typeset, whenever it could be read.
    public var math: GraphMath?
    /// The outcome of a line that is a calculation rather than something to draw.
    public var value: String?
    public var error: GraphError?
}

public enum GraphSheet {
    /// Reads all lines together, since each can use what the others define.
    public static func results(for lines: [GraphLine]) -> [UUID: GraphResult] {
        var definitions = GraphDefinitions()
        var results: [UUID: GraphResult] = [:]
        var statements: [(GraphLine, GraphStatement)] = []
        // Which names are functions decides whether f(x) is a call or a multiplication.
        let functions = Set(lines.compactMap { line -> String? in
            guard !line.isNote, let match = line.text.prefixMatch(of: /\s*([A-Za-z_]\w*)\s*\(\s*[A-Za-z_]\w*(\s*,\s*[A-Za-z_]\w*)*\s*\)\s*=(?!=)/) else { return nil }
            let name = String(match.output.1)
            return GraphDefinitions.coordinates.contains(name) || GraphLibrary.constants[name] != nil ? nil : name
        })
        var read: [(GraphLine, GraphStatement)] = []
        for line in lines where !line.isNote {
            do {
                guard let statement = try GraphStatement(line.text, functions: functions) else { continue }
                read.append((line, statement))
                results[line.id] = GraphResult()
            } catch {
                results[line.id, default: GraphResult()].error = error as? GraphError ?? GraphError("This cannot be read")
            }
        }
        // r = 5 is a circle, unless another line uses r as a number.
        let usesR = read.contains { uses("r", $0.1) }
        for (line, statement) in read {
            statements.append((line, statement))
            do {
                try define(statement, functions, usesR: usesR, &definitions)
            } catch {
                results[line.id]?.error = error as? GraphError ?? GraphError("This cannot be read")
            }
        }
        for (line, statement) in statements {
            results[line.id]?.math = GraphTypesetter(definitions: definitions).math(statement)
            guard results[line.id]?.error == nil else { continue }
            do {
                let found = try result(of: statement, definitions)
                results[line.id]?.plots = found.plots
                results[line.id]?.value = found.value
            } catch {
                results[line.id]?.error = error as? GraphError ?? GraphError("This cannot be drawn")
            }
        }
        return results
    }

    private static func isDomain(_ e: GraphExpression, _ definitions: GraphDefinitions) -> Bool {
        if case .tuple(let ends) = e { return ends.count == 2 }
        return definitions.isList(e)
    }

    private static func uses(_ name: String, _ statement: GraphStatement) -> Bool {
        if statement.left == .name(name) || statement.clauses.contains(where: { $0.name == name }) { return false }
        // The r of f(r) = … is the function's own.
        if case .call(_, let arguments)? = statement.left, arguments.contains(.name(name)) { return false }
        return ([statement.left, statement.right].compactMap { $0 } + statement.clauses.map(\.values)).contains { $0.freeNames.contains(name) }
    }

    private static func define(_ statement: GraphStatement, _ functions: Set<String>, usesR: Bool, _ definitions: inout GraphDefinitions) throws {
        switch statement.left {
        case .name(let name):
            if GraphLibrary.constants[name] != nil { throw GraphError("\(name) already has a value") }
            if GraphDefinitions.coordinates.contains(name) {
                guard name != "y", statement.clauses.isEmpty else { return }
                let isDomain = isDomain(statement.right, definitions)
                if name == "r" ? usesR : name != "x" && !isDomain, statement.right.freeNames.isDisjoint(with: GraphDefinitions.coordinates) {
                    guard definitions.values[name] == nil else { throw GraphError("\(name) is defined twice") }
                    definitions.values[name] = statement.right
                    return
                }
                guard name != "r", isDomain else { return }
                guard definitions.domains[name] == nil else { throw GraphError("\(name) already has a range") }
                definitions.domains[name] = statement.right
                return
            }
            guard definitions.values[name] == nil else { throw GraphError("\(name) is defined twice") }
            // n**2 for n in range(5) is a list here.
            definitions.values[name] = statement.clauses.isEmpty ? statement.right
                : .list([statement.clauses.reversed().reduce(statement.right) { .each($0, $1.name, $1.values) }])
        case .call(let name, let arguments) where functions.contains(name):
            let names = arguments.compactMap { if case .name(let name) = $0 { name } else { nil } }
            guard names.count == arguments.count, statement.clauses.isEmpty else { return }
            guard Set(names).count == names.count else { throw GraphError("Give each value of \(name) its own name") }
            guard definitions.functions[name] == nil else { throw GraphError("\(name) is defined twice") }
            definitions.functions[name] = (names, statement.right)
        default: break
        }
    }

    private static let mostCurves = 60

    /// Runs the work once for every value of every list it turns out to use.
    private static func spread(_ definitions: GraphDefinitions, _ work: (inout GraphCompiler) throws -> [GraphPlot]) throws -> [GraphPlot] {
        var probe = GraphCompiler(definitions)
        let single = try work(&probe)
        guard !probe.lists.isEmpty else { return single }
        var picks: [[String: Double]] = [[:]]
        for (name, values) in probe.lists.sorted(by: { $0.key < $1.key }) {
            picks = Array(picks.lazy.flatMap { pick in values.lazy.map { pick.merging([name: $0]) { $1 } } }.prefix(mostCurves))
        }
        return try picks.flatMap { pick in
            var compiler = GraphCompiler(definitions, picks: pick)
            return try work(&compiler)
        }
    }

    private static func result(of statement: GraphStatement, _ definitions: GraphDefinitions) throws -> (plots: [GraphPlot], value: String?) {
        let right = statement.right
        let clauseNames = Set(statement.clauses.map(\.name))

        /// Complains about every unknown name at once, so all their sliders can be added together.
        func check(_ expressions: [GraphExpression], known: Set<String>) throws {
            var missing: [String] = []
            for e in expressions {
                for name in definitions.missing(in: e, except: known) where !missing.contains(name) && (name == "r" || !GraphDefinitions.coordinates.contains(name))
                    && definitions.functions[name] == nil && !GraphLibrary.functionNames.contains(name) { missing.append(name) }
            }
            guard missing.isEmpty else {
                throw GraphError(missing.count == 1 ? "\(missing[0]) has no value yet" : "\(missing.joined(separator: ", ")) have no value yet", missing: missing)
            }
        }

        func domain(_ e: GraphExpression, _ compiler: inout GraphCompiler) throws -> GraphPlot.Domain {
            if case .tuple(let ends) = e, ends.count == 2 {
                let (low, high) = (try compiler.constant(ends[0]), try compiler.constant(ends[1]))
                guard low.isFinite, high.isFinite, low < high else { throw GraphError("The range needs a lower and a higher end") }
                return .interval(low, high)
            }
            return .values(try compiler.constantList(e))
        }

        /// Draws over one variable; every other `for` gives a curve for each of its values.
        func along(_ variable: String, usual: GraphPlot.Domain, _ make: @escaping (inout GraphCompiler, GraphPlot.Domain, [String: Double]) throws -> GraphPlot) throws -> [GraphPlot] {
            try spread(definitions) { compiler in
                var chosen = usual
                if let e = definitions.domains[variable] { chosen = try domain(e, &compiler) }
                var extras: [[String: Double]] = [[:]]
                for clause in statement.clauses {
                    let values = try domain(clause.values, &compiler)
                    if clause.name == variable { chosen = values; continue }
                    guard case .values(let list) = values else { throw GraphError("Use range(…) for \(clause.name)") }
                    guard !list.isEmpty else { throw GraphError("The range of \(clause.name) is empty") }
                    extras = Array(extras.lazy.flatMap { extra in list.lazy.map { extra.merging([clause.name: $0]) { $1 } } }.prefix(mostCurves))
                }
                if case .values(let list) = chosen, list.isEmpty { throw GraphError("The range of \(variable) is empty") }
                return try extras.map { try make(&compiler, chosen, $0) }
            }
        }

        let everywhere = GraphPlot.Domain.interval(-.infinity, .infinity)
        let turn = GraphPlot.Domain.interval(0, 2 * .pi)

        func curve(_ e: GraphExpression, over variable: String, isSideways: Bool = false) throws -> [GraphPlot] {
            try check([e] + statement.clauses.map(\.values), known: clauseNames.union([variable]))
            return try along(variable, usual: everywhere) { compiler, domain, extra in
                GraphPlot(shape: .curve(try compiler.program(e, over: [variable], also: extra), domain, isSideways: isSideways))
            }
        }

        /// A formula without x runs along the list it uses, so that 1 - s**2 draws over s.
        func overList(_ e: GraphExpression) throws -> [GraphPlot]? {
            guard !e.freeNames.contains("x"), !clauseNames.contains("x") else { return nil }
            if let clause = statement.clauses.last { return try curve(e, over: clause.name) }
            try check([e], known: [])
            var probe = GraphCompiler(definitions)
            _ = try probe.program(e, over: [])
            // With more than one, the longest makes the axis and the others a curve for each value.
            guard let (name, values) = probe.lists.max(by: { ($0.value.count, $1.key) < ($1.value.count, $0.key) }) else { return nil }
            return try along(name, usual: .values(values)) { compiler, domain, extra in
                compiler.axis = name
                return GraphPlot(shape: .curve(try compiler.program(e, over: [name], also: extra), domain, isSideways: false))
            }
        }

        /// Equations and inequalities, over the whole plane.
        func field(_ e: GraphExpression, _ shape: @escaping (GraphProgram) -> GraphPlot.Shape) throws -> [GraphPlot] {
            try check([e] + statement.clauses.map(\.values), known: clauseNames)
            return try along("", usual: everywhere) { compiler, _, extra in
                GraphPlot(shape: shape(try compiler.program(e, over: ["x", "y"], also: extra)))
            }
        }

        func list(_ e: GraphExpression) throws -> String {
            var compiler = GraphCompiler(definitions)
            let values = try compiler.constantList(e)
            let shown = values.count > 6 ? values.prefix(4).map { GraphNumber.text($0, digits: 5) } + ["…", GraphNumber.text(values.last!, digits: 5)] : values.map { GraphNumber.text($0, digits: 5) }
            return "[" + shown.joined(separator: ", ") + "]"
        }

        switch statement.left {
        case .name(let name) where !GraphDefinitions.coordinates.contains(name) || (definitions.values[name] == right && statement.clauses.isEmpty):
            guard let definition = definitions.values[name] else { return ([], nil) }
            if let wrong = right.freeNames.intersection(["x", "y", "t", "theta"]).subtracting(clauseNames).sorted().first {
                throw GraphError("To use \(wrong), write \(name)(\(wrong)) = …")
            }
            try check([definition], known: [])
            if definitions.isList(definition) { return ([], try list(definition)) }
            var compiler = GraphCompiler(definitions)
            let value = try compiler.constant(right)
            if case .number = right { return ([], nil) }
            if case .negate(.number) = right { return ([], nil) }
            return ([], compiler.lists.isEmpty ? GraphNumber.text(value, digits: 8) : nil)

        case .call(let name, _) where definitions.functions[name] != nil:
            guard let function = definitions.functions[name], !function.names.isEmpty else { return ([], nil) }
            guard function.names.count == 1 else {
                try check([right], known: Set(function.names))
                var compiler = GraphCompiler(definitions)
                _ = try compiler.program(right, over: function.names)
                return ([], nil)
            }
            return (try curve(right, over: function.names[0]), nil)

        case .name(let name) where definitions.domains[name] == right:
            if case .tuple = right { return ([], nil) }
            return ([], try list(right))

        case .name("y") where !right.freeNames.contains("y"):
            return (try overList(right) ?? curve(right, over: "x"), nil)

        case .name("x") where !right.freeNames.contains("x"):
            return (try curve(right, over: "y", isSideways: true), nil)

        case .name("r") where right.freeNames.isDisjoint(with: ["r", "x", "y"]):
            try check([right] + statement.clauses.map(\.values), known: clauseNames.union(["theta"]))
            return (try along("theta", usual: turn) { compiler, domain, extra in
                GraphPlot(shape: .polar(try compiler.program(right, over: ["theta"], also: extra), domain))
            }, nil)

        case .some(let left):
            guard !left.freeNames.union(right.freeNames).isDisjoint(with: ["x", "y"]) else { throw GraphError("An equation needs x or y") }
            return (try field(.binary(.subtract, left, right)) { .level($0) }, nil)

        case nil: break
        }

        switch right {
        case .tuple(let items):
            guard items.count == 2 else { throw GraphError("A point has two coordinates: (x, y)") }
            let free = right.freeNames
            // What it moves along: t, or whatever its `for` names.
            let variable = clauseNames.contains("t") || free.contains("t") || statement.clauses.isEmpty ? "t" : statement.clauses.last!.name
            try check(items + statement.clauses.map(\.values), known: clauseNames.union(["t"]))
            if !free.contains(variable) || definitions.values[variable] != nil, statement.clauses.isEmpty { return (try points([right], definitions), nil) }
            return (try along(variable, usual: turn) { compiler, domain, extra in
                GraphPlot(shape: .path(try compiler.program(items[0], over: [variable], also: extra), try compiler.program(items[1], over: [variable], also: extra), domain))
            }, nil)

        case .list(let items) where items.contains { if case .tuple = $0 { true } else { false } }:
            try check(items, known: [])
            return (try points(items, definitions), nil)

        case .compare, .both, .either, .not:
            guard !right.freeNames.isDisjoint(with: ["x", "y"]) else {
                var compiler = GraphCompiler(definitions)
                return ([], try compiler.constant(right) != 0 ? "True" : "False")
            }
            if case .compare(let sides, [.equal]) = right { return (try field(.binary(.subtract, sides[0], sides[1])) { .level($0) }, nil) }
            let (margin, isStrict) = try margin(right)
            return (try field(margin) { .region($0, isStrict: isStrict) }, nil)

        default:
            let free = right.freeNames.filter { definitions.values[$0] == nil }
            if free.contains("y") { throw GraphError("Write an equation, such as y = x or x**2 + y**2 = 4") }
            if free.contains("x") || clauseNames.contains("x") { return (try curve(right, over: "x"), nil) }
            if free.contains("theta") || free.contains("t") { throw GraphError(free.contains("t") ? "Write a point that moves with t: (cos(t), sin(t))" : "Write r = … for a polar curve") }
            try check([right] + statement.clauses.map(\.values), known: clauseNames)
            if !statement.clauses.isEmpty { return (try overList(right) ?? [], statement.clauses.count > 1 ? nil : try list(statement.clauses.reversed().reduce(right) { .each($0, $1.name, $1.values) })) }
            if definitions.isList(right) { return ([], try list(right)) }
            if let plots = try overList(right) { return (plots, nil) }
            var compiler = GraphCompiler(definitions)
            return ([], GraphNumber.text(try compiler.constant(right)))
        }
    }

    private static func points(_ items: [GraphExpression], _ definitions: GraphDefinitions) throws -> [GraphPlot] {
        try spread(definitions) { compiler in
            [GraphPlot(shape: .points(try items.map { item in
                guard case .tuple(let pair) = item, pair.count == 2 else { throw GraphError("Every point has two coordinates: (x, y)") }
                return CGPoint(x: try compiler.constant(pair[0]), y: try compiler.constant(pair[1]))
            }))]
        }
    }

    /// A formula that is above zero exactly where the condition holds.
    private static func margin(_ e: GraphExpression) throws -> (GraphExpression, isStrict: Bool) {
        switch e {
        case .compare(let items, let operators):
            var parts: [GraphExpression] = []
            for (i, op) in operators.enumerated() {
                switch op {
                case .less, .lessEqual: parts.append(.binary(.subtract, items[i + 1], items[i]))
                case .greater, .greaterEqual: parts.append(.binary(.subtract, items[i], items[i + 1]))
                case .equal, .notEqual: throw GraphError("An area needs <, <=, > or >=")
                }
            }
            return (parts.count == 1 ? parts[0] : .call("min", parts), operators.contains(.less) || operators.contains(.greater))
        case .both(let a, let b):
            let (a, b) = (try margin(a), try margin(b))
            return (.call("min", [a.0, b.0]), a.isStrict || b.isStrict)
        case .either(let a, let b):
            let (a, b) = (try margin(a), try margin(b))
            return (.call("max", [a.0, b.0]), a.isStrict || b.isStrict)
        case .not(let a):
            let a = try margin(a)
            return (.negate(a.0), !a.isStrict)
        default: throw GraphError("Compare with <, <=, > or >=")
        }
    }
}

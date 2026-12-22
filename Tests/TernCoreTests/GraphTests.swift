import CoreGraphics
import Foundation
import Testing
@testable import TernCore

struct GraphTests {
    private func value(_ text: String) -> String? { GraphSheet.results(for: [GraphLine(text, color: 0)]).values.first?.value }

    private func results(_ texts: String...) -> [GraphResult] {
        let lines = texts.map { GraphLine($0, color: 0) }
        let found = GraphSheet.results(for: lines)
        return lines.map { found[$0.id] ?? GraphResult() }
    }

    private func latex(_ text: String) -> String { results(text)[0].math?.latex ?? "none" }

    private let area = GraphArea(x: -10...10, y: -10...10, size: CGSize(width: 400, height: 400))

    @Test(arguments: [
        ("2 + 3*4", "14"), ("-2**2", "-4"), ("2**-1", "0.5"), ("2**3**2", "512"), ("7 // 2", "3"), ("-7 % 3", "2"), ("5!", "120"), ("2(3 + 1)", "8"),
        ("2pi", "6.283185307"), ("np.sin(math.pi/2)", "1"), ("log(8, 2)", "3"), ("1e3 + 1_000", "2000"), ("2e", "5.436563657"),
        ("sum(n for n in range(1, 101))", "5050"), ("sum(n for n in range(10) if n % 2 == 0)", "20"), ("prod(n for n in range(1, 6))", "120"), ("max(1, 5, 3)", "5"),
        ("sum(range(5))", "10"), ("mean([1, 2, 3])", "2"), ("len(range(0, 1, 0.1))", "10"), ("integral(t**2, t, 0, 3)", "9"),
        ("integral(exp(-t**2), t, -inf, inf)**2", "3.141592654"), ("1 if 2 > 3 else 4", "4"), ("1 < 2 < 3", "True"), ("normal(0)", "0.3989422804"),
    ])
    func calculates(_ text: String, _ expected: String) {
        #expect(value(text) == expected)
    }

    @Test func rangesAreLikePython() {
        #expect(GraphCompiler.range(0, 5, 1) == [0, 1, 2, 3, 4])
        #expect(GraphCompiler.range(5, 0, -2) == [5, 3, 1])
        #expect(GraphCompiler.range(0, 1, 0.1).count == 10)
        #expect(GraphCompiler.range(3, 3, 1) == [])
        #expect(value("range(2, 11, 4)") == "[2, 6, 10]")
        #expect(value("n**2 for n in range(4)") == "[0, 1, 4, 9]")
    }

    @Test func drawsOnlyTheValuesOfARange() {
        for text in ["y = x**2 for x in range(-2, 3)", "[(x, x**2) for x in range(-2, 3)]", "(n, n**2) for n in range(-2, 3)"] {
            #expect(results(text)[0].plots.first?.drawing(in: area).dots == [-2, -1, 0, 1, 2].map { CGPoint(x: $0, y: $0 * $0) }, "\(text)")
        }
        let shared = results("x = range(0, 3)", "y = 2x")
        #expect(shared[1].plots[0].drawing(in: area).dots.map(\.y) == [0, 2, 4])
    }

    @Test func aRangeForAnotherNameGivesACurveEach() {
        #expect(results("a = range(1, 6)", "y = a*x")[1].plots.count == 5)
        #expect(results("y = n*x for n in range(1, 4)")[0].plots.count == 3)
        #expect(results("a = [1, 2]", "b = range(3)", "y = a*x + b")[2].plots.count == 6)
    }

    /// The chance that locality-sensitive hashing finds a pair, as written in a lecture.
    @Test func drawsOverAnyList() {
        let found = results("1-(1-s^r)^b", "", "s = range(0.1, 1, 0.1)", "r = 5", "b = 20")
        #expect(found.allSatisfy { $0.error == nil })
        let dots = found[0].plots.first?.drawing(in: GraphArea(x: 0...1, y: 0...1, size: area.size)).dots ?? []
        #expect(dots.count == 9)
        #expect(dots.allSatisfy { abs($0.y - (1 - pow(1 - pow($0.x, 5), 20))) < 1e-12 })
        #expect(found[3].plots.isEmpty)
        #expect(results("y = s**2", "s = range(4)")[0].plots[0].drawing(in: area).dots.map(\.y) == [0, 1, 4, 9])
        #expect(results("s**2 for s in range(4)")[0].plots[0].drawing(in: area).dots.count == 4)
        #expect(results("y = s*r", "s = range(9)", "r = [1, 2]")[0].plots.count == 2)
        #expect(results("s**k", "k = 2", "s = 3")[0].value == "9")
    }

    @Test func rIsANumberOnlyWhenUsed() {
        #expect(results("r = 2")[0].plots.count == 1)
        #expect(results("r = cos(theta)", "x*r")[0].plots.count == 1)
        #expect(results("y = x*r")[0].error?.missing == ["r"])
        #expect(results("x**2 + y**2 = r**2", "r = 3")[0].plots.count == 1)
        #expect(results("y = x*t", "t = 2")[0].error == nil)
        #expect(results("(cos(t), t)", "t = 2")[0].plots[0].drawing(in: area).dots.count == 1)
    }

    @Test func linesUseEachOther() {
        let found = results("f(x) = a*x**2", "a = 3", "f(2) + 1", "g(t) = f(t) + 1", "g(1)")
        #expect(found[2].value == "13")
        #expect(found[4].value == "4")
        #expect(found[0].plots.count == 1)
    }

    @Test func saysWhatIsWrong() {
        #expect(results("y = a*x + b")[0].error?.missing == ["a", "b"])
        #expect(results("y = sin(x")[0].error?.message == "Add “)”")
        #expect(results("y = sin x")[0].error != nil)
        #expect(results("a = b", "b = a")[0].error?.message.contains("defined by itself") == true)
        #expect(results("f(x) = f(x - 1)")[0].error != nil)
        #expect(results("a = 1", "a = 2")[1].error?.message == "a is defined twice")
        #expect(results("y = " + String(repeating: "(", count: 5000))[0].error != nil)
        #expect(results("y = " + String(repeating: "-", count: 5000) + "x")[0].error != nil)
        #expect(results("y = ")[0].error != nil)
        #expect(results("y = x for x in range(5, 1)")[0].error != nil)
    }

    @Test func givesUpOnEndlessWork() {
        let heavy = "sum(sum(n*m for n in range(20000)) for m in range(20000))"
        #expect(results(heavy)[0].error?.message == "This takes too long to work out")
        let started = Date()
        _ = results("y = x*sum(sum(n*m for n in range(20000)) for m in range(20000))")[0].plots.first?.drawing(in: area)
        #expect(Date().timeIntervalSince(started) < 30)
    }

    @Test func breaksCurvesAtPolesAndJumps() {
        func lines(_ text: String) -> [[CGPoint]] { results(text)[0].plots[0].drawing(in: area).lines }
        #expect(lines("y = 1/x").count == 2)
        #expect(lines("y = tan(x)").count == 7)
        #expect(lines("y = floor(x)").count >= 20)
        #expect(lines("y = 50*sin(x)").count == 1)
        #expect(lines("y = x**3").count == 1)
        #expect(abs((lines("y = sqrt(x)").first?.first?.x ?? 1)) < 1e-6)
        #expect(lines("y = x if x > 0")[0].allSatisfy { $0.x > -1e-6 })
    }

    @Test func followsEquations() {
        let circle = results("x**2 + y**2 = 9")[0].plots[0].drawing(in: area)
        #expect(circle.lines.count == 1)
        #expect(circle.lines[0].map { abs(hypot($0.x, $0.y) - 3) }.max()! < 1e-3)
        #expect(circle.lines[0].first == circle.lines[0].last)
        let disc = results("x**2 + y**2 < 9")[0].plots[0].drawing(in: area)
        let size = disc.areas.reduce(0) { total, p in total + zip(p, p.dropFirst() + [p[0]]).reduce(0) { $0 + ($1.0.x * $1.1.y - $1.1.x * $1.0.y) / 2 } }
        #expect(abs(size - 9 * .pi) < 0.1)
        #expect(disc.isDashed)
        let polar = results("r = 2")[0].plots[0].drawing(in: area)
        #expect(polar.lines[0].allSatisfy { abs(hypot($0.x, $0.y) - 2) < 1e-9 })
    }

    @Test func derivesAndIntegrates() {
        let f = results("diff(x**3, x)")[0].plots[0].drawing(in: area).lines[0]
        #expect(f.allSatisfy { abs($0.y - 3 * $0.x * $0.x) < 1e-5 })
        let g = results("integral(cos(t), t, 0, x)")[0].plots[0].drawing(in: area).lines[0]
        #expect(g.allSatisfy { abs($0.y - sin($0.x)) < 1e-9 })
    }

    @Test(arguments: [
        ("y = x**2/2", "y = \\frac{x^{2}}{2}"), ("y = sqrt(x + 1)", "y = \\sqrt{x + 1}"), ("y = 2*pi*x", "y = 2\\,\\pi\\,x"),
        ("y = sin(x)**2", "y = \\sin^{2}\\left(x\\right)"), ("a1 = 2", "a_{1} = 2"), ("y = 2*3", "y = 2\\, \\cdot \\,3"),
        ("y = (x + 1)**2", "y = \\left(x + 1\\right)^{2}"),
        ("sum(1/n for n in range(1, 10))", "\\sum_{n=1}^{9} \\frac{1}{n}"),
        ("y = x for x in range(0, 10, 2)", "y = x,\\,x \\in \\left\\{0,\\,2,\\,4,\\,6,\\,8\\right\\}"),
        ("y = 5*sigmoid(x)", "y = 5\\, \\cdot \\,\\frac{1}{1 + e^{-x}}"), ("y = x*(3 % 2)", "y = x\\,\\left(3\\text{ mod }2\\right)"),
        ("y = 1 + sum(n for n in range(3))", "y = 1 + \\sum_{n=0}^{2} n"),
        ("y = sigmoid(x)", "y = \\frac{1}{1 + e^{-x}}"),
    ])
    func typesets(_ text: String, _ expected: String) { #expect(latex(text) == expected) }

    @Test func fillsInReadyMadeFormulas() {
        #expect(latex("y = normal(x, mu, sigma)") == "y = \\frac{1}{\\sigma\\,\\sqrt{2\\,\\pi}}\\,e^{-\\frac{\\left(x - \\mu\\right)^{2}}{2\\,\\sigma^{2}}}")
        #expect(!latex("y = normal(x)").contains("- 0"))
    }

    /// Every suggestion must work as it is inserted, once its sliders are there.
    @Test func everySuggestionWorks() {
        for entry in GraphLibrary.entries {
            #expect(entry.math != nil, "\(entry.name)")
            guard entry.kind != .function else { continue }
            let lines = [GraphLine(entry.insert.replacing("|", with: ""), color: 0)] + entry.parameters.map { GraphLine("\($0.name) = \($0.value)", color: 0) }
            let found = GraphSheet.results(for: lines)
            #expect(found[lines[0].id]?.error == nil, "\(entry.name): \(String(describing: found[lines[0].id]?.error))")
            let drawing = found[lines[0].id]?.plots.first?.drawing(in: area)
            #expect(drawing.map { !$0.lines.isEmpty || !$0.dots.isEmpty } == true, "\(entry.name) draws nothing")
        }
        #expect(GraphLibrary.matches("gau").first?.name == "normal")
        #expect(GraphLibrary.isWhole("beta") && !GraphLibrary.isWhole("gamma") && !GraphLibrary.isWhole("sin"))
        #expect(GraphLibrary.matches("si").first?.name == "sin")
    }

    @Test func keepsItsFile() {
        var file = GraphFile("# My graph\ny = a*x\n\na = 2  #: range(-5, 5, 0.5)\ny = x**2  #: off, color 6\n#: view range(-4, 4), range(-3, 3)\n")
        #expect(file.lines.map(\.text) == ["# My graph", "y = a*x", "a = 2", "y = x**2"])
        #expect(file.lines[2].slider == .init(low: -5, high: 5, step: 0.5))
        #expect(!file.lines[3].isOn && file.lines[3].color == 6)
        #expect(file.x == -4...4 && file.y == -3...3)
        #expect(file.text == "# My graph\ny = a*x\na = 2  #: range(-5, 5, 0.5)\ny = x**2  #: off, color 6\n#: view range(-4, 4), range(-3, 3)\n")
        file.lines = []
        #expect(GraphFile("a = 1 #: range(5, 1)").lines[0].slider == nil)
    }
}

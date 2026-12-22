import Foundation

/// The functions and ready-made formulas a graph knows, and what completion says about them.
public enum GraphLibrary {
    public struct Parameter: Sendable, Equatable {
        public var name: String
        public var value: Double
        public var range: ClosedRange<Double>
    }

    public struct Entry: Sendable, Identifiable {
        public enum Kind: Sendable { case function, formula, curve }
        public var id: String { name }
        public var name: String
        public var kind: Kind
        /// What goes into the line; `|` marks where typing goes on.
        public var insert: String
        public var detail: String
        /// Other words that find it.
        public var words: String
        /// What it stands for, to show typeset.
        public var shows: String
        public var parameters: [Parameter] = []

        public init(name: String, kind: Kind, insert: String, detail: String, words: String, shows: String, parameters: [Parameter] = []) {
            (self.name, self.kind, self.insert, self.detail) = (name, kind, insert, detail)
            (self.words, self.shows, self.parameters) = (words, shows, parameters)
        }
    }

    struct Formula: Sendable {
        var names: [String]
        var defaults: [Double?]
        var body: GraphExpression
    }

    public static let constants: [String: Double] = ["pi": .pi, "e": M_E, "tau": 2 * .pi, "inf": .infinity]
    static let aliases = ["ln": "log", "arcsin": "asin", "arccos": "acos", "arctan": "atan", "ceiling": "ceil", "power": "pow", "arange": "range", "derivative": "diff", "integrate": "integral", "product": "prod"]
    static let listNames: Set<String> = ["range", "linspace"]
    static let aggregates: Set<String> = ["sum", "prod", "min", "max", "mean", "len"]

    typealias One = @Sendable (Double) -> Double
    typealias Two = @Sendable (Double, Double) -> Double

    static let one: [String: One] = [
        "sin": { sin($0) }, "cos": { cos($0) }, "tan": { tan($0) }, "asin": { asin($0) }, "acos": { acos($0) }, "atan": { atan($0) },
        "sinh": { sinh($0) }, "cosh": { cosh($0) }, "tanh": { tanh($0) }, "asinh": { asinh($0) }, "acosh": { acosh($0) }, "atanh": { atanh($0) },
        "sec": { 1 / cos($0) }, "csc": { 1 / sin($0) }, "cot": { cos($0) / sin($0) },
        "exp": { exp($0) }, "log": { log($0) }, "log10": { log10($0) }, "log2": { log2($0) }, "sqrt": { $0.squareRoot() }, "cbrt": { cbrt($0) },
        "abs": { abs($0) }, "floor": { $0.rounded(.down) }, "ceil": { $0.rounded(.up) }, "round": { $0.rounded(.toNearestOrEven) },
        "sign": { $0 > 0 ? 1 : $0 < 0 ? -1 : $0 }, "gamma": { gammaFunction($0) }, "factorial": { gammaFunction($0 + 1) },
        "erf": { erf($0) }, "erfc": { erfc($0) }, "j0": { j0($0) }, "j1": { j1($0) },
        "degrees": { $0 * 180 / .pi }, "radians": { $0 * .pi / 180 },
    ]

    static let two: [String: Two] = [
        "atan2": { atan2($0, $1) }, "hypot": { hypot($0, $1) }, "pow": { pow($0, $1) }, "log": { log($0) / log($1) },
        "comb": { gammaFunction($0 + 1) / (gammaFunction($1 + 1) * gammaFunction($0 - $1 + 1)) },
        "round": { let scale = pow(10, $1); return ($0 * scale).rounded(.toNearestOrEven) / scale },
    ]

    /// The poles at zero and the negative whole numbers have no value.
    private static func gammaFunction(_ x: Double) -> Double { x <= 0 && x == x.rounded() ? .nan : tgamma(x) }

    static let functionNames: Set<String> = Set(one.keys).union(two.keys).union(aggregates).union(listNames).union(["diff", "integral"]).union(formulaNames)

    // MARK: Ready-made formulas

    private struct Recipe {
        var name: String
        var signature: String
        var body: String
        var detail: String
        var words: String
    }

    /// Signature: `name=default:low:high`; a name alone is the variable it is drawn over.
    private static let recipes: [Recipe] = [
        .init(name: "normal", signature: "x mu=0:-5:5 sigma=1:0.1:5", body: "1/(sigma*sqrt(2*pi)) * exp(-(x - mu)**2/(2*sigma**2))", detail: "Normal distribution", words: "gaussian bell curve gauss pdf"),
        .init(name: "normal_cdf", signature: "x mu=0:-5:5 sigma=1:0.1:5", body: "1/2*(1 + erf((x - mu)/(sigma*sqrt(2))))", detail: "Normal distribution, cumulative", words: "gaussian gauss"),
        .init(name: "lognormal", signature: "x mu=0:-2:2 sigma=0.5:0.1:3", body: "1/(x*sigma*sqrt(2*pi)) * exp(-(log(x) - mu)**2/(2*sigma**2)) if x > 0", detail: "Log-normal distribution", words: "pdf"),
        .init(name: "exponential", signature: "x lam=1:0.1:5", body: "lam*exp(-lam*x) if x >= 0", detail: "Exponential distribution", words: "pdf waiting"),
        .init(name: "gamma_pdf", signature: "x k=2:0.1:10 s=1:0.1:5", body: "x**(k - 1)*exp(-x/s)/(gamma(k)*s**k) if x > 0", detail: "Gamma distribution", words: "erlang"),
        .init(name: "beta_pdf", signature: "x alpha=2:0.1:10 beta=3:0.1:10", body: "gamma(alpha + beta)/(gamma(alpha)*gamma(beta)) * x**(alpha - 1)*(1 - x)**(beta - 1) if 0 < x < 1", detail: "Beta distribution", words: ""),
        .init(name: "student_t", signature: "x nu=3:1:30", body: "gamma((nu + 1)/2)/(sqrt(nu*pi)*gamma(nu/2)) * (1 + x**2/nu)**(-(nu + 1)/2)", detail: "Student’s t distribution", words: "pdf"),
        .init(name: "chi_squared", signature: "x k=3:1:20", body: "x**(k/2 - 1)*exp(-x/2)/(2**(k/2)*gamma(k/2)) if x > 0", detail: "Chi-squared distribution", words: "chi2 pdf"),
        .init(name: "cauchy", signature: "x m=0:-5:5 g=1:0.1:5", body: "1/(pi*g*(1 + ((x - m)/g)**2))", detail: "Cauchy distribution", words: "lorentzian pdf"),
        .init(name: "laplace", signature: "x mu=0:-5:5 b=1:0.1:5", body: "1/(2*b) * exp(-abs(x - mu)/b)", detail: "Laplace distribution", words: "double exponential pdf"),
        .init(name: "poisson", signature: "n lam=4:0.1:20", body: "lam**n*exp(-lam)/factorial(n)", detail: "Poisson distribution, over whole n", words: "pmf counts"),
        .init(name: "binomial", signature: "k n=10:1:50 p=0.5:0:1", body: "comb(n, k)*p**k*(1 - p)**(n - k)", detail: "Binomial distribution, over whole k", words: "pmf coin"),
        .init(name: "sigmoid", signature: "x", body: "1/(1 + exp(-x))", detail: "Sigmoid", words: "logistic activation neural"),
        .init(name: "relu", signature: "x", body: "max(0, x)", detail: "Rectified linear unit", words: "activation neural ramp"),
        .init(name: "softplus", signature: "x", body: "log(1 + exp(x))", detail: "Softplus", words: "activation neural"),
        .init(name: "gelu", signature: "x", body: "x/2*(1 + erf(x/sqrt(2)))", detail: "Gaussian error linear unit", words: "activation neural"),
        .init(name: "swish", signature: "x beta=1:0:10", body: "x/(1 + exp(-beta*x))", detail: "Swish", words: "silu activation neural"),
        .init(name: "sinc", signature: "x", body: "sin(pi*x)/(pi*x) if x != 0 else 1", detail: "Sinc", words: "cardinal sine signal"),
        .init(name: "sine_wave", signature: "x A=1:0:5 f=1:0:5 phi=0:-3.14:3.14", body: "A*sin(2*pi*f*x + phi)", detail: "Sine wave with amplitude, frequency and phase", words: "oscillation signal"),
        .init(name: "damped", signature: "x A=2:0:5 b=0.3:0:2 omega=4:0:20", body: "A*exp(-b*x)*cos(omega*x)", detail: "Damped oscillation", words: "spring decay wave"),
        .init(name: "square_wave", signature: "x N=5:1:40", body: "4/pi*sum(sin((2*n - 1)*x)/(2*n - 1) for n in range(1, N + 1))", detail: "Fourier series of a square wave", words: "fourier signal"),
        .init(name: "sawtooth", signature: "x N=5:1:40", body: "2/pi*sum((-1)**(n + 1)*sin(n*x)/n for n in range(1, N + 1))", detail: "Fourier series of a sawtooth wave", words: "fourier signal"),
        .init(name: "triangle_wave", signature: "x N=5:1:40", body: "8/pi**2*sum((-1)**n*sin((2*n + 1)*x)/(2*n + 1)**2 for n in range(N))", detail: "Fourier series of a triangle wave", words: "fourier signal"),
        .init(name: "taylor_exp", signature: "x N=4:0:20", body: "sum(x**n/factorial(n) for n in range(N + 1))", detail: "Taylor series of the exponential", words: "maclaurin polynomial"),
        .init(name: "taylor_sin", signature: "x N=3:0:12", body: "sum((-1)**n*x**(2*n + 1)/factorial(2*n + 1) for n in range(N + 1))", detail: "Taylor series of the sine", words: "maclaurin polynomial"),
        .init(name: "weierstrass", signature: "x a=0.5:0.1:0.9 b=3:1:9", body: "sum(a**n*cos(b**n*pi*x) for n in range(25))", detail: "Weierstrass function: continuous, nowhere smooth", words: "fractal"),
        .init(name: "zeta", signature: "x N=100:1:500", body: "sum(1/n**x for n in range(1, N + 1)) if x > 1", detail: "Riemann zeta, first N terms", words: "riemann series"),
        .init(name: "logistic", signature: "x L=5:0:10 k=1:0:5 m=0:-5:5", body: "L/(1 + exp(-k*(x - m)))", detail: "Logistic growth", words: "sigmoid population"),
        .init(name: "gompertz", signature: "x a=5:0:10 b=3:0:10 c=0.8:0:3", body: "a*exp(-b*exp(-c*x))", detail: "Gompertz growth", words: "population tumor"),
        .init(name: "compound", signature: "x P=100:0:1000 i=0.05:0:0.3 n=12:1:365", body: "P*(1 + i/n)**(n*x)", detail: "Compound interest", words: "money savings finance"),
        .init(name: "michaelis_menten", signature: "x V=5:0:10 K=2:0.1:10", body: "V*x/(K + x)", detail: "Michaelis–Menten kinetics", words: "enzyme biology"),
        .init(name: "hill", signature: "x K=2:0.1:10 n=2:0.5:8", body: "x**n/(K**n + x**n)", detail: "Hill equation", words: "binding biology"),
        .init(name: "lennard_jones", signature: "x epsilon=1:0.1:5 sigma=1:0.5:3", body: "4*epsilon*((sigma/x)**12 - (sigma/x)**6)", detail: "Lennard-Jones potential", words: "physics chemistry"),
        .init(name: "morse", signature: "x D=3:0.1:10 a=1:0.1:5 c=2:0:5", body: "D*(1 - exp(-a*(x - c)))**2", detail: "Morse potential", words: "physics chemistry"),
        .init(name: "maxwell_boltzmann", signature: "x a=1:0.1:5", body: "sqrt(2/pi)*x**2*exp(-x**2/(2*a**2))/a**3 if x >= 0", detail: "Maxwell–Boltzmann speeds", words: "physics gas"),
        .init(name: "projectile", signature: "x v=10:1:50 alpha=0.8:0:1.57 g=9.81:1:25", body: "x*tan(alpha) - g*x**2/(2*v**2*cos(alpha)**2)", detail: "Path of a projectile", words: "physics ballistics throw"),
        .init(name: "quadratic", signature: "x a=1:-5:5 b=0:-10:10 c=0:-10:10", body: "a*x**2 + b*x + c", detail: "Quadratic", words: "parabola polynomial"),
        .init(name: "cubic", signature: "x a=1:-5:5 b=0:-5:5 c=-3:-10:10 d=0:-10:10", body: "a*x**3 + b*x**2 + c*x + d", detail: "Cubic", words: "polynomial"),
    ]

    private static let curves: [Entry] = [
        curve("line", "y = m*x + b", "Straight line", "linear slope", "m=1:-10:10 b=0:-10:10"),
        curve("circle", "(x - a)**2 + (y - b)**2 = c**2", "Circle", "round conic", "a=0:-10:10 b=0:-10:10 c=3:0:10"),
        curve("ellipse", "x**2/a**2 + y**2/b**2 = 1", "Ellipse", "oval conic", "a=5:0.1:10 b=3:0.1:10"),
        curve("hyperbola", "x**2/a**2 - y**2/b**2 = 1", "Hyperbola", "conic", "a=2:0.1:10 b=1:0.1:10"),
        curve("superellipse", "abs(x/a)**n + abs(y/b)**n = 1", "Superellipse", "squircle lame", "a=5:0.1:10 b=4:0.1:10 n=4:0.2:10"),
        curve("heart", "(x**2 + y**2 - 1)**3 = x**2*y**3", "Heart", "love", ""),
        curve("folium", "x**3 + y**3 = 3*a*x*y", "Folium of Descartes", "leaf", "a=2:-5:5"),
        curve("rose", "r = a*cos(k*theta)", "Rose, in polar coordinates", "flower polar petals", "a=4:0:10 k=5:1:12"),
        curve("cardioid", "r = a*(1 - sin(theta))", "Cardioid, in polar coordinates", "heart polar", "a=2:0:10"),
        curve("lemniscate", "r = a*sqrt(cos(2*theta))", "Lemniscate, in polar coordinates", "infinity bernoulli polar", "a=4:0:10"),
        curve("spiral", "r = a*theta for theta in (0, 12*pi)", "Archimedean spiral", "polar", "a=0.2:0:2"),
        curve("lissajous", "(A*sin(a*t), B*sin(b*t))", "Lissajous figure", "parametric oscilloscope", "A=5:0:10 B=4:0:10 a=3:1:12 b=2:1:12"),
        curve("cycloid", "(a*(t - sin(t)), a*(1 - cos(t))) for t in (0, 6*pi)", "Cycloid", "wheel parametric", "a=1:0:5"),
        curve("butterfly", "(sin(t)*(exp(cos(t)) - 2*cos(4*t)), cos(t)*(exp(cos(t)) - 2*cos(4*t)))", "Butterfly", "parametric", ""),
    ]

    private static func parameters(_ signature: String) -> [(name: String, parameter: Parameter?)] {
        signature.split(separator: " ").map { part in
            let sides = part.split(separator: "=")
            guard sides.count == 2 else { return (String(part), nil) }
            let numbers = sides[1].split(separator: ":").compactMap { Double($0) }
            return (String(sides[0]), Parameter(name: String(sides[0]), value: numbers[0], range: numbers[1]...numbers[2]))
        }
    }

    private static func curve(_ name: String, _ text: String, _ detail: String, _ words: String, _ signature: String) -> Entry {
        Entry(name: name, kind: .curve, insert: text + "|", detail: detail, words: words, shows: text, parameters: parameters(signature).compactMap(\.parameter))
    }

    private static let formulaNames = Set(recipes.map(\.name))

    /// Only ever read with names from `recipes`, whose bodies the tests check.
    static let formulas: [String: Formula] = Dictionary(uniqueKeysWithValues: recipes.compactMap { recipe in
        guard let statement = try? GraphStatement(recipe.body) else { return nil }
        let found = parameters(recipe.signature)
        return (recipe.name, Formula(names: found.map(\.name), defaults: found.map { $0.parameter?.value }, body: statement.right))
    })

    // MARK: Completion

    public static let entries: [Entry] = {
        func function(_ name: String, _ detail: String, _ words: String = "", insert: String? = nil, shows: String? = nil) -> Entry {
            Entry(name: name, kind: .function, insert: insert ?? "\(name)(|)", detail: detail, words: words, shows: shows ?? "\(name)(x)")
        }
        let functions = [
            function("sin", "Sine, in radians"), function("cos", "Cosine, in radians"), function("tan", "Tangent, in radians"),
            function("asin", "Inverse sine", "arcsin"), function("acos", "Inverse cosine", "arccos"), function("atan", "Inverse tangent", "arctan"),
            function("atan2", "Angle of the point (x, y)", "arctan", shows: "atan2(y, x)"),
            function("sinh", "Hyperbolic sine"), function("cosh", "Hyperbolic cosine"), function("tanh", "Hyperbolic tangent"),
            function("asinh", "Inverse hyperbolic sine"), function("acosh", "Inverse hyperbolic cosine"), function("atanh", "Inverse hyperbolic tangent"),
            function("sec", "Secant"), function("csc", "Cosecant"), function("cot", "Cotangent"),
            function("exp", "Exponential", "power e"), function("log", "Natural logarithm; log(x, b) for another base", "ln"),
            function("log10", "Logarithm to base 10"), function("log2", "Logarithm to base 2"),
            function("sqrt", "Square root"), function("cbrt", "Cube root"), function("abs", "Absolute value", "modulus"),
            function("floor", "Rounds down"), function("ceil", "Rounds up", "ceiling"), function("round", "Rounds to the nearest whole number"),
            function("sign", "−1, 0 or 1"), function("min", "The smallest", "minimum", shows: "min(x, 1)"), function("max", "The largest", "maximum", shows: "max(x, 1)"),
            function("mean", "The average", "average", shows: "mean([1, 2, 3])"), function("hypot", "Length of the hypotenuse", "distance", shows: "hypot(x, y)"),
            function("gamma", "Gamma function", "factorial"), function("factorial", "Factorial; n! works too", shows: "factorial(n)"),
            function("comb", "Ways to choose k out of n", "binomial choose combinations", shows: "comb(n, k)"),
            function("erf", "Error function"), function("erfc", "Complementary error function"),
            function("j0", "Bessel function of the first kind, order 0", "bessel"), function("j1", "Bessel function of the first kind, order 1", "bessel"),
            function("degrees", "Radians to degrees"), function("radians", "Degrees to radians"),
            function("diff", "Derivative, by what comes second", "derivative slope d/dx", insert: "diff(|, x)", shows: "diff(f(x), x)"),
            function("integral", "Area under a curve, from a to b", "integrate area", insert: "integral(|, t, 0, x)", shows: "integral(f(t), t, a, b)"),
            function("sum", "Adds up over a range", "sigma series total", insert: "sum(| for n in range(1, 10))", shows: "sum(f(n) for n in range(1, 10))"),
            function("prod", "Multiplies over a range", "product pi", insert: "prod(| for n in range(1, 10))", shows: "prod(f(n) for n in range(1, 10))"),
            function("range", "Python’s range: start, stop (left out), step", "values list arange", insert: "range(|)", shows: "x for x in range(0, 10, 2)"),
            function("linspace", "Evenly spaced values, both ends included", "values list", insert: "linspace(|)", shows: "x for x in linspace(0, 1, 5)"),
        ]
        let made = recipes.map { recipe in
            let found = parameters(recipe.signature)
            let call = "\(recipe.name)(\(found.map(\.name).joined(separator: ", ")))"
            // These only mean something on whole numbers, so they come with a range.
            let whole = recipe.name == "poisson" ? "(n, \(call)) for n in range(0, 15)" : recipe.name == "binomial" ? "(k, \(call)) for k in range(0, 11)" : nil
            return Entry(name: recipe.name, kind: .formula, insert: (whole ?? call) + "|", detail: recipe.detail, words: recipe.words, shows: recipe.body, parameters: found.compactMap(\.parameter))
        }
        return functions + made + curves
    }()

    /// Words that are complete as they are: suggesting something longer would only get in the way of Return.
    public static func isWhole(_ word: String) -> Bool {
        constants[word] != nil || ["for", "in", "if", "else", "and", "or", "not"].contains(word) || (GraphTypesetter.greek[word] != nil && !functionNames.contains(word))
    }

    /// The best matches first: names that start with the word, then names and descriptions that hold it.
    public static func matches(_ word: String) -> [Entry] {
        let word = word.lowercased()
        guard !word.isEmpty else { return [] }
        func rank(_ entry: Entry) -> Int? {
            if entry.name == word { return 0 }
            if entry.name.hasPrefix(word) { return 1 }
            guard word.count > 1 else { return nil }
            if entry.words.split(separator: " ").contains(where: { $0.hasPrefix(word) }) { return 2 }
            if entry.name.split(separator: "_").contains(where: { $0.hasPrefix(word) }) { return 2 }
            return word.count > 2 && entry.detail.lowercased().split(whereSeparator: { !$0.isLetter }).contains(where: { $0.hasPrefix(word) }) ? 3 : nil
        }
        return entries.enumerated().compactMap { index, entry in rank(entry).map { (entry, $0, index) } }
            .sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
    }
}

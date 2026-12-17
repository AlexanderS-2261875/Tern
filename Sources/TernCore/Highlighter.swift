import Foundation

public enum TokenKind: UInt8, Sendable {
    case comment, string, number, keyword, type, function, decorator
    case tag, attribute, property, variable
    case iri, prefix, heading, emphasis
    /// The braces, conversion and format around code inside a string.
    case interpolation
    case parameter, member
}

public struct Token: Sendable, Equatable {
    public let range: NSRange
    public let kind: TokenKind

    public init(range: NSRange, kind: TokenKind) {
        self.range = range
        self.kind = kind
    }
}

/// One ordered set of rules compiled into a single alternation. Scanning left to right with one
/// expression is what keeps a `#` inside a string from becoming a comment, and the reverse.
struct Grammar: Sendable {
    private let regex: NSRegularExpression
    private let kinds: [TokenKind]

    /// Patterns must only use non-capturing groups.
    init(_ rules: [(TokenKind, String)], options: NSRegularExpression.Options = [.anchorsMatchLines]) {
        kinds = rules.map(\.0)
        let source = rules.map { "(\($0.1))" }.joined(separator: "|")
        do { regex = try NSRegularExpression(pattern: source, options: options) } catch {
            preconditionFailure("Invalid grammar: \(error)\n\(source)")
        }
        precondition(regex.numberOfCaptureGroups == kinds.count, "A grammar rule uses a capturing group")
    }

    /// Calls `body` for each token until it returns false.
    func scan(_ text: String, in range: NSRange, _ body: (Token) -> Bool) {
        regex.enumerateMatches(in: text, options: [.withTransparentBounds, .withoutAnchoringBounds], range: range) { match, _, stop in
            guard let match, match.range.length > 0 else { return }
            for (i, kind) in kinds.enumerated() where match.range(at: i + 1).location != NSNotFound {
                if !body(Token(range: match.range, kind: kind)) { stop.pointee = true }
                return
            }
        }
    }

    func scan(_ text: String, in range: NSRange, into tokens: inout [Token]) {
        scan(text, in: range) {
            tokens.append($0)
            return true
        }
    }
}

public enum Highlighter {
    /// Tokens in document order, never overlapping.
    public static func tokens(for text: String, language: Language) -> [Token] {
        var tokens: [Token] = []
        let all = NSRange(location: 0, length: (text as NSString).length)
        switch language {
        case .plain: break
        case .python: InterpolationScanner(text: text, style: .python, grammar: Grammars.python).scan(all, into: &tokens)
        case .javascript, .typescript: scanScript(text, in: all, into: &tokens)
        case .html: scanMarkup(text, in: all, html: true, into: &tokens)
        case .xml: scanMarkup(text, in: all, html: false, into: &tokens)
        default: grammar(for: language)?.scan(text, in: all, into: &tokens)
        }
        return tokens
    }

    private static func scanScript(_ text: String, in range: NSRange, into tokens: inout [Token]) {
        InterpolationScanner(text: text, style: .script, grammar: Grammars.script).scan(range, into: &tokens)
    }

    private static func grammar(for language: Language) -> Grammar? {
        switch language {
        case .css: Grammars.css
        case .json: Grammars.json
        case .turtle, .trig, .ntriples, .notation3: Grammars.turtle
        case .sparql: Grammars.sparql
        case .markdown: Grammars.markdown
        case .yaml: Grammars.yaml
        case .toml: Grammars.toml
        case .shell: Grammars.shell
        case .html, .xml, .plain, .python, .javascript, .typescript: nil
        }
    }

    // MARK: Markup

    private static let markupPieces = try! NSRegularExpression(pattern: """
        (<!--[\\s\\S]*?(?:-->|\\z)|<!\\[CDATA\\[[\\s\\S]*?(?:\\]\\]>|\\z))\
        |(<[!?](?:[^>"']|"[^"]*"|'[^']*')*+>?)\
        |(</?[A-Za-z_](?:[^>"'<]|"[^"]*"|'[^']*')*+>?)\
        |(&(?:#x?[0-9A-Fa-f]+|\\w+);)
        """)
    private static let scriptEnd = try! NSRegularExpression(pattern: "</script\\s*>", options: .caseInsensitive)
    private static let styleEnd = try! NSRegularExpression(pattern: "</style\\s*>", options: .caseInsensitive)

    private static func scanMarkup(_ text: String, in range: NSRange, html: Bool, into tokens: inout [Token]) {
        let ns = text as NSString
        var position = range.location
        let end = NSMaxRange(range)

        while position < end,
              let match = markupPieces.firstMatch(in: text, range: NSRange(location: position, length: end - position)) {
            position = NSMaxRange(match.range)
            if match.range(at: 1).location != NSNotFound {
                tokens.append(Token(range: match.range, kind: .comment))
            } else if match.range(at: 2).location != NSNotFound {
                tokens.append(Token(range: match.range, kind: .keyword))
            } else if match.range(at: 4).location != NSNotFound {
                tokens.append(Token(range: match.range, kind: .number))
            } else {
                Grammars.tag.scan(text, in: match.range, into: &tokens)
                guard html else { continue }
                // Hand the body of <script> and <style> to their own grammars.
                let opening = ns.substring(with: match.range).lowercased()
                guard !opening.hasSuffix("/>") else { continue }
                let embedded: (NSRegularExpression, Language)? =
                    if opening.range(of: #"^<script\b"#, options: .regularExpression) != nil {
                        (scriptEnd, opening.contains("json") ? .json : .javascript)
                    } else if opening.range(of: #"^<style\b"#, options: .regularExpression) != nil {
                        (styleEnd, .css)
                    } else { nil }
                if let (closing, language) = embedded {
                    let rest = NSRange(location: position, length: end - position)
                    let close = closing.firstMatch(in: text, range: rest)?.range.location ?? end
                    let body = NSRange(location: position, length: close - position)
                    if let grammar = grammar(for: language) {
                        grammar.scan(text, in: body, into: &tokens)
                    } else {
                        scanScript(text, in: body, into: &tokens)
                    }
                    position = close
                }
            }
        }
    }
}

enum Grammars {
    // The possessive quantifiers matter: without them a long string can exhaust ICU's backtracking stack.
    private static let doubleQuoted = #""(?:[^"\\\n]++|\\[\s\S])*+"?"#
    private static let singleQuoted = #"'(?:[^'\\\n]++|\\[\s\S])*+'?"#
    private static let tripleDouble = #""""(?:[^"\\]++|\\[\s\S]|"(?!""))*+(?:"""|\z)"#
    private static let tripleSingle = #"'''(?:[^'\\]++|\\[\s\S]|'(?!''))*+(?:'''|\z)"#
    private static let anyString = "\(tripleDouble)|\(tripleSingle)|\(doubleQuoted)|\(singleQuoted)"
    private static let number = #"(?<![\w.])(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|(?:\d[\d_]*\.?[\d_]*|\.\d[\d_]*)(?:[eE][+-]?\d+)?)[jnJ]?\b"#

    private static func words(_ list: String) -> String {
        "(?<![\\w.$])(?:" + list.split(separator: " ").joined(separator: "|") + ")(?![\\w$])"
    }

    static let pythonKeywords = "and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield True False None"
    static let pythonBuiltins = "abs all any ascii bin bool breakpoint bytearray bytes callable chr classmethod compile complex delattr dict dir divmod enumerate eval exec filter float format frozenset getattr globals hasattr hash help hex id input int isinstance issubclass iter len list locals map max memoryview min next object oct open ord pow print property range repr reversed round set setattr slice sorted staticmethod str sum super tuple type vars zip Exception ValueError TypeError KeyError IndexError AttributeError RuntimeError StopIteration OSError ImportError FileNotFoundError NotImplementedError"
    static let scriptKeywords = "abstract as async await break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in instanceof interface is keyof let namespace new null of package private protected public readonly return satisfies set static super switch this throw true try type typeof undefined var void while with yield"
    static let sparqlKeywords = "select construct describe ask where from named prefix base optional union minus graph service silent filter bind values undef distinct reduced order by group having asc desc limit offset as not exists in insert delete data load clear drop create add move copy to into using with default all a true false"

    static let python = Grammar([
        (.comment, #"#[^\n]*"#),
        (.string, "(?:(?<!\\w)(?i:br|rb|fr|rf|tr|rt|[rubft]))?(?:\(anyString))"),
        (.decorator, #"^[ \t]*@[\w.]+"#),
        (.function, #"(?<=\bdef )\s*\w+"#),
        (.type, #"(?<=\bclass )\s*\w+"#),
        (.keyword, words(pythonKeywords)),
        (.keyword, #"^[ \t]*(?:match|case|type)(?=[ \t]+[^=\s.,):])"#),
        (.variable, words("self cls")),
        (.type, words(pythonBuiltins)),
        (.number, number),
        (.function, #"\b[A-Za-z_]\w*(?=\()"#),
    ])

    static let script = Grammar([
        (.comment, #"//[^\n]*|/\*[\s\S]*?(?:\*/|\z)"#),
        (.string, "\(doubleQuoted)|\(singleQuoted)|`(?:[^`\\\\]++|\\\\[\\s\\S])*+`?"),
        (.string, #"(?<=[=(,:;!&|?{}\[\n]\s{0,4})/(?![/*\s])(?:[^/\\\n\[]|\\.|\[(?:[^\]\\\n]|\\.)*+\])++/[a-z]*"#),
        (.decorator, #"@[A-Za-z_]\w*"#),
        (.tag, #"(?<=[\s(>{]<|</)[A-Za-z][\w.]*"#),
        (.function, #"(?<=\bfunction )\s*[\w$]+"#),
        (.type, #"(?<=\b(?:class|interface|enum|extends) )\s*[\w$]+"#),
        (.keyword, words(scriptKeywords)),
        (.type, words("string number boolean any unknown never object symbol bigint Array Promise Map Set Record Partial Object String Number Boolean Date Math JSON Error console window document")),
        (.number, number),
        (.function, #"(?<![\w$])[A-Za-z_$][\w$]*(?=\()"#),
    ])

    static let css = Grammar([
        (.comment, #"/\*[\s\S]*?(?:\*/|\z)|(?<!:)//[^\n]*"#),
        (.string, #"(?<=url\()[^)"'\n]+"#),
        (.string, "\(doubleQuoted)|\(singleQuoted)"),
        (.keyword, #"@[\w-]+|!important"#),
        (.variable, #"--[\w-]+|\$[\w-]+"#),
        (.property, #"(?<![\w.#&:-])[a-zA-Z-]+(?=\s*:[^{};]*(?:[;}]|\z))"#),
        (.number, #"#(?:[0-9a-fA-F]{8}|[0-9a-fA-F]{6}|[0-9a-fA-F]{3,4})(?![\w-])"#),
        (.number, #"(?<![\w-])[+-]?(?:\d+\.?\d*|\.\d+)(?:%|[a-zA-Z]+)?"#),
        (.type, #"[.#][A-Za-z_-][\w-]*"#),
        (.attribute, #"::?[a-z-]+(?=[\s,{(.:)])"#),
        (.function, #"[\w-]+(?=\()"#),
        (.tag, #"(?<![\w-])(?:html|body|main|header|footer|nav|section|article|aside|div|span|p|a|ul|ol|li|img|svg|button|input|select|textarea|form|label|table|thead|tbody|tr|td|th|h[1-6]|pre|code|video|figure)(?=[\s,.:#\[{>+~])"#),
    ])

    static let json = Grammar([
        (.comment, #"//[^\n]*|/\*[\s\S]*?(?:\*/|\z)"#),
        // JSON-LD keywords such as "@context" read as language, not data.
        (.keyword, #""@[a-z]+""#),
        (.property, #""(?:[^"\\\n]++|\\.)*+"(?=\s*:)"#),
        (.string, doubleQuoted),
        (.keyword, words("true false null")),
        (.number, #"-?\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#),
    ])

    private static let iri = #"<(?:[^\x00-\x20<>"{}|^`\\]++|\\[uU][0-9A-Fa-f]{4,8})*+>"#
    private static let prefixName = #"(?<![\w:])(?:\p{L}(?:[\p{L}\p{N}_\-]|\.(?=[\p{L}\p{N}_.\-]*:))*+)?:"#
    private static let localName = #"(?<=:)(?:[\p{L}\p{N}_:\-]|%[0-9A-Fa-f]{2}|\\[_~.\-!$&'()*+,;=/?#@%]|\.(?=[\p{L}\p{N}_:%\\.\-]))++"#
    private static let blankNode = #"_:[\p{L}\p{N}_](?:[\p{L}\p{N}_\-]|\.(?=[\p{L}\p{N}_\-]))*+"#

    private static let rdfTerms: [(TokenKind, String)] = [
        (.iri, iri),
        (.string, anyString),
        (.variable, blankNode),
        (.prefix, prefixName),
        (.property, localName),
    ]

    static let turtle = Grammar(
        [(.comment, #"#[^\n]*"#), (.keyword, #"@(?:prefix|base|forSome|forAll)\b"#), (.attribute, #"(?<=["'])@[A-Za-z]+(?:-[A-Za-z0-9]+)*"#)]
        + [(.keyword, #"(?<![\w:@\-])(?i:prefix|base|graph)(?=\s+[^\s.;,])"#)]
        + rdfTerms
        + [
            (.keyword, #"(?<=[\s;\[}]|^)a(?=[\s<\[])|=>|<="#),
            (.keyword, #"(?<![\w:\-])(?:true|false)(?![\w:\-])"#),
            (.number, #"(?<![\w:.\-])[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?"#),
            (.attribute, #"\^\^"#),
            (.variable, #"\?\w+"#),
        ])

    static let sparql = Grammar(
        [(.comment, #"#[^\n]*"#), (.attribute, #"(?<=["'])@[A-Za-z]+(?:-[A-Za-z0-9]+)*"#), (.variable, #"[?$]\w+"#)]
        + [(.keyword, "(?<![\\w:\\-])(?i:" + sparqlKeywords.split(separator: " ").joined(separator: "|") + ")(?![\\w:\\-])")]
        + rdfTerms
        + [
            (.function, #"(?<![\w:])[A-Za-z_]\w*(?=\s*\()"#),
            (.number, #"(?<![\w:.])\d+(?:\.\d+)?(?:[eE][+-]?\d+)?"#),
            (.attribute, #"\^\^"#),
        ])

    /// The inside of one tag, angle brackets included.
    static let tag = Grammar([
        (.prefix, #"(?<=<|</)[\w.\-]+:"#),
        (.tag, #"</?|(?<=[<:/])[\w.\-]+(?=[\s/>]|\z)|/?>"#),
        (.string, #""[^"]*+"?|'[^']*+'?"#),
        (.attribute, #"[\w:@.#\-]+(?=\s*=)|[\w:@.\-]+"#),
    ])

    static let markdown = Grammar([
        (.string, #"^(?:```|~~~)[\s\S]*?(?:^(?:```|~~~)[ \t]*$|\z)"#),
        (.heading, #"^#{1,6}[ \t][^\n]*"#),
        (.comment, #"<!--[\s\S]*?(?:-->|\z)|^>[^\n]*"#),
        (.string, #"`[^`\n]+`"#),
        (.emphasis, #"\*\*[^*\n]+\*\*|__[^_\n]+__"#),
        (.iri, #"!?\[[^\]\n]*\]\([^)\n]*\)|https?://[^\s)>]+"#),
        (.keyword, #"^[ \t]*(?:[-*+]|\d+\.)(?=[ \t])"#),
    ])

    static let yaml = Grammar([
        (.comment, #"(?:(?<=\s)|^)#[^\n]*"#),
        (.property, #"^[ \t]*(?:-[ \t]+)*[\w./$@-]+(?=[ \t]*:(?:\s|$))"#),
        (.string, "\(doubleQuoted)|(?<![\\w])\(singleQuoted)"),
        (.keyword, #"^(?:---|\.\.\.)[ \t]*$|(?<=[:\-,\[][ \t])(?:true|false|null|yes|no|on|off)(?=\s*(?:$|[,\]}#]))"#),
        (.variable, #"(?<=\s)[&*][\w-]+|(?<=\s)!!?[\w/-]+"#),
        (.number, #"(?<=[:\-,\[][ \t])-?\d+(?:\.\d+)?(?=\s*(?:$|[,\]}#]))"#),
    ])

    static let toml = Grammar([
        (.comment, #"#[^\n]*"#),
        (.heading, #"^[ \t]*\[\[?[^\[\]\n]+\]\]?[ \t]*(?=$|#)"#),
        (.property, #"^[ \t]*[\w."'-]+(?=[ \t]*=)"#),
        (.string, anyString),
        (.keyword, words("true false")),
        (.number, #"(?<![\w.-])[+-]?\d[\w.:+-]*"#),
    ])

    static let shell = Grammar([
        (.comment, #"(?:(?<=\s)|^)#[^\n]*"#),
        (.string, #""(?:[^"\\]++|\\[\s\S])*+"?|'[^']*+'?"#),
        (.variable, #"\$\{[^}\n]*\}|\$[\w@#?*!$-]|\$\w+|^[ \t]*\w+(?==)"#),
        (.keyword, words("if then elif else fi for while until do done case esac in function return export local readonly source set unset echo exit cd")),
        (.number, #"(?<![\w.-])\d+\b"#),
    ])
}

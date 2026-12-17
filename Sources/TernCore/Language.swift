import Foundation

public enum Language: String, CaseIterable, Sendable, Identifiable {
    case python, javascript, typescript, html, css, json
    case turtle, trig, ntriples, notation3, sparql, xml
    case markdown, yaml, toml, shell, plain

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .python: "Python"
        case .javascript: "JavaScript"
        case .typescript: "TypeScript"
        case .html: "HTML"
        case .css: "CSS"
        case .json: "JSON"
        case .turtle: "Turtle"
        case .trig: "TriG"
        case .ntriples: "N-Triples / N-Quads"
        case .notation3: "Notation3"
        case .sparql: "SPARQL"
        case .xml: "XML / RDF-XML"
        case .markdown: "Markdown"
        case .yaml: "YAML"
        case .toml: "TOML"
        case .shell: "Shell"
        case .plain: "Plain Text"
        }
    }

    public var lineComment: String? {
        switch self {
        case .python, .turtle, .trig, .ntriples, .notation3, .sparql, .yaml, .toml, .shell: "#"
        case .javascript, .typescript: "//"
        case .html, .xml, .markdown, .css, .json, .plain: nil
        }
    }

    public var blockComment: (open: String, close: String)? {
        switch self {
        case .html, .xml, .markdown: ("<!--", "-->")
        case .css: ("/*", "*/")
        default: nil
        }
    }

    public var defaultIndentWidth: Int {
        switch self {
        case .javascript, .typescript, .html, .css, .json, .yaml, .xml: 2
        default: 4
        }
    }

    public var isTurtleFamily: Bool {
        switch self {
        case .turtle, .trig, .ntriples, .notation3: true
        default: false
        }
    }

    private static let byExtension: [String: Language] = [
        "py": .python, "pyi": .python, "pyw": .python,
        "js": .javascript, "mjs": .javascript, "cjs": .javascript, "jsx": .javascript,
        "ts": .typescript, "tsx": .typescript, "mts": .typescript, "cts": .typescript,
        "html": .html, "htm": .html, "vue": .html, "svelte": .html, "jinja": .html, "j2": .html,
        "css": .css, "scss": .css, "less": .css,
        "json": .json, "jsonld": .json, "jsonc": .json, "geojson": .json, "webmanifest": .json, "ipynb": .json,
        "ttl": .turtle, "turtle": .turtle, "shacl": .turtle,
        "trig": .trig, "nt": .ntriples, "nq": .ntriples, "n3": .notation3,
        "rq": .sparql, "sparql": .sparql, "ru": .sparql,
        "rdf": .xml, "owl": .xml, "xml": .xml, "rdfs": .xml, "svg": .xml, "xsd": .xml, "xsl": .xml, "plist": .xml,
        "md": .markdown, "markdown": .markdown,
        "yaml": .yaml, "yml": .yaml,
        "toml": .toml, "lock": .toml,
        "sh": .shell, "zsh": .shell, "bash": .shell, "env": .shell,
    ]

    /// Extensions that only promise "some RDF serialization", so the content decides.
    private static let ambiguousRDF: Set<String> = ["rdf", "owl", "rdfs"]

    public static func detect(filename: String, content: String) -> Language {
        let ext = (filename as NSString).pathExtension.lowercased()
        let head = content.prefix(4000)

        if ambiguousRDF.contains(ext) {
            let start = head.drop { $0.isWhitespace || $0 == "\u{FEFF}" }
            if start.hasPrefix("<?xml") || start.hasPrefix("<!") || start.hasPrefix("<rdf:") { return .xml }
            if start.hasPrefix("{") { return .json }
            if start.range(of: #"(?im)^\s*(@prefix|@base|prefix|base)\s"#, options: .regularExpression) != nil {
                return .turtle
            }
            return .xml
        }
        if let language = byExtension[ext] { return language }
        switch filename {
        case ".zshrc", ".bashrc", ".bash_profile", ".zprofile", ".env", ".gitignore": return .shell
        default: break
        }
        if head.hasPrefix("#!") {
            let firstLine = head.prefix { !$0.isNewline }
            if firstLine.contains("python") || firstLine.contains("uv run") { return .python }
            if firstLine.contains("node") { return .javascript }
            if firstLine.contains("sh") { return .shell }
        }
        return .plain
    }
}

import Foundation

/// Writes the declarations of well-known RDF prefixes, so that `rdfs:` can be used without looking up its IRI.
public enum Prefixes {
    /// The IRI everybody means by a prefix such as `rdfs`.
    public static func iri(for name: String) -> String? { TurtleChecker.wellKnownPrefixes[name] }

    public static var names: [String] { TurtleChecker.wellKnownPrefixes.keys.sorted() }

    /// Whether files in this language declare prefixes.
    public static func areDeclared(in language: Language) -> Bool {
        language == .sparql || (language.isTurtleFamily && language != .ntriples)
    }

    /// The rest of `@prefix rdfs:`, when the caret stands at the end of such a line: ` <http://…#> .`
    public static func ending(at caret: Int, in text: String, language: Language) -> String? {
        let ns = text as NSString
        guard areDeclared(in: language), caret <= ns.length else { return nil }
        let line = ns.lineRange(for: NSRange(location: caret, length: 0))
        let before = ns.substring(with: NSRange(location: line.location, length: caret - line.location))
        let after = ns.substring(with: NSRange(location: caret, length: NSMaxRange(line) - caret))
        guard after.allSatisfy(\.isWhitespace), let match = before.wholeMatch(of: /\s*(@?)(?i:prefix)\s+([^\s:]+):/), let iri = iri(for: String(match.2)) else { return nil }
        return " <\(iri)>" + (match.1.isEmpty ? "" : " .")
    }

    /// Whether a prefix name is being typed after `@prefix`.
    public static func isDeclaring(at caret: Int, in text: NSString) -> Bool {
        let line = text.lineRange(for: NSRange(location: min(caret, text.length), length: 0)).location
        return text.substring(with: NSRange(location: line, length: caret - line)).wholeMatch(of: /\s*@?(?i:prefix)\s+[^\s:]*:?/) != nil
    }

    public static func isDeclared(_ name: String, in text: String) -> Bool {
        // More than one may stand on a line, but not in a comment.
        let pattern = #"^(?:[^#\n"'<]|<[^>\n]*>)*?(?<![\w:])@?(?i:prefix)\s+"# + NSRegularExpression.escapedPattern(for: name) + ":"
        return text.range(of: "(?m)" + pattern, options: .regularExpression) != nil
    }

    /// What to add above so that the well-known prefixes used in `range` are declared.
    public static func declarations(for range: NSRange, in text: String, language: Language) -> LSP.TextEdit? {
        let ns = text as NSString
        guard areDeclared(in: language), range.length > 0, NSMaxRange(range) <= ns.length else { return nil }
        // Names in strings and comments do not count, which only the text around them can tell. In a huge file the line has to do.
        let line = ns.lineRange(for: range)
        let start = NSMaxRange(range) <= 200_000 ? 0 : line.location
        let tokens = Highlighter.tokens(for: ns.substring(with: NSRange(location: start, length: NSMaxRange(line) - start)), language: language)
        var missing: [(name: String, iri: String)] = []
        var first = range.location
        for (i, token) in tokens.enumerated() where token.kind == .prefix && token.range.location + start >= range.location && token.range.location + start < NSMaxRange(range) {
            let used = NSRange(location: token.range.location + start, length: token.range.length)
            let name = String(ns.substring(with: used).dropLast())
            guard let iri = iri(for: name), !missing.contains(where: { $0.name == name }) else { continue }
            if i > 0, tokens[i - 1].kind == .keyword,
               ns.substring(with: NSRange(location: tokens[i - 1].range.location + start, length: tokens[i - 1].range.length)).lowercased().hasSuffix("prefix") { continue }
            guard !isDeclared(name, in: text) else { continue }
            if missing.isEmpty { first = used.location }
            missing.append((name, iri))
        }
        guard !missing.isEmpty else { return nil }
        let edit = Editing.declarePrefixes(missing, in: text, language: language, before: first)
        return LSP.TextEdit(range: edit.range, text: edit.replacement)
    }
}

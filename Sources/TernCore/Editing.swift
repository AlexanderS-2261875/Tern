import Foundation

/// Editing behaviour as plain functions on text, so it can be tested without a text view.
public enum Editing {
    /// Where deleting or moving by a word from `offset` should stop: after any spaces, at the end of one run of
    /// letters or one run of symbols, so `"): #` loses only the `#`. Never goes past the end of the line's text.
    public static func wordBoundary(in text: NSString, from offset: Int, forward: Bool) -> Int {
        enum Kind { case space, word, symbol, newline }
        func kind(_ index: Int) -> Kind? {
            guard index >= 0, index < text.length else { return nil }
            let unit = text.character(at: index)
            if unit == 10 || unit == 13 { return .newline }
            if unit == 32 || unit == 9 { return .space }
            guard let scalar = Unicode.Scalar(unit) else { return .word }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "_" ? .word : .symbol
        }
        let step = forward ? 1 : -1
        var index = offset
        func next() -> Kind? { kind(forward ? index : index - 1) }
        guard let first = next() else { return offset }
        if first == .newline { return offset + step }
        while next() == .space { index += step }
        guard let run = next(), run != .newline else { return index }
        while next() == run { index += step }
        return index
    }

    public struct Edit: Equatable, Sendable {
        public var range: NSRange
        public var replacement: String
        public var selection: NSRange

        public init(range: NSRange, replacement: String, selection: NSRange) {
            self.range = range
            self.replacement = replacement
            self.selection = selection
        }
    }

    /// The indent used by a file, or the language's default if the file does not say.
    public static func indentUnit(of text: String, language: Language) -> String {
        var counts: [Int: Int] = [:]
        var previous = 0
        for line in text.prefix(100_000).split(whereSeparator: \.isNewline) {
            if line.first == "\t" { return "\t" }
            let width = line.prefix { $0 == " " }.count
            if width == line.count { continue }
            let step = width - previous
            if [2, 4, 8].contains(step) { counts[step, default: 0] += 1 }
            previous = width
        }
        let best = counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        return String(repeating: " ", count: best ?? language.defaultIndentWidth)
    }

    public static func newline(in text: NSString, selection: NSRange, language: Language, unit: String) -> Edit {
        let lineStart = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let before = text.substring(with: NSRange(location: lineStart, length: selection.location - lineStart))
        var indent = String(before.prefix { $0 == " " || $0 == "\t" })
        let code = trimmedCode(before, language: language)

        let next = NSMaxRange(selection) < text.length ? text.substring(with: NSRange(location: NSMaxRange(selection), length: 1)) : ""
        let pairs: [Character: String] = ["{": "}", "[": "]", "(": ")"]

        if let last = code.last, let closer = pairs[last] {
            let inner = "\n" + indent + unit
            let tail = next == closer ? "\n" + indent : ""
            return Edit(range: selection, replacement: inner + tail,
                        selection: NSRange(location: selection.location + inner.utf16.count, length: 0))
        }
        if language == .python {
            if code.hasSuffix(":") {
                indent += unit
            } else if code.range(of: #"^\s*(return|pass|break|continue|raise)\b"#, options: .regularExpression) != nil {
                indent = removingOneLevel(indent, unit: unit)
            }
        } else if language == .turtle || language == .trig {
            if code.hasSuffix(";"), indent.isEmpty {
                indent = unit
            } else if code.hasSuffix(" .") || code.hasSuffix(" ]."), language == .turtle {
                indent = ""
            }
        }
        let replacement = "\n" + indent
        return Edit(range: selection, replacement: replacement,
                    selection: NSRange(location: selection.location + replacement.utf16.count, length: 0))
    }

    /// The line without its trailing comment and whitespace.
    private static func trimmedCode(_ line: String, language: Language) -> String {
        var end = (line as NSString).length
        if let comment = Highlighter.tokens(for: line, language: language).last(where: { $0.kind == .comment }),
           NSMaxRange(comment.range) == end {
            end = comment.range.location
        }
        var code = (line as NSString).substring(to: end)
        while code.last?.isWhitespace == true { code.removeLast() }
        return code
    }

    static func removingOneLevel(_ indent: String, unit: String) -> String {
        if indent.hasSuffix(unit) { return String(indent.dropLast(unit.count)) }
        return String(indent.dropLast(min(indent.count, unit.count)))
    }

    private static func selectedLines(_ text: NSString, _ selection: NSRange) -> (range: NSRange, lines: [String]) {
        var range = text.lineRange(for: selection)
        // A selection that stops at the very start of a line does not include that line.
        if selection.length > 0, range.length > 0 {
            range = text.lineRange(for: NSRange(location: selection.location, length: selection.length - 1))
        }
        var body = text.substring(with: range)
        if body.hasSuffix("\n") {
            body.removeLast()
            range.length -= 1
        }
        return (range, body.components(separatedBy: "\n"))
    }

    private static func replaceLines(_ range: NSRange, _ old: [String], with new: [String], selection: NSRange) -> Edit {
        let replacement = new.joined(separator: "\n")
        let length = replacement.utf16.count
        if selection.length > 0 {
            return Edit(range: range, replacement: replacement, selection: NSRange(location: range.location, length: length))
        }
        let shift = new[0].utf16.count - old[0].utf16.count
        let caret = min(max(range.location, selection.location + shift), range.location + length)
        return Edit(range: range, replacement: replacement, selection: NSRange(location: caret, length: 0))
    }

    public static func indent(_ text: NSString, selection: NSRange, unit: String) -> Edit {
        let (range, lines) = selectedLines(text, selection)
        let new = lines.map { $0.isEmpty && lines.count > 1 ? $0 : unit + $0 }
        return replaceLines(range, lines, with: new, selection: selection)
    }

    public static func outdent(_ text: NSString, selection: NSRange, unit: String) -> Edit {
        let (range, lines) = selectedLines(text, selection)
        let new = lines.map { line in
            let indent = String(line.prefix { $0 == " " || $0 == "\t" })
            return removingOneLevel(indent, unit: unit) + line.dropFirst(indent.count)
        }
        return replaceLines(range, lines, with: new, selection: selection)
    }

    public static func toggleComment(_ text: NSString, selection: NSRange, language: Language) -> Edit? {
        let (range, lines) = selectedLines(text, selection)
        let isBlank: (String) -> Bool = { $0.allSatisfy(\.isWhitespace) }

        if let marker = language.lineComment {
            let content = lines.filter { !isBlank($0) }
            let targets = content.isEmpty ? lines : content
            let isCommented = targets.allSatisfy { $0.drop(while: \.isWhitespace).hasPrefix(marker) }
            let column = targets.map { $0.prefix(while: \.isWhitespace).count }.min() ?? 0
            let new = lines.map { line -> String in
                if isCommented {
                    let indent = line.prefix(while: \.isWhitespace)
                    var rest = line.dropFirst(indent.count)
                    guard rest.hasPrefix(marker) else { return line }
                    rest = rest.dropFirst(marker.count)
                    if rest.first == " " { rest = rest.dropFirst() }
                    return String(indent + rest)
                }
                if isBlank(line), !content.isEmpty { return line }
                return String(line.prefix(column)) + marker + " " + line.dropFirst(column)
            }
            return replaceLines(range, lines, with: new, selection: selection)
        }

        guard let (open, close) = language.blockComment else { return nil }
        let body = lines.joined(separator: "\n")
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let indent = String(body.prefix { $0 == " " || $0 == "\t" })
        let new: String
        if trimmed.hasPrefix(open), trimmed.hasSuffix(close), trimmed.count >= open.count + close.count {
            new = indent + trimmed.dropFirst(open.count).dropLast(close.count).trimmingCharacters(in: .whitespaces)
        } else {
            new = indent + open + " " + body.dropFirst(indent.count) + " " + close
        }
        return replaceLines(range, lines, with: new.components(separatedBy: "\n"), selection: selection)
    }

    private static let voidTags: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"]

    /// The closing tag to add after typing ">", given the text up to and including it.
    public static func closingTag(after text: String) -> String? {
        guard let match = text.suffix(2000).firstMatch(of: /<([A-Za-z][\w:\-]*)(?:[^<>"']|"[^"]*"|'[^']*')*>$/) else { return nil }
        guard !match.0.hasSuffix("/>") else { return nil }
        let name = String(match.1)
        return voidTags.contains(name.lowercased()) ? nil : "</\(name)>"
    }

    /// Where a new `@prefix` line belongs: after the last one, or after the comments a file starts with.
    public static func declarePrefix(_ name: String, iri: String, in text: String, language: Language, before use: Int? = nil) -> Edit {
        declarePrefixes([(name, iri)], in: text, language: language, before: use)
    }

    /// `use` is where the prefixes are needed: declarations further down do not reach it.
    static func declarePrefixes(_ prefixes: [(name: String, iri: String)], in text: String, language: Language, before use: Int? = nil) -> Edit {
        let ns = text as NSString
        let sparql = language == .sparql
        let lines = prefixes.map { sparql ? "PREFIX \($0.name): <\($0.iri)>\n" : "@prefix \($0.name): <\($0.iri)> .\n" }.joined()
        let end = use.map { ns.lineRange(for: NSRange(location: min($0, ns.length), length: 0)).location } ?? ns.length
        let existing = try! NSRegularExpression(pattern: #"^[ \t]*@?(?:prefix|base)\s[^\n]*\n?"#, options: [.anchorsMatchLines, .caseInsensitive])
        let last = existing.matches(in: text, range: NSRange(location: 0, length: end)).last
        // Comments belong to the file, not to what comes next, when an empty line follows them.
        let opening = text.range(of: #"\A(?:[ \t]*#[^\n]*\n)+[ \t]*\n"#, options: .regularExpression).map { NSMaxRange(NSRange($0, in: text)) } ?? 0
        let location = last.map { NSMaxRange($0.range) } ?? (opening <= end ? opening : 0)
        let needsNewline = location > 0 && ns.character(at: location - 1) != 10
        let replacement = (needsNewline ? "\n" : "") + lines + (last == nil && ns.length > location ? "\n" : "")
        return Edit(range: NSRange(location: location, length: 0), replacement: replacement,
                    selection: NSRange(location: location + replacement.utf16.count, length: 0))
    }

    /// Combines edits into one, so they undo together. The caret ends up `caret` characters into the first edit's text.
    public static func merge(_ edits: [LSP.TextEdit], in text: NSString, caret: Int? = nil) -> Edit? {
        guard let main = edits.first else { return nil }
        let ordered = edits.enumerated().sorted { ($0.element.range.location, $0.offset == 0 ? 1 : 0) < ($1.element.range.location, $1.offset == 0 ? 1 : 0) }
        let start = ordered[0].element.range.location
        var position = start
        var replacement = ""
        var selection = 0
        for (i, edit) in ordered {
            // Overlapping or out-of-range edits mean the text changed underneath; apply none of them.
            guard edit.range.location >= position, NSMaxRange(edit.range) <= text.length else { return nil }
            replacement += text.substring(with: NSRange(location: position, length: edit.range.location - position))
            if i == 0 { selection = replacement.utf16.count + (caret ?? main.text.utf16.count) }
            replacement += edit.text
            position = NSMaxRange(edit.range)
        }
        return Edit(range: NSRange(location: start, length: position - start), replacement: replacement,
                    selection: NSRange(location: start + selection, length: 0))
    }

    /// The smallest edit that turns one text into another, keeping the caret on the same spot where possible.
    public static func difference(from old: NSString, to new: NSString, caret: Int) -> Edit? {
        var prefix = 0
        let shortest = min(old.length, new.length)
        while prefix < shortest, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        if prefix == old.length, prefix == new.length { return nil }
        var suffix = 0
        while suffix < shortest - prefix, old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
        let range = NSRange(location: prefix, length: old.length - prefix - suffix)
        let replacement = new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix))
        let moved: Int
        if caret <= prefix {
            moved = caret
        } else if caret >= NSMaxRange(range) {
            moved = caret + new.length - old.length
        } else {
            // Inside the change: stay on the same line and column.
            let before = LineIndex(old), after = LineIndex(new)
            let line = after.range(ofLine: before.line(at: caret))
            moved = min(line.location + before.column(at: caret) - 1, NSMaxRange(line))
        }
        return Edit(range: range, replacement: replacement, selection: NSRange(location: moved, length: 0))
    }

    /// The partner of the bracket next to the caret, ignoring brackets in strings and comments.
    public static func matchingBracket(in text: NSString, caret: Int, tokens: [Token]) -> (Int, Int)? {
        let pairs: [(unichar, unichar)] = [(40, 41), (91, 93), (123, 125)]
        func isCode(_ offset: Int) -> Bool {
            var low = 0, high = tokens.count
            while low < high {
                let mid = (low + high) / 2
                if NSMaxRange(tokens[mid].range) <= offset { low = mid + 1 } else { high = mid }
            }
            guard low < tokens.count, tokens[low].range.contains(offset) else { return true }
            return ![.string, .comment, .iri].contains(tokens[low].kind)
        }
        for offset in [caret - 1, caret] where offset >= 0 && offset < text.length {
            let character = text.character(at: offset)
            guard let pair = pairs.first(where: { $0.0 == character || $0.1 == character }), isCode(offset) else { continue }
            let step = character == pair.0 ? 1 : -1
            var depth = 0
            var position = offset
            var budget = 50_000
            while position >= 0, position < text.length, budget > 0 {
                let current = text.character(at: position)
                if current == pair.0 || current == pair.1, isCode(position) {
                    depth += current == character ? 1 : -1
                    if depth == 0 { return (offset, position) }
                }
                position += step
                budget -= 1
            }
        }
        return nil
    }
}

public enum FuzzyMatch {
    /// Higher is better; nil means no match. Favors file names over folders and runs over scattered letters.
    public static func score(_ query: String, path: String) -> Int? {
        let needle = Array(query.lowercased().filter { !$0.isWhitespace })
        guard !needle.isEmpty else { return 0 }
        let haystack = Array(path.lowercased())
        let nameStart = (haystack.lastIndex(of: "/") ?? -1) + 1
        func match(from start: Int) -> Int? {
            var index = 0, score = 0, previous = -2
            for i in start..<haystack.count where index < needle.count && haystack[i] == needle[index] {
                score += 1
                if i == previous + 1 { score += 4 }
                if i == start || "/_-. ".contains(haystack[i - 1]) { score += 3 }
                previous = i
                index += 1
            }
            return index == needle.count ? score : nil
        }
        if let inName = match(from: nameStart) { return inName * 10 + 1000 - min(haystack.count, 500) }
        return match(from: 0).map { $0 * 10 - min(haystack.count, 500) }
    }
}

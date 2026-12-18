import Foundation

/// Turns Markdown into HTML for the preview: the common core plus tables, task lists and strikethrough.
/// HTML written in the Markdown is passed through, so the preview must not run scripts.
public struct Markdown {
    private var references: [String: (url: String, title: String?)] = [:]

    public init() {}

    public static func html(_ text: String) -> String {
        var markdown = Markdown()
        return markdown.html(text)
    }

    public mutating func html(_ text: String) -> String {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\t", with: "    ")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // Front matter is settings, not text.
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { lines.removeSubrange(0...end) }
        references = [:]
        var inFence: String?
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = inFence {
                if trimmed.hasPrefix(fence) { inFence = nil }
            } else if let fence = Self.fence(line) {
                inFence = fence.marker
            } else if let reference = Self.reference(line) {
                references[reference.label] = (reference.url, reference.title)
            }
        }
        return blocks(lines, tight: false)
    }

    // MARK: Blocks

    private func blocks(_ lines: [String], tight: Bool) -> String {
        var out = ""
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if Self.isBlank(line) { i += 1; continue }

            if let fence = Self.fence(line) {
                var code: [String] = []
                i += 1
                while i < lines.count {
                    let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix(fence.marker), trimmed.allSatisfy({ $0 == fence.marker.first }) { i += 1; break }
                    code.append(String(lines[i].dropFirst(min(fence.indent, Self.indent(of: lines[i])))))
                    i += 1
                }
                out += Self.codeBlock(code.joined(separator: "\n"), info: fence.info)
                continue
            }
            if let heading = Self.heading(line) {
                out += "<h\(heading.level) id=\"\(Self.slug(heading.text))\">\(inline(heading.text))</h\(heading.level)>\n"
                i += 1
                continue
            }
            if Self.isRule(line) {
                out += "<hr>\n"
                i += 1
                continue
            }
            if Self.isQuote(line) {
                var quoted: [String] = []
                while i < lines.count, !Self.isBlank(lines[i]), Self.isQuote(lines[i]) || !startsBlock(lines, at: i) {
                    var rest = Substring(lines[i].drop { $0 == " " })
                    if rest.hasPrefix(">") { rest = rest.dropFirst(); if rest.hasPrefix(" ") { rest = rest.dropFirst() } }
                    quoted.append(String(rest))
                    i += 1
                }
                out += "<blockquote>\n\(blocks(quoted, tight: false))</blockquote>\n"
                continue
            }
            if let marker = Self.listMarker(line) {
                out += list(lines, at: &i, first: marker)
                continue
            }
            if let table = table(lines, at: &i) {
                out += table
                continue
            }
            if Self.isHTMLBlock(line) {
                var raw: [String] = []
                while i < lines.count, !Self.isBlank(lines[i]) { raw.append(lines[i]); i += 1 }
                out += raw.joined(separator: "\n") + "\n"
                continue
            }
            if Self.indent(of: line) >= 4 {
                var code: [String] = []
                while i < lines.count, Self.isBlank(lines[i]) || Self.indent(of: lines[i]) >= 4 { code.append(String(lines[i].dropFirst(4))); i += 1 }
                while code.last.map(Self.isBlank) == true { code.removeLast() }
                out += Self.codeBlock(code.joined(separator: "\n"), info: "")
                continue
            }
            if Self.reference(line) != nil { i += 1; continue }

            var paragraph = [line]
            i += 1
            var level: Int?
            while i < lines.count, !Self.isBlank(lines[i]) {
                let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
                if Self.indent(of: lines[i]) < 4, !trimmed.isEmpty, trimmed.allSatisfy({ $0 == "=" }) || trimmed.allSatisfy({ $0 == "-" }) {
                    level = trimmed.first == "=" ? 1 : 2
                    i += 1
                    break
                }
                if startsBlock(lines, at: i) { break }
                paragraph.append(lines[i])
                i += 1
            }
            var text = paragraph.map { String($0.drop { $0 == " " }) }.joined(separator: "\n")
            while text.hasSuffix(" ") { text.removeLast() }
            if let level {
                out += "<h\(level) id=\"\(Self.slug(text))\">\(inline(text))</h\(level)>\n"
            } else {
                out += tight ? inline(text) + "\n" : "<p>\(inline(text))</p>\n"
            }
        }
        return out
    }

    /// Whether a line ends the paragraph before it.
    private func startsBlock(_ lines: [String], at index: Int) -> Bool {
        let line = lines[index]
        if Self.fence(line) != nil || Self.heading(line) != nil || Self.isRule(line) || Self.isQuote(line) || Self.isHTMLBlock(line) { return true }
        // A list only interrupts text when it clearly is one: "2012. A year" stays a sentence.
        if let marker = Self.listMarker(line) { return !marker.rest.isEmpty && (marker.number ?? 1) == 1 }
        return false
    }

    private func list(_ lines: [String], at i: inout Int, first: ListMarker) -> String {
        var items: [[String]] = []
        var loose = false
        while i < lines.count, let marker = Self.listMarker(lines[i]), marker.isOrdered == first.isOrdered, marker.bullet == first.bullet, marker.indent < first.indent + 2 {
            var item = [marker.rest]
            i += 1
            while i < lines.count {
                let line = lines[i]
                if Self.isBlank(line) {
                    guard let next = lines[i...].firstIndex(where: { !Self.isBlank($0) }) else { break }
                    if Self.indent(of: lines[next]) >= marker.width {
                        item += Array(repeating: "", count: next - i)
                        i = next
                        continue
                    }
                    if let sibling = Self.listMarker(lines[next]), sibling.isOrdered == first.isOrdered, sibling.bullet == first.bullet { loose = true; i = next }
                    break
                }
                if Self.indent(of: line) >= marker.width {
                    item.append(String(line.dropFirst(marker.width)))
                } else if Self.listMarker(line) != nil || startsBlock(lines, at: i) {
                    break
                } else {
                    item.append(String(line.drop { $0 == " " }))
                }
                i += 1
            }
            // A blank line between two blocks of one item also makes the list a loose one.
            if let blank = item.firstIndex(where: Self.isBlank), Self.listMarker(item[blank...].first { !Self.isBlank($0) } ?? "") == nil, Self.fence(item[0]) == nil { loose = true }
            items.append(item)
        }
        var out = first.isOrdered ? (first.number == 1 ? "<ol>\n" : "<ol start=\"\(first.number ?? 1)\">\n") : "<ul>\n"
        for var item in items {
            var box = ""
            for (mark, checked) in [("[ ] ", ""), ("[x] ", " checked"), ("[X] ", " checked")] where item[0].hasPrefix(mark) {
                item[0].removeFirst(4)
                box = "<input type=\"checkbox\" disabled\(checked)> "
            }
            var body = blocks(item, tight: !loose)
            if !box.isEmpty, body.hasPrefix("<p>") { body.insert(contentsOf: box, at: body.index(body.startIndex, offsetBy: 3)); box = "" }
            while body.hasSuffix("\n") { body.removeLast() }
            out += "<li\(box.isEmpty && !item.isEmpty && body.contains("type=\"checkbox\"") || !box.isEmpty ? " class=\"task\"" : "")>\(box)\(body)</li>\n"
        }
        return out + (first.isOrdered ? "</ol>\n" : "</ul>\n")
    }

    private func table(_ lines: [String], at i: inout Int) -> String? {
        guard i + 1 < lines.count, lines[i].contains("|") else { return nil }
        let header = Self.cells(lines[i]), rule = Self.cells(lines[i + 1])
        guard header.count == rule.count, lines[i + 1].contains("-"),
              rule.allSatisfy({ cell in !cell.isEmpty && cell.contains("-") && cell.allSatisfy { "-:".contains($0) } }) else { return nil }
        let align = rule.map { cell -> String in
            switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): " style=\"text-align:center\""
            case (false, true): " style=\"text-align:right\""
            case (true, false): " style=\"text-align:left\""
            default: ""
            }
        }
        var out = "<table>\n<thead><tr>"
        for (cell, align) in zip(header, align) { out += "<th\(align)>\(inline(cell))</th>" }
        out += "</tr></thead>\n<tbody>\n"
        i += 2
        while i < lines.count, !Self.isBlank(lines[i]), lines[i].contains("|") {
            let row = Self.cells(lines[i])
            out += "<tr>"
            for (column, align) in align.enumerated() { out += "<td\(align)>\(inline(column < row.count ? row[column] : ""))</td>" }
            out += "</tr>\n"
            i += 1
        }
        return out + "</tbody>\n</table>\n"
    }

    // MARK: Lines

    private static func isBlank(_ line: String) -> Bool { line.allSatisfy { $0 == " " } }
    private static func indent(of line: String) -> Int { line.prefix { $0 == " " }.count }
    private static func isQuote(_ line: String) -> Bool { indent(of: line) < 4 && line.drop { $0 == " " }.hasPrefix(">") }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { $0 != " " }
        guard indent(of: line) < 4, marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static func fence(_ line: String) -> (marker: String, indent: Int, info: String)? {
        let indent = indent(of: line)
        let rest = line.dropFirst(indent)
        guard indent < 4, let first = rest.first, first == "`" || first == "~" else { return nil }
        let marker = rest.prefix { $0 == first }
        let info = rest.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
        guard marker.count >= 3, first == "~" || !info.contains("`") else { return nil }
        return (String(marker), indent, info)
    }

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        let rest = line.dropFirst(indent(of: line))
        let marks = rest.prefix { $0 == "#" }
        guard indent(of: line) < 4, (1...6).contains(marks.count) else { return nil }
        let after = rest.dropFirst(marks.count)
        guard after.isEmpty || after.hasPrefix(" ") else { return nil }
        var text = after.trimmingCharacters(in: .whitespaces)
        // Closing marks, as in "## Title ##".
        if let end = text.range(of: #"(^|\s+)#+$"#, options: .regularExpression) { text.removeSubrange(end) }
        return (marks.count, text)
    }

    private struct ListMarker {
        var indent: Int
        /// How far the item's own text is indented.
        var width: Int
        var isOrdered: Bool
        var bullet: Character
        var number: Int?
        var rest: String
    }

    private static func listMarker(_ line: String) -> ListMarker? {
        let indent = indent(of: line)
        let rest = line.dropFirst(indent)
        guard indent < 4, let first = rest.first else { return nil }
        var mark = 1
        var number: Int?
        var bullet = first
        if first.isASCII, first.isNumber {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            guard digits.count <= 9, let end = rest.dropFirst(digits.count).first, end == "." || end == ")" else { return nil }
            (mark, number, bullet) = (digits.count + 1, Int(digits), end)
        } else if !"-*+".contains(first) {
            return nil
        }
        let after = rest.dropFirst(mark)
        guard after.isEmpty || after.hasPrefix(" ") else { return nil }
        let spaces = after.prefix { $0 == " " }.count
        let gap = after.allSatisfy({ $0 == " " }) || spaces > 4 ? 1 : spaces
        return ListMarker(indent: indent, width: indent + mark + gap, isOrdered: number != nil, bullet: bullet, number: number, rest: String(after.dropFirst(gap)))
    }

    private static func reference(_ line: String) -> (label: String, url: String, title: String?)? {
        guard indent(of: line) < 4, let match = line.wholeMatch(of: /\s*\[([^\]]+)\]:\s*<?([^\s>]+)>?(?:\s+["'(](.*)["')])?\s*/) else { return nil }
        return (match.1.lowercased(), String(match.2), match.3.map(String.init))
    }

    private static let blockTags: Set<String> = [
        "p", "div", "details", "summary", "table", "thead", "tbody", "tr", "td", "th", "h1", "h2", "h3", "h4", "h5", "h6", "center", "picture", "figure",
        "ul", "ol", "li", "pre", "blockquote", "hr", "br", "section", "article", "header", "footer", "nav", "aside", "dl", "dt", "dd", "video", "iframe",
    ]

    private static func isHTMLBlock(_ line: String) -> Bool {
        let rest = line.dropFirst(indent(of: line))
        guard indent(of: line) < 4, rest.hasPrefix("<") else { return false }
        if rest.hasPrefix("<!--") { return true }
        let name = rest.dropFirst().drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }
        return blockTags.contains(name.lowercased())
    }

    private static func cells(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var inCode = false
        var previous: Character = " "
        for character in line.trimmingCharacters(in: .whitespaces) {
            if character == "`" { inCode.toggle() }
            if character == "|", !inCode, previous != "\\" {
                cells.append(current)
                current = ""
            } else {
                if character == "|", previous == "\\" { current.removeLast() }
                current.append(character)
            }
            previous = character
        }
        cells.append(current)
        if cells.first?.allSatisfy({ $0 == " " }) == true { cells.removeFirst() }
        if cells.last?.allSatisfy({ $0 == " " }) == true { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static let languages: [String: Language] = [
        "py": .python, "python": .python, "python3": .python, "js": .javascript, "javascript": .javascript, "jsx": .javascript, "ts": .typescript,
        "typescript": .typescript, "tsx": .typescript, "html": .html, "css": .css, "json": .json, "ttl": .turtle, "turtle": .turtle, "trig": .trig,
        "sparql": .sparql, "xml": .xml, "yaml": .yaml, "yml": .yaml, "toml": .toml, "sh": .shell, "bash": .shell, "zsh": .shell, "shell": .shell,
        "console": .shell, "md": .markdown, "markdown": .markdown,
    ]

    /// Code keeps the colors it has in the editor: every token becomes a span with its kind as class.
    private static func codeBlock(_ code: String, info: String) -> String {
        let name = info.split(separator: " ").first.map { $0.lowercased() } ?? ""
        guard let language = languages[name], (code as NSString).length < 200_000 else {
            return "<pre><code\(name.isEmpty ? "" : " class=\"language-\(escape(name))\"")>\(escape(code))</code></pre>\n"
        }
        let text = code as NSString
        var out = "<pre><code class=\"language-\(escape(name))\">"
        var position = 0
        for token in Highlighter.tokens(for: code, language: language).sorted(by: { $0.range.location < $1.range.location }) where token.range.location >= position {
            guard NSMaxRange(token.range) <= text.length else { break }
            out += escape(text.substring(with: NSRange(location: position, length: token.range.location - position)))
            out += "<span class=\"t-\(token.kind)\">\(escape(text.substring(with: token.range)))</span>"
            position = NSMaxRange(token.range)
        }
        return out + escape(text.substring(from: position)) + "</code></pre>\n"
    }

    /// The name a heading can be linked to, as GitHub makes it.
    public static func slug(_ text: String) -> String {
        String(text.lowercased().compactMap { character -> Character? in
            if character.isLetter || character.isNumber || character == "-" || character == "_" { return character }
            return character == " " ? "-" : nil
        })
    }

    public static func escape(_ text: String) -> String {
        var out = ""
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(character)
            }
        }
        return out
    }

    /// Addresses that would run code when clicked lead nowhere.
    private static func safe(_ url: String) -> String {
        let trimmed = url.trimmingCharacters(in: .whitespaces)
        if let colon = trimmed.firstIndex(of: ":"), trimmed[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || "+.-".contains($0) }), !trimmed[..<colon].isEmpty {
            guard ["http", "https", "mailto", "file", "tel"].contains(trimmed[..<colon].lowercased()) || trimmed.lowercased().hasPrefix("data:image/") else { return "#" }
        }
        return escape(trimmed)
    }

    // MARK: Inline

    private func inline(_ source: String) -> String {
        let text = Array(source)
        var out = ""
        var i = 0

        func isWord(_ index: Int) -> Bool { text.indices.contains(index) && (text[index].isLetter || text[index].isNumber) }
        func isSpace(_ index: Int) -> Bool { !text.indices.contains(index) || text[index].isWhitespace }
        func run(at index: Int) -> Int {
            var end = index
            while end < text.count, text[end] == text[index] { end += 1 }
            return end - index
        }
        /// Where the code span that opens at `index` ends, so nothing inside it is read as markup.
        func codeEnd(from index: Int) -> Int? {
            let length = run(at: index)
            var j = index + length
            while j < text.count {
                if text[j] == "`" {
                    let found = run(at: j)
                    if found == length { return j }
                    j += found
                } else {
                    j += 1
                }
            }
            return nil
        }
        /// The closing mark for emphasis opened at `start` with `length` marks.
        func closer(of mark: Character, length: Int, from start: Int) -> (at: Int, run: Int)? {
            var j = start
            while j < text.count {
                let character = text[j]
                if character == "\\" { j += 2; continue }
                if character == "`", let end = codeEnd(from: j) { j = end + run(at: end); continue }
                if character == mark {
                    let found = run(at: j)
                    let closes = !isSpace(j - 1) && (mark != "_" || !isWord(j + found))
                    if closes, length == 2 ? found >= 2 : found != 2 { return (j, found) }
                    j += found
                } else {
                    j += 1
                }
            }
            return nil
        }
        /// The matching bracket of the one at `open`.
        func bracketEnd(_ open: Int, _ left: Character, _ right: Character) -> Int? {
            var depth = 0
            var j = open
            while j < text.count {
                if text[j] == "\\" { j += 2; continue }
                if text[j] == "`", let end = codeEnd(from: j) { j = end + run(at: end); continue }
                if text[j] == left { depth += 1 }
                if text[j] == right { depth -= 1; if depth == 0 { return j } }
                j += 1
            }
            return nil
        }
        /// A link or image that starts with the bracket at `open`: its text, where it leads and where it ends.
        func link(at open: Int) -> (label: String, url: String, title: String?, end: Int)? {
            guard let close = bracketEnd(open, "[", "]") else { return nil }
            let label = String(text[(open + 1)..<close])
            if close + 1 < text.count, text[close + 1] == "(", let end = bracketEnd(close + 1, "(", ")") {
                var inside = String(text[(close + 2)..<end]).trimmingCharacters(in: .whitespaces)
                var title: String?
                if let match = inside.firstMatch(of: /\s+["'](.*)["']$/) {
                    title = String(match.1)
                    inside.removeSubrange(match.range)
                }
                if inside.hasPrefix("<"), inside.hasSuffix(">") { inside = String(inside.dropFirst().dropLast()) }
                return (label, inside, title, end + 1)
            }
            if close + 1 < text.count, text[close + 1] == "[", let end = bracketEnd(close + 1, "[", "]") {
                let name = String(text[(close + 2)..<end])
                guard let found = references[(name.isEmpty ? label : name).lowercased()] else { return nil }
                return (label, found.url, found.title, end + 1)
            }
            guard let found = references[label.lowercased()] else { return nil }
            return (label, found.url, found.title, close + 1)
        }

        while i < text.count {
            let character = text[i]
            switch character {
            case "\\":
                if i + 1 < text.count, text[i + 1] == "\n" {
                    out += "<br>\n"
                    i += 2
                } else if i + 1 < text.count, text[i + 1].isPunctuation || text[i + 1].isSymbol {
                    out += Self.escape(String(text[i + 1]))
                    i += 2
                } else {
                    out += "\\"
                    i += 1
                }
            case "`":
                let length = run(at: i)
                if let end = codeEnd(from: i) {
                    var code = String(text[(i + length)..<end]).replacingOccurrences(of: "\n", with: " ")
                    if code.hasPrefix(" "), code.hasSuffix(" "), code.contains(where: { $0 != " " }) { code = String(code.dropFirst().dropLast()) }
                    out += "<code>\(Self.escape(code))</code>"
                    i = end + length
                } else {
                    out += String(repeating: "`", count: length)
                    i += length
                }
            case "!" where i + 1 < text.count && text[i + 1] == "[":
                if let found = link(at: i + 1) {
                    let title = found.title.map { " title=\"\(Self.escape($0))\"" } ?? ""
                    out += "<img src=\"\(Self.safe(found.url))\" alt=\"\(Self.escape(found.label))\"\(title)>"
                    i = found.end
                } else {
                    out += "!"
                    i += 1
                }
            case "[":
                if let found = link(at: i) {
                    let title = found.title.map { " title=\"\(Self.escape($0))\"" } ?? ""
                    out += "<a href=\"\(Self.safe(found.url))\"\(title)>\(inline(found.label))</a>"
                    i = found.end
                } else {
                    out += "["
                    i += 1
                }
            case "<":
                let rest = String(text[i...])
                if let match = rest.prefixMatch(of: /<((?:https?|mailto|ftp):[^\s<>]+)>/) {
                    out += "<a href=\"\(Self.safe(String(match.1)))\">\(Self.escape(String(match.1)))</a>"
                    i += match.0.count
                } else if let match = rest.prefixMatch(of: /<([^\s<>@]+@[^\s<>@]+\.[^\s<>@]+)>/) {
                    out += "<a href=\"mailto:\(Self.escape(String(match.1)))\">\(Self.escape(String(match.1)))</a>"
                    i += match.0.count
                } else if let match = rest.prefixMatch(of: /<\/?[A-Za-z][A-Za-z0-9-]*(?:\s[^<>]*)?\/?>|<!--[\s\S]*?-->/) {
                    out += String(match.0)
                    i += match.0.count
                } else {
                    out += "&lt;"
                    i += 1
                }
            case "*", "_":
                let length = run(at: i)
                let opens = !isSpace(i + length) && (character != "_" || !isWord(i - 1))
                let wanted = min(length, 2)
                if opens, let close = closer(of: character, length: wanted, from: i + length) {
                    // Marks beyond the ones used here belong to the text inside: ***both*** is strong around emphasis.
                    let inner = String(text[(i + wanted)..<(close.at + close.run - wanted)])
                    out += wanted == 2 ? "<strong>\(inline(inner))</strong>" : "<em>\(inline(inner))</em>"
                    i = close.at + close.run
                } else {
                    out += String(repeating: character, count: length)
                    i += length
                }
            case "~" where run(at: i) == 2:
                var end: Int?
                var j = i + 2
                while j + 1 < text.count { if text[j] == "~", text[j + 1] == "~" { end = j; break }; j += 1 }
                if let end, end > i + 2 {
                    out += "<del>\(inline(String(text[(i + 2)..<end])))</del>"
                    i = end + 2
                } else {
                    out += "~~"
                    i += 2
                }
            case "\n":
                if out.hasSuffix("  ") {
                    while out.hasSuffix(" ") { out.removeLast() }
                    out += "<br>\n"
                } else {
                    out += "\n"
                }
                i += 1
            case "h" where !isWord(i - 1):
                // A bare web address becomes a link, without the punctuation that ends the sentence.
                if let match = String(text[i...]).prefixMatch(of: /https?:\/\/[^\s<>]+/) {
                    var url = String(match.0)
                    while let last = url.last, ".,;:!?".contains(last) || (last == ")" && !url.contains("(")) { url.removeLast() }
                    out += "<a href=\"\(Self.safe(url))\">\(Self.escape(url))</a>"
                    i += url.count
                } else {
                    out += "h"
                    i += 1
                }
            default:
                out += Self.escape(String(character))
                i += 1
            }
        }
        return out
    }
}

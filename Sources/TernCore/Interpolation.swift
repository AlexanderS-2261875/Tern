import Foundation

/// Splits Python f-strings and JavaScript template literals into text and code. This is done by hand
/// because the code part can itself contain strings, which no single expression can follow.
struct InterpolationScanner {
    enum Style { case python, script }

    let text: String
    let units: NSString
    let style: Style
    let grammar: Grammar

    init(text: String, style: Style, grammar: Grammar) {
        self.text = text
        units = text as NSString
        self.style = style
        self.grammar = grammar
    }

    private enum Unit {
        static let newline: unichar = 10, quote: unichar = 34, dollar: unichar = 36, apostrophe: unichar = 39
        static let backslash: unichar = 92, backtick: unichar = 96, open: unichar = 123, close: unichar = 125
    }

    /// Each level is scanned twice, once to find its end, so the cost doubles with depth.
    private static let maxDepth = 4

    private func unit(_ offset: Int, _ end: Int) -> unichar? { offset < end ? units.character(at: offset) : nil }

    /// Scans code, following interpolated strings wherever they start.
    func scan(_ range: NSRange, depth: Int = 0, into tokens: inout [Token]) {
        var position = range.location
        let end = NSMaxRange(range)
        while position < end {
            var interpolated: Int?
            grammar.scan(text, in: NSRange(location: position, length: end - position)) { token in
                if token.kind == .string, opening(at: token.range.location, end) != nil {
                    interpolated = token.range.location
                    return false
                }
                tokens.append(token)
                return true
            }
            guard let start = interpolated else { return }
            position = string(at: start, end, depth: depth, into: &tokens)
        }
    }

    private struct Opening { let quote: unichar, quotes: Int, bodyStart: Int }

    /// Recognizes `f"`, `rf'''`, `t"` or a backtick; nil for ordinary strings.
    private func opening(at start: Int, _ end: Int) -> Opening? {
        if style == .script {
            return unit(start, end) == Unit.backtick ? Opening(quote: Unit.backtick, quotes: 1, bodyStart: start + 1) : nil
        }
        var offset = start
        var isFormatted = false
        while let letter = unit(offset, end).flatMap(Unicode.Scalar.init).map(Character.init), "rbuftRBUFT".contains(letter), offset < start + 2 {
            if "ftFT".contains(letter) { isFormatted = true }
            offset += 1
        }
        guard isFormatted, let quote = unit(offset, end), quote == Unit.quote || quote == Unit.apostrophe else { return nil }
        let isTriple = unit(offset + 1, end) == quote && unit(offset + 2, end) == quote
        return Opening(quote: quote, quotes: isTriple ? 3 : 1, bodyStart: offset + (isTriple ? 3 : 1))
    }

    private func closes(_ opening: Opening, at offset: Int, _ end: Int) -> Bool {
        (0..<opening.quotes).allSatisfy { unit(offset + $0, end) == opening.quote }
    }

    /// Scans one interpolated string and returns where it ends.
    private func string(at start: Int, _ end: Int, depth: Int, into tokens: inout [Token]) -> Int {
        guard let opening = opening(at: start, end) else { return start + 1 }
        var segment = start
        var offset = opening.bodyStart
        func flush(to stop: Int) {
            if stop > segment { tokens.append(Token(range: NSRange(location: segment, length: stop - segment), kind: .string)) }
        }
        let isSingleLine = style == .python && opening.quotes == 1

        while let current = unit(offset, end) {
            if current == Unit.backslash {
                if style == .python, unit(offset + 1, end) == 78, unit(offset + 2, end) == Unit.open {
                    // \N{NAME} is a character, not an expression.
                    while let next = unit(offset, end), next != Unit.close, next != Unit.newline { offset += 1 }
                } else {
                    offset += style == .python && unit(offset + 1, end) == Unit.open ? 1 : 2
                }
            } else if closes(opening, at: offset, end) {
                flush(to: offset + opening.quotes)
                return offset + opening.quotes
            } else if isSingleLine, current == Unit.newline {
                break
            } else if style == .python, current == Unit.open, unit(offset + 1, end) == Unit.open {
                offset += 2
            } else if depth < Self.maxDepth,
                      style == .python ? current == Unit.open : current == Unit.dollar && unit(offset + 1, end) == Unit.open {
                flush(to: offset)
                offset = expression(at: offset, end, isSingleLine: isSingleLine, depth: depth, into: &tokens)
                segment = offset
            } else {
                offset += 1
            }
        }
        let stop = min(offset, end)
        flush(to: stop)
        return max(stop, start + 1)
    }

    private func mark(_ start: Int, _ end: Int, into tokens: inout [Token]) {
        if end > start { tokens.append(Token(range: NSRange(location: start, length: end - start), kind: .interpolation)) }
    }

    /// Scans `{expression!r:format}` or `${expression}` and returns the offset after it.
    private func expression(at start: Int, _ end: Int, isSingleLine: Bool, depth: Int, into tokens: inout [Token]) -> Int {
        let codeStart = start + (style == .python ? 1 : 2)
        mark(start, codeStart, into: &tokens)
        var offset = codeStart
        var nesting = 0
        func code(to stop: Int) {
            if stop > codeStart { scan(NSRange(location: codeStart, length: stop - codeStart), depth: depth + 1, into: &tokens) }
        }

        while let current = unit(offset, end) {
            // While a string is still being typed, do not let it swallow the lines below.
            if isSingleLine, current == Unit.newline { break }
            switch current {
            case Unit.quote, Unit.apostrophe, Unit.backtick:
                offset = skipString(at: offset, end, depth: depth)
                continue
            case 40, 91, Unit.open: // ( [ {
                nesting += 1
            case 41, 93: // ) ]
                nesting -= 1
            case Unit.close:
                if nesting <= 0 {
                    code(to: offset)
                    mark(offset, offset + 1, into: &tokens)
                    return offset + 1
                }
                nesting -= 1
            case 33 where style == .python && nesting <= 0 && unit(offset + 1, end) != 61, // "!", but not "!="
                 58 where style == .python && nesting <= 0: // ":"
                code(to: offset)
                return format(at: offset, end, isSingleLine: isSingleLine, depth: depth, into: &tokens)
            default: break
            }
            offset += 1
        }
        code(to: min(offset, end))
        return min(offset, end)
    }

    /// Scans the `!r:>10` part, which may hold expressions of its own.
    private func format(at start: Int, _ end: Int, isSingleLine: Bool, depth: Int, into tokens: inout [Token]) -> Int {
        var segment = start
        var offset = start
        while let current = unit(offset, end) {
            if current == Unit.newline || current == Unit.quote || current == Unit.apostrophe { break }
            if current == Unit.close {
                mark(segment, offset + 1, into: &tokens)
                return offset + 1
            }
            if current == Unit.open, depth < Self.maxDepth {
                mark(segment, offset, into: &tokens)
                offset = expression(at: offset, end, isSingleLine: isSingleLine, depth: depth + 1, into: &tokens)
                segment = offset
            } else {
                offset += 1
            }
        }
        mark(segment, offset, into: &tokens)
        return offset
    }

    private func skipString(at start: Int, _ end: Int, depth: Int) -> Int {
        // Step back over a prefix such as the f in f"...".
        var first = start
        while style == .python, first > 0, start - first < 2,
              let letter = Unicode.Scalar(units.character(at: first - 1)).map(Character.init), "rbuftRBUFT".contains(letter) { first -= 1 }
        for candidate in first...start where depth < Self.maxDepth && opening(at: candidate, end) != nil {
            var ignored: [Token] = []
            return string(at: candidate, end, depth: depth + 1, into: &ignored)
        }
        let quote = units.character(at: start)
        let isTriple = style == .python && unit(start + 1, end) == quote && unit(start + 2, end) == quote
        var offset = start + (isTriple ? 3 : 1)
        while let current = unit(offset, end) {
            if current == Unit.backslash {
                offset += 2
            } else if current == quote, !isTriple || (unit(offset + 1, end) == quote && unit(offset + 2, end) == quote) {
                return offset + (isTriple ? 3 : 1)
            } else if current == Unit.newline, !isTriple {
                return offset
            } else {
                offset += 1
            }
        }
        return end
    }
}

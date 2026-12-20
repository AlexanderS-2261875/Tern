import Foundation

/// Ruff's findings, which cover the mistakes a type checker does not look for: unused names,
/// risky defaults, comparisons that do not do what they say.
public enum Lint {
    /// Rules for projects that have not chosen their own: real mistakes only, nothing about layout.
    public static let defaultRules = "E4,E7,E9,F,B,PLE"
    /// Parts of E7 that are about layout after all: several statements on a line, stray semicolons.
    public static let layoutRules = "E701,E702,E703"

    private struct Finding: Decodable {
        struct Place: Decodable { let row: Int, column: Int }
        let code: String?
        let message: String
        let location: Place
        let end_location: Place
    }

    /// Whether a folder or one of its parents configures Ruff.
    public static func isConfigured(at folder: URL) -> Bool {
        var folder = folder.standardizedFileURL
        while true {
            for name in ["ruff.toml", ".ruff.toml"] where FileManager.default.fileExists(atPath: folder.appending(path: name).path) { return true }
            let project = try? String(contentsOf: folder.appending(path: "pyproject.toml"), encoding: .utf8)
            if project?.contains("[tool.ruff") == true { return true }
            if folder.path == "/" { return false }
            folder.deleteLastPathComponent()
        }
    }

    /// Reads `ruff check --output-format json`. Unused code is also returned on its own, to be dimmed.
    public static func problems(from data: Data, text: String) -> (problems: [Problem], unused: [NSRange])? {
        guard let findings = try? JSONDecoder().decode([Finding].self, from: data) else { return nil }
        let string = text as NSString
        let lines = LineIndex(string)
        // Ruff counts characters, the editor UTF-16 units.
        func offset(_ place: Finding.Place) -> Int {
            guard place.row <= lines.count else { return lines.length }
            let line = lines.range(ofLine: place.row)
            let before = string.substring(with: line).unicodeScalars.prefix(max(0, place.column - 1))
            return line.location + before.reduce(0) { $0 + $1.utf16.count }
        }
        var problems: [Problem] = [], unused: [NSRange] = []
        for finding in findings {
            let start = offset(finding.location)
            let range = NSRange(location: start, length: max(0, offset(finding.end_location) - start))
            let code = finding.code ?? "invalid-syntax"
            let breaks = code == "invalid-syntax" || ["F821", "F822", "F823"].contains(code) || code.hasPrefix("E9") || code.hasPrefix("PLE")
            if code == "F401" || code == "F841" { unused.append(range) }
            problems.append(Problem(breaks ? .error : .warning, finding.message.replacingOccurrences(of: "`", with: "'"), range: range))
        }
        return (problems, unused)
    }

    /// The type checker's problems, plus whatever Ruff found that it did not.
    public static func merge(_ checker: [Problem], _ lint: [Problem], text: String) -> [Problem] {
        let lines = LineIndex(text as NSString)
        let hasSyntaxError = { (problem: Problem) in problem.severity == .error && problem.message.hasPrefix("Expected") }
        let extra = lint.filter { found in
            let line = lines.line(at: found.range.location)
            return !checker.contains { known in
                guard lines.line(at: known.range.location) == line else { return false }
                // The same mistake, worded differently by the two tools.
                return known.range.location == found.range.location && known.severity == .error && found.severity == .error
                    || hasSyntaxError(known) && hasSyntaxError(found)
            }
        }
        return (checker + extra).sorted { ($0.severity == .error ? 0 : 1, $0.range.location) < ($1.severity == .error ? 0 : 1, $1.range.location) }
    }

    /// Keeps problems on their text while it is edited, until the next check. `range` is where the new text is,
    /// `delta` how much longer the text became, `old` the lines before the change. A problem on a changed line
    /// is dropped: only the check can tell whether it still holds.
    public static func following(_ problems: [Problem], range: NSRange, delta: Int, old: LineIndex) -> [Problem] {
        let start = old.range(ofLine: old.line(at: range.location)).location
        let end = NSMaxRange(old.range(ofLine: old.line(at: NSMaxRange(range) - delta)))
        return problems.compactMap { problem in
            if NSMaxRange(problem.range) < start { return problem }
            guard problem.range.location > end else { return nil }
            var moved = problem
            moved.range.location += delta
            return moved
        }
    }

    /// Moves underlines that would fall on a line break or a space, and so not be seen, onto the last text before them.
    public static func visible(_ problems: [Problem], in text: String) -> [Problem] {
        let string = text as NSString
        func isBlank(_ index: Int) -> Bool {
            UnicodeScalar(string.character(at: index)).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
        }
        return problems.map { problem in
            let start = min(problem.range.location, string.length)
            let end = min(NSMaxRange(problem.range), string.length)
            if (start..<end).contains(where: { !isBlank($0) }) { return problem }
            var index = start - 1
            while index >= 0, isBlank(index) { index -= 1 }
            guard index >= 0 else { return problem }
            var moved = problem
            moved.range = string.rangeOfComposedCharacterSequence(at: index)
            return moved
        }
    }
}

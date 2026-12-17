import Foundation

/// Finds what an imported name refers to by reading the import lines, for modules the language server cannot find,
/// such as a folder a script adds to `sys.path` while it runs.
public enum ImportLookup {
    public struct Target: Equatable, Sendable {
        /// `a.b` as `["a", "b"]`.
        public var module: [String]
        /// A name inside that module, or nil for the module itself.
        public var member: String?
    }

    private struct Import {
        var module: [String]
        /// The name each imported thing has in this file, and its own name. Empty for `import a.b`.
        var names: [(local: String, original: String)] = []
        var alias: String?
    }

    private static func parse(_ line: String) -> [Import] {
        let code = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let words = code.trimmingCharacters(in: .whitespaces)
        func pair(_ text: Substring) -> (String, String?) {
            let parts = text.trimmingCharacters(in: CharacterSet(charactersIn: " ()\\")).components(separatedBy: " as ")
            return (parts[0].trimmingCharacters(in: .whitespaces), parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : nil)
        }
        if words.hasPrefix("from "), let range = words.range(of: " import ") {
            let module = words[words.index(words.startIndex, offsetBy: 5)..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            guard !module.isEmpty, !module.hasPrefix(".") else { return [] }
            let names = words[range.upperBound...].split(separator: ",").map(pair).filter { !$0.0.isEmpty }
            return [Import(module: module.components(separatedBy: "."), names: names.map { ($0.1 ?? $0.0, $0.0) })]
        }
        if words.hasPrefix("import ") {
            return words.dropFirst(7).split(separator: ",").map(pair).filter { !$0.0.isEmpty && !$0.0.hasPrefix(".") }
                .map { Import(module: $0.0.components(separatedBy: "."), alias: $0.1) }
        }
        return []
    }

    /// What `word` on `line` refers to, going by the imports in `code`.
    public static func target(of word: String, onLine line: String, in code: String) -> Target? {
        guard !word.isEmpty else { return nil }
        for found in parse(line) {
            if let name = found.names.first(where: { $0.local == word || $0.original == word }) { return Target(module: found.module, member: name.original) }
            if let index = found.module.firstIndex(of: word) { return Target(module: Array(found.module[...index]), member: nil) }
            if found.alias == word { return Target(module: found.module, member: nil) }
        }
        for found in code.components(separatedBy: "\n").flatMap(parse) {
            if let name = found.names.first(where: { $0.local == word }) { return Target(module: found.module, member: name.original) }
            if found.names.isEmpty, found.alias == word || (found.alias == nil && found.module.first == word) {
                return Target(module: found.alias == word ? found.module : [word], member: nil)
            }
        }
        return nil
    }

    /// The files, among paths relative to the project, that could hold the target.
    public static func files(for target: Target, among paths: [String]) -> [String] {
        let base = target.module.joined(separator: "/")
        var endings = ["\(base).py", "\(base)/__init__.py"]
        if let member = target.member { endings += ["\(base)/\(member).py", "\(base)/\(member)/__init__.py"] }
        return paths.filter { path in endings.contains { path == $0 || path.hasSuffix("/" + $0) } }
    }

    /// The line, counted from 1, where `member` is defined at the top level of `code`.
    public static func line(of member: String, in code: String) -> Int? {
        let name = NSRegularExpression.escapedPattern(for: member)
        guard let pattern = try? NSRegularExpression(pattern: "^(?:(?:async\\s+)?def|class)\\s+\(name)\\b|^\(name)\\s*[:=]", options: .anchorsMatchLines),
              let match = pattern.firstMatch(in: code, range: NSRange(location: 0, length: (code as NSString).length)) else { return nil }
        return (code as NSString).substring(to: match.range.location).components(separatedBy: "\n").count
    }
}

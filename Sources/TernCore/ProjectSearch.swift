import Foundation

/// Plain text search, the way people expect from "find in files": the words as typed, upper and lower case alike.
public enum ProjectSearch {
    public struct Match: Sendable, Equatable {
        public var line: Int
        public var column: Int
        /// The line it was found on, without the spaces around it.
        public var text: String
    }

    /// At most one match per line, lines and columns 1-based.
    public static func matches(of query: String, in text: String, limit: Int = 100) -> [Match] {
        let code = text as NSString
        guard !query.isEmpty, limit > 0 else { return [] }
        var result: [Match] = []
        var (line, counted, from) = (1, 0, 0)
        while from < code.length, result.count < limit {
            let found = code.range(of: query, options: .caseInsensitive, range: NSRange(location: from, length: code.length - from))
            guard found.location != NSNotFound else { break }
            var (start, end, contentsEnd) = (0, 0, 0)
            code.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: found.location, length: 0))
            // Count the newlines between the previous match and this one.
            var index = counted
            while index < start {
                let newline = code.range(of: "\n", range: NSRange(location: index, length: start - index))
                guard newline.location != NSNotFound else { break }
                line += 1
                index = newline.location + 1
            }
            counted = start
            let whole = code.substring(with: NSRange(location: start, length: min(contentsEnd - start, 400)))
            result.append(Match(line: line, column: found.location - start + 1, text: whole.trimmingCharacters(in: .whitespaces)))
            from = max(end, found.location + 1)
        }
        return result
    }

    private static let sizeLimit = 2_000_000

    /// The text of a file worth searching. Looks at the size first: a data set of gigabytes must not be read to be skipped.
    public static func text(at url: URL) -> String? {
        guard let size = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)[.size] as? Int, size <= sizeLimit else { return nil }
        return (try? Data(contentsOf: url)).flatMap(text)
    }

    /// Whether a file's bytes look like text worth searching.
    public static func text(from data: Data) -> String? {
        guard data.count <= sizeLimit, !data.prefix(4096).contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

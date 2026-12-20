import Foundation

/// The parts of the Language Server Protocol the editor uses, as plain values.
public enum LSP {
    /// Cuts a byte stream into messages.
    public struct Framer: Sendable {
        private var buffer = Data()
        private static let separator = Data("\r\n\r\n".utf8)

        public init() {}

        public mutating func append(_ data: Data) -> [Data] {
            buffer.append(data)
            var messages: [Data] = []
            while let header = buffer.range(of: Self.separator) {
                let fields = String(decoding: buffer[..<header.lowerBound], as: UTF8.self).lowercased()
                guard let match = fields.firstMatch(of: /content-length:\s*(\d+)/), let length = Int(match.1) else {
                    buffer = Data(buffer[header.upperBound...])
                    continue
                }
                guard buffer.endIndex - header.upperBound >= length else { break }
                let end = header.upperBound + length
                messages.append(Data(buffer[header.upperBound..<end]))
                buffer = Data(buffer[end...])
            }
            return messages
        }
    }

    public static func frame(_ message: JSON) -> Data {
        let body = message.data
        return Data("Content-Length: \(body.count)\r\n\r\n".utf8) + body
    }

    public struct TextEdit: Sendable, Equatable {
        public var range: NSRange
        public var text: String
        public init(range: NSRange, text: String) {
            self.range = range
            self.text = text
        }
    }

    public struct Completion: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable { case function, type, module, variable, property, keyword, word }
        public var label: String
        public var kind: Kind
        public var detail: String?
        public var documentation: String?
        /// Where an automatic import would come from.
        public var source: String?
        public var insertion: String
        public var replacing: NSRange?
        public var additional: [TextEdit]
        public var sortKey: String

        public var id: String { "\(label)|\(source ?? "")|\(detail ?? "")" }

        public init(word: String, kind: Kind = .word) {
            label = word
            self.kind = kind
            insertion = word
            additional = []
            sortKey = word.lowercased()
        }
    }

    public struct Signature: Sendable, Equatable {
        public var label: String
        /// The argument being typed, within `label`.
        public var active: NSRange?
        public var documentation: String?
    }

    public struct Location: Sendable, Equatable {
        public var url: URL
        public var line: Int
        public var column: Int

        public init(url: URL, line: Int, column: Int) {
            self.url = url
            self.line = line
            self.column = column
        }
    }

    public struct Symbol: Sendable, Equatable {
        public var name: String
        public var kind: Completion.Kind
        public var container: String?
        public var line: Int
        public var column: Int
    }

    // MARK: Reading

    static func range(_ json: JSON, _ lines: LineIndex) -> NSRange? {
        guard let startLine = json["start"]["line"].int, let startCharacter = json["start"]["character"].int,
              let endLine = json["end"]["line"].int, let endCharacter = json["end"]["character"].int else { return nil }
        let start = lines.offset(line: startLine, character: startCharacter)
        let end = lines.offset(line: endLine, character: endCharacter)
        return NSRange(location: start, length: max(0, end - start))
    }

    public static func ranges(_ json: JSON, _ lines: LineIndex) -> [NSRange] {
        (json.array ?? []).compactMap { range($0["range"], lines) }
    }

    public static func edits(_ json: JSON, _ lines: LineIndex) -> [TextEdit] {
        (json.array ?? []).compactMap { item in
            guard let range = range(item["range"], lines), let text = item["newText"].string else { return nil }
            return TextEdit(range: range, text: text)
        }
    }

    private static func markup(_ json: JSON) -> String? {
        let text = json.string ?? json["value"].string ?? json.array?.compactMap(markup).joined(separator: "\n\n")
        return text?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    }

    public static func completions(_ json: JSON, _ lines: LineIndex) -> [Completion] {
        (json.array ?? json["items"].array ?? []).compactMap { item in
            guard let label = item["label"].string else { return nil }
            let kind: Completion.Kind = switch item["kind"].int {
            case 2, 3, 4: .function
            case 7, 8, 13, 22, 25: .type
            case 9, 17, 19: .module
            case 5, 10, 20: .property
            case 14: .keyword
            default: .variable
            }
            var completion = Completion(word: label, kind: kind)
            completion.detail = item["detail"].string?.nonEmpty
            completion.documentation = markup(item["documentation"])
            completion.additional = edits(item["additionalTextEdits"], lines)
            completion.insertion = item["textEdit"]["newText"].string ?? item["insertText"].string ?? label
            completion.replacing = range(item["textEdit"]["range"], lines) ?? range(item["textEdit"]["insert"], lines)
            completion.sortKey = item["sortText"].string ?? label
            if !completion.additional.isEmpty {
                let imported = completion.additional.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                completion.source = imported.firstMatch(of: /(?:from|import)\s+([\w.]+)/).map { String($0.1) } ?? "import"
            }
            return completion
        }
    }

    public static func signature(_ json: JSON) -> Signature? {
        guard let signatures = json["signatures"].array, !signatures.isEmpty else { return nil }
        let chosen = signatures[min(max(json["activeSignature"].int ?? 0, 0), signatures.count - 1)]
        guard let label = chosen["label"].string else { return nil }
        var signature = Signature(label: label, documentation: markup(chosen["documentation"]))
        let index = chosen["activeParameter"].int ?? json["activeParameter"].int ?? 0
        if let parameters = chosen["parameters"].array, parameters.indices.contains(index) {
            let parameter = parameters[index]["label"]
            if let name = parameter.string {
                let found = (label as NSString).range(of: name)
                if found.location != NSNotFound { signature.active = found }
            } else if let bounds = parameter.array, bounds.count == 2, let start = bounds[0].int, let end = bounds[1].int, end >= start {
                signature.active = NSRange(location: start, length: end - start)
            }
        }
        return signature
    }

    public static func hover(_ json: JSON) -> String? { markup(json["contents"]) }

    public static func locations(_ json: JSON) -> [Location] {
        (json.array ?? [json]).compactMap { item in
            guard let uri = item["uri"].string ?? item["targetUri"].string, let url = URL(string: uri), url.isFileURL else { return nil }
            let start = (item["targetSelectionRange"].object ?? item["range"].object)?["start"] ?? .null
            return Location(url: url, line: (start["line"].int ?? 0) + 1, column: (start["character"].int ?? 0) + 1)
        }
    }

    public static func symbols(_ json: JSON) -> [Symbol] {
        func read(_ items: [JSON], container: String?) -> [Symbol] {
            items.flatMap { item -> [Symbol] in
                guard let name = item["name"].string else { return [] }
                let start = (item["selectionRange"].object ?? item["location"]["range"].object)?["start"] ?? .null
                let kind: Completion.Kind = switch item["kind"].int {
                case 6, 9, 12: .function
                case 5, 10, 11, 23: .type
                case 2, 3: .module
                case 7, 8: .property
                default: .variable
                }
                let symbol = Symbol(name: name, kind: kind, container: container ?? item["containerName"].string,
                                    line: (start["line"].int ?? 0) + 1, column: (start["character"].int ?? 0) + 1)
                return [symbol] + read(item["children"].array ?? [], container: name)
            }
        }
        return read(json.array ?? [], container: nil)
    }

    /// Edits per file, from either form of WorkspaceEdit.
    public static func workspaceEdit(_ json: JSON) -> [URL: JSON] {
        var result: [URL: JSON] = [:]
        for (uri, edits) in json["changes"].object ?? [:] { if let url = URL(string: uri) { result[url] = edits } }
        for change in json["documentChanges"].array ?? [] {
            if let uri = change["textDocument"]["uri"].string, let url = URL(string: uri) { result[url] = change["edits"] }
        }
        return result
    }

    /// Problems worth showing, and ranges of unused code to dim.
    public static func diagnostics(_ json: JSON, _ lines: LineIndex, environmentKnown: Bool) -> (problems: [Problem], unused: [NSRange]) {
        var problems: [Problem] = []
        var unused: [NSRange] = []
        for item in json["items"].array ?? json.array ?? [] {
            guard var range = range(item["range"], lines), let full = item["message"].string else { continue }
            // Everything after the first paragraph is background, such as the search path.
            let message = full.components(separatedBy: "\n\n")[0]
            let severity = item["severity"].int ?? 1
            if severity >= 3 {
                if item["tags"].array?.contains(1) == true { unused.append(range) }
                continue
            }
            let code = item["code"].string
            // An unfinished "name." is already reported as a syntax error.
            if code == "missing-attribute" || code == "unresolved-attribute", message.contains("``") { continue }
            if range.length == 0 {
                range.location = max(0, min(range.location, lines.length - 1))
                range.length = min(1, lines.length)
            }
            // These stop the program when it gets there; type mismatches may still run.
            let breaks = ["invalid-syntax", "unresolved-reference", "missing-argument", "unknown-argument", "too-many-positional-arguments"]
            var problem = Problem(code.map(breaks.contains) == true ? .error : .warning, message.replacingOccurrences(of: "`", with: "'"), range: range)
            // The name of this rule has changed between versions of ty; the message has not.
            if message.hasPrefix("Cannot resolve imported module") {
                // Without an environment nothing is installed, which says nothing about this line.
                guard environmentKnown else { continue }
                if let name = message.firstMatch(of: /`([A-Za-z_]\w*)/).map({ String($0.1) }) {
                    problem.message = "“\(name)” is not installed in this environment"
                    problem.fix = .addPackage(PythonChecker.packageNames[name] ?? name)
                }
            }
            problems.append(problem)
        }
        return (problems.sorted { ($0.severity == .error ? 0 : 1, $0.range.location) < ($1.severity == .error ? 0 : 1, $1.range.location) }, unused)
    }

    /// Colors the server knows better than a grammar can, such as parameters and class names.
    public static func semanticTokens(_ json: JSON, legend: [String], _ lines: LineIndex) -> [Token] {
        guard let data = json["data"].array?.compactMap(\.int), data.count % 5 == 0 else { return [] }
        var tokens: [Token] = []
        var line = 0, character = 0
        for i in stride(from: 0, to: data.count, by: 5) {
            character = data[i] == 0 ? character + data[i + 1] : data[i + 1]
            line += data[i]
            guard legend.indices.contains(data[i + 3]) else { continue }
            let kind: TokenKind? = switch legend[data[i + 3]] {
            case "namespace", "class", "typeParameter", "type", "enum", "interface": .type
            case "parameter": .parameter
            case "selfParameter", "clsParameter": .variable
            case "property": .member
            case "function", "method": .function
            default: nil
            }
            let start = lines.offset(line: line, character: character)
            let length = min(data[i + 2], lines.length - start)
            if let kind, length > 0 { tokens.append(Token(range: NSRange(location: start, length: length), kind: kind)) }
        }
        return tokens
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

public enum CompletionRanking {
    /// Filters by what has been typed: exact prefixes first, then scattered letters as in "gbf" for "get_by_family".
    public static func rank(_ items: [LSP.Completion], typed: String, limit: Int = 200) -> [LSP.Completion] {
        let lowered = Array(typed.lowercased())
        func score(_ label: String) -> Int? {
            if typed.isEmpty { return 0 }
            if label == typed { return 5 }
            if label.hasPrefix(typed) { return 4 }
            let candidate = Array(label.lowercased())
            if candidate.starts(with: lowered) { return 3 }
            let core = candidate.drop { $0 == "_" }
            guard core.first == lowered.first || candidate.first == lowered.first else {
                return lowered.count > 2 && label.lowercased().contains(typed.lowercased()) ? 1 : nil
            }
            var index = 0
            for character in candidate where index < lowered.count && character == lowered[index] { index += 1 }
            return index == lowered.count ? 2 : nil
        }
        let scored = items.enumerated().compactMap { i, item in score(item.label).map { (score: $0, i: i, item: item) } }
        return scored.sorted {
            // Names that are already in scope come before ones that need an import.
            let (a, b) = ($0.item.source == nil ? 1 : 0, $1.item.source == nil ? 1 : 0)
            if ($0.score, a) != ($1.score, b) { return ($0.score, a) > ($1.score, b) }
            if $0.item.sortKey != $1.item.sortKey { return $0.item.sortKey < $1.item.sortKey }
            return $0.i < $1.i
        }.prefix(limit).map(\.item)
    }
}

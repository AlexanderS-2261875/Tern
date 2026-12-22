import Foundation

/// A Jupyter notebook (nbformat 4). What Tern does not understand is kept as it was, keys stay in their
/// order and numbers as written, so saving changes only what was edited.
public struct Notebook: Equatable, Sendable {
    public enum Kind: String, Sendable { case code, markdown, raw }

    public struct Cell: Equatable, Sendable, Identifiable {
        /// Tells cells apart while the notebook is open; not written to the file.
        public let id = UUID()
        public fileprivate(set) var value: NotebookValue

        public static func == (a: Cell, b: Cell) -> Bool { a.value == b.value }

        public var kind: Kind { Kind(rawValue: value["cell_type"].string ?? "") ?? .raw }
        public var executionCount: Int? { value["execution_count"].int }
        public var outputs: [NotebookValue] { value["outputs"].array ?? [] }
        public var source: String { value["source"].text }

        public mutating func setSource(_ text: String) {
            guard text != source else { return }
            // A source written as one string stays one string.
            if case .string = value["source"] { value["source"] = .string(text) } else { value["source"] = .lines(text) }
        }

        /// A picture pasted into a Markdown cell, as a data URL.
        public func attachment(_ name: String) -> String? {
            guard let type = value["attachments"][name].members?.first, let data = type.value.string else { return nil }
            return "data:\(type.key);base64,\(data)"
        }

        public mutating func clearOutputs() {
            guard kind == .code else { return }
            value["outputs"] = .array([])
            value["execution_count"] = .null
            // Timings belong to the outputs that are gone.
            value["metadata"].remove("execution")
        }

        public mutating func setExecutionCount(_ count: Int?) {
            guard kind == .code else { return }
            value["execution_count"] = count.map { .number(String($0)) } ?? .null
        }

        /// Adds an output as the kernel sent it. Text printed in pieces becomes one output.
        public mutating func append(_ output: NotebookValue) {
            guard kind == .code else { return }
            var outputs = self.outputs
            if output["output_type"].string == "stream", let last = outputs.last, last["output_type"].string == "stream", last["name"] == output["name"] {
                outputs[outputs.count - 1]["text"] = .lines(Self.overwritten(last["text"].text + output["text"].text))
            } else {
                var added = output
                if added["output_type"].string == "stream" { added["text"] = .lines(Self.overwritten(added["text"].text)) }
                if let data = added["data"].members {
                    added["data"] = .object(data.map { .init(key: $0.key, value: $0.value.string.map { NotebookValue.lines($0) } ?? $0.value) })
                }
                outputs.append(added)
            }
            value["outputs"] = .array(outputs)
        }

        /// A carriage return redraws the line, as progress bars do.
        static func overwritten(_ text: String) -> String {
            guard text.utf8.contains(13) else { return text }
            return text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { line in
                // A return at the very end waits for the text that will replace the line.
                let parts = line.split(separator: "\r", omittingEmptySubsequences: false)
                if parts.count > 1, parts.last == "" { return parts[parts.count - 2] + "\r" }
                return parts.last ?? ""
            }.joined(separator: "\n")
        }
    }

    public var cells: [Cell]
    private var root: NotebookValue

    public enum ReadError: LocalizedError {
        case notANotebook
        public var errorDescription: String? { "This is not a notebook in Jupyter's format 4." }
    }

    public init(_ text: String) throws {
        guard let root = NotebookValue(parsing: text), root["nbformat"].int == 4, let cells = root["cells"].array,
              cells.allSatisfy({ $0.members != nil }) else { throw ReadError.notANotebook }
        self.root = root
        self.cells = cells.map { Cell(value: $0) }
        self.root["cells"] = .array([])
    }

    /// The language of the code cells.
    public var language: String { root["metadata"]["language_info"]["name"].string ?? root["metadata"]["kernelspec"]["language"].string ?? "python" }

    /// Written the way Jupyter writes it.
    public var text: String {
        var whole = root
        whole["cells"] = .array(cells.map(\.value))
        return whole.serialized + "\n"
    }

    public func newCell(_ kind: Kind) -> Cell {
        var members: [NotebookValue.Member] = [.init(key: "cell_type", value: .string(kind.rawValue))]
        if kind == .code { members.append(.init(key: "execution_count", value: .null)) }
        // Cell ids came with 4.5; older notebooks must not have them.
        if (root["nbformat_minor"].int ?? 0) >= 5 {
            members.append(.init(key: "id", value: .string(String(UUID().uuidString.prefix(8)).lowercased())))
        }
        members.append(.init(key: "metadata", value: .object([])))
        if kind == .code { members.append(.init(key: "outputs", value: .array([]))) }
        members.append(.init(key: "source", value: .array([])))
        return Cell(value: .object(members))
    }

    /// The same cell as another kind, keeping its text and id.
    public func converted(_ cell: Cell, to kind: Kind) -> Cell {
        var result = cell
        result.value["cell_type"] = .string(kind.rawValue)
        if kind == .code {
            result.value["execution_count"] = .null
            result.value["outputs"] = .array([])
            result.value.remove("attachments")
        } else {
            result.value.remove("execution_count")
            result.value.remove("outputs")
        }
        return result
    }
}

/// JSON that remembers the order of keys and the spelling of numbers.
public indirect enum NotebookValue: Equatable, Sendable {
    case null, bool(Bool), number(String), string(String), array([NotebookValue]), object([Member])

    public struct Member: Equatable, Sendable {
        public var key: String
        public var value: NotebookValue
        public init(key: String, value: NotebookValue) { (self.key, self.value) = (key, value) }
    }

    public var string: String? { if case .string(let value) = self { value } else { nil } }
    public var int: Int? { if case .number(let value) = self { Int(value) } else { nil } }
    public var array: [NotebookValue]? { if case .array(let value) = self { value } else { nil } }
    public var members: [Member]? { if case .object(let value) = self { value } else { nil } }

    /// Multiline text is stored as one string or as a list of lines.
    public var text: String {
        if case .array(let lines) = self { return lines.compactMap(\.string).joined() }
        return string ?? ""
    }

    public static func lines(_ text: String) -> NotebookValue {
        var lines: [NotebookValue] = []
        var line = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            line.append(scalar)
            if scalar == "\n" {
                lines.append(.string(String(line)))
                line = .init()
            }
        }
        if !line.isEmpty { lines.append(.string(String(line))) }
        return .array(lines)
    }

    public subscript(key: String) -> NotebookValue {
        get { members?.first { $0.key == key }?.value ?? .null }
        set {
            var members = self.members ?? []
            if let index = members.firstIndex(where: { $0.key == key }) {
                members[index].value = newValue
            } else {
                // Jupyter sorts keys.
                members.insert(Member(key: key, value: newValue), at: members.firstIndex { $0.key > key } ?? members.count)
            }
            self = .object(members)
        }
    }

    public mutating func remove(_ key: String) {
        if let members { self = .object(members.filter { $0.key != key }) }
    }

    public init?(parsing text: String) {
        var parser = Parser(bytes: Array(text.utf8))
        guard let value = parser.value(depth: 0) else { return nil }
        parser.skipSpace()
        guard parser.at == parser.bytes.count else { return nil }
        self = value
    }

    public var serialized: String {
        var out = ""
        write(to: &out, indent: 0)
        return out
    }

    private func write(to out: inout String, indent: Int) {
        func newline(_ level: Int) {
            out += "\n"
            out += String(repeating: " ", count: level)
        }
        switch self {
        case .null: out += "null"
        case .bool(let value): out += value ? "true" : "false"
        case .number(let value): out += value
        case .string(let value): Self.quote(value, into: &out)
        case .array(let values):
            if values.isEmpty { out += "[]"; return }
            out += "["
            for (i, value) in values.enumerated() {
                if i > 0 { out += "," }
                newline(indent + 1)
                value.write(to: &out, indent: indent + 1)
            }
            newline(indent)
            out += "]"
        case .object(let members):
            if members.isEmpty { out += "{}"; return }
            out += "{"
            for (i, member) in members.enumerated() {
                if i > 0 { out += "," }
                newline(indent + 1)
                Self.quote(member.key, into: &out)
                out += ": "
                member.value.write(to: &out, indent: indent + 1)
            }
            newline(indent)
            out += "}"
        }
    }

    private static func quote(_ text: String, into out: inout String) {
        out += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{8}": out += "\\b"
            case "\u{C}": out += "\\f"
            case "\0"..<" ": out += "\\u" + String(format: "%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }

    private struct Parser {
        let bytes: [UInt8]
        var at = 0

        mutating func skipSpace() {
            while at < bytes.count, bytes[at] == 32 || bytes[at] == 10 || bytes[at] == 13 || bytes[at] == 9 { at += 1 }
        }

        mutating func eat(_ character: Character) -> Bool {
            skipSpace()
            guard at < bytes.count, bytes[at] == character.asciiValue else { return false }
            at += 1
            return true
        }

        mutating func word(_ word: String) -> Bool {
            guard bytes[at...].starts(with: word.utf8) else { return false }
            at += word.utf8.count
            return true
        }

        mutating func value(depth: Int) -> NotebookValue? {
            skipSpace()
            guard at < bytes.count, depth < 200 else { return nil }
            if eat("{") {
                var members: [Member] = []
                if eat("}") { return .object(members) }
                repeat {
                    skipSpace()
                    guard let key = string(), eat(":"), let value = value(depth: depth + 1) else { return nil }
                    members.append(Member(key: key, value: value))
                } while eat(",")
                return eat("}") ? .object(members) : nil
            }
            if eat("[") {
                var values: [NotebookValue] = []
                if eat("]") { return .array(values) }
                repeat {
                    guard let value = value(depth: depth + 1) else { return nil }
                    values.append(value)
                } while eat(",")
                return eat("]") ? .array(values) : nil
            }
            if bytes[at] == UInt8(ascii: "\"") { return string().map { .string($0) } }
            if word("true") { return .bool(true) }
            if word("false") { return .bool(false) }
            if word("null") { return .null }
            // Python writes these three, though JSON does not have them.
            for special in ["NaN", "Infinity", "-Infinity"] where word(special) { return .number(special) }
            let start = at
            while at < bytes.count, "+-.eE0123456789".utf8.contains(bytes[at]) { at += 1 }
            let number = String(decoding: bytes[start..<at], as: UTF8.self)
            return Double(number) == nil ? nil : .number(number)
        }

        mutating func string() -> String? {
            guard at < bytes.count, bytes[at] == UInt8(ascii: "\"") else { return nil }
            at += 1
            var result: [UInt8] = []
            var start = at
            while at < bytes.count {
                if bytes[at] == UInt8(ascii: "\"") {
                    result += bytes[start..<at]
                    at += 1
                    return String(decoding: result, as: UTF8.self)
                }
                guard bytes[at] == UInt8(ascii: "\\") else { at += 1; continue }
                result += bytes[start..<at]
                at += 1
                guard at < bytes.count else { return nil }
                let escape = bytes[at]
                at += 1
                switch escape {
                case UInt8(ascii: "n"): result.append(10)
                case UInt8(ascii: "r"): result.append(13)
                case UInt8(ascii: "t"): result.append(9)
                case UInt8(ascii: "b"): result.append(8)
                case UInt8(ascii: "f"): result.append(12)
                case UInt8(ascii: "u"):
                    guard var code = hex() else { return nil }
                    if (0xD800..<0xDC00).contains(code), word("\\u"), let low = hex(), (0xDC00..<0xE000).contains(low) {
                        code = 0x10000 + (code - 0xD800) << 10 + (low - 0xDC00)
                    }
                    result += String(Character(Unicode.Scalar(code) ?? "\u{FFFD}")).utf8
                default: result.append(escape)
                }
                start = at
            }
            return nil
        }

        mutating func hex() -> UInt32? {
            guard at + 4 <= bytes.count, let code = UInt32(String(decoding: bytes[at..<at + 4], as: UTF8.self), radix: 16) else { return nil }
            at += 4
            return code
        }
    }
}

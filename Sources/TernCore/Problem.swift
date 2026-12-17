import Foundation

public struct Problem: Sendable, Equatable, Identifiable {
    public enum Severity: Sendable { case error, warning }

    /// Something the editor can offer to do about the problem.
    public enum Fix: Sendable, Equatable {
        case declarePrefix(String, iri: String)
        case addPackage(String)
    }

    public var severity: Severity
    public var message: String
    public var range: NSRange
    public var fix: Fix?

    public var id: String { "\(range.location):\(range.length):\(message)" }

    public init(_ severity: Severity, _ message: String, range: NSRange, fix: Fix? = nil) {
        self.severity = severity
        self.message = message
        self.range = range
        self.fix = fix
    }
}

/// Checks that need nothing but the text. Python is checked separately, by a real interpreter.
public enum Checker {
    public static func problems(in text: String, language: Language) -> [Problem] {
        switch language {
        case .turtle, .trig, .ntriples: TurtleChecker.problems(in: text, language: language)
        case .sparql: TurtleChecker.undeclaredPrefixes(inSPARQL: text)
        case .json: json(text)
        case .xml: xml(text)
        default: []
        }
    }

    private static func json(_ text: String) -> [Problem] {
        guard text.contains(where: { !$0.isWhitespace }) else { return [] }
        do {
            _ = try JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)
            return []
        } catch let error as NSError {
            // The index counts bytes; the editor counts UTF-16.
            let byte = error.userInfo["NSJSONSerializationErrorIndex"] as? Int ?? 0
            let utf8 = text.utf8
            let index = utf8.index(utf8.startIndex, offsetBy: min(byte, utf8.count))
            let offset = text.utf16.distance(from: text.utf16.startIndex, to: index)
            let detail = error.userInfo[NSDebugDescriptionErrorKey] as? String ?? "Invalid JSON"
            let message = detail.replacing(#/ around (line|character).*$/#, with: "")
            let length = (text as NSString).length
            let start = min(offset, max(0, length - 1))
            return [Problem(.error, message, range: NSRange(location: start, length: min(1, length - start)))]
        }
    }

    private static func xml(_ text: String) -> [Problem] {
        guard text.contains(where: { !$0.isWhitespace }) else { return [] }
        let parser = XMLParser(data: Data(text.utf8))
        parser.shouldResolveExternalEntities = false
        guard !parser.parse(), let error = parser.parserError as NSError? else { return [] }
        let detail = (error.userInfo["NSXMLParserErrorMessage"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let message = detail.flatMap { $0.isEmpty ? nil : $0 } ?? xmlMessage(error.code)
        let lines = LineIndex(text as NSString)
        return [Problem(.error, message, range: lines.range(ofLine: max(1, parser.lineNumber)))]
    }

    private static func xmlMessage(_ code: Int) -> String {
        switch XMLParser.ErrorCode(rawValue: code) {
        case .tagNameMismatchError: "Opening and closing tags do not match"
        case .undeclaredEntityError: "Undeclared entity"
        case .prematureDocumentEndError, .notWellBalancedError: "The document ends before every tag is closed"
        case .attributeRedefinedError: "Attribute is defined twice"
        default: "Not well-formed XML"
        }
    }
}

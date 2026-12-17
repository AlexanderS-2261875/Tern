import Foundation

/// Parses Python with a real interpreter of the right version, without running the file.
public enum PythonChecker {
    public struct Report: Sendable, Decodable {
        public struct Failure: Sendable, Decodable { public let line: Int, column: Int, message: String }
        public struct Import: Sendable, Decodable { public let name: String, line: Int, column: Int }
        public let error: Failure?
        public let imports: [Import]
        public let stdlib: [String]
    }

    /// Reads source on stdin and prints a `Report`. Imports inside `try` are skipped: those are
    /// usually optional on purpose.
    public static let script = #"""
    import ast, json, sys, warnings
    warnings.simplefilter("ignore")
    source = sys.stdin.buffer.read().decode("utf-8", "replace")
    error, imports = None, []
    def visit(node):
        for child in ast.iter_child_nodes(node):
            if isinstance(child, ast.Import):
                for alias in child.names:
                    imports.append(dict(name=alias.name.split(".")[0], line=child.lineno, column=child.col_offset + 1))
            elif isinstance(child, ast.ImportFrom):
                if not child.level and child.module:
                    imports.append(dict(name=child.module.split(".")[0], line=child.lineno, column=child.col_offset + 1))
            elif not isinstance(child, ast.Try):
                visit(child)
    try:
        tree = ast.parse(source)
        visit(tree)
        compile(source, "<editor>", "exec", dont_inherit=True)
    except SyntaxError as e:
        error = dict(line=e.lineno or 1, column=e.offset or 1, message=e.msg or "Invalid syntax")
    except (ValueError, RecursionError, MemoryError) as e:
        error = dict(line=1, column=1, message=str(e))
    print(json.dumps(dict(error=error, imports=imports, stdlib=sorted(getattr(sys, "stdlib_module_names", [])))))
    """#

    /// Import names whose package on PyPI is called something else.
    static let packageNames = [
        "yaml": "pyyaml", "cv2": "opencv-python", "sklearn": "scikit-learn", "PIL": "pillow", "bs4": "beautifulsoup4",
        "dotenv": "python-dotenv", "dateutil": "python-dateutil", "serial": "pyserial", "skimage": "scikit-image",
        "jwt": "pyjwt", "fitz": "pymupdf", "docx": "python-docx", "pptx": "python-pptx", "SPARQLWrapper": "sparqlwrapper",
        "git": "gitpython", "Crypto": "pycryptodome", "attr": "attrs", "OpenSSL": "pyopenssl", "psycopg2": "psycopg2-binary",
    ]

    /// - Parameter available: names importable besides the standard library, or nil to skip that check.
    public static func problems(from report: Report, text: String, available: Set<String>?) -> [Problem] {
        let lines = LineIndex(text as NSString)
        if let error = report.error {
            let message = error.message.prefix(1).uppercased() + error.message.dropFirst()
            return [Problem(.error, message, range: lines.range(line: error.line, column: error.column))]
        }
        guard let available, !report.stdlib.isEmpty else { return [] }
        let known = available.union(report.stdlib)
        var reported: Set<String> = []
        return report.imports
            .filter { !known.contains($0.name) && reported.insert($0.name).inserted }
            .map {
                Problem(.warning, "“\($0.name)” is not installed in this environment",
                        range: lines.range(line: $0.line, column: $0.column),
                        fix: .addPackage(packageNames[$0.name] ?? $0.name))
            }
    }
}

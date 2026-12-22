import Foundation
import Testing
@testable import TernCore

struct NotebookTests {
    static let sample = """
    {
     "cells": [
      {
       "cell_type": "markdown",
       "id": "a1",
       "metadata": {},
       "source": [
        "# Title\\n",
        "Ünïcode \\"quoted\\" \\u0007"
       ]
      },
      {
       "cell_type": "code",
       "execution_count": 1,
       "id": "b2",
       "metadata": {
        "scrolled": true
       },
       "outputs": [],
       "source": [
        "print(1.50e+3)"
       ]
      }
     ],
     "metadata": {
      "custom": 1.0
     },
     "nbformat": 4,
     "nbformat_minor": 5
    }

    """

    @Test func savesUnchangedNotebookByteForByte() throws {
        #expect(try Notebook(Self.sample).text == Self.sample)
    }

    @Test func editingChangesOnlyTheSource() throws {
        var notebook = try Notebook(Self.sample)
        notebook.cells[1].setSource("x = 1\ny = 2")
        #expect(notebook.text == Self.sample.replacingOccurrences(of: "\"print(1.50e+3)\"", with: "\"x = 1\\n\",\n    \"y = 2\""))
    }

    @Test func streamedTextJoinsAndProgressBarsRedraw() throws {
        var cell = try Notebook(Self.sample).cells[1]
        for text in ["10%\r", "50%\r", "100%\n", "done\n"] {
            cell.append(.object([.init(key: "name", value: .string("stdout")), .init(key: "output_type", value: .string("stream")),
                                 .init(key: "text", value: .string(text))]))
        }
        #expect(cell.outputs.count == 1)
        #expect(cell.outputs[0]["text"].text == "100%\ndone\n")
    }

    @Test func newCellsFollowTheFormatVersion() throws {
        let notebook = try Notebook(Self.sample)
        #expect(notebook.newCell(.code).value["id"].string?.count == 8)
        #expect(notebook.converted(notebook.cells[1], to: .markdown).value["outputs"] == .null)
    }

    @Test func rejectsOtherJSON() {
        #expect(throws: (any Error).self) { try Notebook("{\"a\": 1}") }
        #expect(throws: (any Error).self) { try Notebook("not json") }
    }

    @Test func kernelRunsInTheProjectsEnvironment() {
        let project = UVProject(root: URL(filePath: "/p"), environmentRoot: URL(filePath: "/p"), name: "p")
        let command = NotebookKernel.command(for: URL(filePath: "/p/notes/a.ipynb"), choice: .project(project, nil), uv: URL(filePath: "/uv"))
        #expect(command.arguments.prefix(5) == ["run", "--project", "/p", "--with", "ipykernel"])
        #expect(command.directory.path == "/p/notes")
    }
}

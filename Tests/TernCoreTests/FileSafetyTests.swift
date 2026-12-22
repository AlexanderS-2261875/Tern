import Foundation
import Testing
@testable import TernCore

struct FileSafetyTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "tern-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test(arguments: [("a\nb\n", false), ("a\r\nb\r\n", true), ("a\r\nb\nc\n", false), ("a\r\nb\r\nc\n", true), ("a\rb", false), ("", false)])
    func theMajorityDecidesTheLineEnding(_ text: String, _ expected: Bool) {
        #expect(TextFile.usesCRLF(text) == expected)
    }

    @Test func savingKeepsAttributesAndMode() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "run.sh")
        try TextFile.write(Data("one".utf8), to: url)
        chmod(url.path, 0o755)
        #expect(setxattr(url.path, "local.tern.test", "tag", 3, 0, 0) == 0)
        try TextFile.write(Data("two".utf8), to: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "two")
        #expect(getxattr(url.path, "local.tern.test", nil, 0, 0, 0) == 3)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o755)
    }

    @Test func draftsComeBackExactly() throws {
        let store = DraftStore(folder: try folder().appending(path: "Drafts"))
        defer { try? FileManager.default.removeItem(at: store.folder.deletingLastPathComponent()) }
        #expect(store.all().isEmpty)
        var draft = Draft(id: UUID(), path: "/p/a.py", project: "/p", language: "python", text: "é\r\n\u{0}\"", diskDate: Date())
        try store.save(draft)
        draft.text += "more"
        try store.save(draft)
        #expect(store.all() == [draft])
        let mode = try FileManager.default.attributesOfItem(atPath: store.folder.appending(path: "\(draft.id.uuidString).json").path)[.posixPermissions]
        #expect(mode as? Int == 0o600)
        try Data("broken".utf8).write(to: store.folder.appending(path: "x.json"))
        #expect(store.all() == [draft])
        store.remove(draft.id)
        #expect(store.all().isEmpty)
    }

    @Test func searchLeavesHugeFilesUnread() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let small = folder.appending(path: "a.txt"), huge = folder.appending(path: "b.bin")
        try Data("needle".utf8).write(to: small)
        // Sparse, so it takes no room on disk; reading it would take 8 GB of memory.
        FileManager.default.createFile(atPath: huge.path, contents: nil)
        #expect(truncate(huge.path, 8_000_000_000) == 0)
        #expect(ProjectSearch.text(at: small) == "needle")
        #expect(ProjectSearch.text(at: huge) == nil)
    }
}

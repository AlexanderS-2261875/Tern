import Foundation

/// Unsaved text, kept aside so that a crash or a power cut does not take it along.
public struct Draft: Codable, Sendable, Equatable {
    public var id: UUID
    /// The file it belongs to; a new document has none yet.
    public var path: String?
    /// The folder of the project whose tab it was.
    public var project: String?
    public var language: String
    public var text: String
    /// When the file on disk was last changed as far as the editor knew, to notice later changes by others.
    public var diskDate: Date?

    public init(id: UUID, path: String?, project: String?, language: String, text: String, diskDate: Date?) {
        (self.id, self.path, self.project) = (id, path, project)
        (self.language, self.text, self.diskDate) = (language, text, diskDate)
    }
}

/// One file per draft, readable by the user only: a draft can hold a secret as well as its original can.
public struct DraftStore: Sendable {
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    private func file(_ id: UUID) -> URL { folder.appending(path: "\(id.uuidString).json") }

    public func save(_ draft: Draft) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = file(draft.id)
        try JSONEncoder().encode(draft).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func remove(_ id: UUID) { try? FileManager.default.removeItem(at: file(id)) }

    /// Unreadable files are skipped, not deleted.
    public func all() -> [Draft] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { try? JSONDecoder().decode(Draft.self, from: Data(contentsOf: $0)) }
    }
}

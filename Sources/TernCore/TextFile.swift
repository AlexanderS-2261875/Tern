import Foundation

/// Reading and writing files without changing more than the user did.
public enum TextFile {
    /// Whether most lines end the Windows way. One stray "\r\n" must not turn a whole file around when it is saved.
    public static func usesCRLF(_ text: String) -> Bool {
        var windows = 0, unix = 0
        var previous: UInt8 = 0
        for byte in text.utf8 {
            if byte == 10 { if previous == 13 { windows += 1 } else { unix += 1 } }
            previous = byte
        }
        return windows > unix
    }

    /// Replaces the file in one step. That makes a new file, so Finder tags and other extended attributes are carried over.
    public static func write(_ data: Data, to url: URL) throws {
        let kept = attributes(of: url)
        try data.write(to: url, options: .atomic)
        for (name, value) in kept {
            // The text is already safe; an attribute the system refuses is no reason to report a failed save.
            _ = value.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, $0.count, 0, 0) }
        }
    }

    private static func attributes(of url: URL) -> [String: Data] {
        let size = listxattr(url.path, nil, 0, 0)
        guard size > 0 else { return [:] }
        var names = [CChar](repeating: 0, count: size)
        let listed = listxattr(url.path, &names, size, 0)
        guard listed > 0 else { return [:] }
        var result: [String: Data] = [:]
        for bytes in names.prefix(listed).split(separator: 0) {
            let name = String(decoding: bytes.map(UInt8.init(bitPattern:)), as: UTF8.self)
            let length = getxattr(url.path, name, nil, 0, 0, 0)
            guard length >= 0 else { continue }
            var value = Data(count: length)
            let read = value.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, length, 0, 0) }
            if read == length { result[name] = value }
        }
        return result
    }
}

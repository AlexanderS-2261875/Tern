import Foundation

/// Maps UTF-16 offsets to line numbers. Lines are 1-based, as people read them.
public struct LineIndex: Sendable, Equatable {
    public private(set) var starts: [Int]
    public let length: Int

    public init(_ text: NSString) {
        length = text.length
        starts = [0]
        let chunk = 16_384
        var buffer = [unichar](repeating: 0, count: chunk)
        var offset = 0
        while offset < length {
            let count = min(chunk, length - offset)
            text.getCharacters(&buffer, range: NSRange(location: offset, length: count))
            for i in 0..<count where buffer[i] == 10 { starts.append(offset + i + 1) }
            offset += count
        }
    }

    public var count: Int { starts.count }

    public func line(at offset: Int) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] <= offset { low = mid + 1 } else { high = mid }
        }
        return max(1, low)
    }

    public func column(at offset: Int) -> Int { offset - starts[line(at: offset) - 1] + 1 }

    /// The offset of a zero-based line and character, as language servers count them.
    public func offset(line: Int, character: Int) -> Int {
        guard line < starts.count else { return length }
        let range = range(ofLine: line + 1)
        return min(range.location + max(0, character), NSMaxRange(range))
    }

    /// The range of a line without its newline. Out-of-range lines are clamped.
    public func range(ofLine line: Int) -> NSRange {
        let index = min(max(line, 1), starts.count) - 1
        let start = starts[index]
        let end = index + 1 < starts.count ? starts[index + 1] - 1 : length
        return NSRange(location: start, length: max(0, end - start))
    }

    /// A range to underline for a problem at a line and 1-based column: the rest of that line.
    public func range(line: Int, column: Int) -> NSRange {
        let whole = range(ofLine: line)
        let offset = min(max(column - 1, 0), max(whole.length - 1, 0))
        return NSRange(location: whole.location + offset, length: max(whole.length - offset, 0))
    }
}

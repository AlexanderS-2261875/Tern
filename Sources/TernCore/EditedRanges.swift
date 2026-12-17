import Foundation

/// Remembers which parts of a text were typed or changed since it was last saved, so their lines can be marked.
public struct EditedRanges: Sendable, Equatable {
    public private(set) var ranges: [NSRange] = []

    public init() {}

    public var isEmpty: Bool { ranges.isEmpty }

    public mutating func clear() { ranges = [] }

    /// Call after every change: `range` is where the new text is in `text`, `delta` how much longer the text became.
    /// What is kept are whole lines, without their newline.
    public mutating func record(_ range: NSRange, delta: Int, in text: NSString) {
        let oldEnd = NSMaxRange(range) - delta
        var first = min(range.location, text.length), last = min(NSMaxRange(range), text.length)
        if first < last {
            // New text that ends in a newline leaves the line after it as it was.
            if text.character(at: last - 1) == 10 { last -= 1 }
            // Text added after the end of a line leaves that line as it was.
            if first < last, text.character(at: first) == 10 { first += 1 }
        }
        var start = text.lineRange(for: NSRange(location: first, length: 0)).location
        var end = 0
        text.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: last, length: 0))

        var before: [NSRange] = [], after: [NSRange] = []
        for old in ranges {
            if NSMaxRange(old) < range.location {
                before.append(old)
            } else if old.location > oldEnd {
                after.append(NSRange(location: old.location + delta, length: old.length))
            } else {
                start = min(start, old.location)
                end = max(end, NSMaxRange(old) + delta)
            }
        }
        ranges = before + [NSRange(location: start, length: max(0, end - start))] + after
    }

    /// The 1-based lines that hold changed text.
    public func lines(in index: LineIndex) -> IndexSet {
        var result = IndexSet()
        for range in ranges {
            result.insert(integersIn: index.line(at: min(range.location, index.length))...index.line(at: min(NSMaxRange(range), index.length)))
        }
        return result
    }
}

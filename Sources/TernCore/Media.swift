import Foundation

public enum MediaTime {
    /// 65 as `1:05`, 3725 as `1:02:05`.
    public static func text(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let all = Int(min(seconds, 1e9)), minutes = all / 60 % 60, rest = all % 60
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return all < 3600 ? "\(minutes):\(two(rest))" : "\(all / 3600):\(two(minutes)):\(two(rest))"
    }
}

/// Subtitles from an `.srt` or `.vtt` file.
public struct Captions: Sendable, Equatable {
    public struct Cue: Sendable, Equatable {
        public let start: Double, end: Double
        public let text: String

        public init(start: Double, end: Double, text: String) { (self.start, self.end, self.text) = (start, end, text) }
    }

    /// By start time.
    public let cues: [Cue]
    /// The longest any cue lasts, so a search knows how far back to look.
    private let longest: Double

    public init(cues: [Cue]) {
        self.cues = cues.sorted { $0.start < $1.start }
        longest = cues.map { $0.end - $0.start }.max() ?? 0
    }

    /// Both formats are blocks of a time line and text; what is not one, such as numbers and notes, is skipped.
    public init(parsing text: String) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var cues: [Cue] = [], index = 0
        while index < lines.count {
            let times = Self.times(in: lines[index])
            index += 1
            guard let times else { continue }
            var words: [String] = []
            while index < lines.count, !lines[index].allSatisfy(\.isWhitespace) {
                words.append(lines[index])
                index += 1
            }
            let plain = Self.plain(words.joined(separator: "\n"))
            if !plain.isEmpty, times.end > times.start { cues.append(Cue(start: times.start, end: times.end, text: plain)) }
        }
        self.init(cues: cues)
    }

    /// What to show at a moment; cues that overlap are shown together.
    public func text(at time: Double) -> String? {
        // The first cue that starts later.
        var low = 0, high = cues.count
        while low < high {
            let middle = (low + high) / 2
            if cues[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        var found: [String] = []
        while low > 0, cues[low - 1].start >= time - longest {
            low -= 1
            if cues[low].end > time { found.append(cues[low].text) }
        }
        return found.isEmpty ? nil : found.reversed().joined(separator: "\n")
    }

    private static func times(in line: String) -> (start: Double, end: Double)? {
        let sides = line.components(separatedBy: "-->")
        guard sides.count == 2, let start = seconds(sides[0]),
              // VTT may say where on the screen the text goes, after the time.
              let end = sides[1].split(whereSeparator: \.isWhitespace).first.flatMap({ seconds(String($0)) }) else { return nil }
        return (start, end)
    }

    /// `01:02:03,450`, `02:03.450`
    private static func seconds(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").components(separatedBy: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var total = 0.0
        for part in parts {
            guard let value = Double(part), value.isFinite, value >= 0 else { return nil }
            total = total * 60 + value
        }
        return total
    }

    /// Without `<i>` and `{\an8}`, which say how to draw it.
    private static func plain(_ text: String) -> String {
        var result = text.replacingOccurrences(of: #"</?[a-zA-Z][^>]*>|<[0-9:.]+>|\{\\[^}]*\}"#, with: "", options: .regularExpression)
        for (name, character) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&quot;", "\""), ("&amp;", "&")] {
            result = result.replacingOccurrences(of: name, with: character)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The subtitle files that belong to a recording: `week 3.srt`, `week 3.en.vtt` for `week 3.mp4`. Each with what sets it apart.
    public static func files(for media: String, among names: [String]) -> [(name: String, label: String)] {
        let stem = (media as NSString).deletingPathExtension
        return names.sorted().compactMap { name in
            guard ["srt", "vtt"].contains((name as NSString).pathExtension.lowercased()) else { return nil }
            let own = (name as NSString).deletingPathExtension
            if own == stem { return (name, "Subtitles") }
            guard own.hasPrefix(stem + ".") else { return nil }
            let tag = String(own.dropFirst(stem.count + 1))
            return (name, Locale.current.localizedString(forIdentifier: tag) ?? tag)
        }
    }
}

/// How loud a recording is along its length, folded into a fixed number of bars while it is read.
public struct Waveform: Sendable {
    /// From 0 to 1.
    public private(set) var bars: [Float]
    private let samplesPerBar: Double
    private var position = 0

    public init(bars: Int, samples: Int) {
        self.bars = Array(repeating: 0, count: max(1, bars))
        samplesPerBar = max(1, Double(samples) / Double(max(1, bars)))
    }

    public mutating func add(_ samples: UnsafeBufferPointer<Int16>) {
        for sample in samples {
            let bar = min(bars.count - 1, Int(Double(position) / samplesPerBar))
            bars[bar] = max(bars[bar], Float(sample.magnitude) / 32768)
            position += 1
        }
    }
}

/// Where each recording was stopped, to go on from there the next time.
public struct MediaPositions: Codable, Sendable, Equatable {
    private struct Entry: Codable, Equatable { var time: Double, date: Date }

    private var entries: [String: Entry] = [:]
    private static let limit = 300

    public init() {}

    public subscript(path: String) -> Double? { entries[path]?.time }

    /// The very start and the end are not worth returning to.
    public mutating func remember(_ time: Double, of duration: Double, for path: String, date: Date = Date()) {
        guard time > 5, time < duration - max(5, min(30, duration * 0.02)) else {
            entries[path] = nil
            return
        }
        entries[path] = Entry(time: time, date: date)
        if entries.count > Self.limit, let oldest = entries.min(by: { $0.value.date < $1.value.date }) { entries[oldest.key] = nil }
    }
}

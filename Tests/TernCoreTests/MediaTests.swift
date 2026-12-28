import Foundation
import Testing
@testable import TernCore

struct MediaTests {
    @Test(arguments: [(0.0, "0:00"), (65.9, "1:05"), (3725, "1:02:05"), (-3, "0:00"), (.nan, "0:00"), (.infinity, "0:00"), (600, "10:00")])
    func timesReadLikeAClock(_ seconds: Double, _ expected: String) { #expect(MediaTime.text(seconds) == expected) }

    @Test func subRipIsRead() {
        let captions = Captions(parsing: "1\r\n00:00:01,000 --> 00:00:02,500\r\n<i>Hello</i>\r\nthere\r\n\r\n2\r\n01:00:00,000 --> 01:00:01,000\r\n{\\an8}Later\r\n")
        #expect(captions.cues == [.init(start: 1, end: 2.5, text: "Hello\nthere"), .init(start: 3600, end: 3601, text: "Later")])
    }

    @Test func webVTTIsRead() {
        let captions = Captions(parsing: """
        WEBVTT

        NOTE not shown

        intro
        00:01.000 --> 00:03.000 align:start position:10%
        <v Teacher>If a &lt; b &amp; b &lt; c

        00:02.000 --> 00:04.000
        overlapping

        bad --> line
        """)
        #expect(captions.cues.map(\.text) == ["If a < b & b < c", "overlapping"])
        #expect(captions.text(at: 0.5) == nil)
        #expect(captions.text(at: 1) == "If a < b & b < c")
        #expect(captions.text(at: 2.5) == "If a < b & b < c\noverlapping")
        #expect(captions.text(at: 3) == "overlapping")
        #expect(captions.text(at: 4) == nil)
    }

    @Test func aLongCueIsFoundBehindShortOnes() {
        let captions = Captions(cues: [.init(start: 0, end: 100, text: "long")] + (1..<50).map { .init(start: Double($0), end: Double($0) + 0.5, text: "\($0)") })
        #expect(captions.text(at: 49.2) == "long\n49")
        #expect(captions.text(at: 60) == "long")
    }

    @Test func subtitleFilesAreMatchedByName() {
        let found = Captions.files(for: "week 3.mp4", among: ["week 3.srt", "week 30.srt", "week 3.xx-notes.vtt", "week 3.txt", "week 3.mp4"])
        #expect(found.map(\.name) == ["week 3.srt", "week 3.xx-notes.vtt"])
        #expect(found.first?.label == "Subtitles")
    }

    @Test func loudnessIsFoldedIntoBars() {
        var wave = Waveform(bars: 2, samples: 4)
        [Int16(0), 16384].withUnsafeBufferPointer { wave.add($0) }
        // More than was promised goes into the last bar.
        [Int16.min, 0, 0, 0].withUnsafeBufferPointer { wave.add($0) }
        #expect(wave.bars == [0.5, 1])
    }

    @Test func positionsAreKeptUnlessAtAnEnd() throws {
        var positions = MediaPositions()
        positions.remember(100, of: 1000, for: "a")
        #expect(positions["a"] == 100)
        #expect(try JSONDecoder().decode(MediaPositions.self, from: JSONEncoder().encode(positions)) == positions)
        positions.remember(995, of: 1000, for: "a")
        #expect(positions["a"] == nil)
        for index in 0..<301 { positions.remember(50, of: 1000, for: "\(index)", date: Date(timeIntervalSince1970: Double(index))) }
        #expect(positions["0"] == nil && positions["1"] == 50 && positions["300"] == 50)
    }
}

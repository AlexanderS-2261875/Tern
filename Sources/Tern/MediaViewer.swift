import AppKit
import AVFoundation
import AVKit
import MediaPlayer
import Observation
import TernCore

/// Plays one video or audio file. Nothing plays by itself: a file opens where it was stopped, and waits.
@Observable
final class MediaViewer {
    enum State: Equatable { case loading, ready, failed(String) }

    enum CaptionChoice: Hashable {
        case off
        /// A file beside the recording.
        case file(URL)
        /// A track inside it, by its place in the list.
        case track(Int)
    }

    struct Chapter: Identifiable {
        let start: Double
        let title: String
        var id: Double { start }
    }

    static let playable: Set<String> = ["mp4", "m4v", "mov", "qt", "mpg", "mpeg", "3gp", "3g2", "mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "aifc", "flac", "caf", "ac3", "eac3", "au", "opus"]
    /// macOS mostly cannot play these. Opening them says so, instead of calling them broken text.
    static let foreign: Set<String> = ["mkv", "webm", "avi", "wmv", "wma", "flv", "ogg", "oga", "ogv"]
    static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    static let barCount = 600

    static func opens(_ url: URL) -> Bool {
        let kind = url.pathExtension.lowercased()
        return playable.contains(kind) || foreign.contains(kind)
    }

    /// The one that plays or last played, which the media keys and the Playback menu act on from any tab.
    static var current: MediaViewer? { NowPlaying.shared.viewer }

    private(set) var state = State.loading
    private(set) var hasVideo = false
    /// As shown, so already turned upright.
    private(set) var videoSize = CGSize.zero
    private(set) var title: String?
    private(set) var artist: String?
    private(set) var artwork: NSImage?
    private(set) var chapters: [Chapter] = []
    private(set) var duration = 0.0
    private(set) var time = 0.0
    private(set) var isPlaying = false
    private(set) var rate: Float
    private(set) var volume: Float
    private(set) var isMuted = false
    var repeats = false
    /// The part that plays over and over, and where it will start while its end is not set yet.
    private(set) var section: ClosedRange<Double>?
    private(set) var sectionStart: Double?
    private(set) var captionChoices: [(choice: CaptionChoice, title: String)] = []
    private(set) var captionChoice = CaptionChoice.off
    private(set) var captionText: String?
    /// How loud each stretch is, for audio.
    private(set) var bars: [Float] = []
    /// The picture at the place the pointer is over the timeline.
    private(set) var preview: NSImage?
    private(set) var isFullScreen = false
    /// Says shortly what a key did.
    private(set) var notice: String?

    var name: String { url.lastPathComponent }
    var canPictureInPicture: Bool { hasVideo && pictureInPicture != nil }

    @ObservationIgnored var url: URL
    /// Brings its tab to the front.
    @ObservationIgnored var reveal: () -> Void = {}
    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored private(set) lazy var pane = MediaPane(viewer: self)
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var measuring: Task<Void, Never>?
    @ObservationIgnored private var previewing: Task<Void, Never>?
    @ObservationIgnored private var noticing: Task<Void, Never>?
    @ObservationIgnored private var ticks: Any?
    @ObservationIgnored private var ending: NSObjectProtocol?
    @ObservationIgnored private var captions: Captions?
    @ObservationIgnored private var tracks: AVMediaSelectionGroup?
    @ObservationIgnored private var images: AVAssetImageGenerator?
    @ObservationIgnored private var pictureInPicture: AVPictureInPictureController?
    @ObservationIgnored private var pictureDelegate: PictureDelegate?
    @ObservationIgnored private var screen: MediaScreen?
    /// Where a seek should end up. While one is under way only the latest wish is kept.
    @ObservationIgnored private var goal: Double?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var lastRemembered = 0.0

    init(url: URL) {
        self.url = url
        rate = Preferences.shared.mediaRate
        volume = Preferences.shared.mediaVolume
        player.volume = volume
        player.defaultRate = rate
        player.appliesMediaSelectionCriteriaAutomatically = false
        ticks = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    // MARK: Loading

    /// Also after the file changed on disk, and then it stays where it was.
    func load() {
        loading?.cancel()
        measuring?.cancel()
        let resume = state == .ready ? time : Preferences.shared.mediaPositions[url.path] ?? 0
        let wasPlaying = isPlaying
        player.pause()
        state = .loading
        let url = url
        // A recording must not fetch parts of itself from elsewhere.
        let restrictions = AVAssetReferenceRestrictions.forbidRemoteReferenceToLocal.union(.forbidLocalReferenceToRemote)
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true, AVURLAssetReferenceRestrictionsKey: restrictions.rawValue])
        loading = Task { [weak self] in
            do {
                let (isPlayable, length) = try await asset.load(.isPlayable, .duration)
                guard isPlayable, length.seconds.isFinite, length.seconds > 0 else { throw CocoaError(.fileReadCorruptFile) }
                let picture = try await asset.loadTracks(withMediaType: .video).first
                let shape = try await picture?.load(.naturalSize, .preferredTransform)
                let tracks = try? await asset.loadMediaSelectionGroup(for: .legible)
                let details = (try? await asset.load(.commonMetadata)) ?? []
                func detail(_ identifier: AVMetadataIdentifier) -> AVMetadataItem? { AVMetadataItem.metadataItems(from: details, filteredByIdentifier: identifier).first }
                let title = try? await detail(.commonIdentifierTitle)?.load(.stringValue)
                let artist = try? await detail(.commonIdentifierArtist)?.load(.stringValue)
                let cover = try? await detail(.commonIdentifierArtwork)?.load(.dataValue)
                var chapters: [Chapter] = []
                var groups = (try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages)) ?? []
                // Chapters often do not say what language they are in, and then match none.
                if groups.isEmpty, let locale = try? await asset.load(.availableChapterLocales).first {
                    groups = (try? await asset.loadChapterMetadataGroups(withTitleLocale: locale, containingItemsWithCommonKeys: [])) ?? []
                }
                for group in groups {
                    let name = try? await AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .commonIdentifierTitle).first?.load(.stringValue)
                    chapters.append(Chapter(start: group.timeRange.start.seconds, title: name ?? "Chapter \(chapters.count + 1)"))
                }
                guard let self, !Task.isCancelled else { return }
                duration = length.seconds
                hasVideo = picture != nil
                videoSize = shape.map { size, transform in
                    let turned = CGRect(origin: .zero, size: size).applying(transform)
                    return CGSize(width: abs(turned.width), height: abs(turned.height))
                } ?? .zero
                (self.title, self.artist, self.chapters, self.tracks) = (title ?? nil, artist ?? nil, chapters, tracks)
                artwork = (cover ?? nil).flatMap(NSImage.init(data:))
                show(asset, from: resume)
                if wasPlaying { play() }
            } catch {
                guard let self, !Task.isCancelled else { return }
                player.replaceCurrentItem(with: nil)
                let kind = url.pathExtension.uppercased()
                state = .failed(Self.foreign.contains(url.pathExtension.lowercased()) ? "macOS cannot play \(kind) files. Convert it to MP4 or M4A first." : "This file could not be played. It may be damaged or not finished yet.")
            }
        }
    }

    private func show(_ asset: AVURLAsset, from start: Double) {
        let item = AVPlayerItem(asset: asset)
        // Keeps voices at their own pitch at any speed.
        item.audioTimePitchAlgorithm = .timeDomain
        if let ending { NotificationCenter.default.removeObserver(ending) }
        ending = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ended() }
        }
        player.replaceCurrentItem(with: item)
        state = .ready
        images = hasVideo ? AVAssetImageGenerator(asset: asset) : nil
        images?.appliesPreferredTrackTransform = true
        images?.maximumSize = CGSize(width: 360, height: 360)
        images?.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        images?.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        pane.showsVideo = hasVideo
        if hasVideo, pictureInPicture == nil, AVPictureInPictureController.isPictureInPictureSupported() {
            pictureInPicture = AVPictureInPictureController(playerLayer: pane.video)
            pictureDelegate = PictureDelegate { [weak self] in self?.reveal() }
            pictureInPicture?.delegate = pictureDelegate
        }
        findCaptions()
        seek(to: start < duration ? start : 0)
        if !hasVideo { measure(asset) }
    }

    /// Draws the loudness while it reads, so a long lecture fills in from the left.
    private func measure(_ asset: AVURLAsset) {
        bars = Array(repeating: 0, count: Self.barCount)
        let length = duration
        measuring = Task { [weak self] in
            await Self.readLoudness(of: asset, duration: length) { bars in self?.bars = bars }
        }
    }

    @concurrent
    nonisolated private static func readLoudness(of asset: AVURLAsset, duration: Double, report: @escaping @MainActor @Sendable ([Float]) -> Void) async {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else { return }
        // Few samples are enough to see where somebody speaks.
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return }
        reader.add(output)
        guard reader.startReading() else { return }
        var wave = Waveform(bars: await barCount, samples: Int(duration * 8000)), last = ContinuousClock.now
        while !Task.isCancelled, let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var bytes = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(block) / 2)
            let count = bytes.count * 2
            guard count > 0, bytes.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: $0.baseAddress!) }) == noErr else { continue }
            bytes.withUnsafeBufferPointer { wave.add($0) }
            if last.duration(to: .now) > .milliseconds(250) {
                last = .now
                await report(wave.bars)
            }
        }
        if Task.isCancelled { reader.cancelReading() } else { await report(wave.bars) }
    }

    // MARK: Playing

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard state == .ready else { return }
        // At the end, from the start again.
        if time >= duration - 0.05 { seek(to: section?.lowerBound ?? 0) }
        NowPlaying.shared.take(self)
        isPlaying = true
        player.play()
        NowPlaying.shared.update()
    }

    func pause() {
        player.pause()
        isPlaying = false
        remember()
        NowPlaying.shared.update()
    }

    /// The tab closes, or Tern quits.
    func stop() {
        pause()
        [loading, measuring, previewing, noticing].forEach { $0?.cancel() }
        pictureInPicture?.stopPictureInPicture()
        leaveFullScreen()
        NowPlaying.shared.leave(self)
        player.replaceCurrentItem(with: nil)
        if let ticks { player.removeTimeObserver(ticks) }
        ticks = nil
        if let ending { NotificationCenter.default.removeObserver(ending) }
        ending = nil
    }

    func seek(to seconds: Double) {
        guard state == .ready else { return }
        let place = min(max(0, seconds), duration)
        time = place
        updateCaption()
        goal = place
        chase()
    }

    func skip(_ seconds: Double) { seek(to: time + seconds) }

    /// Dragging asks for more places than can be shown, so each seek goes to the newest one.
    private func chase() {
        guard !isSeeking, let place = goal else { return }
        goal = nil
        isSeeking = true
        player.seek(to: CMTime(seconds: place, preferredTimescale: 6000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isSeeking = false
                self.chase()
                NowPlaying.shared.update()
            }
        }
    }

    func step(_ frames: Int) {
        guard hasVideo else { return }
        if isPlaying { pause() }
        player.currentItem?.step(byCount: frames)
    }

    private func tick() {
        guard state == .ready else { return }
        // Something else may have stopped it, such as the picture in picture window.
        let plays = player.timeControlStatus != .paused
        if plays != isPlaying { isPlaying = plays }
        guard !isSeeking, goal == nil else { return }
        let now = player.currentTime().seconds
        guard now.isFinite else { return }
        if let section, isPlaying, now >= section.upperBound { return seek(to: section.lowerBound) }
        if now != time { time = min(now, duration) }
        updateCaption()
        if isPlaying, abs(now - lastRemembered) > 10 { remember() }
    }

    private func ended() {
        if let section { return again(from: section.lowerBound) }
        if repeats { return again(from: 0) }
        isPlaying = false
        time = duration
        remember()
        NowPlaying.shared.update()
    }

    private func again(from place: Double) {
        seek(to: place)
        player.play()
    }

    private func remember() {
        guard duration > 0 else { return }
        lastRemembered = time
        Preferences.shared.mediaPositions.remember(time, of: duration, for: url.path)
    }

    // MARK: Settings

    func setRate(_ value: Float) {
        rate = value
        Preferences.shared.mediaRate = value
        player.defaultRate = value
        if isPlaying { player.rate = value }
        NowPlaying.shared.update()
    }

    func changeRate(faster: Bool) {
        setRate((faster ? Self.speeds.first { $0 > rate } : Self.speeds.last { $0 < rate }) ?? rate)
        say(Self.name(ofSpeed: rate))
    }

    static func name(ofSpeed speed: Float) -> String { speed.formatted(.number.precision(.fractionLength(0...2))) + "×" }

    func setVolume(_ value: Float) {
        volume = min(1, max(0, value))
        player.volume = volume
        Preferences.shared.mediaVolume = volume
        if isMuted { setMuted(false) }
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        player.isMuted = muted
    }

    /// Shows a word or two over the picture for a moment.
    func say(_ text: String) {
        notice = text
        noticing?.cancel()
        noticing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.1))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    // MARK: Repeating a section

    func startSection() {
        section = nil
        sectionStart = time
        say("Repeat from \(MediaTime.text(time))")
    }

    func endSection() {
        let start = sectionStart ?? section?.lowerBound ?? 0
        guard time > start + 0.2 else { return NSSound.beep() }
        section = start...time
        sectionStart = nil
        say("Repeating \(MediaTime.text(start)) – \(MediaTime.text(time))")
        seek(to: start)
    }

    func clearSection() { (section, sectionStart) = (nil, nil) }

    // MARK: Chapters

    var chapter: Chapter? { chapters.last { $0.start <= time + 0.05 } }

    // MARK: Subtitles

    private func findCaptions() {
        let folder = url.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        captionChoices = Captions.files(for: url.lastPathComponent, among: names).map { (.file(folder.appending(path: $0.name)), $0.label) }
        // Forced ones only translate signs and the odd foreign line.
        captionChoices += (tracks?.options ?? []).enumerated().filter { !$0.element.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }.map { (.track($0.offset), $0.element.displayName) }
        // The one in use may be gone when the file changed.
        let wanted = captionChoices.contains { $0.choice == captionChoice } ? captionChoice : Preferences.shared.mediaCaptions ? captionChoices.first?.choice : nil
        apply(wanted ?? .off)
    }

    func choose(_ choice: CaptionChoice) {
        Preferences.shared.mediaCaptions = choice != .off
        apply(choice)
    }

    func toggleCaptions() {
        guard let first = captionChoices.first else { return NSSound.beep() }
        choose(captionChoice == .off ? first.choice : .off)
        say(captionChoice == .off ? "Subtitles off" : "Subtitles on")
    }

    private func apply(_ choice: CaptionChoice) {
        captionChoice = choice
        captions = nil
        var track: AVMediaSelectionOption?
        switch choice {
        case .off: break
        case .file(let file):
            if let data = try? Data(contentsOf: file), data.count < 20_000_000 {
                captions = Captions(parsing: String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? "")
            }
        case .track(let index): track = tracks.flatMap { $0.options.indices.contains(index) ? $0.options[index] : nil }
        }
        if let tracks { player.currentItem?.select(track, in: tracks) }
        updateCaption()
    }

    private func updateCaption() {
        let text = captions?.text(at: time)
        if text != captionText { captionText = text }
    }

    // MARK: Pictures

    /// Shows what is at a place on the timeline; nil when the pointer leaves it.
    func showPreview(at seconds: Double?) {
        previewing?.cancel()
        guard let seconds, let images else { return preview = nil }
        previewing = Task { [weak self] in
            // A pointer that only passes asks for nothing.
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled, let found = await Self.picture(from: images, at: CMTime(seconds: seconds, preferredTimescale: 600)), !Task.isCancelled else { return }
            self?.preview = NSImage(cgImage: found, size: .zero)
        }
    }

    private static func picture(from images: AVAssetImageGenerator, at time: CMTime) async -> CGImage? {
        await withCheckedContinuation { done in
            images.generateCGImageAsynchronously(for: time) { @Sendable image, _, _ in done.resume(returning: image) }
        }
    }

    /// Puts the picture in view on the clipboard in full size, such as a slide for in the notes.
    @discardableResult
    func copyFrame() -> Task<Void, Never>? {
        guard hasVideo, let asset = player.currentItem?.asset else {
            NSSound.beep()
            return nil
        }
        let exact = AVAssetImageGenerator(asset: asset), place = player.currentTime()
        exact.appliesPreferredTrackTransform = true
        exact.requestedTimeToleranceBefore = .zero
        exact.requestedTimeToleranceAfter = .zero
        return Task { [weak self] in
            guard let found = await Self.picture(from: exact, at: place) else { return NSSound.beep() }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([NSImage(cgImage: found, size: .zero)])
            self?.say("Frame copied")
        }
    }

    // MARK: Picture in picture and full screen

    func togglePictureInPicture() {
        guard let pictureInPicture else { return NSSound.beep() }
        leaveFullScreen()
        if pictureInPicture.isPictureInPictureActive { pictureInPicture.stopPictureInPicture() } else { pictureInPicture.startPictureInPicture() }
    }

    func toggleFullScreen() {
        guard hasVideo, state == .ready else { return NSSound.beep() }
        if isFullScreen { return leaveFullScreen() }
        isFullScreen = true
        screen = MediaScreen(viewer: self, on: pane.window?.screen ?? NSScreen.main)
    }

    func leaveFullScreen() {
        guard isFullScreen else { return }
        isFullScreen = false
        screen?.close()
        screen = nil
        pane.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Keys

    /// The same keys as in most players. Returns false for one it does not know.
    func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        switch event.specialKey {
        case .leftArrow?: skip(-5)
        case .rightArrow?: skip(5)
        case .upArrow?: changeVolume(by: 0.1)
        case .downArrow?: changeVolume(by: -0.1)
        case .home?: seek(to: 0)
        default:
            if event.keyCode == 53 {
                guard isFullScreen else { return false }
                leaveFullScreen()
                return true
            }
            guard let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
            switch key {
            case " ", "k": if !event.isARepeat { toggle() }
            case "j": skip(-10)
            case "l": skip(10)
            case ",": step(-1)
            case ".": step(1)
            case "<": changeRate(faster: false)
            case ">": changeRate(faster: true)
            case "m":
                setMuted(!isMuted)
                say(isMuted ? "Muted" : "Sound on")
            case "f": toggleFullScreen()
            case "p": togglePictureInPicture()
            case "c": toggleCaptions()
            case "[": startSection()
            case "]": endSection()
            case "\\": clearSection()
            default:
                guard let digit = Int(key), (0...9).contains(digit) else { return false }
                seek(to: duration * Double(digit) / 10)
            }
        }
        return true
    }

    private func changeVolume(by amount: Float) {
        setVolume(volume + amount)
        say("Volume \(Int((volume * 100).rounded()))%")
    }
}

/// Goes back to the tab from the little window.
private final class PictureDelegate: NSObject, AVPictureInPictureControllerDelegate {
    private let restore: () -> Void

    init(restore: @escaping () -> Void) { self.restore = restore }

    func pictureInPictureController(_ controller: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        restore()
        done(true)
    }
}

/// One recording plays at a time. The play key, headphones and Control Center reach it here.
@Observable
final class NowPlaying {
    static let shared = NowPlaying()

    private(set) weak var viewer: MediaViewer?
    @ObservationIgnored private var hasCommands = false

    func take(_ viewer: MediaViewer) {
        if self.viewer !== viewer {
            self.viewer?.pause()
            self.viewer = viewer
        }
        addCommands()
    }

    func leave(_ viewer: MediaViewer) {
        guard self.viewer === viewer else { return }
        self.viewer = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    func update() {
        guard let viewer else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: viewer.title ?? viewer.name, MPMediaItemPropertyPlaybackDuration: viewer.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: viewer.time, MPNowPlayingInfoPropertyPlaybackRate: viewer.isPlaying ? Double(viewer.rate) : 0,
        ]
        info[MPMediaItemPropertyArtist] = viewer.artist
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = viewer.isPlaying ? .playing : .paused
    }

    private func addCommands() {
        guard !hasCommands else { return }
        hasCommands = true
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor @Sendable (MediaViewer) -> Void) {
            command.addTarget { @Sendable _ in
                Task { @MainActor in NowPlaying.shared.viewer.map(action) }
                return .success
            }
        }
        on(center.playCommand) { $0.play() }
        on(center.pauseCommand) { $0.pause() }
        on(center.togglePlayPauseCommand) { $0.toggle() }
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.preferredIntervals = [10]
        on(center.skipForwardCommand) { $0.skip(10) }
        on(center.skipBackwardCommand) { $0.skip(-10) }
        center.changePlaybackPositionCommand.addTarget { @Sendable event in
            guard let place = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in NowPlaying.shared.viewer?.seek(to: place) }
            return .success
        }
    }
}

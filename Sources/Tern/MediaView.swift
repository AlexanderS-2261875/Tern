import AppKit
import AVFoundation
import SwiftUI
import TernCore

/// The picture of a video, and what takes the keys for video and audio alike.
final class MediaPane: NSView {
    let video = AVPlayerLayer()
    private unowned let viewer: MediaViewer
    var showsVideo = false {
        didSet {
            video.isHidden = !showsVideo
            layer?.backgroundColor = showsVideo ? NSColor.black.cgColor : nil
        }
    }

    init(viewer: MediaViewer) {
        self.viewer = viewer
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        video.player = viewer.player
        video.videoGravity = .resizeAspect
        video.isHidden = true
        video.actions = ["bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(video)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Player")
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (title, action) in [("Copy Frame", #selector(copyFrame)), ("Picture in Picture", #selector(pictureInPicture)), ("Full Screen", #selector(fullScreen))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        self.menu = menu
    }

    required init?(coder: NSCoder) { fatalError("Not made from a file") }

    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        video.frame = bounds
    }

    override func menu(for event: NSEvent) -> NSMenu? { viewer.hasVideo ? menu : nil }

    override func keyDown(with event: NSEvent) {
        if !viewer.handle(event) { super.keyDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard viewer.hasVideo else { return }
        // The second click of a double one undoes what the first did.
        viewer.toggle()
        if event.clickCount == 2 { viewer.toggleFullScreen() }
    }

    @objc func copy(_ sender: Any?) { viewer.copyFrame() }
    @objc private func copyFrame() { viewer.copyFrame() }
    @objc private func pictureInPicture() { viewer.togglePictureInPicture() }
    @objc private func fullScreen() { viewer.toggleFullScreen() }
}

/// What lies over the pane: subtitles, short notices, and for audio its name and shape.
struct MediaOverlay: View {
    let viewer: MediaViewer
    var captionSize: CGFloat = 17

    var body: some View {
        ZStack {
            switch viewer.state {
            case .loading: EmptyView()
            case .failed(let reason):
                VStack(spacing: 14) {
                    Image(systemName: "play.slash").font(.system(size: 30, weight: .light)).foregroundStyle(Paint.tertiary)
                    Text(reason).font(.system(size: 13)).foregroundStyle(Paint.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([viewer.url]) }
                }
                .padding(24)
            case .ready:
                if viewer.hasVideo { captions.frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 18) } else { AudioStage(viewer: viewer) { captions } }
            }
            if let notice = viewer.notice {
                Text(notice).font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(height: 32)
                    .background(.black.opacity(0.72), in: .capsule)
                    .frame(maxHeight: .infinity, alignment: .top).padding(.top, 20)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.hover, value: viewer.notice)
    }

    @ViewBuilder private var captions: some View {
        if let text = viewer.captionText {
            Text(text).font(.system(size: captionSize, weight: .medium)).foregroundStyle(.white).multilineTextAlignment(.center)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.black.opacity(0.75), in: .rect(cornerRadius: 7))
                .padding(.horizontal, 24)
                .allowsHitTesting(false)
        }
    }
}

/// Audio has no picture, so its loudness is one: silence and speech are easy to tell apart, and a click goes there.
private struct AudioStage<Captions: View>: View {
    let viewer: MediaViewer
    @ViewBuilder let captions: Captions

    var body: some View {
        VStack(spacing: 22) {
            HStack(spacing: 16) {
                Group {
                    if let artwork = viewer.artwork {
                        Image(nsImage: artwork).resizable().scaledToFill()
                    } else {
                        Image(systemName: "waveform").font(.system(size: 26, weight: .medium)).foregroundStyle(Paint.accent)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Paint.selected)
                    }
                }
                .frame(width: 72, height: 72)
                .clipShape(.rect(cornerRadius: 12))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(viewer.title ?? viewer.url.deletingPathExtension().lastPathComponent).font(.system(size: 19, weight: .semibold)).foregroundStyle(Paint.text).lineLimit(2)
                    if let artist = viewer.artist { Text(artist).font(.system(size: 13)).foregroundStyle(Paint.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            Timeline(viewer: viewer, style: .wave).frame(height: 110)
            // Room is kept, so nothing jumps when somebody starts to speak.
            ZStack { captions }.frame(height: 60, alignment: .top)
        }
        .frame(maxWidth: 760)
        .padding(.horizontal, 32)
    }
}

/// Where it is and what is around there. Press or drag to go somewhere else.
private struct Timeline: View {
    enum Style { case line, wave }

    let viewer: MediaViewer
    let style: Style
    @State private var pointer: CGFloat?
    @State private var isDragging = false

    var body: some View {
        GeometryReader { area in
            let width = max(1, area.size.width)
            ZStack(alignment: .leading) {
                if style == .wave { wave } else { line(width) }
                marks(width, area.size.height)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    isDragging = true
                    follow(drag.location.x, width)
                    viewer.seek(to: seconds(drag.location.x, width))
                }
                .onEnded { _ in isDragging = false })
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): follow(point.x, width)
                case .ended:
                    pointer = nil
                    viewer.showPreview(at: nil)
                }
            }
            .overlay(alignment: .bottomLeading) { if let pointer { bubble(pointer, width, area.size.height) } }
        }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(MediaTime.text(viewer.time)) of \(MediaTime.text(viewer.duration))")
        .accessibilityAdjustableAction { viewer.skip($0 == .increment ? 10 : -10) }
    }

    private var progress: CGFloat { viewer.duration > 0 ? min(1, viewer.time / viewer.duration) : 0 }

    private func seconds(_ x: CGFloat, _ width: CGFloat) -> Double { Double(min(1, max(0, x / width))) * viewer.duration }

    private func follow(_ x: CGFloat, _ width: CGFloat) {
        guard pointer != x else { return }
        pointer = x
        viewer.showPreview(at: seconds(x, width))
    }

    private func line(_ width: CGFloat) -> some View {
        let isLit = pointer != nil || isDragging
        return ZStack(alignment: .leading) {
            Capsule().fill(Paint.strongBorder).frame(height: isLit ? 6 : 4)
            Capsule().fill(Paint.accent).frame(width: max(4, width * progress), height: isLit ? 6 : 4)
            Circle().fill(Paint.accent).frame(width: 12, height: 12).offset(x: width * progress - 6).opacity(isLit ? 1 : 0)
        }
        .animation(.hover, value: isLit)
    }

    private var wave: some View {
        let (bars, progress) = (viewer.bars, progress)
        return Canvas { context, size in
            guard !bars.isEmpty else { return }
            let count = max(1, Int(size.width / 4))
            var past = Path(), future = Path()
            for index in 0..<count {
                let from = index * bars.count / count, to = max(from + 1, (index + 1) * bars.count / count)
                let loud = CGFloat(bars[from..<min(to, bars.count)].max() ?? 0)
                let height = max(3, loud.squareRoot() * size.height), x = CGFloat(index) * 4
                let bar = Path(roundedRect: CGRect(x: x, y: (size.height - height) / 2, width: 2.5, height: height), cornerRadius: 1.25)
                if x < size.width * progress { past.addPath(bar) } else { future.addPath(bar) }
            }
            context.fill(future, with: .color(Paint.tertiary.opacity(0.55)))
            context.fill(past, with: .color(Paint.accent))
        }
    }

    /// The section that repeats, and where chapters start.
    @ViewBuilder private func marks(_ width: CGFloat, _ height: CGFloat) -> some View {
        let scale = width / max(0.001, viewer.duration)
        let tall = style == .wave ? height : 14
        if let section = viewer.section {
            RoundedRectangle(cornerRadius: 3).fill(Paint.warning.opacity(0.25)).strokeBorder(Paint.warning, lineWidth: 1)
                .frame(width: max(3, (section.upperBound - section.lowerBound) * scale), height: tall).offset(x: section.lowerBound * scale)
        } else if let start = viewer.sectionStart {
            Capsule().fill(Paint.warning).frame(width: 2, height: tall).offset(x: start * scale)
        }
        ForEach(viewer.chapters.filter { $0.start > 0 }) { chapter in
            Rectangle().fill(Paint.background).frame(width: 2, height: style == .wave ? height : 8).offset(x: chapter.start * scale - 1)
        }
    }

    /// The time under the pointer, with the picture there.
    private func bubble(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat) -> some View {
        let picture = viewer.preview, size = picture.map { $0.size.width > 0 ? CGSize(width: 160, height: min(160, 160 * $0.size.height / $0.size.width)) : .zero } ?? .zero
        let wide = max(size.width, 60), place = seconds(x, width)
        return VStack(spacing: 4) {
            if let picture { Image(nsImage: picture).resizable().frame(width: size.width, height: size.height).clipShape(.rect(cornerRadius: 6)) }
            Text(MediaTime.text(place)).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(Paint.text)
            if let chapter = viewer.chapters.last(where: { $0.start <= place }) { Text(chapter.title).font(.system(size: 11)).foregroundStyle(Paint.secondary).lineLimit(1).frame(maxWidth: 160) }
        }
        .padding(5)
        .frame(minWidth: wide)
        .modifier(PanelSurface(radius: 9))
        .fixedSize()
        .frame(width: 0)
        // Stays within the row at both ends.
        .offset(x: min(max(x, wide / 2 + 5), max(wide / 2 + 5, width - wide / 2 - 5)), y: -height - 4)
        .allowsHitTesting(false)
    }
}

/// Everything under the picture: the timeline and the buttons.
struct MediaControls: View {
    let viewer: MediaViewer

    var body: some View {
        VStack(spacing: 4) {
            if viewer.hasVideo { Timeline(viewer: viewer, style: .line).frame(height: 18).zIndex(1) }
            ViewThatFits(in: .horizontal) {
                row(isRoomy: true)
                row(isRoomy: false)
            }
            .frame(height: 34)
        }
        .padding(.horizontal, 14)
        .padding(.top, viewer.hasVideo ? 8 : 4)
        .padding(.bottom, 6)
        .disabled(viewer.state != .ready)
        .opacity(viewer.state == .ready ? 1 : 0.4)
    }

    private func row(isRoomy: Bool) -> some View {
        HStack(spacing: 4) {
            button("Back 10 seconds (J)", "gobackward.10") { viewer.skip(-10) }
            Button { viewer.toggle() } label: {
                Image(systemName: viewer.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 15))
                    .foregroundStyle(Paint.onAccent).frame(width: 32, height: 32)
                    .background(Paint.accent, in: .circle).contentShape(.circle)
            }
            .buttonStyle(PressStyle())
            .help(viewer.isPlaying ? "Pause (Space)" : "Play (Space)")
            .accessibilityLabel(viewer.isPlaying ? "Pause" : "Play")
            .padding(.horizontal, 2)
            button("Forward 10 seconds (L)", "goforward.10") { viewer.skip(10) }
            Text("\(MediaTime.text(viewer.time)) / \(MediaTime.text(viewer.duration))").font(.system(size: 12)).monospacedDigit().foregroundStyle(Paint.secondary).fixedSize().padding(.leading, 8)
            if isRoomy, let chapter = viewer.chapter {
                Text(chapter.title).font(.system(size: 12)).foregroundStyle(Paint.tertiary).lineLimit(1).frame(maxWidth: 200, alignment: .leading).fixedSize().padding(.leading, 6)
            }
            Spacer(minLength: 8)
            if !viewer.chapters.isEmpty { chapters }
            if !viewer.captionChoices.isEmpty { captions }
            repeats
            speeds
            button(viewer.isMuted ? "Sound on (M)" : "Mute (M)", viewer.isMuted || viewer.volume == 0 ? "speaker.slash.fill" : viewer.volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill") {
                viewer.setMuted(!viewer.isMuted)
            }
            if isRoomy {
                Slider(value: Binding { viewer.isMuted ? 0 : viewer.volume } set: { viewer.setVolume($0) }, in: 0...1).controlSize(.mini).frame(width: 74)
                    .help("Volume (↑ and ↓)").accessibilityLabel("Volume")
            }
            if viewer.hasVideo {
                button("Copy this frame as a picture (⌘C)", "camera") { viewer.copyFrame() }
                if viewer.canPictureInPicture { button("Picture in picture (P)", "pip.enter") { viewer.togglePictureInPicture() } }
                button(viewer.isFullScreen ? "Leave full screen (F)" : "Full screen (F)", viewer.isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") { viewer.toggleFullScreen() }
            }
        }
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        IconButton(title: title, symbol: symbol, size: 28, symbolSize: 14, weight: .regular, action: action)
    }

    private func plate(_ symbol: String, isOn: Bool = false) -> some View {
        Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(isOn ? Paint.accent : Paint.secondary).frame(width: 28, height: 28).contentShape(.rect)
    }

    private var chapters: some View {
        Menu {
            ForEach(viewer.chapters) { chapter in Button("\(MediaTime.text(chapter.start))  \(chapter.title)") { viewer.seek(to: chapter.start) } }
        } label: { plate("list.bullet") }
        .modifier(PlainMenu(title: "Chapters"))
    }

    private var captions: some View {
        Menu {
            Picker("Subtitles", selection: Binding { viewer.captionChoice } set: { viewer.choose($0) }) {
                Text("Off").tag(MediaViewer.CaptionChoice.off)
                ForEach(viewer.captionChoices, id: \.choice) { Text($0.title).tag($0.choice) }
            }
            .pickerStyle(.inline)
        } label: { plate(viewer.captionChoice == .off ? "captions.bubble" : "captions.bubble.fill", isOn: viewer.captionChoice != .off) }
        .modifier(PlainMenu(title: "Subtitles (C)"))
    }

    private var repeats: some View {
        Menu {
            Toggle("Repeat File", isOn: Binding { viewer.repeats } set: { viewer.repeats = $0 })
            Divider()
            Button("Start Section Here  [") { viewer.startSection() }
            Button("End Section Here  ]") { viewer.endSection() }
            Button("Clear Section  \\") { viewer.clearSection() }.disabled(viewer.section == nil && viewer.sectionStart == nil)
        } label: { plate("repeat", isOn: viewer.repeats || viewer.section != nil) }
        .modifier(PlainMenu(title: "Repeat all, or a section from [ to ]"))
    }

    private var speeds: some View {
        Menu {
            Picker("Speed", selection: Binding { viewer.rate } set: { viewer.setRate($0) }) {
                ForEach(MediaViewer.speeds, id: \.self) { Text(MediaViewer.name(ofSpeed: $0)).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Text(MediaViewer.name(ofSpeed: viewer.rate)).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(viewer.rate == 1 ? Paint.secondary : Paint.accent)
                .frame(minWidth: 30).frame(height: 28).contentShape(.rect)
        }
        .modifier(PlainMenu(title: "Speed (< and >)"))
    }

    private struct PlainMenu: ViewModifier {
        let title: String

        func body(content: Content) -> some View {
            content.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().modifier(HoverLift(plate: true)).help(title).accessibilityLabel(title)
        }
    }
}

// MARK: Full screen

/// A video over the whole screen. The controls come with the pointer and go when it rests.
final class MediaScreen {
    private final class Window: NSWindow {
        weak var viewer: MediaViewer?
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
        override func keyDown(with event: NSEvent) {
            if viewer?.handle(event) != true { super.keyDown(with: event) }
        }
        @objc func copy(_ sender: Any?) { viewer?.copyFrame() }
    }

    private let window: Window
    private let earlier = NSApp.presentationOptions

    init(viewer: MediaViewer, on screen: NSScreen?) {
        window = Window(contentRect: screen?.frame ?? .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.viewer = viewer
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces]
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = NSHostingView(rootView: MediaScreenView(viewer: viewer).ignoresSafeArea())
        if let screen { window.setFrame(screen.frame, display: true) }
        NSApp.presentationOptions = [.autoHideDock, .autoHideMenuBar]
        window.makeKeyAndOrderFront(nil)
        // The keys go to the window, not to a button in it.
        window.makeFirstResponder(nil)
    }

    func close() {
        NSApp.presentationOptions = earlier
        window.contentView = nil
        window.close()
    }
}

private struct MediaScreenView: View {
    let viewer: MediaViewer
    @State private var showsControls = true
    @State private var hiding: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
            Surface(player: viewer.player)
                .contentShape(.rect)
                .onTapGesture(count: 2) { viewer.leaveFullScreen() }
                .simultaneousGesture(TapGesture().onEnded { viewer.toggle() })
            MediaOverlay(viewer: viewer, captionSize: 30).padding(.bottom, showsControls ? 90 : 20).allowsHitTesting(false)
            MediaControls(viewer: viewer)
                .modifier(PanelSurface(radius: 14))
                .frame(maxWidth: 860)
                .padding(24)
                .opacity(showsControls ? 1 : 0)
                .allowsHitTesting(showsControls)
        }
        .tint(Paint.accent)
        .animation(.easeOut(duration: 0.2), value: showsControls)
        .onContinuousHover { _ in wake() }
        .onAppear { wake() }
        .onChange(of: viewer.isPlaying) { wake() }
        .onDisappear { hiding?.cancel() }
    }

    private func wake() {
        if !showsControls { showsControls = true }
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, viewer.isPlaying else { return }
            showsControls = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    /// A second picture of the same player.
    private struct Surface: NSViewRepresentable {
        let player: AVPlayer

        final class Screen: NSView {
            let video = AVPlayerLayer()

            override func layout() {
                super.layout()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                video.frame = bounds
                CATransaction.commit()
            }
        }

        func makeNSView(context: Context) -> Screen {
            let view = Screen()
            view.wantsLayer = true
            view.video.player = player
            view.video.videoGravity = .resizeAspect
            view.layer?.addSublayer(view.video)
            return view
        }

        func updateNSView(_ view: Screen, context: Context) {}
        static func dismantleNSView(_ view: Screen, coordinator: ()) { view.video.player = nil }
    }
}

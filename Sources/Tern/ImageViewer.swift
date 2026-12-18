import AppKit
import ImageIO
import Observation
import SwiftUI

/// Shows one picture: zoom and pan like a photo app, sharp pixels up close, and the color under the pointer.
@Observable
final class ImageViewer {
    enum Backdrop: String, CaseIterable, Identifiable {
        case checker = "Checkerboard", light = "White", dark = "Black"
        var id: String { rawValue }
    }

    /// The file types that open as a picture instead of as text.
    static let types: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "ico", "icns", "avif", "svg", "pdf"]
    static let stops: [CGFloat] = [0.05, 0.1, 0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8, 12, 16, 32, 64]

    static func opens(_ url: URL) -> Bool { types.contains(url.pathExtension.lowercased()) }

    /// Width and height in the picture's own pixels; nil when it could not be read.
    private(set) var pixels: CGSize?
    private(set) var bytes = 0
    private(set) var frames = 1
    private(set) var zoom: CGFloat = 1
    private(set) var isFitted = true
    /// The pixel under the pointer, with its color as a web color.
    private(set) var probe: (x: Int, y: Int, color: String)?
    var backdrop = Backdrop.checker { didSet { pane.backdropChanged() } }

    @ObservationIgnored private(set) lazy var pane = ImagePane(viewer: self)
    @ObservationIgnored private var url: URL

    init(url: URL) { self.url = url }

    func load(_ url: URL? = nil) {
        if let url { self.url = url }
        bytes = (try? self.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let picture = Picture(url: self.url)
        pixels = picture?.size
        frames = picture?.frameCount ?? 1
        pane.show(picture)
    }

    func zoomIn() { pane.zoom(to: Self.stops.first { $0 > zoom * 1.01 } ?? zoom) }
    func zoomOut() { pane.zoom(to: Self.stops.last { $0 < zoom * 0.99 } ?? zoom) }
    func zoom(to scale: CGFloat) { pane.zoom(to: scale) }
    func fit() { pane.fit() }

    func copy() {
        guard let image = pane.currentImage else { return NSSound.beep() }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([NSImage(cgImage: image, size: .zero)])
    }

    fileprivate func report(zoom: CGFloat, isFitted: Bool) {
        if abs(zoom - self.zoom) > 0.0001 { self.zoom = zoom }
        if isFitted != self.isFitted { self.isFitted = isFitted }
    }

    fileprivate func report(probe: (x: Int, y: Int, color: String)?) {
        if probe?.x != self.probe?.x || probe?.y != self.probe?.y || probe?.color != self.probe?.color { self.probe = probe }
    }
}

/// A picture read from disk: its pixels, and its frames if it moves.
private struct Picture {
    let size: CGSize
    let frameCount: Int
    private let source: CGImageSource?
    private let still: CGImage?

    init?(url: URL) {
        let kind = url.pathExtension.lowercased()
        if kind != "svg", kind != "pdf", let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
           let first = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            // Icon files hold many sizes, not frames: show the largest.
            let count = CGImageSourceGetCount(source)
            if kind == "gif" || kind == "webp" || kind == "png" || kind == "heic" || kind == "avif" {
                (self.source, still, frameCount, size) = (source, first, min(count, 2000), CGSize(width: first.width, height: first.height))
            } else {
                let largest = (0..<count).compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil) }.max { $0.width < $1.width } ?? first
                (self.source, still, frameCount, size) = (nil, largest, 1, CGSize(width: largest.width, height: largest.height))
            }
            return
        }
        // Drawings have no pixels of their own, so draw them large enough to zoom into.
        guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(4, 8192 / max(image.size.width, image.size.height))
        let (width, height) = (Int(image.size.width * scale), Int(image.size.height * scale))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        guard let drawn = context.makeImage() else { return nil }
        (source, still, frameCount, size) = (nil, drawn, 1, CGSize(width: width, height: height))
    }

    func frame(_ index: Int) -> CGImage? {
        guard let source, index > 0 else { return still }
        return CGImageSourceCreateImageAtIndex(source, index, nil) ?? still
    }

    /// How long a frame stays, in seconds.
    func delay(_ index: Int) -> Double {
        guard let source, let all = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else { return 0.1 }
        for key in [kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary, kCGImagePropertyWebPDictionary, kCGImagePropertyHEICSDictionary] {
            guard let values = all[key] as? [CFString: Any] else { continue }
            let found = values.first { ($0.key as String).hasPrefix("Unclamped") }?.value as? Double ?? values.first { ($0.key as String).hasSuffix("DelayTime") }?.value as? Double
            if let found, found > 0.011 { return found }
        }
        return 0.1
    }
}

final class ImagePane: NSView {
    private unowned let viewer: ImageViewer
    private let scroll = ZoomScrollView()
    private let canvas = Canvas()
    private let checker = CheckerView()
    private let message = NSTextField(labelWithString: "")
    private var picture: Picture?
    private var index = 0
    private var timer: Timer?
    private var isFitted = true
    private var dragStart: (point: NSPoint, origin: NSPoint)?

    var currentImage: CGImage? { picture?.frame(index) }

    fileprivate init(viewer: ImageViewer) {
        self.viewer = viewer
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        checker.clipsToBounds = true
        checker.autoresizingMask = []
        addSubview(checker)
        scroll.frame = bounds
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.01
        scroll.maxMagnification = 64
        scroll.contentView = CenteringClipView()
        scroll.contentView.drawsBackground = false
        scroll.documentView = canvas
        scroll.onZoom = { [weak self] scale, point in self?.zoom(to: scale, at: point) }
        scroll.onDoubleClick = { [weak self] point in
            guard let self else { return }
            if isFitted, abs(scroll.magnification - 1) > 0.001 { zoom(to: 1, at: point) } else { fit() }
        }
        addSubview(scroll)
        message.textColor = Theme.secondary
        message.font = .systemFont(ofSize: 13)
        message.translatesAutoresizingMaskIntoConstraints = false
        addSubview(message)
        NSLayoutConstraint.activate([message.centerXAnchor.constraint(equalTo: centerXAnchor), message.centerYAnchor.constraint(equalTo: centerYAnchor)])
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(magnified), name: NSScrollView.didEndLiveMagnifyNotification, object: scroll)
        canvas.onProbe = { [weak self] point in self?.probe(point) }
        canvas.onDrag = { [weak self] phase, event in self?.drag(phase, event) }
        menu = Self.makeMenu(target: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    fileprivate func show(_ picture: Picture?) {
        timer?.invalidate()
        self.picture = picture
        index = 0
        message.stringValue = picture == nil ? "This picture could not be read." : ""
        scroll.isHidden = picture == nil
        checker.isHidden = picture == nil
        guard let picture else { return }
        // At 100% one pixel of the picture is one pixel of the screen.
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        scroll.magnification = 1
        canvas.frame = CGRect(origin: .zero, size: CGSize(width: picture.size.width / scale, height: picture.size.height / scale))
        canvas.image.contents = picture.frame(0)
        if isFitted { fit() } else { moved() }
        if picture.frameCount > 1 { step() }
    }

    private func step() {
        guard let picture, picture.frameCount > 1 else { return }
        timer = .scheduledTimer(withTimeInterval: picture.delay(index), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let picture = self.picture else { return }
                self.index = (self.index + 1) % picture.frameCount
                // Hidden tabs keep their place but stop drawing.
                if self.window != nil {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.canvas.image.contents = picture.frame(self.index)
                    CATransaction.commit()
                }
                self.step()
            }
        }
    }

    // MARK: Zoom

    /// The largest zoom that shows the whole picture, never past 100%.
    private var fittingZoom: CGFloat {
        guard canvas.frame.width > 0, canvas.frame.height > 0, bounds.width > 40, bounds.height > 40 else { return 1 }
        return min(1, (bounds.width - 40) / canvas.frame.width, (bounds.height - 40) / canvas.frame.height)
    }

    fileprivate func fit() {
        isFitted = true
        scroll.magnification = fittingZoom
        moved()
    }

    fileprivate func zoom(to scale: CGFloat, at point: NSPoint? = nil) {
        isFitted = false
        let scale = min(scroll.maxMagnification, max(scroll.minMagnification, scale))
        let visible = scroll.contentView.bounds
        scroll.setMagnification(scale, centeredAt: point ?? NSPoint(x: visible.midX, y: visible.midY))
        moved()
    }

    override func layout() {
        super.layout()
        if isFitted, picture != nil { scroll.magnification = fittingZoom }
        moved()
    }

    @objc private func magnified() {
        isFitted = false
        moved()
    }

    /// Keeps what sits around the picture in step with it: the backdrop behind it and the numbers in the status bar.
    @objc private func moved() {
        let zoom = scroll.magnification
        if scroll.inLiveMagnify { isFitted = false }
        canvas.image.magnificationFilter = zoom >= 3 ? .nearest : .linear
        checker.frame = convert(canvas.bounds, from: canvas).intersection(bounds.insetBy(dx: -1, dy: -1))
        checker.origin = convert(canvas.bounds, from: canvas).origin
        checker.needsDisplay = true
        viewer.report(zoom: zoom, isFitted: isFitted)
    }

    fileprivate func backdropChanged() {
        checker.backdrop = viewer.backdrop
        checker.needsDisplay = true
    }

    // MARK: Pointer

    private func probe(_ point: NSPoint?) {
        guard let point, let image = currentImage, canvas.bounds.width > 0 else { return viewer.report(probe: nil) }
        let x = Int(point.x / canvas.bounds.width * CGFloat(image.width)), y = Int((1 - point.y / canvas.bounds.height) * CGFloat(image.height))
        guard x >= 0, y >= 0, x < image.width, y < image.height else { return viewer.report(probe: nil) }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.draw(image, in: CGRect(x: -CGFloat(x), y: -CGFloat(image.height - 1 - y), width: CGFloat(image.width), height: CGFloat(image.height)))
        let alpha = CGFloat(pixel[3]) / 255
        func plain(_ value: UInt8) -> Int { alpha > 0 ? min(255, Int((CGFloat(value) / alpha).rounded())) : 0 }
        var color = String(format: "#%02X%02X%02X", plain(pixel[0]), plain(pixel[1]), plain(pixel[2]))
        if pixel[3] < 255 { color += String(format: "%02X", pixel[3]) }
        viewer.report(probe: (x, y, color))
    }

    private func drag(_ phase: Canvas.Phase, _ event: NSEvent) {
        switch phase {
        case .began:
            dragStart = (event.locationInWindow, scroll.contentView.bounds.origin)
            NSCursor.closedHand.push()
        case .moved:
            guard let dragStart else { return }
            let zoom = scroll.magnification
            let origin = NSPoint(x: dragStart.origin.x - (event.locationInWindow.x - dragStart.point.x) / zoom,
                                 y: dragStart.origin.y - (event.locationInWindow.y - dragStart.point.y) / zoom)
            scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(NSRect(origin: origin, size: scroll.contentView.bounds.size)).origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        case .ended:
            if dragStart != nil { NSCursor.pop() }
            dragStart = nil
        }
    }

    // MARK: Menu

    private static func makeMenu(target: ImagePane) -> NSMenu {
        let menu = NSMenu()
        for (title, action) in [("Copy Image", #selector(copyImage)), ("Zoom to Fit", #selector(zoomFit)), ("Actual Size", #selector(zoomActual))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = target
        }
        return menu
    }

    @objc func copy(_ sender: Any?) { viewer.copy() }
    @objc private func copyImage() { viewer.copy() }
    @objc private func zoomFit() { fit() }
    @objc private func zoomActual() { zoom(to: 1) }

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case "+", "=": viewer.zoomIn()
        case "-": viewer.zoomOut()
        case "0": fit()
        case "1": zoom(to: 1)
        default: super.keyDown(with: event)
        }
    }
}

/// The picture itself. Its layer is stretched by the scroll view, so close up every pixel stays a clean square.
private final class Canvas: NSView {
    enum Phase { case began, moved, ended }

    let image = CALayer()
    var onProbe: ((NSPoint?) -> Void)?
    var onDrag: ((Phase, NSEvent) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        image.contentsGravity = .resize
        image.minificationFilter = .trilinear
        image.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(image)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        image.frame = bounds
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseMoved(with event: NSEvent) { onProbe?(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { onProbe?(nil) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(enclosingScrollView?.superview)
        if event.clickCount == 2 {
            (enclosingScrollView as? ZoomScrollView)?.onDoubleClick?(convert(event.locationInWindow, from: nil))
        } else {
            onDrag?(.began, event)
        }
    }

    override func mouseDragged(with event: NSEvent) { onDrag?(.moved, event) }
    override func mouseUp(with event: NSEvent) { onDrag?(.ended, event) }
}

/// Zooms around the pointer when the wheel turns with ⌘ held.
private final class ZoomScrollView: NSScrollView {
    var onZoom: ((CGFloat, NSPoint) -> Void)?
    var onDoubleClick: ((NSPoint) -> Void)?
    var inLiveMagnify = false

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command), let document = documentView else { return super.scrollWheel(with: event) }
        let amount = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.1
        onZoom?(magnification * exp(amount), document.convert(event.locationInWindow, from: nil))
    }

    override func magnify(with event: NSEvent) {
        inLiveMagnify = true
        super.magnify(with: event)
        inLiveMagnify = false
    }
}

/// Keeps a picture smaller than the pane in its middle.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        guard let document = documentView else { return rect }
        if rect.width > document.frame.width { rect.origin.x = (document.frame.width - rect.width) / 2 }
        if rect.height > document.frame.height { rect.origin.y = (document.frame.height - rect.height) / 2 }
        return rect
    }
}

/// What shows through the see-through parts of a picture. Its squares keep their size at every zoom.
private final class CheckerView: NSView {
    var backdrop = ImageViewer.Backdrop.checker
    /// Where the picture starts, so the squares stay attached to it while it moves.
    var origin = NSPoint.zero

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        switch backdrop {
        case .light: NSColor.white.setFill()
        case .dark: NSColor.black.setFill()
        case .checker: Self.light.setFill()
        }
        let dirtyRect = dirtyRect.intersection(bounds)
        dirtyRect.fill()
        guard backdrop == .checker else { return }
        let size: CGFloat = 8
        let shift = convert(origin, from: superview)
        Self.dark.setFill()
        var row = Int(floor((dirtyRect.minY - shift.y) / size))
        while CGFloat(row) * size + shift.y < dirtyRect.maxY {
            var column = Int(floor((dirtyRect.minX - shift.x) / size))
            while CGFloat(column) * size + shift.x < dirtyRect.maxX {
                if (row + column) % 2 != 0 { NSRect(x: CGFloat(column) * size + shift.x, y: CGFloat(row) * size + shift.y, width: size, height: size).intersection(dirtyRect).fill() }
                column += 1
            }
            row += 1
        }
    }

    private static let light = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.20, alpha: 1) : NSColor(white: 1, alpha: 1) }
    private static let dark = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.92, alpha: 1) }
}

/// Puts a document's picture in the window. Each document keeps its own pane, with its zoom and place.
struct ImageHost: NSViewRepresentable {
    let pane: ImagePane

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ host: NSView, context: Context) {
        guard pane.superview !== host else { return }
        host.subviews.forEach { $0.removeFromSuperview() }
        pane.frame = host.bounds
        pane.autoresizingMask = [.width, .height]
        host.addSubview(pane)
        DispatchQueue.main.async { pane.window?.makeFirstResponder(pane) }
    }
}

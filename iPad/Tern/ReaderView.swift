import PDFKit
import PencilKit
import SwiftUI

struct ReaderView: View {
    @Bindable var reader: Reader
    @State private var isAskingForPage = false
    @State private var number = ""
    @State private var isShowingProblem = false
    @State private var isLettingGo = false
    /// Light on dark, for every PDF. Only how it looks: the file and the colors of the ink stay the same.
    @AppStorage("darkPages") private var isDark = false

    var body: some View {
        Group {
            switch reader.state {
            case .loading: ProgressView("Opening…")
            case .failed(let reason): ContentUnavailableView("Could not open this PDF", systemImage: "exclamationmark.triangle", description: Text(reason))
            case .ready: Pages(reader: reader, isDark: isDark).ignoresSafeArea(edges: .bottom).modifier(DarkPages(isOn: isDark))
                .safeAreaInset(edge: .top, spacing: 0) { if !reader.isProtected { MarkupBar(marks: reader.marks) } }
            }
        }
        .navigationTitle(reader.url.deletingPathExtension().lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if reader.isSyncing {
                    ProgressView().accessibilityLabel("Syncing")
                } else if let problem = reader.problem {
                    Button("Sync Failed", systemImage: "exclamationmark.icloud") { isShowingProblem = true }.tint(.red).help(problem)
                } else if reader.needsSync {
                    SyncButton(title: "Sync") { Task { await reader.sync() } }
                } else {
                    // Looks for what is new from the Mac.
                    Button("Synced", systemImage: "checkmark.icloud") { Task { await reader.sync() } }
                }
                Button("Page \(reader.page) of \(reader.pageCount)") {
                    number = ""
                    isAskingForPage = true
                }
                .monospacedDigit()
                Toggle("Dark Pages", systemImage: "moon", isOn: $isDark)
                Button("Undo", systemImage: "arrow.uturn.backward") { reader.undo() }.disabled(!reader.canUndo)
                Button("Redo", systemImage: "arrow.uturn.forward") { reader.redo() }.disabled(!reader.canRedo)
                if reader.isProtected { Label("Read Only", systemImage: "lock") }
                if reader.needsSync {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Use the Mac’s Version…", systemImage: "macbook", role: .destructive) { isLettingGo = true }
                    }
                }
            }
        }
        .sheet(item: Bindable(reader.marks).typing) { typing in
            TypingSheet(typing: typing) { reader.marks.finishTyping(typing, $0) }
        }
        .alert("Changed on the Mac too", isPresented: $reader.isAsking) {
            Button("Keep Both") { Task { await reader.sync(keepingBoth: true) } }
            Button("Use the Mac’s Version", role: .destructive) { Task { await reader.useMacVersion() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Keep both puts what you wrote into the Mac’s version. Using the Mac’s version deletes what you wrote on the iPad since the last sync.")
        }
        .alert("Use the Mac’s version?", isPresented: $isLettingGo) {
            Button("Use the Mac’s Version", role: .destructive) { Task { await reader.useMacVersion() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes what you wrote in this PDF on the iPad since the last sync, and shows it as it is in iCloud.")
        }
        .alert("Not synced", isPresented: $isShowingProblem) {
            Button("Try Again") { Task { await reader.sync() } }
            Button("Later", role: .cancel) {}
        } message: {
            Text("What you wrote is still on this iPad. \(reader.problem ?? "")")
        }
        .alert("Go to Page", isPresented: $isAskingForPage) {
            TextField("1 to \(reader.pageCount)", text: $number).keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("Go") { if let page = Int(number) { reader.controller.show(page: min(max(page, 1), reader.pageCount)) } }
        }
    }
}

/// With its word beside the cloud: a bar shows only the picture of an ordinary label.
struct SyncButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "icloud.and.arrow.up")
                Text(title)
            }
            .fontWeight(.semibold)
            .foregroundStyle(.tint)
        }
        .accessibilityLabel(title)
    }
}

private struct Pages: UIViewControllerRepresentable {
    let reader: Reader
    let isDark: Bool
    func makeUIViewController(context: Context) -> PagesController { reader.controller }
    func updateUIViewController(_ controller: PagesController, context: Context) { controller.isDark = isDark }
}

/// The look of dark pages on the Mac: inverted, the hues turned back so colors stay themselves, then lifted off
/// black, so that white paper becomes #262626 and black ink #E8E8E8.
private struct DarkPages: ViewModifier {
    let isOn: Bool
    private static let (paper, ink) = (0.149, 0.91)

    func body(content: Content) -> some View {
        content
            .colorInvert(isOn)
            .hueRotation(.degrees(isOn ? 180 : 0))
            .contrast(isOn ? Self.ink - Self.paper : 1)
            .brightness(isOn ? (Self.ink + Self.paper - 1) / 2 : 0)
    }
}

private extension View {
    /// Always the same view, so that turning it on does not build the pages again.
    func colorInvert(_ isOn: Bool) -> some View { contrast(isOn ? -1 : 1) }
}

/// PDFKit's pages with a PencilKit canvas over each, and the system's tool palette.
final class PagesController: UIViewController, PDFPageOverlayViewProvider {
    private unowned let reader: Reader
    private let pdfView = PDFView()
    private let picker = PKToolPicker(toolItems: [
        PKToolPickerInkingItem(type: .pen, color: .black, width: 2),
        PKToolPickerInkingItem(type: .pen, color: UIColor(red: 0.15, green: 0.4, blue: 0.9, alpha: 1), width: 2, identifier: "blue"),
        PKToolPickerInkingItem(type: .marker, color: UIColor(red: 1, green: 0.85, blue: 0.2, alpha: 1), width: 14),
        // Whole strokes: a stroke cut in two by a mask could not be put in the file as it looks.
        PKToolPickerEraserItem(type: .vector),
        PKToolPickerLassoItem(),
        PKToolPickerRulerItem(),
    ])
    private lazy var layer = MarkupLayer(reader: reader, view: pdfView)
    private var moving: NSKeyValueObservation?
    private var wanted: Int?
    /// The pages are shown inverted, with all that is around them.
    var isDark = false { didSet { if isDark != oldValue { showSurroundings() } } }

    init(reader: Reader) {
        self.reader = reader
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var undoManager: UndoManager? { reader.undoManager }
    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        pdfView.frame = view.bounds
        pdfView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        showSurroundings()
        pdfView.displayMode = .singlePageContinuous
        pdfView.autoScales = true
        pdfView.pageOverlayViewProvider = self
        pdfView.isInMarkupMode = true
        view.addSubview(pdfView)
        layer.frame = view.bounds
        layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(layer)
        picker.setVisible(true, forFirstResponder: self)
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: pdfView)
        NotificationCenter.default.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: pdfView)
        pdfView.document = reader.document
        writingChanged()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if reader.isWriting { becomeFirstResponder() }
        goToWanted()
    }

    private func showSurroundings() {
        // Inverted along with the pages, so it starts out light.
        pdfView.backgroundColor = isDark ? UIColor(white: 0.95, alpha: 1) : .secondarySystemBackground
    }

    // MARK: Pages

    var place: CGPoint? { isViewLoaded ? scroll?.contentOffset : nil }
    private var scroll: UIScrollView? { pdfView.subviews.compactMap { $0 as? UIScrollView }.first }

    func show(page: Int, at place: CGPoint? = nil) {
        wanted = page
        guard isViewLoaded else { return }
        if pdfView.document !== reader.document {
            let (scale, fits) = (pdfView.scaleFactor, pdfView.autoScales)
            shown = [:]
            pdfView.document = reader.document
            if !fits { pdfView.scaleFactor = scale }
            // The canvas that had the tools is gone with the old pages.
            DispatchQueue.main.async { [self] in writingChanged() }
        }
        if let place {
            wanted = nil
            pdfView.layoutIfNeeded()
            scroll?.setContentOffset(place, animated: false)
        } else {
            goToWanted()
        }
    }

    private func goToWanted() {
        guard let number = wanted, view.window != nil, let page = pdfView.document?.page(at: number - 1) else { return }
        // PDFKit has to have laid out its pages first.
        DispatchQueue.main.async { [self] in
            wanted = nil
            pdfView.go(to: page)
        }
    }

    @objc private func pageChanged() {
        guard wanted == nil, let page = pdfView.currentPage, let index = pdfView.document?.index(for: page), index != NSNotFound else { return }
        reader.page = index + 1
    }

    // MARK: Canvases

    func writingChanged() {
        guard isViewLoaded else { return }
        let writes = reader.isWriting
        // Without it PDFKit selects text and follows links.
        pdfView.isInMarkupMode = reader.marks.tool != .select
        layer.toolChanged()
        moving = scroll?.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.showSelection() } }
        shown.values.forEach { $0.canvas.isUserInteractionEnabled = writes }
        if writes { becomeFirstResponder() } else { resignFirstResponder() }
        picker.setVisible(writes, forFirstResponder: self)
    }

    func toolChanged() {
        guard isViewLoaded else { return }
        pdfView.clearSelection()
        writingChanged()
    }

    var selection: PDFSelection? { pdfView.currentSelection }
    func clearSelection() { pdfView.clearSelection() }
    /// The outline goes along with its page.
    func showSelection() { layer.setNeedsDisplay() }

    func redraw(_ pages: [PDFPage]) {
        for page in pages { pdfView.annotationsChanged(on: page) }
        showSelection()
    }

    private var shown: [PDFPage: CanvasHolder] = [:]

    /// The tool in hand. A canvas only hears when it changes, and a new one starts with a pen of its own.
    private var tool: PKTool? {
        switch picker.selectedToolItem {
        case let item as PKToolPickerInkingItem: item.inkingTool
        case let item as PKToolPickerEraserItem: item.eraserTool
        case let item as PKToolPickerLassoItem: item.lassoTool
        default: nil
        }
    }

    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
        guard let canvas = reader.canvas(for: page) else { return nil }
        canvas.isUserInteractionEnabled = reader.isWriting
        picker.addObserver(canvas)
        if let tool { canvas.tool = tool }
        picker.setVisible(reader.isWriting, forFirstResponder: canvas)
        let holder = CanvasHolder(canvas)
        holder.sharpness = sharpness
        shown[page] = holder
        return holder
    }

    func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
        if shown[page] === overlayView { shown[page] = nil }
    }

    var isDrawing: Bool { layer.isBusy || shown.values.contains(where: \.isDrawing) }

    private var sharpness: CGFloat { min(max(1, pdfView.scaleFactor), 3) }

    @objc private func scaleChanged() {
        // Once the fingers are done: drawing all the ink again at every step would stutter.
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(sharpen), object: nil)
        perform(#selector(sharpen), with: nil, afterDelay: 0.15)
    }

    @objc private func sharpen() {
        // Changing a canvas would cut off the stroke being drawn on it.
        guard !isDrawing else { return scaleChanged() }
        shown.values.forEach { $0.sharpness = sharpness }
    }
}

/// Fits a canvas on its page. PDFKit only enlarges what is there when zooming, which leaves ink soft, so the canvas
/// is made larger by as much, zoomed in, and shrunk back.
private final class CanvasHolder: UIView {
    let canvas: PKCanvasView
    var sharpness: CGFloat = 1 { didSet { if abs(sharpness - oldValue) > 0.01 { setNeedsLayout() } } }

    private var laidOut: [CGFloat] = []

    init(_ canvas: PKCanvasView) {
        self.canvas = canvas
        super.init(frame: .zero)
        addSubview(canvas)
    }

    required init?(coder: NSCoder) { fatalError() }

    var isDrawing: Bool { [.began, .changed].contains(canvas.drawingGestureRecognizer.state) || canvas.drawingGestureRecognizer.numberOfTouches > 0 }

    override func layoutSubviews() {
        super.layoutSubviews()
        // PDFKit lays out often; only a new size or sharpness needs anything done.
        guard laidOut != [bounds.width, bounds.height, sharpness] else { return }
        laidOut = [bounds.width, bounds.height, sharpness]
        canvas.transform = .identity
        canvas.frame = CGRect(x: 0, y: 0, width: bounds.width * sharpness, height: bounds.height * sharpness)
        (canvas.minimumZoomScale, canvas.maximumZoomScale) = (sharpness, sharpness)
        canvas.zoomScale = sharpness
        canvas.contentSize = canvas.bounds.size
        canvas.contentOffset = .zero
        canvas.transform = CGAffineTransform(scaleX: 1 / sharpness, y: 1 / sharpness)
        canvas.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

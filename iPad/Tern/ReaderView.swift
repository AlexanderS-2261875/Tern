import PDFKit
import PencilKit
import SwiftUI

struct ReaderView: View {
    @Bindable var reader: Reader
    @State private var isAskingForPage = false
    @State private var number = ""

    var body: some View {
        Group {
            switch reader.state {
            case .loading: ProgressView("Opening…")
            case .failed(let reason): ContentUnavailableView("Could not open this PDF", systemImage: "exclamationmark.triangle", description: Text(reason))
            case .ready: Pages(reader: reader).ignoresSafeArea(edges: .bottom)
            }
        }
        .navigationTitle(reader.url.deletingPathExtension().lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let problem = reader.problem {
                    Button("Not Saved", systemImage: "exclamationmark.icloud") { Task { await reader.save() } }.tint(.red).help(problem)
                } else if !reader.isSaved {
                    Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.secondary).accessibilityLabel("Saving")
                }
                Button("Page \(reader.page) of \(reader.pageCount)") {
                    number = ""
                    isAskingForPage = true
                }
                .monospacedDigit()
                Button("Undo", systemImage: "arrow.uturn.backward") { reader.undo() }.disabled(!reader.canUndo)
                Button("Redo", systemImage: "arrow.uturn.forward") { reader.redo() }.disabled(!reader.canRedo)
                if reader.isProtected {
                    Label("Read Only", systemImage: "lock")
                } else {
                    Toggle("Write", systemImage: "pencil.tip.crop.circle", isOn: $reader.isWriting)
                }
            }
        }
        .alert("Go to Page", isPresented: $isAskingForPage) {
            TextField("1 to \(reader.pageCount)", text: $number).keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("Go") { if let page = Int(number) { reader.controller.show(page: min(max(page, 1), reader.pageCount)) } }
        }
    }
}

private struct Pages: UIViewControllerRepresentable {
    let reader: Reader
    func makeUIViewController(context: Context) -> PagesController { reader.controller }
    func updateUIViewController(_ controller: PagesController, context: Context) {}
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
    private var wanted: Int?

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
        pdfView.backgroundColor = .secondarySystemBackground
        pdfView.displayMode = .singlePageContinuous
        pdfView.autoScales = true
        pdfView.pageOverlayViewProvider = self
        pdfView.isInMarkupMode = true
        view.addSubview(pdfView)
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
        let writes = reader.isWriting && !reader.isProtected
        // Without it PDFKit selects text and follows links.
        pdfView.isInMarkupMode = writes
        shown.values.forEach { $0.canvas.isUserInteractionEnabled = writes }
        if writes { becomeFirstResponder() } else { resignFirstResponder() }
        picker.setVisible(writes, forFirstResponder: self)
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

    var isDrawing: Bool { shown.values.contains(where: \.isDrawing) }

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

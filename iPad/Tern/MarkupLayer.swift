import PDFKit
import TernInk
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Lets the tools other than handwriting work on the pages, and shows what is being drawn or is selected.
final class MarkupLayer: UIView, UIGestureRecognizerDelegate {
    private unowned let marks: Marks
    private unowned let reader: Reader
    private unowned let view: PDFView
    private let stroke = StrokeGesture()
    private var start: (point: CGPoint, page: PDFPage)?
    private var end: CGPoint?
    /// Where the selected mark is being dragged to.
    private var dragged: CGRect?
    var isBusy: Bool { start != nil }

    init(reader: Reader, view: PDFView) {
        (self.reader, self.view, marks) = (reader, view, reader.marks)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        contentMode = .redraw
        stroke.addTarget(self, action: #selector(drawn))
        stroke.delegate = self
        view.addGestureRecognizer(stroke)
    }

    required init?(coder: NSCoder) { fatalError() }

    func toolChanged() {
        stroke.isEnabled = marks.tool != .write && !reader.isProtected
        // Someone who writes with the Pencil only scrolls with a finger, also with these tools.
        let pencilOnly = UIPencilInteraction.prefersPencilOnlyDrawing && marks.tool != .select
        stroke.allowedTouchTypes = (pencilOnly ? [.pencil] : [.direct, .pencil, .indirectPointer] as [UITouch.TouchType]).map { NSNumber(value: $0.rawValue) }
        setNeedsDisplay()
    }

    // MARK: Who gets the touch

    /// With no tool in hand only touches on a mark are for this; PDFKit selects text and follows links with the others.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard marks.tool == .select else { return marks.tool != .write }
        let hit = mark(at: touch.location(in: self))
        if hit == nil, marks.selected != nil { DispatchQueue.main.async { [marks] in marks.select(nil) } }
        stroke.onlyTaps = hit.map { !MarkFile.canChange($0.annotation) } ?? false
        return hit != nil
    }

    /// Scrolling waits until it is clear that this is not a stroke. A second finger makes it clear.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && other.view is UIScrollView
    }

    /// The topmost mark at a point.
    private func mark(at point: CGPoint) -> Marks.Mark? {
        let inView = convert(point, to: view)
        guard let page = view.page(for: inView, nearest: false) else { return nil }
        let place = view.convert(inView, to: page)
        let reach = 6 / max(view.scaleFactor, 0.1)
        return page.annotations.last { MarkFile.isMark($0) && $0.bounds.insetBy(dx: -reach, dy: -reach).contains(place) }.map { .init(annotation: $0, page: page) }
    }

    private func place(_ point: CGPoint, on page: PDFPage) -> CGPoint { view.convert(convert(point, to: view), to: page) }
    private func screen(_ rect: CGRect, on page: PDFPage) -> CGRect { convert(view.convert(rect, from: page), from: view) }

    // MARK: Drawing

    @objc private func drawn() {
        let point = stroke.location(in: self)
        switch stroke.state {
        case .began: begin(at: convert(stroke.firstPoint, from: view), now: point)
        case .changed: go(to: point)
        case .ended:
            // A tap ends without having begun.
            if start == nil { begin(at: convert(stroke.firstPoint, from: view), now: point) }
            finish(at: point)
        default: clear()
        }
        setNeedsDisplay()
    }

    private func clear() { (start, end, dragged) = (nil, nil, nil) }

    private func begin(at first: CGPoint, now: CGPoint) {
        guard let page = view.page(for: convert(first, to: view), nearest: true) else { return }
        start = (first, page)
        end = first
        switch marks.tool {
        case .select: marks.select(mark(at: first))
        case .eraser: erase(at: first)
        case .highlight, .underline, .strikethrough: view.clearSelection()
        default: break
        }
        go(to: now)
    }

    private func go(to point: CGPoint) {
        guard let start else { return }
        let last = end ?? point
        end = point
        switch marks.tool {
        case .select:
            guard let selected = marks.selected, hypot(point.x - start.point.x, point.y - start.point.y) > 4, MarkFile.canChange(selected.annotation) else { return }
            let (from, to) = (place(start.point, on: selected.page), place(point, on: selected.page))
            dragged = selected.annotation.bounds.offsetBy(dx: to.x - from.x, dy: to.y - from.y)
        case .eraser:
            // A quick finger is only seen here and there; what lies between counts too.
            let steps = max(1, (hypot(point.x - last.x, point.y - last.y) / 5).rounded(.up))
            for step in stride(from: 1, through: steps, by: 1) {
                erase(at: CGPoint(x: last.x + (point.x - last.x) * step / steps, y: last.y + (point.y - last.y) * step / steps))
            }
        case .highlight, .underline, .strikethrough:
            guard hypot(point.x - start.point.x, point.y - start.point.y) > 4, let page = view.page(for: convert(point, to: view), nearest: true) else { return }
            view.currentSelection = view.document?.selection(from: start.page, at: place(start.point, on: start.page), to: page, at: place(point, on: page))
        default: break
        }
    }

    private func finish(at point: CGPoint) {
        go(to: point)
        guard let start else { return }
        let dragged = dragged
        clear()
        switch marks.tool {
        case .select: if let selected = marks.selected, let dragged { marks.move(selected, to: dragged) }
        case .highlight, .underline, .strikethrough: marks.mark(marks.tool)
        case .eraser, .write: break
        default: marks.addShape(marks.tool, from: place(start.point, on: start.page), to: place(point, on: start.page), on: start.page)
        }
    }

    private func erase(at point: CGPoint) {
        if let hit = mark(at: point) { return marks.remove([hit]) }
        guard let page = view.page(for: convert(point, to: view), nearest: false) else { return }
        reader.eraseInk(at: place(point, on: page), within: 8 / max(view.scaleFactor, 0.1), on: page)
    }

    override func draw(_ rect: CGRect) {
        if let selected = marks.selected {
            tintColor.setStroke()
            let outline = UIBezierPath(roundedRect: screen(dragged ?? selected.annotation.bounds, on: selected.page).insetBy(dx: -4, dy: -4), cornerRadius: 3)
            outline.lineWidth = 2
            outline.setLineDash([6, 4], count: 2, phase: 0)
            outline.stroke()
        }
        guard let start, let end, marks.tool.hasWidth || marks.tool == .text else { return }
        let box = CGRect(x: min(start.point.x, end.x), y: min(start.point.y, end.y), width: abs(end.x - start.point.x), height: abs(end.y - start.point.y))
        let path: UIBezierPath
        switch marks.tool {
        case .rectangle, .text: path = UIBezierPath(rect: box)
        case .oval: path = UIBezierPath(ovalIn: box)
        default:
            path = UIBezierPath()
            path.move(to: start.point)
            path.addLine(to: end)
        }
        Marks.inkColors[marks.inkColor].color.setStroke()
        path.lineWidth = marks.tool == .text ? 1 : max(1, marks.width * view.scaleFactor)
        path.lineCapStyle = .round
        path.stroke()
    }
}

/// One finger or the Pencil, from where it came down: a tap or a drag. A second finger is for scrolling and zooming.
private final class StrokeGesture: UIGestureRecognizer {
    private(set) var firstPoint = CGPoint.zero
    /// Leaves drags to the page.
    var onlyTaps = false
    private var touch: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touch == nil, touches.count == 1, let first = touches.first else {
            state = state == .possible ? .failed : .cancelled
            return
        }
        touch = first
        firstPoint = first.location(in: view)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch, touches.contains(touch) else { return }
        if state == .possible {
            let now = touch.location(in: view)
            guard hypot(now.x - firstPoint.x, now.y - firstPoint.y) > 6 else { return }
            state = onlyTaps ? .failed : .began
        } else {
            state = .changed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch, touches.contains(touch) { state = .ended }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = state == .possible ? .failed : .cancelled }

    /// PDFKit's own taps, which select text, would take a touch on a mark away.
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func reset() {
        super.reset()
        touch = nil
    }
}

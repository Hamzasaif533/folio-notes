import UIKit

/// Background for the infinite canvas: only the lines/dots that are on screen
/// are drawn, as vectors, so they stay sharp at every zoom level.
final class InfiniteBackgroundView: UIView {
    var template: PageTemplate = .grid { didSet { setNeedsLayout() } }
    var paper: PaperColor = .white { didSet { backgroundColor = paper.uiColor; setNeedsLayout() } }
    /// Line spacing (1 = normal).
    var spacing: CGFloat = 1 { didSet { setNeedsLayout() } }
    /// Visible part of the canvas, in canvas units.
    var visible: CGRect = .zero
    var zoom: CGFloat = 1

    private let lines = CAShapeLayer()
    private let dots = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        lines.fillColor = nil
        layer.addSublayer(lines)
        layer.addSublayer(dots)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func update(visible: CGRect, zoom: CGFloat) {
        self.visible = visible
        self.zoom = zoom
        redraw()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        redraw()
    }

    private func redraw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lines.frame = bounds
        dots.frame = bounds
        let linePath = CGMutablePath()
        let dotPath = CGMutablePath()
        let z = max(zoom, 0.0001)
        func sx(_ x: CGFloat) -> CGFloat { (x - visible.minX) * z }
        func sy(_ y: CGFloat) -> CGFloat { (y - visible.minY) * z }

        // Spacing in canvas units; doubled when zoomed far out so it never gets too dense.
        var step: CGFloat
        switch template {
        case .blank: step = 0
        case .grid, .dotted: step = 25
        case .ruled, .cornell, .todo, .weeklyPlanner: step = 32
        case .narrowRuled: step = 24
        case .engineering, .drawingSheet, .isometric, .termPlanner, .music: step = 25
        }
        step *= min(max(spacing, 0.5), 2.5)
        if step > 0 {
            while step * z < 9 { step *= 2 }
            let x0 = (visible.minX / step).rounded(.down) * step
            let y0 = (visible.minY / step).rounded(.down) * step
            switch template {
            case .grid:
                var x = x0
                while x <= visible.maxX { linePath.move(to: CGPoint(x: sx(x), y: 0)); linePath.addLine(to: CGPoint(x: sx(x), y: bounds.height)); x += step }
                var y = y0
                while y <= visible.maxY { linePath.move(to: CGPoint(x: 0, y: sy(y))); linePath.addLine(to: CGPoint(x: bounds.width, y: sy(y))); y += step }
            case .dotted:
                let r = max(0.9, min(1.5 * z, 2.2))
                var y = y0
                while y <= visible.maxY {
                    var x = x0
                    while x <= visible.maxX {
                        dotPath.addEllipse(in: CGRect(x: sx(x) - r, y: sy(y) - r, width: r * 2, height: r * 2))
                        x += step
                    }
                    y += step
                }
            default:
                var y = y0
                while y <= visible.maxY { linePath.move(to: CGPoint(x: 0, y: sy(y))); linePath.addLine(to: CGPoint(x: bounds.width, y: sy(y))); y += step }
            }
        }
        lines.path = linePath
        lines.strokeColor = paper.lineColor.withAlphaComponent(template == .grid ? 0.75 : 1).cgColor
        lines.lineWidth = template == .grid ? 0.7 : 1
        dots.path = dotPath
        dots.fillColor = paper.lineColor.cgColor
        CATransaction.commit()
    }
}

/// An endless whiteboard (like GoodNotes' whiteboard): one sheet of Folio ink that scrolls
/// and zooms in every direction. The ink is drawn in tiles, only where you look, so the
/// board can be huge without using much memory.
final class CanvasViewController: DrawingSurfaceController, UIScrollViewDelegate {
    private let scroller = UIScrollView()
    /// The part of the endless board that exists so far; it grows in every direction as you move.
    private var board = CGRect(x: 0, y: 0, width: 20000, height: 20000)
    private lazy var ink = InkCanvasView(size: board.size)
    /// What the minimap shows.
    var map = CanvasMap()
    /// Highlights sit under the ink, so writing under them stays dark.
    private let marks = HighlightTileView()
    private let background = InfiniteBackgroundView()
    private var didPlace = false
    private var placedSize: CGSize = .zero
    private var saveTask: Task<Void, Never>?
    private var isDirty = false
    private var pageId: UUID { notebook.pages.first ?? notebook.id }
    private lazy var model = ElementModel(items: [])
    private lazy var underLayer = ElementsLayer(model: model, overInk: false)
    private lazy var overLayer = ElementsLayer(model: model, overInk: true)

    override var scrollingView: UIScrollView? { scroller }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = notebook.paper.uiColor
        background.frame = view.bounds
        background.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        background.template = notebook.template
        background.spacing = notebook.spacing
        background.paper = notebook.paper
        view.addSubview(background)

        scroller.frame = view.bounds
        scroller.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scroller.backgroundColor = .clear
        scroller.contentInsetAdjustmentBehavior = .never
        scroller.showsVerticalScrollIndicator = false
        scroller.showsHorizontalScrollIndicator = false
        scroller.delaysContentTouches = false
        scroller.bouncesZoom = true
        scroller.minimumZoomScale = 0.2
        scroller.maximumZoomScale = 6
        scroller.delegate = self
        let drawing = store.loadDrawing(notebookId: notebook.id, pageId: pageId)
        let items = store.loadElements(notebookId: notebook.id, pageId: pageId)
        let b = Self.area(of: drawing, items)
        if !b.isNull { board = board.union(b.insetBy(dx: -6000, dy: -6000)) }
        ink.setArea(board)
        // Even far out there's always a coarse copy of the ink ready to show.
        ink.tiles.baseLevel = -2
        marks.tiles.baseLevel = -2
        scroller.addSubview(marks)
        ink.darkSurface = notebook.paper.isDark
        ink.highlights = marks
        ink.setDrawing(drawing)
        wireInk(ink)
        configureLayers(underLayer)
        configureLayers(overLayer)
        scroller.addSubview(ink)
        scroller.contentSize = board.size
        view.addSubview(scroller)

        // Objects float above the board (photos, text, stickies, tape).
        let nbId = notebook.id
        let pid = pageId
        model.items = items
        let lib = self.store
        model.imageLoader = { [weak lib] name in lib?.loadImageAsset(name, notebookId: nbId) }
        model.onSave = { [weak self] items in
            self?.store.saveElements(items, notebookId: nbId, pageId: pid)
            self?.store.touch(nbId)
            self?.notesChanged()
        }
        for l in [underLayer, overLayer] {
            l.frame = view.bounds
            l.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            l.onTouchingObject = { [weak self] active in self?.objectTouch(active) }
            view.addSubview(l)
        }
        model.reloadLayers()
        installPalmRejection()
        installOverlays()
        refreshMode()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.width > 0 else { return }
        if didPlace {
            // The window was resized or turned: there's more (or less) of the board to show.
            if view.bounds.size != placedSize { placedSize = view.bounds.size; viewportChanged() }
            return
        }
        didPlace = true
        placedSize = view.bounds.size
        // Where you left off, or at the latest writing, or in the middle of the board.
        let notes = Self.area(of: ink.drawing, model.items)
        var focus = CGPoint(x: board.midX, y: board.midY)
        var zoom: CGFloat = 1
        if LastPages.enabled, let last = CanvasPlaces.place(for: notebook.id) {
            focus = last.centre
            zoom = min(max(last.zoom, scroller.minimumZoomScale), scroller.maximumZoomScale)
        } else if let s = ink.drawing.strokes.last {
            focus = CGPoint(x: s.bounds.midX, y: s.bounds.midY)
        } else if !notes.isNull {
            focus = CGPoint(x: notes.midX, y: notes.midY)
        }
        board = board.union(CGRect(origin: focus, size: .zero).insetBy(dx: -6000, dy: -6000))
        jump(to: focus, zoom: zoom)
        notesChanged()
        onPageChanged?(0, 1)
    }

    /// Keeps the ink's top-left corner at the scroll view's origin at the current zoom.
    private func placeInk() {
        let z = scroller.zoomScale
        ink.setArea(board)
        ink.transform = CGAffineTransform(scaleX: z, y: z)
        ink.center = CGPoint(x: board.width * z / 2, y: board.height * z / 2)
        ink.syncHighlights()
        scroller.contentSize = CGSize(width: board.width * z, height: board.height * z)
    }

    /// The part of the board on screen.
    private var viewport: CGRect {
        let z = max(scroller.zoomScale, 0.0001)
        let o = scroller.contentOffset
        return CGRect(x: o.x / z + board.minX, y: o.y / z + board.minY,
                      width: view.bounds.width / z, height: view.bounds.height / z)
    }

    private func offset(centring p: CGPoint, zoom z: CGFloat) -> CGPoint {
        CGPoint(x: (p.x - board.minX) * z - view.bounds.width / 2, y: (p.y - board.minY) * z - view.bounds.height / 2)
    }

    /// Zoom and place in one step (inside an animation it moves there).
    private func jump(to p: CGPoint, zoom z: CGFloat) {
        placing = true
        scroller.zoomScale = z
        placeInk()
        scroller.contentOffset = offset(centring: p, zoom: z)
        placing = false
        viewportChanged()
    }

    /// Everything written or placed.
    private static func area(of drawing: InkDrawing, _ items: [PageElement]) -> CGRect {
        var b = drawing.bounds
        for e in items { b = b.union(e.frame) }
        return b
    }

    // MARK: Minimap

    private static let mapQueue = DispatchQueue(label: "folio.minimap", qos: .utility)
    private var mapRun = 0

    /// Something was written, placed or removed: the map's picture is drawn again shortly.
    private func notesChanged() {
        let look = layers.look
        let strokes = look.strokes(ink.drawing.strokes), items = look.elements(model.items)
        let area = Self.area(of: InkDrawing(strokes: strokes), items)
        if map.content != area { map.content = area }
        updateLost()
        mapRun += 1
        let run = mapRun
        guard !area.isNull, area.width > 0, area.height > 0 else {
            map.picture = nil
            map.pictureArea = .null
            return
        }
        let loader = imageLoader
        let draw = {
            let s = min(620 / max(area.width, area.height), 2)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            let size = CGSize(width: max(area.width * s, 1), height: max(area.height * s, 1))
            return UIGraphicsImageRenderer(size: size, format: format).image { r in
                let c = r.cgContext
                c.scaleBy(x: s, y: s)
                c.translateBy(x: -area.minX, y: -area.minY)
                ElementRenderer.draw(items, overInk: false, in: c, imageLoader: loader)
                InkRenderer.draw(strokes, in: c)
                ElementRenderer.draw(items, overInk: true, in: c, imageLoader: loader)
            }
        }
        // Not after every stroke: once you pause for a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard self?.mapRun == run else { return }
            Self.mapQueue.async {
                let img = draw()
                DispatchQueue.main.async {
                    guard let self, self.mapRun == run else { return }
                    self.map.picture = img
                    self.map.pictureArea = area
                }
            }
        }
    }

    private func updateLost() {
        let v = viewport
        var lost = !map.content.isNull && !map.content.intersects(v)
        if !lost, !map.content.isNull {
            // Between two far-apart notes there can still be nothing on screen.
            lost = !ink.drawing.strokes.contains { $0.bounds.intersects(v) } && !model.items.contains { $0.frame.intersects(v) }
        }
        if map.lost != lost { map.lost = lost }
    }

    /// The minimap was tapped or dragged.
    func go(to p: CGPoint, animated: Bool) {
        board = board.union(CGRect(origin: p, size: .zero).insetBy(dx: -4000, dy: -4000))
        let here = viewport
        placeBoard(keeping: here)
        scroller.setContentOffset(offset(centring: p, zoom: scroller.zoomScale), animated: animated && !Power.shared.noAnimations)
    }

    /// Back to my notes: all of them on screen, or the latest writing when they're too spread out.
    func showNotes() {
        let notes = map.content
        guard !notes.isNull else { return }
        let b = view.bounds.insetBy(dx: 60, dy: 110)
        let fit = min(b.width / max(notes.width, 1), b.height / max(notes.height, 1), 1.5)
        var p = CGPoint(x: notes.midX, y: notes.midY)
        if fit < scroller.minimumZoomScale, let s = ink.drawing.strokes.last { p = CGPoint(x: s.bounds.midX, y: s.bounds.midY) }
        let z = min(max(fit, scroller.minimumZoomScale), scroller.maximumZoomScale)
        placeBoard(keeping: viewport)
        let move = { self.jump(to: p, zoom: z) }
        let done = { (_: Bool) in
            self.ink.zoomChanged()
            self.savePlace()
        }
        if Power.shared.noAnimations {
            move()
            done(true)
        } else {
            UIView.animate(withDuration: 0.5, delay: 0, usingSpringWithDamping: 0.92, initialSpringVelocity: 0,
                           options: [.allowUserInteraction], animations: move, completion: done)
        }
    }

    override func layersChanged() { notesChanged() }

    private func savePlace() {
        guard didPlace, view.bounds.width > 0 else { return }
        let v = viewport
        CanvasPlaces.set(CGPoint(x: v.midX, y: v.midY), zoom: scroller.zoomScale, for: notebook.id)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { savePlace() } }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { savePlace() }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { savePlace() }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { ink }
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool { false }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { viewportChanged() }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        ink.syncHighlights()
        viewportChanged()
    }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        growIfNeeded()
        ink.zoomChanged()
        positionSelectionMenu()
        savePlace()
    }

    private func viewportChanged() {
        guard didPlace, !placing else { return }
        if !scroller.isZooming { growIfNeeded() }
        let z = scroller.zoomScale
        let v = viewport
        background.update(visible: v, zoom: z)
        map.viewport = v
        updateLost()
        ink.viewportChanged()
        onZoomChanged?(Int((z * 100).rounded()))
        for l in [underLayer, overLayer] {
            l.scale = z
            l.origin = v.origin
            l.relayout()
        }
        positionSelectionMenu()
    }

    /// Keeps adding room on every side as you move towards the edge.
    private func growIfNeeded() {
        let v = viewport
        let margin: CGFloat = 3000, more: CGFloat = 8000
        var b = board
        if v.maxX > b.maxX - margin { b.size.width += more }
        if v.maxY > b.maxY - margin { b.size.height += more }
        if v.minX < b.minX + margin { b.origin.x -= more; b.size.width += more }
        if v.minY < b.minY + margin { b.origin.y -= more; b.size.height += more }
        guard b != board else { return }
        board = b
        placeBoard(keeping: v)
    }

    /// True while the board's size and the scroll position are being changed together.
    private var placing = false

    /// The board got bigger: what's on screen stays exactly where it is.
    private func placeBoard(keeping v: CGRect) {
        placing = true
        placeInk()
        let z = scroller.zoomScale
        let o = CGPoint(x: (v.minX - board.minX) * z, y: (v.minY - board.minY) * z)
        if hypot(o.x - scroller.contentOffset.x, o.y - scroller.contentOffset.y) > 0.01 { scroller.contentOffset = o }
        placing = false
    }

    override func resetZoom() {
        let v = viewport
        let middle = CGPoint(x: v.midX, y: v.midY)
        UIView.animate(withDuration: 0.3) {
            self.jump(to: middle, zoom: 1)
        } completion: { _ in
            self.ink.zoomChanged()
            self.savePlace()
        }
    }

    // MARK: Tools

    override func applyTool() { ink.tool = tool }
    override func applyDrawingPolicy(fingerDraws: Bool) { ink.fingerDraws = fingerDraws }

    override func applyCanvasEnabled(_ enabled: Bool) {
        // The board still scrolls and zooms; it just stops taking ink.
        ink.isUserInteractionEnabled = enabled
        if !enabled { ink.clearSelection() }
    }

    override func objectLayers(at point: CGPoint) -> (under: ElementsLayer, over: ElementsLayer)? {
        (underLayer, overLayer)
    }

    override var allObjectLayers: [ElementsLayer] { [underLayer, overLayer] }
    override var allInkViews: [InkCanvasView] { [ink] }

    override func removeLayerContent(_ layer: UInt8) {
        saveAll()
        undo.removeAllActions()
        var d = ink.drawing
        d.strokes.removeAll { $0.layer == layer }
        ink.clearSelection()
        ink.setDrawing(d)
        _ = inkChanged(ink, to: d)
        if model.items.contains(where: { ($0.layer ?? 0) == layer }) {
            model.items.removeAll { ($0.layer ?? 0) == layer }
            model.save()
            model.reloadLayers()
        }
    }

    // MARK: Saving

    override func inkChanged(_ canvas: InkCanvasView, to drawing: InkDrawing) -> InkCanvasView {
        isDirty = true
        notesChanged()
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            self?.saveAll()
        }
        return canvas
    }

    override func saveAll() {
        savePlace()
        saveTask?.cancel()
        saveTask = nil
        guard isDirty else { return }
        store.saveDrawing(ink.drawing, notebookId: notebook.id, pageId: pageId)
        store.touch(notebook.id)
        isDirty = false
    }

    func applyPaper(template: PageTemplate, paper: PaperColor) {
        notebook.template = template
        notebook.paper = paper
        if var fresh = store.notebook(notebook.id) {
            fresh.template = template
            fresh.paper = paper
            store.updateNotebook(fresh)
        }
        view.backgroundColor = paper.uiColor
        ink.darkSurface = paper.isDark
        background.template = template
        background.paper = paper
    }

    func applyLineSpacing(_ spacing: Double) {
        notebook.lineSpacing = spacing == 1 ? nil : spacing
        if var fresh = store.notebook(notebook.id) {
            fresh.lineSpacing = notebook.lineSpacing
            store.updateNotebook(fresh)
        }
        background.spacing = notebook.spacing
    }

    func clearAll() {
        ink.clearSelection()
        ink.setDrawing(InkDrawing())
        undo.removeAllActions()
        onUndoChanged?(false, false)
        model.items = []
        model.save()
        model.reloadLayers()
        notesChanged()
        isDirty = true
        saveAll()
    }

    /// The written area (ink and objects, plus a margin) for PDF export.
    func drawingForExport() -> (InkDrawing, [PageElement], CGRect) {
        saveAll()
        // Only the layers you can see.
        let drawing = InkDrawing(strokes: layers.look.strokes(ink.drawing.strokes))
        let items = layers.look.elements(model.items)
        var b = drawing.bounds
        for e in items { b = b.isNull ? e.frame : b.union(e.frame) }
        let rect = (b.isNull || b.isEmpty) ? CGRect(x: 0, y: 0, width: 800, height: 1131) : b.insetBy(dx: -40, dy: -40)
        return (drawing, items, rect)
    }

    var imageLoader: (String) -> UIImage? {
        let nbId = notebook.id
        let store = self.store
        return { name in store.loadImageAsset(name, notebookId: nbId) }
    }
}

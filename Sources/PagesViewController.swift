import UIKit
import SwiftUI
import Combine

/// One page: paper colour + template lines (vector layers) or an imported page
/// (a picture or a PDF page), objects under the ink, Folio's own ink, and tape on top.
/// With "Load Only Nearby Pages" on, a page far from the screen lets go of its ink,
/// objects and imported page, and loads them again when it comes back near.
final class PageView: UIView {
    /// Everything that draws a page. It's only put together when the page first comes near the
    /// screen, so a long notebook opens without making thousands of layers nobody sees.
    @MainActor
    private final class Parts {
        let ink = InkCanvasView(size: TemplateRenderer.pageSize)
        /// The highlights, under the ink and blended so the text under them stays dark.
        let marks = HighlightTileView()
        let backgroundView = UIImageView()
        let pdfView = PDFTileView()
        /// A small finished picture of the PDF page under its tiles, so zooming never shows a blank page
        /// while the sharp tiles are being drawn.
        let pdfPreview = UIImageView()
        let model: ElementModel
        let under: ElementsLayer
        let over: ElementsLayer

        init() {
            model = ElementModel(items: [])
            under = ElementsLayer(model: model, overInk: false)
            over = ElementsLayer(model: model, overInk: true)
        }
    }

    let pageId: UUID
    private var parts: Parts?
    /// Connects the parts to the notebook, right after they're made.
    var onBuild: ((PageView) -> Void)?
    var isBuilt: Bool { parts != nil }
    private var inside: Parts {
        if let parts { return parts }
        let p = Parts()
        parts = p
        putTogether(p)
        onBuild?(self)
        return p
    }
    // Asking for any of these puts the page together. Check `isBuilt` first when going over every page.
    var ink: InkCanvasView { inside.ink }
    var marks: HighlightTileView { inside.marks }
    var backgroundView: UIImageView { inside.backgroundView }
    var pdfView: PDFTileView { inside.pdfView }
    var pdfPreview: UIImageView { inside.pdfPreview }
    var model: ElementModel { inside.model }
    var under: ElementsLayer { inside.under }
    var over: ElementsLayer { inside.over }
    /// Whether this ink view is this page's (without putting the page together to find out).
    func owns(_ canvas: InkCanvasView) -> Bool { parts?.ink === canvas }

    private var previewToken = 0
    private var templateLayers: [CAShapeLayer] = []
    /// While a recording plays: soft marks behind the writing made at that moment.
    private var audioGlow: CAShapeLayer?
    private var audioRects: [CGRect] = []
    /// Below zero: not laid out yet (or out of date).
    private(set) var zoom: CGFloat = -1
    /// Its ink was last told that it's on screen.
    var inkOnScreen = false
    /// Space added around this page (Add Space to Page).
    var extent: PageExtent = .zero
    /// The page's size in page units, including added space.
    var unitSize: CGSize { extent.size }
    /// Its ink, objects and imported page are in memory.
    private(set) var isLoaded = false
    /// Shows an imported page instead of template lines (known even while not loaded).
    private(set) var hasImport: Bool

    var template: PageTemplate { didSet { rebuildTemplate() } }
    var paper: PaperColor { didSet { rebuildTemplate(); parts?.ink.darkSurface = paper.isDark } }
    /// Line spacing of the template (1 = normal).
    var spacing: CGFloat = 1 { didSet { if spacing != oldValue { rebuildTemplate() } } }
    private(set) var background: UIImage? {
        didSet {
            darkBackground = nil
            showBackground()
        }
    }
    /// Dark Imported Pages: the imported page (PDF or picture) is shown dark, and black ink light.
    var dark = false { didSet { if dark != oldValue { applyDark() } } }
    private var darkBackground: UIImage?
    private var showsDark: Bool { dark && hasImport }

    private func showBackground() {
        if showsDark, let bg = background, darkBackground == nil { darkBackground = bg.darkPageVersion() }
        backgroundView.image = showsDark ? (darkBackground ?? background) : background
        backgroundView.isHidden = background == nil
    }

    private func applyDark() {
        if isBuilt {
            pdfView.dark = showsDark
            makePDFPreview()
            ink.darkPaper = showsDark
            showBackground()
        }
        rebuildTemplate()
    }
    private(set) var pdf: PDFBackground? {
        didSet {
            pdfView.pdf = pdf
            pdfView.isHidden = pdf == nil
            makePDFPreview()
        }
    }

    private static let previewQueue = DispatchQueue(label: "folio.pdfpreview", qos: .userInitiated)
    /// Previews already drawn, so a page coming back shows its picture at once.
    private static let previews: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 24
        return c
    }()

    /// Draws the PDF page once, small, in the background.
    private func makePDFPreview() {
        previewToken += 1
        let token = previewToken
        guard let pdf, pdfView.pdf === pdf else {
            pdfPreview.image = nil
            pdfPreview.isHidden = true
            return
        }
        let o = extent.originalRect.size
        let dark = showsDark
        guard o.width > 0, o.height > 0 else { return }
        let key = "\(pageId.uuidString)-\(dark)" as NSString
        if let hit = Self.previews.object(forKey: key) {
            pdfPreview.image = hit
            pdfPreview.isHidden = false
            return
        }
        Self.previewQueue.async { [weak self] in
            let k = 1100 / max(o.width, o.height)
            let size = CGSize(width: (o.width * k).rounded(), height: (o.height * k).rounded())
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1
            fmt.opaque = true
            let img = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                if dark {
                    PaperColor.darkImport.setFill()
                } else {
                    UIColor.white.setFill()
                }
                ctx.fill(CGRect(origin: .zero, size: size))
                pdf.draw(in: CGRect(origin: .zero, size: size), ctx: ctx.cgContext, dark: dark)
            }
            DispatchQueue.main.async {
                Self.previews.setObject(img, forKey: key)
                guard let self, self.previewToken == token else { return }
                self.pdfPreview.image = img
                self.pdfPreview.isHidden = false
            }
        }
    }

    init(pageId: UUID, template: PageTemplate, paper: PaperColor, hasImport: Bool) {
        self.pageId = pageId
        self.template = template
        self.paper = paper
        self.hasImport = hasImport
        super.init(frame: .zero)
        rebuildTemplate()
    }

    private func putTogether(_ p: Parts) {
        p.ink.darkSurface = paper.isDark
        p.ink.darkPaper = showsDark
        p.pdfView.dark = showsDark
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.13
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 2)

        p.backgroundView.contentMode = .scaleAspectFit
        p.backgroundView.isHidden = true
        addSubview(p.backgroundView)
        p.pdfPreview.isHidden = true
        p.pdfPreview.contentMode = .scaleToFill
        addSubview(p.pdfPreview)
        p.pdfView.isHidden = true
        addSubview(p.pdfView)
        addSubview(p.under)
        addSubview(p.marks)
        addSubview(p.ink)
        addSubview(p.over)
        p.ink.setSize(unitSize)
        p.ink.highlights = p.marks
        showPaperParts()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Puts the page's saved content in place.
    func load(_ c: PageContent) {
        ink.setDrawing(c.drawing)
        model.items = c.elements
        model.reloadLayers()
        background = c.background
        pdf = c.pdf
        isLoaded = true
        let imported = c.background != nil || c.pdf != nil
        if imported != hasImport {
            hasImport = imported
            applyDark()
        }
    }

    /// Lets go of everything heavy (it's all saved already).
    func unload() {
        ink.clearSelection()
        ink.setDrawing(InkDrawing())
        model.items = []
        model.reloadLayers()
        background = nil
        pdf = nil
        isLoaded = false
    }

    /// Lays the page out at a real on-screen size so the template renders natively at that
    /// size. The ink keeps page units and is scaled; its tiles redraw at the detail needed.
    func apply(zoom z: CGFloat) {
        zoom = z
        let size = CGSize(width: unitSize.width * z, height: unitSize.height * z)
        let rect = CGRect(origin: .zero, size: size)
        ink.setSize(unitSize)
        ink.transform = CGAffineTransform(scaleX: z, y: z)
        ink.center = CGPoint(x: size.width / 2, y: size.height / 2)
        ink.syncHighlights()
        ink.zoomChanged()
        let o = extent.originalRect
        backgroundView.frame = CGRect(x: o.minX * z, y: o.minY * z, width: o.width * z, height: o.height * z)
        pdfPreview.frame = backgroundView.frame
        // Like the ink, the PDF keeps page units and is scaled (its tiles sharpen as you zoom).
        pdfView.setSize(o.size)
        pdfView.transform = CGAffineTransform(scaleX: z, y: z)
        pdfView.center = CGPoint(x: o.midX * z, y: o.midY * z)
        for l in [under, over] {
            l.frame = rect
            l.scale = z
            l.origin = .zero
            l.relayout()
        }
        layer.shadowPath = UIBezierPath(rect: rect).cgPath
        rebuildTemplate()
        drawAudioGlow()
    }

    /// Lights up writing (boxes in page units) that was made at the moment being played.
    func showAudioGlow(_ rects: [CGRect]) {
        guard rects != audioRects else { return }
        audioRects = rects
        drawAudioGlow()
    }

    private func drawAudioGlow() {
        // A page that isn't put together yet gets its marks when it's laid out.
        if !isBuilt || (audioRects.isEmpty && audioGlow == nil) { return }
        let l: CAShapeLayer
        if let g = audioGlow { l = g } else {
            l = CAShapeLayer()
            l.actions = ["path": NSNull(), "fillColor": NSNull()]
            layer.insertSublayer(l, below: marks.layer)
            audioGlow = l
        }
        // Under the ink and tinting the paper, like a highlighter, so the writing stays clear.
        let dark = paper.isDark || showsDark
        l.compositingFilter = dark ? nil : "multiplyBlendMode"
        l.fillColor = UIColor(red: 1, green: 0.62, blue: 0.1, alpha: dark ? 0.35 : 0.42).cgColor
        let z = max(zoom, 0.01)
        let path = CGMutablePath()
        for r in audioRects {
            let box = r.insetBy(dx: -5, dy: -5)
            path.addRoundedRect(in: CGRect(x: box.minX * z, y: box.minY * z, width: box.width * z, height: box.height * z),
                                cornerWidth: min(6 * z, box.width * z / 2), cornerHeight: min(6 * z, box.height * z / 2))
        }
        l.frame = bounds
        l.path = path
    }

    private func rebuildTemplate() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundColor = showsDark ? PaperColor.darkImport : paper.uiColor
        templateLayers.forEach { $0.removeFromSuperlayer() }
        templateLayers = []
        // Imported pages (photos, scans, PDFs) show the page itself instead of lines.
        // A page that hasn't been near the screen has no size yet and gets its lines when it does.
        if !hasImport, zoom > 0 {
            let scale = window?.screen.scale ?? UIScreen.main.scale
            templateLayers = TemplateRenderer.layers(template: template, paper: paper, scale: zoom, size: unitSize,
                                                    spacing: spacing).map { l in
                let s = CAShapeLayer()
                s.frame = CGRect(x: 0, y: 0, width: unitSize.width * zoom, height: unitSize.height * zoom)
                s.contentsScale = scale
                s.path = l.path
                if l.filled {
                    s.fillColor = l.color.cgColor
                    s.strokeColor = nil
                } else {
                    s.fillColor = nil
                    s.strokeColor = l.color.cgColor
                    s.lineWidth = l.lineWidth
                }
                layer.insertSublayer(s, at: 0)
                s.isHidden = plainPaper
                return s
            }
        }
        CATransaction.commit()
    }

    /// Layers › Paper hidden: only the plain paper colour shows under the writing.
    var plainPaper = false {
        didSet {
            guard plainPaper != oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for l in templateLayers { l.isHidden = plainPaper }
            CATransaction.commit()
            showPaperParts()
        }
    }

    private func showPaperParts() {
        guard let parts else { return }
        let a: CGFloat = plainPaper ? 0 : 1
        parts.backgroundView.alpha = a
        parts.pdfView.alpha = a
        parts.pdfPreview.alpha = a
    }

    /// Its size changed while it was off screen; it lays itself out again when it comes near.
    func markStale() { zoom = -1 }

    var content: PageContent {
        PageContent(drawing: ink.drawing, elements: model.items, background: background, extent: extent, pdf: pdf,
                    spacing: spacing)
    }

    /// The imported page drawn on the paper, the size of the whole page (for the zoom box).
    func importedPaper(scale: CGFloat) -> UIImage? {
        guard background != nil || pdf != nil else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        var c = content
        c.drawing = InkDrawing()
        c.elements = []
        return UIGraphicsImageRenderer(size: unitSize, format: format).image { ctx in
            PageRenderer.draw(c, template: template, paper: paper, in: ctx.cgContext, imageLoader: { _ in nil })
        }
    }
}

/// How a notebook's pages are laid out.
enum PageLayout: String, CaseIterable, Identifiable {
    case vertical, horizontal, twoPages
    var id: String { rawValue }
    var title: String {
        switch self {
        case .vertical: return "Vertical"
        case .horizontal: return "Horizontal"
        case .twoPages: return "Two Pages"
        }
    }
    var icon: String {
        switch self {
        case .vertical: return "rectangle.split.1x2"
        case .horizontal: return "rectangle.split.2x1"
        case .twoPages: return "book"
        }
    }
    /// The setting before Two Pages existed was just "horizontal or not".
    static var saved: PageLayout {
        UserDefaults.standard.bool(forKey: "folio.horizontalPages") ? .horizontal : .vertical
    }
}

/// Ticks (at most a dozen times a second) when new page pictures are ready for the pages panel.
@MainActor
final class ThumbTicker: ObservableObject {
    @Published private(set) var tick = 0
    private var pending = false

    func bump() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.pending = false
            self?.tick &+= 1
        }
    }
}

/// The scrolling stack of pages inside a notebook (down, across, or two at a time like a book).
final class PagesViewController: DrawingSurfaceController, UIScrollViewDelegate {
    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private(set) var pageViews: [PageView] = []

    private var docZoom: CGFloat = 1
    private var fitZoom: CGFloat = 1
    private var lastSize: CGSize = .zero
    private var isBaking = false
    private(set) var currentPage = 0
    private(set) var layout: PageLayout = .vertical
    /// Pages run across the screen (Horizontal and Two Pages).
    var horizontal: Bool { layout != .vertical }
    /// Two pages side by side, turned a pair at a time.
    private var spreads: Bool { layout == .twoPages }
    /// Settings › Snap to Pages: scrolling down settles on one whole page at a time.
    private var snapPages: Bool { UserDefaults.standard.bool(forKey: "folio.snapPages") }
    /// At the normal (fit) zoom, where snapping applies.
    private var atFit: Bool { abs(docZoom * scrollView.zoomScale - fitZoom) < 0.01 }
    /// The gap between the two pages of a pair, in page units.
    private static let spineUnits: CGFloat = 4

    private var saveTasks: [UUID: Task<Void, Never>] = [:]
    private var dirty: Set<UUID> = []

    private var zoomBox: ZoomBox?
    /// "New Page", Template, Image, Import, More: always after the last page.
    var onEndCard: ((EndCardAction) -> Void)?
    private lazy var endCard: UIHostingController<EndPageCard> = {
        let h = UIHostingController(rootView: EndPageCard(onAction: { [weak self] a in self?.onEndCard?(a) }))
        h.sizingOptions = []
        return h
    }()
    var onZoomBox: ((Bool) -> Void)?

    /// Pages fill the screen width edge to edge, with a small gap between them.
    static let gapUnits: CGFloat = 14
    // 20% to 600% of the page fitting the screen.
    private var minZoom: CGFloat { fitZoom * 0.2 }
    private var maxZoom: CGFloat { fitZoom * 6 }

    override var scrollingView: UIScrollView? { scrollView }
    var currentPageId: UUID? { pageViews.indices.contains(currentPage) ? pageViews[currentPage].pageId : nil }

    init(store: LibraryStore, notebook: Notebook, layout: PageLayout) {
        self.layout = layout
        super.init(store: store, notebook: notebook)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.deskBackground

        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delaysContentTouches = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceVertical = !horizontal
        scrollView.alwaysBounceHorizontal = horizontal
        // Real values are set in layoutPages; set early so the pinch recogniser exists for palm rejection.
        scrollView.minimumZoomScale = 0.2
        scrollView.maximumZoomScale = 6
        view.addSubview(scrollView)
        scrollView.addSubview(contentView)

        let imported = store.importedPages(notebookId: notebook.id)
        pageViews.reserveCapacity(notebook.pages.count)
        for pid in notebook.pages {
            pageViews.append(makePage(pid, imported: imported.contains(pid)))
        }
        addChild(endCard)
        endCard.view.backgroundColor = .clear
        contentView.addSubview(endCard.view)
        endCard.didMove(toParent: self)
        installPalmRejection()
        installFitTap()
        installAudio()
        installOverlays()
        refreshMode()
    }

    /// Page to open a notebook on (set by search results just before opening).
    static var startPages: [UUID: Int] = [:]

    /// Library setting: pages far from the screen let go of their content (default on).
    static var lazyPagesEnabled: Bool {
        UserDefaults.standard.object(forKey: "folio.lazyPages") as? Bool ?? true
    }
    /// Battery Saver keeps fewer pages in memory and laid out.
    private let saver = Power.saverOn
    private lazy var lazyPages = PagesViewController.lazyPagesEnabled || saver

    private func makePage(_ id: UUID, imported: Bool? = nil) -> PageView {
        let nbId = notebook.id
        let pv = PageView(pageId: id, template: notebook.template, paper: notebook.paper,
                          hasImport: imported ?? store.hasBackground(notebookId: nbId, pageId: id))
        pv.extent = notebook.extent(id)
        pv.spacing = notebook.spacing
        pv.dark = notebook.isDarkPages
        pv.plainPaper = layers.hideBackground
        pv.onBuild = { [weak self] pv in self?.connect(pv) }
        if !lazyPages { loadPage(pv) }
        contentView.addSubview(pv)
        return pv
    }

    /// A page was just put together: gives it the tool, the layers and everything else as they are now.
    private func connect(_ pv: PageView) {
        let nbId = notebook.id, id = pv.pageId
        wireInk(pv.ink)
        configureLayers(pv.under)
        configureLayers(pv.over)
        let lib = self.store
        pv.model.imageLoader = { [weak lib] name in lib?.loadImageAsset(name, notebookId: nbId) }
        pv.model.onSave = { [weak self, weak pv] items in
            // A page that isn't loaded has nothing new to save.
            guard let self, let pv, pv.isLoaded else { return }
            self.thumbStale(id)
            self.store.saveElements(items, notebookId: nbId, pageId: id)
            self.store.touch(nbId)
        }
        pv.model.reloadLayers()
        for l in [pv.under, pv.over] {
            l.onTouchingObject = { [weak self] active in self?.objectTouch(active) }
            l.editing = editorTool == .text && !readOnly
            l.erasing = editorTool == .eraser && !readOnly
        }
        pv.ink.isUserInteractionEnabled = canvasEnabled
    }

    /// A page's saved content, straight from disk.
    private func storedContent(_ id: UUID, extent: PageExtent) -> PageContent { reader(id, extent: extent)() }

    /// Reads a page's saved content when called, on any thread.
    private func reader(_ id: UUID, extent: PageExtent) -> () -> PageContent {
        let nbId = notebook.id, spacing = notebook.spacing, store = self.store
        let unsaved = store.unsavedDrawing(notebookId: nbId, pageId: id)
        return {
            PageContent(drawing: unsaved ?? store.loadDrawingFromDisk(notebookId: nbId, pageId: id),
                        elements: store.loadElements(notebookId: nbId, pageId: id),
                        background: store.loadBackground(notebookId: nbId, pageId: id),
                        extent: extent,
                        pdf: store.loadPDF(notebookId: nbId, pageId: id),
                        spacing: spacing)
        }
    }

    /// The pages being read in the background, and which of them are still worth reading.
    private final class LoadList {
        private let lock = NSLock()
        private var wanted: Set<UUID> = []
        func want(_ ids: Set<UUID>) { lock.lock(); wanted = ids; lock.unlock() }
        func add(_ id: UUID) { lock.lock(); wanted.insert(id); lock.unlock() }
        func isWanted(_ id: UUID) -> Bool { lock.lock(); defer { lock.unlock() }; return wanted.contains(id) }
    }
    private let loadList = LoadList()
    private var loading: Set<UUID> = []
    private static let loadQueue = DispatchQueue(label: "folio.pages.load", qos: .userInitiated)

    /// A page that's coming up is read in the background, so scrolling doesn't wait for it.
    private func loadSoon(_ pv: PageView) {
        let id = pv.pageId
        guard !pv.isLoaded, !loading.contains(id) else { return }
        loading.insert(id)
        let read = reader(id, extent: pv.extent)
        let writes = store.pageWrites[id]
        let list = loadList
        list.add(id)
        Self.loadQueue.async { [weak self, weak pv] in
            var content: PageContent?
            if list.isWanted(id) {
                content = autoreleasepool { read() }
                // Unpacked here as well, or that would still hold up the scrolling.
                if let bg = content?.background, let ready = bg.preparingForDisplay() { content?.background = ready }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading.remove(id)
                guard let pv, let content, !pv.isLoaded, pv.superview != nil else { return }
                if self.store.pageWrites[id] == writes {
                    pv.load(content)
                } else {
                    // It changed while it was being read.
                    self.loadPage(pv)
                }
                pv.ink.viewportChanged()
            }
        }
    }

    private func loadPage(_ pv: PageView) {
        guard !pv.isLoaded else { return }
        pv.load(storedContent(pv.pageId, extent: pv.extent))
    }

    private func unloadPage(_ pv: PageView) {
        guard pv.isLoaded, pv !== zoomBox?.page else { return }
        // Never the page you're on or its neighbours (its partner in Two Pages).
        if let i = pageViews.firstIndex(where: { $0 === pv }), abs(i - currentPage) <= (spreads ? 2 : 1) { return }
        if dirty.contains(pv.pageId) { save(pageId: pv.pageId) }
        pv.unload()
    }

    /// What's on page `i`, whether or not it's loaded.
    private func content(at i: Int) -> PageContent {
        let pv = pageViews[i]
        var c = pv.isLoaded ? pv.content : storedContent(pv.pageId, extent: pv.extent)
        c.look = layers.look
        c.plainPaper = layers.hideBackground
        return c
    }

    // MARK: Double-tap to fit

    private lazy var fitTap = UITapGestureRecognizer(target: self, action: #selector(fitTapped(_:)))
    private let fitTapFilter = FitTapFilter()

    /// A single-finger double tap fits the whole page on screen; again, it fits the page's width.
    // MARK: Recordings

    private var audioSubs: Set<AnyCancellable> = []
    private lazy var listenTap = UITapGestureRecognizer(target: self, action: #selector(listenTapped(_:)))
    private let listenFilter = FitTapFilter()
    private var lastUserScroll = Date.distantPast
    private var glowing = false

    private func installAudio() {
        let audio = NotebookAudio.shared
        // With a recording open in the player, a finger tap on writing plays what was said then.
        listenTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        listenTap.cancelsTouchesInView = false
        listenFilter.allow = { [weak self] _ in
            guard let self else { return false }
            return audio.hasPlayer && audio.notebookId == self.notebook.id
        }
        listenTap.delegate = listenFilter
        scrollView.addGestureRecognizer(listenTap)

        audio.clock.$time.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateAudioGlow(follow: false) }
            .store(in: &audioSubs)
        audio.$jumps.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateAudioGlow(follow: true) }
            .store(in: &audioSubs)
        audio.$playerId.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateAudioGlow(follow: false) }
            .store(in: &audioSubs)
    }

    override func strokeWritten(_ canvas: InkCanvasView, _ stroke: InkStroke) {
        let audio = NotebookAudio.shared
        guard audio.isRecording else { return }
        let pv: PageView?
        if let box = zoomBox, canvas === box.ink { pv = box.page } else { pv = pageViews.first { $0.owns(canvas) } }
        guard let pv else { return }
        audio.noteStroke(notebookId: notebook.id, page: pv.pageId, rect: stroke.bounds)
    }

    /// Lights up what was written in the moment being played, and turns to its page.
    private func updateAudioGlow(follow forced: Bool) {
        let audio = NotebookAudio.shared
        guard audio.hasPlayer, audio.notebookId == notebook.id else {
            if glowing {
                glowing = false
                for pv in pageViews { pv.showAudioGlow([]) }
            }
            return
        }
        glowing = true
        let recent = audio.recentMarks()
        var byPage: [UUID: [CGRect]] = [:]
        for m in recent { byPage[m.page, default: []].append(m.rect) }
        for pv in pageViews { pv.showAudioGlow(byPage[pv.pageId] ?? []) }
        // The newest of them is first. Follow it to its page, unless you've just scrolled yourself.
        guard let newest = recent.first, forced || (audio.isPlaying && Date().timeIntervalSince(lastUserScroll) > 4),
              let i = pageViews.firstIndex(where: { $0.pageId == newest.page }) else { return }
        let pv = pageViews[i]
        let shown = pv.convert(pv.bounds, to: scrollView).intersection(scrollView.bounds)
        if shown.height < min(pv.bounds.height, scrollView.bounds.height) * 0.3 { jump(to: i) }
    }

    @objc private func listenTapped(_ g: UITapGestureRecognizer) {
        let audio = NotebookAudio.shared
        for pv in pageViews where pv.isLoaded && pv.bounds.contains(g.location(in: pv)) {
            if let m = audio.moment(at: g.location(in: pv.ink), page: pv.pageId) {
                // A moment before the writing, so the sentence is heard from its start.
                audio.play(m.rec, from: m.t - 2)
            }
            return
        }
    }

    private func installFitTap() {
        fitTap.numberOfTapsRequired = 2
        fitTap.numberOfTouchesRequired = 1
        fitTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        fitTap.cancelsTouchesInView = false
        fitTapFilter.allow = { [weak self] touch in self?.fitTapAllowed(touch) ?? false }
        fitTap.delegate = fitTapFilter
        scrollView.addGestureRecognizer(fitTap)
    }

    private func fitTapAllowed(_ touch: UITouch) -> Bool {
        // When fingers write, a double tap is two dots; with the text tool it's for typing.
        if fingerDraws && canvasEnabled && !readOnly { return false }
        if editorTool == .text && !readOnly { return false }
        var v = touch.view
        while let cur = v {
            if cur is ElementView || cur is UITextView || cur is UIControl || cur === endCard.view { return false }
            v = cur.superview
        }
        return true
    }

    @objc private func fitTapped(_ g: UITapGestureRecognizer) {
        guard g.state == .recognized, !pageViews.isEmpty, !isBaking else { return }
        let p = g.location(in: contentView)
        let pv = pageViews.first { $0.frame.insetBy(dx: 0, dy: -Self.gapUnits * docZoom).contains(p) }
            ?? pageViews[min(max(currentPage, 0), pageViews.count - 1)]
        let f = pv.frame
        let b = scrollView.bounds.size
        guard f.width > 0, f.height > 0, b.width > 0, b.height > 24 else { return }
        let zs = scrollView.zoomScale
        let fitsHeight = abs(f.height * zs - (b.height - 24)) < max(6, b.height * 0.02)
        var rect: CGRect
        if fitsHeight {
            // Page width across the screen, staying around where you tapped.
            let h = f.width * b.height / b.width
            let y = min(max(p.y - h / 2, f.minY), max(f.minY, f.maxY - h))
            rect = CGRect(x: f.minX, y: y, width: f.width, height: h)
        } else {
            // The whole page top to bottom, with a little room above and below.
            let m = 12 * f.height / (b.height - 24)
            let h = f.height + 2 * m
            let w = h * b.width / b.height
            rect = CGRect(x: f.midX - w / 2, y: f.minY - m, width: w, height: h)
        }
        UISelectionFeedbackGenerator().selectionChanged()
        scrollView.zoom(to: rect, animated: true)
    }

    // MARK: Layout & zoom

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 0, !isBaking,
              abs(size.width - lastSize.width) > 0.5 || (horizontal && abs(size.height - lastSize.height) > 0.5) else { return }
        let wasFit = lastSize == .zero || abs(docZoom - fitZoom) < 0.001
        // First layout: open on the page a search result asked for.
        let first = lastSize == .zero
        if first, let start = Self.startPages.removeValue(forKey: notebook.id) ?? LastPages.page(for: notebook.id) {
            currentPage = max(0, min(start, pageViews.count - 1))
        }
        let anchor = currentPage
        lastSize = size
        fitZoom = computeFit()
        docZoom = wasFit ? fitZoom : min(max(docZoom, minZoom), maxZoom)
        // Settings > Start Zoom: the whole page on screen instead of its width.
        if first, !horizontal, UserDefaults.standard.bool(forKey: "folio.startFitPage") {
            docZoom = max(minZoom, min(fitZoom, (size.height - 24) / max(fitBase.height, 1)))
        }
        isBaking = true
        scrollView.zoomScale = 1
        isBaking = false
        scrollView.decelerationRate = .normal
        layoutPages()
        scrollTo(page: anchor, animated: false)
        reportPage(force: true)
        reportZoom()
        zoomBox?.layout(in: view.bounds)
    }

    /// The biggest page size in the notebook (pages can differ once the page size changes).
    private var fitBase: CGSize {
        var s = CGSize.zero
        for pv in pageViews {
            let b = pv.extent.base
            s.width = max(s.width, b.width)
            s.height = max(s.height, b.height)
        }
        return s.width > 0 ? s : TemplateRenderer.pageSize
    }

    private func computeFit() -> CGFloat {
        let ps = fitBase
        let w = view.bounds.width
        if spreads {
            // Both pages of a pair on screen.
            let pairW = ps.width * 2 + Self.spineUnits
            return max(min(w / pairW, (view.bounds.height - 24) / ps.height), 0.1)
        }
        if horizontal || snapPages {
            // Whole page on screen (side by side like a book, or one page at a time going down).
            return max(min(w / ps.width, (view.bounds.height - 24) / ps.height), 0.1)
        }
        return w / ps.width
    }

    /// Down (default), across, or two pages at a time.
    func setLayout(_ l: PageLayout) {
        guard l != layout else { return }
        layout = l
        relayout()
    }

    /// Snap to Pages was switched on or off (from the More menu): fit the page again.
    func snapChanged() {
        guard !horizontal else { return }
        relayout()
    }

    private func relayout() {
        let page = currentPage
        let on = horizontal
        scrollView.alwaysBounceVertical = !on
        scrollView.alwaysBounceHorizontal = on
        isBaking = true
        scrollView.zoomScale = 1
        fitZoom = computeFit()
        docZoom = fitZoom
        layoutPages()
        isBaking = false
        scrollTo(page: page, animated: false)
        reportPage(force: true)
        reportZoom()
    }

    private var pageStep: CGFloat {
        let ps = TemplateRenderer.pageSize
        return (horizontal ? ps.width : ps.height) + Self.gapUnits
    }

    /// Where each page starts along the scrolling direction, in page units.
    /// Pages can differ in size once space has been added to them.
    private var pageOffsets: [CGFloat] = []

    private func layoutPages(nearby: Bool = true) {
        let z = docZoom
        let ps = fitBase
        let g = Self.gapUnits
        var offsets: [CGFloat] = []
        var along: CGFloat = 0
        var across: CGFloat = horizontal ? ps.height : ps.width
        for (i, pv) in pageViews.enumerated() {
            let s = pv.unitSize
            offsets.append(along)
            if spreads && i % 2 == 0 && i + 1 < pageViews.count {
                // The left page of a pair: its partner follows just across the spine.
                along += s.width + Self.spineUnits
            } else {
                // Pairs sit a little further apart than single pages, like turning a page.
                along += (horizontal ? s.width : s.height) + (spreads ? g * 3 : g)
            }
            across = max(across, horizontal ? s.height : s.width)
        }
        // The New Page card after the last page keeps the same size on screen at any zoom.
        let cardAt = along
        let cardUnits = (horizontal ? 500 : 600) / max(z, 0.05)
        along = max(horizontal ? ps.width : ps.height, along + cardUnits)
        pageOffsets = offsets
        let size = horizontal
            ? CGSize(width: along * z, height: across * z)
            : CGSize(width: across * z, height: along * z)

        contentView.transform = .identity
        contentView.frame = CGRect(origin: .zero, size: size)
        for (i, pv) in pageViews.enumerated() {
            let s = pv.unitSize
            pv.frame = horizontal
                ? CGRect(x: offsets[i] * z, y: (across - s.height) / 2 * z, width: s.width * z, height: s.height * z)
                : CGRect(x: (across - s.width) / 2 * z, y: offsets[i] * z, width: s.width * z, height: s.height * z)
        }
        endCard.view.frame = horizontal
            ? CGRect(x: cardAt * z, y: 0, width: cardUnits * z, height: across * z)
            : CGRect(x: 0, y: cardAt * z, width: across * z, height: cardUnits * z)
        endCard.view.isHidden = readOnly
        scrollView.contentSize = size
        scrollView.minimumZoomScale = minZoom / z
        scrollView.maximumZoomScale = maxZoom / z
        updateInsets()
        // Re-render only the pages near the screen now; the rest catch up as you scroll to them.
        // Redrawing every page after each pinch blocked the next pinch in long notebooks.
        if nearby { applyZoomToNearbyPages(force: true) }
        zoomBox?.refreshFrame()
    }

    /// Pages within about a screen of what's visible get laid out at the current zoom.
    private func applyZoomToNearbyPages(force: Bool = false) {
        let z = docZoom
        let visible = scrollView.convert(scrollView.bounds, to: contentView)
        let margin = (horizontal ? visible.width : visible.height) * (saver ? 0.5 : 1)
        let near = visible.insetBy(dx: horizontal ? -margin : 0, dy: horizontal ? 0 : -margin)
        // Pages are let go a bit further out than they're loaded, so scrolling back and
        // forth doesn't keep reloading the same page.
        let keep = visible.insetBy(dx: horizontal ? -margin * 3 : 0, dy: horizontal ? 0 : -margin * 3)
        let around = pageRange(in: keep)
        var wanted: Set<UUID> = []
        for (i, pv) in pageViews.enumerated() {
            // Runs at every step of a scroll: pages far away that aren't loaded need nothing.
            if !force && !pv.isLoaded && !around.contains(i) { continue }
            let placed = pv.frame.width > 0 && pv.frame.height > 0
            if placed && pv.frame.intersects(near) {
                if pv.frame.intersects(visible) {
                    loadPage(pv)
                } else if !pv.isLoaded {
                    wanted.insert(pv.pageId)
                    loadSoon(pv)
                }
                if force || abs(pv.zoom - z) > 0.0001 { pv.apply(zoom: z) }
            } else {
                if force { pv.markStale() }
                if lazyPages && placed && !pv.frame.intersects(keep) { unloadPage(pv) }
            }
        }
        loadList.want(wanted)
        inkViewportChanged()
    }

    /// The pages that can be inside `r` (a rectangle in the page stack), found without looking at
    /// each page.
    private func pageRange(in r: CGRect) -> Range<Int> {
        let n = pageViews.count
        guard pageOffsets.count == n, n > 0, docZoom > 0 else { return 0..<n }
        let from = (horizontal ? r.minX : r.minY) / docZoom, to = (horizontal ? r.maxX : r.maxY) / docZoom
        /// How many pages start at or before `v`.
        func count(_ v: CGFloat) -> Int {
            var lo = 0, hi = n
            while lo < hi {
                let mid = (lo + hi) / 2
                if pageOffsets[mid] <= v { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }
        let a = max(0, count(from) - 2), b = count(to)
        return a..<max(a, b)
    }

    private func updateInsets() {
        let cs = scrollView.contentSize
        let side = max(0, (scrollView.bounds.width - cs.width) / 2)
        let extra: CGFloat = zoomBox == nil ? 0 : ZoomBox.panelHeight + 40
        if horizontal {
            // Room on both sides so any page can sit in the middle of the screen.
            var unitW = pageViews.indices.contains(currentPage) ? pageViews[currentPage].unitSize.width
                                                                 : TemplateRenderer.pageSize.width
            if spreads {
                // The whole pair sits in the middle (a last page on its own keeps the pair's width).
                let left = currentPage - currentPage % 2
                let lw = pageViews.indices.contains(left) ? pageViews[left].unitSize.width : unitW
                let rw = pageViews.indices.contains(left + 1) ? pageViews[left + 1].unitSize.width : lw
                unitW = lw + Self.spineUnits + rw
            }
            let pageW = unitW * docZoom * scrollView.zoomScale
            let h = max(0, (scrollView.bounds.width - pageW) / 2)
            let vertical = max(0, (scrollView.bounds.height - cs.height) / 2)
            scrollView.contentInset = UIEdgeInsets(top: vertical, left: h, bottom: vertical + extra, right: h)
        } else {
            var top: CGFloat = 0
            var bottom = view.safeAreaInsets.bottom + 60 + extra
            if snapPages {
                // Room above the first page and below the last, so each can sit in the middle.
                let pageH = fitBase.height * docZoom * scrollView.zoomScale
                let v = max(0, (scrollView.bounds.height - pageH) / 2)
                top = v
                bottom = max(bottom, v)
            }
            scrollView.contentInset = UIEdgeInsets(top: top, left: side, bottom: bottom, right: side)
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { contentView }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool { false }

    /// Tells the pages near the screen what part of them can be seen, so their ink is drawn for it.
    private func inkViewportChanged() {
        guard !isBaking else { return }
        let near = pageRange(in: scrollView.convert(scrollView.bounds, to: contentView))
        for (i, pv) in pageViews.enumerated() where pv.isLoaded {
            // Pages that were off screen and still are have nothing to do.
            let on = near.contains(i)
            if on || pv.inkOnScreen { pv.ink.viewportChanged() }
            pv.inkOnScreen = on
        }
    }

    func scrollViewDidZoom(_ sv: UIScrollView) {
        guard sv === scrollView else { return }
        updateInsets()
        inkViewportChanged()
        reportZoom()
        positionSelectionMenu()
    }

    func scrollViewDidEndZooming(_ sv: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        guard sv === scrollView, !isBaking, abs(scale - 1) > 0.001 else { return }
        isBaking = true
        let offset = sv.contentOffset
        var newZoom = min(max(docZoom * scale, minZoom), maxZoom)
        if abs(newZoom - fitZoom) / fitZoom < 0.06 { newZoom = fitZoom }
        let ratio = newZoom / (docZoom * scale)
        sv.zoomScale = 1
        docZoom = newZoom
        // Pages are picked (and let go) only once the scroll position is back where you were:
        // in between, the old position points somewhere else and the page you're on would be
        // let go and loaded again, which made the whole page (ink too) blink white.
        layoutPages(nearby: false)
        sv.contentOffset = clamped(CGPoint(x: offset.x * ratio, y: offset.y * ratio))
        isBaking = false
        applyZoomToNearbyPages(force: true)
        reportPage(force: true)
        reportZoom()
        positionSelectionMenu()
    }

    override func resetZoom() {
        guard abs(docZoom - fitZoom) > 0.001 || abs(scrollView.zoomScale - 1) > 0.001 else { return }
        let page = currentPage
        isBaking = true
        scrollView.zoomScale = 1
        docZoom = fitZoom
        layoutPages()
        isBaking = false
        scrollTo(page: page, animated: false)
        reportPage(force: true)
        reportZoom()
    }

    private func reportZoom() {
        let z = docZoom * scrollView.zoomScale / max(fitZoom, 0.001)
        onZoomChanged?(Int((z * 100).rounded()))
    }

    private func clamped(_ p: CGPoint) -> CGPoint {
        let inset = scrollView.contentInset
        let maxX = max(-inset.left, scrollView.contentSize.width - scrollView.bounds.width + inset.right)
        let maxY = max(-inset.top, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
        return CGPoint(x: min(max(p.x, -inset.left), maxX), y: min(max(p.y, -inset.top), maxY))
    }

    func scrollViewDidScroll(_ sv: UIScrollView) {
        guard sv === scrollView else { return }
        if sv.isTracking { lastUserScroll = Date() }
        // While the zoom is being settled the position is half-way changed: leave pages alone.
        if !isBaking { applyZoomToNearbyPages() }
        positionSelectionMenu()
        guard !isBaking else { return }
        reportPage(force: false)
    }

    /// In horizontal view at normal zoom, a swipe lands on a whole page.
    func scrollViewWillEndDragging(_ sv: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset target: UnsafeMutablePointer<CGPoint>) {
        if sv === scrollView, !horizontal, snapPages, atFit, !pageOffsets.isEmpty {
            // Scrolls on freely; the page is settled once it stops (see settleSnap).
            let moved = sv.contentOffset.y - snapDragStart
            snapDirection = velocity.y != 0 ? (velocity.y > 0 ? 1 : -1) : (abs(moved) > 2 ? (moved > 0 ? 1 : -1) : 0)
            return
        }
        guard sv === scrollView, horizontal, abs(docZoom * sv.zoomScale - fitZoom) < 0.01 else { return }
        guard !pageOffsets.isEmpty else { return }
        let x = (target.pointee.x + sv.contentInset.left) / docZoom
        // Two Pages turns a pair at a time: only left pages are stops.
        let step = spreads ? 2 : 1
        let stops = Array(stride(from: 0, to: pageOffsets.count, by: step))
        let here = currentPage - currentPage % step
        var index = stops.min { abs(pageOffsets[$0] - x) < abs(pageOffsets[$1] - x) } ?? here
        if velocity.x > 0.2 { index = min(index, here + step) } else if velocity.x < -0.2 { index = max(index, here - step) }
        index = min(max(index, 0), stops.last ?? 0)
        // Past the last page lies the New Page card.
        let last = stops.last ?? 0
        if here == last, index == last, velocity.x > 0.2 {
            target.pointee.x = clamped(CGPoint(x: CGFloat.greatestFiniteMagnitude, y: 0)).x
            return
        }
        target.pointee.x = clamped(CGPoint(x: pageOffsets[index] * docZoom - sv.contentInset.left, y: 0)).x
    }

    /// Snap to Pages, going down: the page scrolls like normal, and once it comes to rest the
    /// nearest page slides to the middle of the screen. Leaning the way you scrolled, so even a
    /// gentle push of a fifth of a page moves on to the next one.
    private var snapDragStart: CGFloat = 0
    private var snapDirection: CGFloat = 0

    func scrollViewWillBeginDragging(_ sv: UIScrollView) {
        guard sv === scrollView else { return }
        snapDragStart = sv.contentOffset.y
        snapDirection = 0
    }

    func scrollViewDidEndDragging(_ sv: UIScrollView, willDecelerate decelerate: Bool) {
        if sv === scrollView, !decelerate { settleSnap() }
    }

    func scrollViewDidEndDecelerating(_ sv: UIScrollView) {
        if sv === scrollView { settleSnap() }
    }

    private func settleSnap() {
        guard !horizontal, snapPages, atFit, !pageViews.isEmpty, !pageOffsets.isEmpty,
              !scrollView.isTracking, !scrollView.isZooming else { return }
        let z = docZoom
        let h = scrollView.bounds.height
        func centred(_ i: Int) -> CGFloat {
            pageOffsets[i] * z + pageViews[i].unitSize.height * z / 2 - h / 2
        }
        let y = scrollView.contentOffset.y
        let stops = pageViews.indices.map(centred)
        // Past the last page lies the New Page card (the very end of the scroll).
        let end = clamped(CGPoint(x: 0, y: CGFloat.greatestFiniteMagnitude)).y
        var points = stops
        if end > stops[stops.count - 1] + 40 { points.append(end) }
        let lean: CGFloat = snapDirection > 0 ? 0.2 : (snapDirection < 0 ? 0.8 : 0.5)
        var goal = points[0]
        if y >= points[points.count - 1] {
            goal = points[points.count - 1]
        } else if y > points[0] {
            let k = (points.firstIndex { $0 > y } ?? 1) - 1
            let a = points[k], b = points[k + 1]
            goal = (y - a) / max(b - a, 1) > lean ? b : a
        }
        let target = clamped(CGPoint(x: scrollView.contentOffset.x, y: goal))
        guard abs(target.y - y) > 0.5 else { return }
        snapDirection = 0
        scrollView.setContentOffset(target, animated: true)
    }

    private func reportPage(force: Bool) {
        guard !pageViews.isEmpty else { return }
        let z = docZoom * scrollView.zoomScale
        let center = horizontal
            ? (scrollView.contentOffset.x + scrollView.bounds.width / 2) / z
            : (scrollView.contentOffset.y + scrollView.bounds.height / 2) / z
        var idx = 0
        for (i, o) in pageOffsets.enumerated() where o <= center { idx = i }
        idx = min(max(idx, 0), pageViews.count - 1)
        if force || idx != currentPage {
            currentPage = idx
            LastPages.set(idx, for: notebook.id)
            onPageChanged?(idx, pageViews.count)
        }
    }

    func scrollTo(page: Int, animated: Bool) {
        guard pageViews.indices.contains(page) else { return }
        // In Two Pages, a page is shown with its partner.
        let page = spreads ? page - page % 2 : page
        let start = pageOffsets.indices.contains(page) ? pageOffsets[page] : CGFloat(page) * pageStep
        var d = start * docZoom * scrollView.zoomScale
        if !horizontal, snapPages, atFit {
            // The page in the middle of the screen.
            d += (pageViews[page].unitSize.height * docZoom * scrollView.zoomScale - scrollView.bounds.height) / 2
        }
        let p = horizontal
            ? CGPoint(x: d - scrollView.contentInset.left, y: scrollView.contentOffset.y)
            : CGPoint(x: scrollView.contentOffset.x, y: d)
        scrollView.setContentOffset(clamped(p), animated: animated)
    }

    // MARK: Tools

    private var canvasEnabled = true

    /// Pages not put together yet aren't in these lists: they get everything as it is when they are.
    private var allInk: [InkCanvasView] { pageViews.filter(\.isBuilt).map(\.ink) + (zoomBox.map { [$0.ink] } ?? []) }
    override var allInkViews: [InkCanvasView] { allInk }

    override func layersChanged() {
        for pv in pageViews { pv.plainPaper = layers.hideBackground }
        clearThumbs()
        thumbTicker.bump()
    }

    /// Deleting a layer: its writing and objects go from every page (loaded or not).
    override func removeLayerContent(_ layer: UInt8) {
        saveAll()
        undo.removeAllActions()
        let nbId = notebook.id
        for pv in pageViews {
            if pv.isLoaded {
                var d = pv.ink.drawing
                let before = d.strokes.count
                d.strokes.removeAll { $0.layer == layer }
                if d.strokes.count != before {
                    pv.ink.clearSelection()
                    pv.ink.setDrawing(d)
                    store.saveDrawing(d, notebookId: nbId, pageId: pv.pageId)
                }
                if pv.model.items.contains(where: { ($0.layer ?? 0) == layer }) {
                    pv.model.items.removeAll { ($0.layer ?? 0) == layer }
                    pv.model.save()
                    pv.model.reloadLayers()
                }
            } else {
                var d = store.loadDrawing(notebookId: nbId, pageId: pv.pageId)
                let before = d.strokes.count
                d.strokes.removeAll { $0.layer == layer }
                if d.strokes.count != before { store.saveDrawing(d, notebookId: nbId, pageId: pv.pageId) }
                var items = store.loadElements(notebookId: nbId, pageId: pv.pageId)
                if items.contains(where: { ($0.layer ?? 0) == layer }) {
                    items.removeAll { ($0.layer ?? 0) == layer }
                    store.saveElements(items, notebookId: nbId, pageId: pv.pageId)
                }
            }
            thumbStale(pv.pageId)
        }
        if let box = zoomBox, let page = pageViews.first(where: { $0 === box.page }) { box.ink.setDrawing(page.ink.drawing) }
        thumbTicker.bump()
    }

    override func applyTool() {
        for ink in allInk { ink.tool = tool }
    }

    override func applyDrawingPolicy(fingerDraws: Bool) {
        for ink in allInk { ink.fingerDraws = fingerDraws }
    }

    override func applyCanvasEnabled(_ enabled: Bool) {
        canvasEnabled = enabled
        if isViewLoaded { endCard.view.isHidden = readOnly }
        // Switching the ink off lets taps reach the objects under it.
        for ink in allInk {
            ink.isUserInteractionEnabled = enabled
            if !enabled { ink.clearSelection() }
        }
    }

    override func objectLayers(at point: CGPoint) -> (under: ElementsLayer, over: ElementsLayer)? {
        let p = view.convert(point, to: contentView)
        let pv = pageViews.first { $0.frame.contains(p) } ?? (pageViews.indices.contains(currentPage) ? pageViews[currentPage] : nil)
        guard let pv else { return nil }
        return (pv.under, pv.over)
    }

    override var allObjectLayers: [ElementsLayer] { pageViews.filter(\.isBuilt).flatMap { [$0.under, $0.over] } }

    // MARK: Saving

    override func inkChanged(_ canvas: InkCanvasView, to drawing: InkDrawing) -> InkCanvasView {
        // Written in the zoom box: it lands on the page, and the page is what undo restores.
        if let box = zoomBox, canvas === box.ink {
            guard let pv = pageViews.first(where: { $0 === box.page }) else { return canvas }
            pv.ink.setDrawing(drawing)
            scheduleSave(pv)
            box.wrote(drawing)
            return pv.ink
        }
        guard let pv = pageViews.first(where: { $0.owns(canvas) }) else { return canvas }
        if !pv.isLoaded {
            // Undo on a page that was let go: bring the rest of it back, keeping the restored ink.
            loadPage(pv)
            pv.ink.setDrawing(drawing)
        }
        scheduleSave(pv)
        zoomBox?.pageChanged(pv)
        return canvas
    }

    private func scheduleSave(_ pv: PageView) {
        thumbStale(pv.pageId)
        dirty.insert(pv.pageId)
        saveTasks[pv.pageId]?.cancel()
        let pid = pv.pageId
        saveTasks[pid] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, let self else { return }
            self.save(pageId: pid)
        }
    }

    private func save(pageId: UUID) {
        guard dirty.contains(pageId), let pv = pageViews.first(where: { $0.pageId == pageId }) else { return }
        store.saveDrawing(pv.ink.drawing, notebookId: notebook.id, pageId: pageId)
        dirty.remove(pageId)
        saveTasks[pageId] = nil
        store.touch(notebook.id)
    }

    override func saveAll() {
        for (_, t) in saveTasks { t.cancel() }
        saveTasks.removeAll()
        for pid in dirty {
            if let pv = pageViews.first(where: { $0.pageId == pid }) {
                store.saveDrawing(pv.ink.drawing, notebookId: notebook.id, pageId: pid)
            }
        }
        if !dirty.isEmpty { store.touch(notebook.id) }
        dirty.removeAll()
    }

    // MARK: Pages

    func addPage(background: UIImage? = nil) {
        insertPages(count: 1, backgrounds: background.map { [$0] } ?? [])
    }

    /// Adds pages after the current one (imported pages get their image as the background).
    func insertPages(count: Int, backgrounds: [UIImage], at index: Int? = nil) {
        let nbId = notebook.id
        insertPages(count: max(count, backgrounds.count), at: index, formatted: backgrounds.isEmpty) { [store] i, pid in
            if i < backgrounds.count {
                store.saveBackground(backgrounds[i].scaledDown(maxSide: 2400), notebookId: nbId, pageId: pid)
            }
        }
    }

    /// Adds every page of a PDF after the current one, kept as the PDF itself.
    /// Returns how many pages were added (0 when it can't be read as a PDF).
    func insertPDF(_ url: URL) -> Int {
        let nbId = notebook.id
        guard let added = store.addPDFFile(url, notebookId: nbId) else { return 0 }
        insertPages(count: added.pages, at: nil, formatted: false) { [store] i, pid in
            store.savePDFRef(PDFPageRef(file: added.file, index: i), notebookId: nbId, pageId: pid)
            // The page keeps the PDF page's own size.
            store.usePDFSizes(notebookId: nbId, pageIds: [pid])
        }
        return added.pages
    }

    private func insertPages(count n: Int, at index: Int?, formatted: Bool, prepare: (Int, UUID) -> Void) {
        saveAll()
        guard n > 0 else { return }
        var at = max(0, min(index ?? currentPage + 1, pageViews.count))
        let first = at
        for i in 0..<n {
            guard let pid = store.insertPage(notebookId: notebook.id, at: at, formatted: formatted) else { break }
            prepare(i, pid)
            // The new page's size is in the notebook's page extents.
            if let fresh = store.notebook(notebook.id) { notebook = fresh }
            let pv = makePage(pid)
            pageViews.insert(pv, at: min(at, pageViews.count))
            at += 1
        }
        if let fresh = store.notebook(notebook.id) { notebook = fresh }
        // A bigger page (another page size) changes what "fit to screen" is.
        let newFit = computeFit()
        if abs(newFit - fitZoom) > 0.0001 {
            let wasFit = abs(docZoom - fitZoom) < 0.001 && abs(scrollView.zoomScale - 1) < 0.001
            fitZoom = newFit
            if wasFit { docZoom = fitZoom }
        }
        layoutPages()
        if let pv = pageViews.indices.contains(first) ? pageViews[first] : nil {
            // Slide the new page in.
            pv.alpha = 0
            pv.transform = CGAffineTransform(translationX: horizontal ? 40 : 0, y: horizontal ? 0 : 40)
            UIView.animate(withDuration: 0.4, delay: 0.05, options: [.curveEaseOut]) {
                pv.alpha = 1
                pv.transform = .identity
            }
        }
        scrollTo(page: first, animated: true)
        reportPage(force: true)
        onPageChanged?(currentPage, pageViews.count)
    }

    func duplicateCurrentPage() { duplicatePage(at: currentPage) }

    func duplicatePage(at index: Int) {
        saveAll()
        guard pageViews.indices.contains(index),
              let copy = store.duplicatePage(notebookId: notebook.id, pageId: pageViews[index].pageId) else { return }
        if let fresh = store.notebook(notebook.id) { notebook = fresh }
        let at = index + 1
        pageViews.insert(makePage(copy), at: min(at, pageViews.count))
        layoutPages()
        scrollTo(page: at, animated: true)
        reportPage(force: true)
        onPageChanged?(currentPage, pageViews.count)
    }

    func deleteCurrentPage() { deletePage(at: currentPage) }

    func deletePage(at index: Int) {
        let i = index
        guard pageViews.indices.contains(i) else { return }
        closeZoomBox()
        if pageViews.count == 1 {
            // Last page: just clear it.
            let pv = pageViews[0]
            loadPage(pv)
            pv.ink.clearSelection()
            pv.ink.setDrawing(InkDrawing())
            pv.model.items = []
            pv.model.save()
            pv.model.reloadLayers()
            dirty.insert(pv.pageId)
            saveAll()
            return
        }
        dropPage(at: i)
        finishRemoving(currentAfter: i)
    }

    private func dropPage(at i: Int) {
        let pv = pageViews.remove(at: i)
        saveTasks[pv.pageId]?.cancel()
        dirty.remove(pv.pageId)
        pv.removeFromSuperview()
        store.deletePage(notebookId: notebook.id, pageId: pv.pageId)
    }

    private func finishRemoving(currentAfter i: Int) {
        if let fresh = store.notebook(notebook.id) { notebook = fresh }
        undo.removeAllActions()
        onUndoChanged?(false, false)
        layoutPages()
        currentPage = max(0, min(i, pageViews.count - 1))
        scrollTo(page: currentPage, animated: false)
        reportPage(force: true)
        onPageChanged?(currentPage, pageViews.count)
    }

    /// Deletes several pages at once (all of them leaves one empty page).
    func deletePages(_ indices: [Int]) {
        let set = Set(indices.filter { pageViews.indices.contains($0) })
        guard !set.isEmpty else { return }
        closeZoomBox()
        if set.count >= pageViews.count {
            for i in stride(from: pageViews.count - 1, through: 1, by: -1) { dropPage(at: i) }
            finishRemoving(currentAfter: 0)
            deletePage(at: 0) // clears the one that's left
            return
        }
        for i in set.sorted(by: >) { dropPage(at: i) }
        finishRemoving(currentAfter: set.min() ?? 0)
    }

    /// Moves pages (kept in their order) so the first of them ends up at `position`,
    /// counted among the pages that aren't moving.
    func movePages(_ indices: [Int], to position: Int) {
        let set = Set(indices.filter { pageViews.indices.contains($0) })
        guard !set.isEmpty, set.count < pageViews.count || position == 0 else { return }
        closeZoomBox()
        saveAll()
        let keep = pageViews.indices.contains(currentPage) ? pageViews[currentPage].pageId : nil
        let moving = pageViews.indices.filter { set.contains($0) }.map { pageViews[$0] }
        var rest = pageViews.indices.filter { !set.contains($0) }.map { pageViews[$0] }
        rest.insert(contentsOf: moving, at: max(0, min(position, rest.count)))
        guard rest.map(\.pageId) != pageViews.map(\.pageId) else { return }
        pageViews = rest
        store.setPageOrder(notebookId: notebook.id, pages: pageViews.map(\.pageId))
        if let fresh = store.notebook(notebook.id) { notebook = fresh }
        layoutPages()
        if let keep, let idx = pageViews.firstIndex(where: { $0.pageId == keep }) { currentPage = idx }
        scrollTo(page: currentPage, animated: false)
        reportPage(force: true)
        onPageChanged?(currentPage, pageViews.count)
    }

    /// Pastes a copied page (possibly from another notebook) at `index`.
    func pastePage(from srcNb: UUID, pageId: UUID, at index: Int) {
        saveAll()
        let at = max(0, min(index, pageViews.count))
        guard let pid = store.copyPage(from: srcNb, pageId: pageId, into: notebook.id, at: at) else { return }
        if let fresh = store.notebook(notebook.id) { notebook = fresh }
        pageViews.insert(makePage(pid), at: at)
        layoutPages()
        scrollTo(page: at, animated: true)
        reportPage(force: true)
        onPageChanged?(currentPage, pageViews.count)
    }

    func pageId(at index: Int) -> UUID? { pageViews.indices.contains(index) ? pageViews[index].pageId : nil }

    /// Size of the current page in page units (including space already added).
    var currentPageSize: CGSize {
        pageViews.indices.contains(currentPage) ? pageViews[currentPage].unitSize : TemplateRenderer.pageSize
    }

    /// Add Space to Page: grows the current page (or every page) by `add`.
    func addSpace(_ add: PageExtent, allPages: Bool) {
        guard add != .zero else { return }
        let ids = allPages ? pageViews.map { $0.pageId } : (currentPageId.map { [$0] } ?? [])
        applySpace(add, ids: ids, undoable: true)
    }

    /// Grows (or, with negative values, shrinks back) the pages. Undo takes the space away again.
    private func applySpace(_ add: PageExtent, ids: [UUID], undoable: Bool) {
        closeZoomBox()
        saveAll()
        store.addSpace(notebookId: notebook.id, pageIds: ids, add: add)
        if let fresh = store.notebook(notebook.id) { notebook = fresh }
        let page = currentPage
        for (i, pv) in pageViews.enumerated() where ids.contains(pv.pageId) {
            saveTasks[pv.pageId]?.cancel()
            dirty.remove(pv.pageId)
            pv.removeFromSuperview()
            thumbStale(pv.pageId)
            pageViews[i] = makePage(pv.pageId)
        }
        // Earlier undo steps belong to the pages as they were; this change can be undone.
        undo.removeAllActions()
        if undoable {
            let back = PageExtent(top: -add.top, left: -add.left, bottom: -add.bottom, right: -add.right)
            undo.registerUndo(withTarget: self) { pages in
                // Run after the undo finishes, so the undo history can be cleared safely.
                DispatchQueue.main.async { pages.applySpace(back, ids: ids, undoable: false) }
            }
            undo.setActionName("Add Space")
        }
        onUndoChanged?(undo.canUndo, false)
        layoutPages()
        scrollTo(page: page, animated: false)
        reportPage(force: true)
    }

    func jump(to page: Int) {
        scrollTo(page: page, animated: true)
        currentPage = page
        onPageChanged?(page, pageViews.count)
    }

    func applyPaper(template: PageTemplate, paper: PaperColor) {
        clearThumbs()
        notebook.template = template
        notebook.paper = paper
        if var fresh = store.notebook(notebook.id) {
            fresh.template = template
            fresh.paper = paper
            store.updateNotebook(fresh)
        }
        for pv in pageViews {
            pv.template = template
            pv.paper = paper
        }
    }

    /// Line spacing, the size of new pages (pages already made keep theirs) and dark imported pages.
    func applyPageOptions(spacing: Double, format: PageFormat, darkPages: Bool) {
        clearThumbs()
        notebook.lineSpacing = abs(spacing - 1) < 0.001 ? nil : spacing
        notebook.pageFormat = format == .standard ? nil : format
        notebook.darkPages = darkPages ? true : nil
        if var fresh = store.notebook(notebook.id) {
            fresh.lineSpacing = notebook.lineSpacing
            fresh.pageFormat = notebook.pageFormat
            fresh.darkPages = notebook.darkPages
            store.updateNotebook(fresh)
        }
        for pv in pageViews {
            pv.spacing = notebook.spacing
            pv.dark = notebook.isDarkPages
        }
    }

    // MARK: Export & thumbnails

    /// Exports pages (all of them when `indices` is nil) as a PDF without holding up the screen.
    func exportPDF(title: String, indices: [Int]? = nil, progress: @escaping (Int, Int) -> Void,
                   done: @escaping (URL?) -> Void) {
        saveAll()
        store.flushInk()
        let list = (indices.map { Set($0).sorted() } ?? Array(pageViews.indices)).filter { pageViews.indices.contains($0) }
        guard !list.isEmpty else { done(nil); return }
        // Pages on screen are taken as they are; the rest are read from their files, one by one.
        enum Source { case ready(PageContent), file(UUID, PageExtent) }
        let sources: [Source] = list.map { i in
            let pv = pageViews[i]
            return pv.isLoaded ? .ready(pv.content) : .file(pv.pageId, pv.extent)
        }
        let store = self.store, nbId = notebook.id, spacing = notebook.spacing
        let look = layers.look, plain = layers.hideBackground
        let total = sources.count
        PDFExporter.exportInBackground(
            title: title, template: notebook.template, paper: notebook.paper, count: total,
            page: { i in
                var c: PageContent
                switch sources[i] {
                case .ready(let ready): c = ready
                case .file(let id, let extent):
                    c = PageContent(drawing: store.loadDrawingFromDisk(notebookId: nbId, pageId: id),
                                    elements: store.loadElements(notebookId: nbId, pageId: id),
                                    background: store.loadBackground(notebookId: nbId, pageId: id),
                                    extent: extent,
                                    pdf: store.loadPDF(notebookId: nbId, pageId: id),
                                    spacing: spacing)
                }
                // Only the layers you can see go into the PDF.
                c.look = look
                c.plainPaper = plain
                return c
            },
            imageLoader: imageLoader,
            progress: { n in progress(n, total) },
            done: done)
    }

    func pageContents() -> [PageContent] {
        saveAll()
        return pageViews.indices.map(content(at:))
    }

    /// Just these pages, in page order (exporting a selection or a range).
    func pageContents(_ indices: [Int]) -> [PageContent] {
        saveAll()
        return Set(indices).sorted().filter { pageViews.indices.contains($0) }.map(content(at:))
    }

    private var imageLoader: (String) -> UIImage? {
        let nbId = notebook.id
        let store = self.store
        return { name in store.loadImageAsset(name, notebookId: nbId) }
    }

    /// A box inside one page is drawn again from the page itself (PDF, photos, text and ink), so it
    /// stays sharp however far out the page is zoomed. A box across two pages is a plain screen picture.
    override func snapshot(windowRect: CGRect) -> UIImage? {
        let r = view.convert(windowRect, from: nil).intersection(view.bounds)
        guard r.width > 4, r.height > 4 else { return nil }
        let inContent = view.convert(r, to: contentView)
        let hits = pageViews.indices.filter { pageViews[$0].frame.intersects(inContent) }
        guard hits.count == 1, let i = hits.first else { return super.snapshot(windowRect: windowRect) }
        let pv = pageViews[i]
        let a = pv.under.unitPoint(view.convert(r.origin, to: pv.under))
        let b = pv.under.unitPoint(view.convert(CGPoint(x: r.maxX, y: r.maxY), to: pv.under))
        let unit = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            .intersection(CGRect(origin: .zero, size: pv.unitSize))
        guard !unit.isNull, unit.width > 1, unit.height > 1 else { return super.snapshot(windowRect: windowRect) }
        // About three pixels per screen point, at least as sharp as the page itself, at most 4000 px across.
        var s = max(r.width * 3 / unit.width, 3)
        s = min(s, 4000 / max(unit.width, unit.height))
        let content = content(at: i)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let size = CGSize(width: (unit.width * s).rounded(), height: (unit.height * s).rounded())
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let c = ctx.cgContext
            c.scaleBy(x: s, y: s)
            c.translateBy(x: -unit.minX, y: -unit.minY)
            PageRenderer.draw(content, template: notebook.template, paper: notebook.paper, in: c,
                              imageLoader: imageLoader, inkScale: s)
        }
    }

    /// The whole page (paper, objects and ink) as an image.
    func pageImage(_ index: Int, width: CGFloat) -> UIImage? {
        guard pageViews.indices.contains(index) else { return nil }
        return PageRenderer.image(content(at: index), template: notebook.template, paper: notebook.paper,
                                  width: width, imageLoader: imageLoader)
    }

    /// Sidebar pictures of the pages. Only the recent ones are kept (iOS also empties the cache
    /// when memory runs low), and they're drawn off the main thread, so a long notebook neither
    /// fills memory nor stutters while the pages panel scrolls.
    private final class Thumb {
        let image: UIImage
        var stale = false
        init(_ image: UIImage) { self.image = image }
    }
    private let thumbCache: NSCache<NSUUID, Thumb> = {
        let c = NSCache<NSUUID, Thumb>()
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()
    private var thumbJobs: Set<UUID> = []
    /// Bumped when a page changes, so a picture drawn from the page as it was is known to be old.
    private var thumbGen: [UUID: Int] = [:]
    private static let thumbQueue = DispatchQueue(label: "folio.thumbs", qos: .userInitiated)
    /// Ticks when new sidebar pictures are ready.
    let thumbTicker = ThumbTicker()

    /// Every page looks different now (new paper or line spacing).
    private func clearThumbs() {
        for pv in pageViews { thumbGen[pv.pageId, default: 0] += 1 }
        thumbCache.removeAllObjects()
    }

    /// The page changed: its picture is kept on show until the new one is drawn.
    private func thumbStale(_ id: UUID) {
        thumbCache.object(forKey: id as NSUUID)?.stale = true
        thumbGen[id, default: 0] += 1
    }

    /// The sidebar picture of a page, or nil while it's being drawn (the ticker ticks when it's ready).
    func thumbnail(of index: Int, width: CGFloat) -> UIImage? {
        guard pageViews.indices.contains(index) else { return nil }
        let id = pageViews[index].pageId
        let px = width * 2
        let hit = thumbCache.object(forKey: id as NSUUID)
        if let hit, !hit.stale, abs(hit.image.size.width - px) < 1 { return hit.image }
        if !thumbJobs.contains(id) {
            thumbJobs.insert(id)
            let gen = thumbGen[id, default: 0]
            let pv = pageViews[index]
            let loaded = pv.isLoaded ? pv.content : nil
            let read = reader(id, extent: pv.extent)
            let look = layers.look, plain = layers.hideBackground
            let template = notebook.template, paper = notebook.paper
            let loader = imageLoader
            Self.thumbQueue.async { [weak self] in
                var content = loaded ?? read()
                content.look = look
                content.plainPaper = plain
                let img = PageRenderer.image(content, template: template, paper: paper, width: px, imageLoader: loader)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.thumbJobs.remove(id)
                    let cost = Int(img.size.width * img.size.height * img.scale * img.scale * 4)
                    let thumb = Thumb(img)
                    thumb.stale = self.thumbGen[id, default: 0] != gen
                    self.thumbCache.setObject(thumb, forKey: id as NSUUID, cost: cost)
                    self.thumbTicker.bump()
                }
            }
        }
        return hit?.image
    }

    /// Text typed on each page (text boxes and stickies), for search.
    func pageText(_ index: Int) -> String {
        guard pageViews.indices.contains(index) else { return "" }
        return elements(at: index).compactMap { $0.text }.joined(separator: " ")
    }

    private func elements(at index: Int) -> [PageElement] {
        let pv = pageViews[index]
        return pv.isLoaded ? pv.model.items : store.loadElements(notebookId: notebook.id, pageId: pv.pageId)
    }

    func pageHasPhotos(_ index: Int) -> Bool {
        guard pageViews.indices.contains(index) else { return false }
        return pageViews[index].hasImport || elements(at: index).contains { $0.kind == .image }
    }

    // MARK: Zoom box

    var isZoomBoxOpen: Bool { zoomBox != nil }

    func toggleZoomBox() {
        if zoomBox != nil { closeZoomBox(); return }
        guard pageViews.indices.contains(currentPage) else { return }
        loadPage(pageViews[currentPage])
        let box = ZoomBox(owner: self, page: pageViews[currentPage])
        wireInk(box.ink)
        box.ink.isUserInteractionEnabled = canvasEnabled
        zoomBox = box
        view.insertSubview(box.panel, belowSubview: laser)
        box.layout(in: view.bounds)
        updateInsets()
        box.panel.transform = CGAffineTransform(translationX: 0, y: ZoomBox.panelHeight)
        box.panel.alpha = 0
        UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseOut]) {
            box.panel.transform = .identity
            box.panel.alpha = 1
        }
        revealZoomRect()
        onZoomBox?(true)
    }

    func closeZoomBox() {
        guard let box = zoomBox else { return }
        zoomBox = nil
        box.ink.clearSelection()
        onZoomBox?(false)
        box.frameView.removeFromSuperview()
        box.grip.removeFromSuperview()
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseIn], animations: {
            box.panel.transform = CGAffineTransform(translationX: 0, y: ZoomBox.panelHeight)
            box.panel.alpha = 0
        }) { _ in box.panel.removeFromSuperview() }
        updateInsets()
    }

    /// Scrolls so the zoom box's rectangle on the page is visible above the panel.
    func revealZoomRect() {
        guard let box = zoomBox else { return }
        let r = box.frameView.convert(box.frameView.bounds, to: scrollView)
        scrollView.scrollRectToVisible(r.insetBy(dx: -30, dy: -60), animated: true)
    }

}

/// Noteshelf-style Zoom Box: write large in a magnified strip at the bottom of the
/// screen; the ink lands at normal size inside the blue box on the page.
final class ZoomBox: NSObject {
    static let panelHeight: CGFloat = 250

    unowned let owner: PagesViewController
    let page: PageView
    let panel = UIView()
    let ink: InkCanvasView
    /// The page's lines (or imported background), shown behind the magnified ink.
    /// It also clips the ink to the writing area.
    private let paperClip = UIView()
    private let paperImage = UIImageView()
    /// Highlights in the box, under its ink, so text under them stays dark there too.
    private let marks = HighlightTileView()
    let frameView = UIView()
    /// Finger handle for moving the box (the box itself lets the pencil write through).
    let grip = UIView()
    /// The part of the page being written in, in page units.
    private(set) var region: CGRect
    private var zoom: CGFloat = 2.4
    private var strokeCount = 0

    init(owner: PagesViewController, page: PageView) {
        self.owner = owner
        self.page = page
        ink = InkCanvasView(size: page.unitSize)
        region = CGRect(x: 60, y: 120, width: 340, height: 100)
        super.init()

        panel.backgroundColor = Theme.panelColor
        panel.layer.cornerRadius = 22
        panel.layer.cornerCurve = .continuous
        panel.layer.shadowColor = UIColor.black.cgColor
        panel.layer.shadowOpacity = 0.25
        panel.layer.shadowRadius = 16

        paperClip.backgroundColor = page.paper.uiColor
        paperClip.layer.cornerRadius = 14
        paperClip.clipsToBounds = true
        paperImage.image = page.importedPaper(scale: 2.5) ?? Self.templateImage(page)
        paperImage.contentMode = .scaleToFill
        paperClip.addSubview(paperImage)
        paperClip.addSubview(marks)
        ink.darkSurface = page.ink.darkSurface || page.ink.darkPaper
        ink.highlights = marks
        ink.setDrawing(page.ink.drawing)
        strokeCount = page.ink.drawing.strokes.count
        paperClip.addSubview(ink)
        panel.addSubview(paperClip)

        let buttons: [(String, Selector)] = [("chevron.left", #selector(left)), ("chevron.right", #selector(right)),
                                            ("return", #selector(newLine)), ("xmark", #selector(close))]
        for (i, b) in buttons.enumerated() {
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: b.0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)), for: .normal)
            button.tintColor = .label
            button.backgroundColor = UIColor.label.withAlphaComponent(0.09)
            button.layer.cornerRadius = 22
            button.tag = 100 + i
            button.addTarget(self, action: b.1, for: .touchUpInside)
            panel.addSubview(button)
        }

        frameView.layer.borderColor = UIColor(red: 0.1, green: 0.62, blue: 0.86, alpha: 1).cgColor
        frameView.layer.borderWidth = 2
        frameView.layer.cornerRadius = 4
        frameView.backgroundColor = UIColor(red: 0.1, green: 0.62, blue: 0.86, alpha: 0.06)
        frameView.isUserInteractionEnabled = false
        page.addSubview(frameView)
        grip.backgroundColor = UIColor(red: 0.1, green: 0.62, blue: 0.86, alpha: 1)
        grip.layer.cornerRadius = 14
        grip.layer.borderColor = UIColor.white.cgColor
        grip.layer.borderWidth = 2
        let arrows = UIImageView(image: UIImage(systemName: "arrow.up.and.down.and.arrow.left.and.right",
                                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)))
        arrows.tintColor = .white
        arrows.frame = CGRect(x: 6, y: 6, width: 16, height: 16)
        arrows.contentMode = .center
        grip.addSubview(arrows)
        grip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragFrame(_:))))
        page.addSubview(grip)
    }

    func layout(in bounds: CGRect) {
        let w = min(bounds.width - 24, 1000)
        panel.frame = CGRect(x: (bounds.width - w) / 2, y: bounds.height - Self.panelHeight - 78,
                             width: w, height: Self.panelHeight)
        let canvasFrame = CGRect(x: 14, y: 14, width: w - 14 * 3 - 46, height: Self.panelHeight - 28)
        paperClip.frame = canvasFrame
        for i in 0..<4 {
            panel.viewWithTag(100 + i)?.frame = CGRect(x: w - 14 - 46, y: 14 + CGFloat(i) * 56, width: 46, height: 46)
        }
        // The box on the page has the same shape as the writing area.
        zoom = max(canvasFrame.width / 360, 1.2)
        region.size = CGSize(width: canvasFrame.width / zoom, height: canvasFrame.height / zoom)
        clampRegion()
        refreshFrame()
    }

    func refreshFrame() {
        let z = page.zoom
        frameView.frame = CGRect(x: region.minX * z, y: region.minY * z, width: region.width * z, height: region.height * z)
        grip.frame = CGRect(x: frameView.frame.minX - 14, y: frameView.frame.minY - 14, width: 28, height: 28)
        page.bringSubviewToFront(frameView)
        page.bringSubviewToFront(grip)
        let ps = page.unitSize
        ink.setSize(ps)
        ink.transform = CGAffineTransform(scaleX: zoom, y: zoom)
        ink.center = CGPoint(x: (ps.width / 2 - region.minX) * zoom, y: (ps.height / 2 - region.minY) * zoom)
        ink.syncHighlights()
        ink.zoomChanged()
        owner.positionSelectionMenu()
        paperImage.frame = CGRect(x: -region.minX * zoom, y: -region.minY * zoom, width: ps.width * zoom, height: ps.height * zoom)
    }

    private static func templateImage(_ page: PageView) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.5
        format.opaque = true
        return UIGraphicsImageRenderer(size: page.unitSize, format: format).image { ctx in
            TemplateRenderer.draw(template: page.template, paper: page.paper, in: ctx.cgContext, size: page.unitSize,
                                      spacing: page.spacing)
        }
    }

    private func clampRegion() {
        let ps = page.unitSize
        region.origin.x = min(max(region.minX, 0), ps.width - region.width)
        region.origin.y = min(max(region.minY, 0), ps.height - region.height)
    }

    private func move(to origin: CGPoint) {
        region.origin = origin
        clampRegion()
        UIView.animate(withDuration: 0.22) { self.refreshFrame() }
        owner.revealZoomRect()
    }

    @objc private func left() { move(to: CGPoint(x: region.minX - region.width * 0.8, y: region.minY)) }
    @objc private func right() {
        if region.maxX >= page.unitSize.width - 1 { newLine() } else {
            move(to: CGPoint(x: region.minX + region.width * 0.8, y: region.minY))
        }
    }
    @objc private func newLine() { move(to: CGPoint(x: 40, y: region.maxY + 4)) }
    @objc private func close() { owner.closeZoomBox() }

    @objc private func dragFrame(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: page)
        g.setTranslation(.zero, in: page)
        region.origin.x += t.x / page.zoom
        region.origin.y += t.y / page.zoom
        clampRegion()
        refreshFrame()
    }

    /// Something was written in the box (it is already on the page). A new stroke near
    /// the right edge moves the box on, like Noteshelf.
    func wrote(_ d: InkDrawing) {
        defer { strokeCount = d.strokes.count }
        guard d.strokes.count > strokeCount, let last = d.strokes.last else { return }
        if last.bounds.maxX > region.maxX - region.width * 0.16, last.bounds.minX > region.minX {
            ink.clearSelection()
            right()
        }
    }

    /// Writing straight on the page (or erasing there, or undo) shows up in the box too.
    func pageChanged(_ pv: PageView) {
        guard pv === page else { return }
        ink.setDrawing(page.ink.drawing)
        strokeCount = page.ink.drawing.strokes.count
    }
}

/// Decides which touches the double-tap-to-fit gesture may use, and lets it run alongside the rest.
private final class FitTapFilter: NSObject, UIGestureRecognizerDelegate {
    var allow: (UITouch) -> Bool = { _ in true }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool { allow(touch) }

    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

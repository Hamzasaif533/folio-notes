import SwiftUI

enum EditorTool: String, Codable {
    case pen, highlighter, eraser, lasso
    /// Draw roughly; the stroke snaps to a clean line, circle, rectangle, triangle…
    case shapes
    /// Tap the page to type. Also moves and resizes photos, stickies and stickers.
    case text
    /// A glowing pointer that fades away (for presenting).
    case laser
    /// Drag to cover writing with tape; tap tape to peek under it.
    case tape

    /// Tools that put ink on the page.
    var inks: Bool { self == .pen || self == .highlighter || self == .shapes }
    /// Tools that have a colour/size bar.
    var hasContextBar: Bool { self == .pen || self == .highlighter || self == .eraser || self == .shapes || self == .text || self == .tape }

    var symbol: String {
        switch self {
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .eraser: return "eraser"
        case .lasso: return "lasso"
        case .shapes: return "square.on.circle"
        case .text: return "textformat"
        case .laser: return "wand.and.rays"
        case .tape: return "bandage"
        }
    }
}

/// GoodNotes-style pen feel. All values 0…1.
struct InkFeel: Codable, Hashable {
    /// How pointed the start and end of each stroke are.
    var tipSharpness: Double = 0
    /// How much the line width follows how hard you press.
    var pressure: Double = 0.5
    /// 0 = round nib, 1 = flat, calligraphy-style nib.
    var tipFlatness: Double = 0
    /// Smooths out shaky lines.
    var stabilization: Double = 0

    static let standard = InkFeel()
    var isStandard: Bool { self == .standard }
}

/// Everything that can be put on the editor toolbar ("Customize Toolbar").
enum ToolbarItemKind: String, Codable, CaseIterable, Identifiable {
    case shapes, textBox, laser, tape, ruler, zoomBox, stickyNote, photo, camera, emoji, stickers
    case addPage, duplicatePage, bookmark, outline, readOnly, viewMode, search, allNotes
    case sharePDF, sharePNG, savePhoto
    case timer
    // Added in 1.12.
    case browser, calculator
    // Added in 1.20.
    case layers

    var id: String { rawValue }

    static let defaults: [ToolbarItemKind] = [.shapes, .textBox, .laser, .ruler, .browser, .calculator]

    var title: String {
        switch self {
        case .shapes: return "Shapes"
        case .textBox: return "Text Box"
        case .laser: return "Laser Pointer"
        case .tape: return "Tape"
        case .ruler: return "Ruler"
        case .zoomBox: return "Zoom Box"
        case .stickyNote: return "Sticky Note"
        case .photo: return "Photo"
        case .camera: return "Camera"
        case .emoji: return "Emojis"
        case .stickers: return "Stickers"
        case .addPage: return "Add Page"
        case .duplicatePage: return "Duplicate Page"
        case .bookmark: return "Bookmark"
        case .outline: return "Add to Outline"
        case .readOnly: return "Reading Mode"
        case .viewMode: return "View Mode"
        case .search: return "Search"
        case .allNotes: return "Recent Notebooks"
        case .sharePDF: return "Share Notebook as PDF"
        case .sharePNG: return "Share Page as PNG"
        case .savePhoto: return "Save Page as Photo"
        case .timer: return "Pomodoro Timer"
        case .browser: return "Browser"
        case .calculator: return "Calculator"
        case .layers: return "Layers"
        }
    }

    var symbol: String {
        switch self {
        case .shapes: return "square.on.circle"
        case .textBox: return "textformat"
        case .laser: return "wand.and.rays"
        case .tape: return "bandage"
        case .ruler: return "ruler"
        case .zoomBox: return "rectangle.and.text.magnifyingglass"
        case .stickyNote: return "note.text"
        case .photo: return "photo"
        case .camera: return "camera"
        case .emoji: return "face.smiling"
        case .stickers: return "seal"
        case .addPage: return "doc.badge.plus"
        case .duplicatePage: return "plus.square.on.square"
        case .bookmark: return "bookmark"
        case .outline: return "list.bullet.indent"
        case .readOnly: return "book"
        case .viewMode: return "rectangle.split.2x1"
        case .search: return "magnifyingglass"
        case .allNotes: return "clock.arrow.circlepath"
        case .sharePDF: return "doc.richtext"
        case .sharePNG: return "square.and.arrow.up"
        case .savePhoto: return "photo.badge.arrow.down"
        case .timer: return "timer"
        case .browser: return "safari"
        case .calculator: return "plus.forwardslash.minus"
        case .layers: return "square.3.layers.3d"
        }
    }

    var info: String {
        switch self {
        case .shapes: return "Draw a rough shape and it snaps into a clean line, circle, rectangle or triangle."
        case .textBox: return "Tap anywhere to type. Also lets you move and resize photos and stickies."
        case .laser: return "Point things out while presenting. The trail fades away."
        case .tape: return "Cover answers with tape, then tap the tape to peek underneath."
        case .ruler: return "Show the ruler to draw perfectly straight lines."
        case .zoomBox: return "Write big in a magnified box; it lands small on the page."
        case .stickyNote: return "Add a coloured sticky note you can type on."
        case .photo: return "Place a photo from your library on the page."
        case .camera: return "Take a photo and put it straight on the page."
        case .emoji: return "Drop an emoji onto the page."
        case .stickers: return "Add a sticker: stars, arrows, check marks and more."
        case .addPage: return "Add a new page after this one."
        case .duplicatePage: return "Make a copy of this page."
        case .bookmark: return "Bookmark this page so it's easy to find."
        case .outline: return "Name this page in the notebook's outline."
        case .readOnly: return "Lock the notebook so you can read without marking it."
        case .viewMode: return "Switch between scrolling pages down or across."
        case .search: return "Find pages by outline titles and typed text."
        case .allNotes: return "Jump to another notebook."
        case .sharePDF: return "Export the whole notebook as a PDF."
        case .sharePNG: return "Share this page as an image."
        case .savePhoto: return "Save this page to your Photos."
        case .timer: return "Focus in 25-minute sessions with short breaks in between."
        case .browser: return "Look something up in a small web browser that floats over your notes."
        case .calculator: return "A calculator, without leaving your notes."
        case .layers: return "Write on separate layers: show, hide, lock or fade each one, and hide the paper under your notes."
        }
    }

    /// Items that select a drawing tool rather than run an action.
    var tool: EditorTool? {
        switch self {
        case .shapes: return .shapes
        case .textBox: return .text
        case .laser: return .laser
        case .tape: return .tape
        default: return nil
        }
    }

    /// Only makes sense in a paged notebook (not the endless canvas).
    var pagedOnly: Bool {
        switch self {
        case .zoomBox, .addPage, .duplicatePage, .bookmark, .outline, .viewMode, .search, .sharePNG, .savePhoto:
            return true
        default: return false
        }
    }
}

enum InkKind: String, Codable, CaseIterable, Identifiable {
    case ballpoint, fountain, pencil, monoline, brush, crayon
    var id: String { rawValue }
    /// The pen types offered for the pen tool.
    static let penKinds: [InkKind] = [.fountain, .ballpoint]

    var title: String {
        switch self {
        case .ballpoint: return "Ball Pen"
        case .fountain: return "Fountain Pen"
        case .pencil: return "Pencil"
        case .monoline: return "Fineliner"
        case .brush: return "Brush Pen"
        case .crayon: return "Crayon"
        }
    }

    var subtitle: String {
        switch self {
        case .ballpoint: return "Smooth"
        case .fountain: return "Oval tip, bold when pressed"
        case .pencil: return "Textured"
        case .monoline: return "Even width"
        case .brush: return "Soft & wet"
        case .crayon: return "Waxy"
        }
    }

    var symbol: String {
        switch self {
        case .ballpoint: return "pencil.tip"
        case .fountain: return "pencil.tip.crop.circle"
        case .pencil: return "pencil"
        case .monoline: return "pencil.line"
        case .brush: return "paintbrush.pointed"
        case .crayon: return "scribble.variable"
        }
    }

    /// The Folio pen that draws this kind.
    var inkStyle: InkStyle {
        switch self {
        case .fountain: return .oval
        case .brush: return .brush
        default: return .ballpoint
        }
    }

    /// How each pen feels out of the box (sharpness, pressure, flatness, stabilization).
    var defaultFeel: InkFeel {
        switch self {
        case .fountain: return InkFeel(tipSharpness: 0.5, pressure: 0.5, tipFlatness: 0.5, stabilization: 0.15)
        default: return InkFeel(tipSharpness: 0.1, pressure: 0.25, tipFlatness: 0, stabilization: 0.05)
        }
    }

    var widthRange: ClosedRange<CGFloat> {
        switch self {
        case .ballpoint: return 0.5...20
        case .fountain: return 1...25
        case .pencil: return 1...16
        case .monoline: return 0.5...20
        case .brush: return 3...40
        case .crayon: return 4...40
        }
    }
}

struct PenPreset: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var kind: InkKind
    var colorHex: String
    var width: CGFloat
    var opacity: CGFloat = 1
    // Added in 1.3 (nil = standard feel).
    var feel: InkFeel? = nil

    var uiColor: UIColor { UIColor(hex: colorHex).withAlphaComponent(opacity) }
    /// The ink style this pen draws with.
    var inkStyle: InkStyle { kind.inkStyle }
    var inkFeel: InkFeel {
        get { feel ?? kind.defaultFeel }
        set { feel = newValue }
    }

    func sameLook(as other: PenPreset) -> Bool {
        kind == other.kind && colorHex == other.colorHex
            && abs(width - other.width) < 0.01 && abs(opacity - other.opacity) < 0.01
            && inkFeel == other.inkFeel
    }
}

enum EraserMode: String, Codable, CaseIterable, Identifiable {
    case stroke, pixel
    var id: String { rawValue }
    var title: String { self == .stroke ? "Whole Stroke" : "Precise" }
}

enum DrawingInput: String, Codable, CaseIterable, Identifiable {
    case auto, pencilOnly, anyInput
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "Automatic"
        case .pencilOnly: return "Apple Pencil Only"
        case .anyInput: return "Pencil and Finger"
        }
    }
}

/// The current tool and every pen setting, remembered between launches.
@MainActor
final class ToolState: ObservableObject {
    @Published var tool: EditorTool = .pen {
        didSet { if oldValue != .eraser && oldValue != tool { lastDrawingTool = oldValue } }
    }
    /// The tool to go back to after a Pencil double-tap switched to the eraser.
    private var lastDrawingTool: EditorTool = .pen
    @Published var pen: PenPreset { didSet { save() } }
    @Published var highlighter: PenPreset { didSet { save() } }
    /// The highlighter's tip: flat like a real chisel highlighter (default), or round.
    @Published var highlighterFlat: Bool = UserDefaults.standard.object(forKey: "folio.highlighterFlat") as? Bool ?? true {
        didSet { UserDefaults.standard.set(highlighterFlat, forKey: "folio.highlighterFlat") }
    }
    @Published var eraserMode: EraserMode { didSet { save() } }
    @Published var eraserWidth: CGFloat { didSet { save() } }
    @Published var favorites: [PenPreset] { didSet { save() } }
    @Published var recentColors: [String] { didSet { save() } }
    @Published var inputMode: DrawingInput { didSet { save() } }
    @Published var penQuickColors: [String] { didSet { save() } }
    @Published var penQuickSizes: [CGFloat] { didSet { save() } }
    @Published var highlighterQuickColors: [String] { didSet { save() } }
    @Published var highlighterQuickSizes: [CGFloat] { didSet { save() } }
    @Published var eraserQuickSizes: [CGFloat] { didSet { save() } }
    @Published var textColorHex: String { didSet { save() } }
    @Published var textSize: CGFloat { didSet { save() } }
    @Published var tapeColorHex: String { didSet { save() } }
    @Published var tapeWidth: CGFloat { didSet { save() } }
    @Published var tapeQuickSizes: [CGFloat] { didSet { save() } }
    @Published var toolbarItems: [ToolbarItemKind] { didSet { save() } }
    /// Each pen type remembers its own feel sliders.
    @Published var penFeels: [String: InkFeel] { didSet { save() } }
    /// Lifting the Pencil after erasing goes back to the tool used before.
    @Published var eraserReturns: Bool { didSet { save() } }
    @Published var rulerActive = false

    static let defaultPenColors = ["#D32F2F", "#1F3BB3", "#2E6B1F"]
    static let defaultPenSizes: [CGFloat] = [1.5, 3, 6]
    static let defaultHighlighterColors = ["#F7E14A", "#A3D977", "#FF9EC4"]
    static let defaultHighlighterSizes: [CGFloat] = [10, 18, 30]
    static let defaultEraserSizes: [CGFloat] = [10, 25, 50]
    static let defaultTapeSizes: [CGFloat] = [18, 30, 46]

    private struct Saved: Codable {
        var pen: PenPreset
        var highlighter: PenPreset
        var eraserMode: EraserMode
        var eraserWidth: CGFloat
        var favorites: [PenPreset]
        var recentColors: [String]
        var inputMode: DrawingInput
        // Added in 1.1 (optional so 1.0 settings still load).
        var penQuickColors: [String]?
        var penQuickSizes: [CGFloat]?
        var highlighterQuickColors: [String]?
        var highlighterQuickSizes: [CGFloat]?
        var eraserQuickSizes: [CGFloat]?
        // Added in 1.2.
        var palmMigrated: Bool?
        // Added in 1.3.
        var textColorHex: String?
        var textSize: CGFloat?
        var tapeColorHex: String?
        var tapeWidth: CGFloat?
        var toolbarItems: [String]?
        // Added in 1.5.
        var tapeQuickSizes: [CGFloat]?
        // Added in 1.7.
        var penFeels: [String: InkFeel]?
        // Added in 1.9 (was fountainV2 in 1.8): the fountain pen was reworked, so its old feel is dropped once.
        var fountainV4: Bool?
        var eraserReturns: Bool?
        // Added in 1.11: the fountain pen became an oval tip, so its old feel is dropped once more.
        var fountainV5: Bool?
        // Added in 1.12: Browser and Calculator were put on the toolbar once.
        var toolsV12: Bool?
    }

    private static let key = "folio.toolstate.v1"
    private var loading = true

    init() {
        var resetFountain = false
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let s = try? JSONDecoder().decode(Saved.self, from: data) {
            pen = s.pen
            highlighter = s.highlighter
            eraserMode = s.eraserMode
            eraserWidth = s.eraserWidth
            favorites = s.favorites
            recentColors = s.recentColors
            // 1.2: Apple Pencil only (palm rejection) is now the default.
            inputMode = (s.palmMigrated == nil && s.inputMode == .auto) ? .pencilOnly : s.inputMode
            penQuickColors = Self.three(s.penQuickColors, Self.defaultPenColors)
            penQuickSizes = Self.three(s.penQuickSizes, Self.defaultPenSizes)
            highlighterQuickColors = Self.three(s.highlighterQuickColors, Self.defaultHighlighterColors)
            highlighterQuickSizes = Self.three(s.highlighterQuickSizes, Self.defaultHighlighterSizes)
            eraserQuickSizes = Self.three(s.eraserQuickSizes, Self.defaultEraserSizes)
            textColorHex = s.textColorHex ?? "#1C1C1E"
            textSize = s.textSize ?? 22
            tapeColorHex = s.tapeColorHex ?? "#F2B8C6"
            tapeWidth = s.tapeWidth ?? 30
            tapeQuickSizes = Self.three(s.tapeQuickSizes, Self.defaultTapeSizes)
            penFeels = s.penFeels ?? [:]
            eraserReturns = s.eraserReturns ?? true
            resetFountain = s.fountainV5 == nil
            toolbarItems = s.toolbarItems.map { $0.compactMap(ToolbarItemKind.init(rawValue:)) } ?? ToolbarItemKind.defaults
            if s.toolsV12 == nil {
                for k in [ToolbarItemKind.browser, .calculator] where !toolbarItems.contains(k) { toolbarItems.append(k) }
            }
        } else {
            textColorHex = "#1C1C1E"
            textSize = 22
            tapeColorHex = "#F2B8C6"
            tapeWidth = 30
            toolbarItems = ToolbarItemKind.defaults
            tapeQuickSizes = Self.defaultTapeSizes
            penFeels = [:]
            eraserReturns = true
            penQuickColors = Self.defaultPenColors
            penQuickSizes = Self.defaultPenSizes
            highlighterQuickColors = Self.defaultHighlighterColors
            highlighterQuickSizes = Self.defaultHighlighterSizes
            eraserQuickSizes = Self.defaultEraserSizes
            pen = PenPreset(kind: .ballpoint, colorHex: "#000000", width: 3)
            highlighter = PenPreset(kind: .monoline, colorHex: "#F7E14A", width: 18, opacity: 1)
            eraserMode = .stroke
            eraserWidth = 20
            favorites = [
                PenPreset(kind: .ballpoint, colorHex: "#000000", width: 3),
                PenPreset(kind: .ballpoint, colorHex: "#2F6FDE", width: 3),
                PenPreset(kind: .ballpoint, colorHex: "#E53935", width: 3),
                PenPreset(kind: .fountain, colorHex: "#1E7F4F", width: 5)
            ]
            recentColors = []
            inputMode = .pencilOnly
        }
        if resetFountain {
            penFeels["fountain"] = nil
            if pen.kind == .fountain || pen.kind == .brush { pen.feel = nil }
            for i in favorites.indices where favorites[i].kind == .fountain { favorites[i].feel = nil }
        }
        if !InkKind.penKinds.contains(pen.kind) { pen.kind = pen.kind == .brush ? .fountain : .ballpoint }
        loading = false
        save()
    }

    private func save() {
        guard !loading else { return }
        let s = Saved(pen: pen, highlighter: highlighter, eraserMode: eraserMode,
                      eraserWidth: eraserWidth, favorites: favorites,
                      recentColors: recentColors, inputMode: inputMode,
                      penQuickColors: penQuickColors, penQuickSizes: penQuickSizes,
                      highlighterQuickColors: highlighterQuickColors,
                      highlighterQuickSizes: highlighterQuickSizes,
                      eraserQuickSizes: eraserQuickSizes,
                      palmMigrated: true,
                      textColorHex: textColorHex, textSize: textSize,
                      tapeColorHex: tapeColorHex, tapeWidth: tapeWidth,
                      toolbarItems: toolbarItems.map { $0.rawValue },
                      tapeQuickSizes: tapeQuickSizes, penFeels: penFeels, fountainV4: true, eraserReturns: eraserReturns,
                      fountainV5: true, toolsV12: true)
        if let data = try? JSONEncoder().encode(s) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    var inkTool: InkTool {
        switch tool {
        case .pen:
            return .pen(InkPen(style: pen.inkStyle, colorHex: pen.colorHex, width: pen.width, opacity: pen.opacity,
                               feel: pen.inkFeel))
        case .highlighter:
            return .pen(InkPen(style: highlighterFlat ? .flatHighlighter : .highlighter,
                               colorHex: highlighter.colorHex, width: highlighter.width,
                               opacity: highlighter.opacity))
        case .eraser:
            return .eraser(precise: eraserMode != .stroke, width: eraserWidth)
        case .lasso:
            return .lasso
        case .shapes:
            return .pen(InkPen(style: .ballpoint, colorHex: pen.colorHex, width: pen.width, opacity: pen.opacity, shapes: true))
        case .text, .laser, .tape:
            // These don't draw ink; the ink layer is switched off while they're active.
            return .none
        }
    }

    /// Switch pen type, keeping each type's own feel and a size that suits it.
    func choosePen(_ kind: InkKind) {
        guard kind != pen.kind else { return }
        penFeels[pen.kind.rawValue] = pen.inkFeel
        var p = pen
        p.kind = kind
        p.feel = penFeels[kind.rawValue]
        p.width = min(max(p.width, kind.widthRange.lowerBound), kind.widthRange.upperBound)
        pen = p
    }

    private static func three<T>(_ saved: [T]?, _ fallback: [T]) -> [T] {
        guard let saved, !saved.isEmpty else { return fallback }
        return saved
    }

    func noteRecent(_ hex: String) {
        var list = recentColors.filter { $0 != hex }
        list.insert(hex, at: 0)
        recentColors = Array(list.prefix(8))
    }

    func addFavorite(_ preset: PenPreset) {
        guard !favorites.contains(where: { $0.sameLook(as: preset) }) else { return }
        var p = preset
        p.id = UUID()
        favorites.append(p)
    }

    func removeFavorite(_ id: UUID) {
        favorites.removeAll { $0.id == id }
    }

    /// Apple Pencil double-tap: switch to the eraser, or back to the previous tool.
    /// After an eraser stroke: back to the pen (or whatever was in use before).
    func leaveEraser() {
        guard tool == .eraser, eraserReturns else { return }
        tool = lastDrawingTool
    }

    func toggleEraser() {
        tool = tool == .eraser ? lastDrawingTool : .eraser
    }

    var toolTitle: String {
        switch tool {
        case .pen: return pen.kind.title
        case .highlighter: return "Highlighter"
        case .eraser: return "Eraser"
        case .lasso: return "Lasso"
        case .shapes: return "Shapes"
        case .text: return "Text Box"
        case .laser: return "Laser Pointer"
        case .tape: return "Tape"
        }
    }

    /// The toolbar symbol for the current tool (pen shows its pen type).
    var toolSymbol: String { tool == .pen ? pen.kind.symbol : tool.symbol }

    func selectFavorite(_ preset: PenPreset) {
        pen = preset
        tool = .pen
    }
}

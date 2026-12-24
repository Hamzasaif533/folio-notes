import UIKit

/// One square of ink at one level of detail. Each level has twice the detail of the one before,
/// so a tile always covers exactly four tiles of the next level.
struct TileKey: Hashable {
    let level: Int
    let x: Int
    let y: Int

    var parent: TileKey { TileKey(level: level - 1, x: x >> 1, y: y >> 1) }
    var children: [TileKey] {
        [TileKey(level: level + 1, x: x * 2, y: y * 2), TileKey(level: level + 1, x: x * 2 + 1, y: y * 2),
         TileKey(level: level + 1, x: x * 2, y: y * 2 + 1), TileKey(level: level + 1, x: x * 2 + 1, y: y * 2 + 1)]
    }

    /// The tile's side in page units.
    static func side(_ level: Int) -> CGFloat { InkTileSheet.pixels / pow(2, CGFloat(level)) }

    var rect: CGRect {
        let s = Self.side(level)
        return CGRect(x: CGFloat(x) * s, y: CGFloat(y) * s, width: s, height: s)
    }
}

/// Draws a page's (or the canvas's) ink in tiles, off the main thread.
///
/// iPadOS's own tiled layer throws a tile away before its replacement is ready, so ink could blink
/// while zooming out. Here whatever is on screen stays until the new tile is finished: a tile that
/// isn't ready is stood in for by finer tiles, or by a coarser one, and the change is made in one go.
final class InkTileSheet {
    static let pixels: CGFloat = 512
    /// A pixel of the neighbouring tile all round, so no seams show between tiles.
    private static let gutter: CGFloat = 1
    private static let rootLevel = -3
    private static let maxLevel = 5

    private struct Tile {
        /// Nil when there's no ink in this square.
        var image: CGImage?
        /// The content revision it was drawn from (-1: not drawn yet).
        var drawn = -1
        /// The last content revision that changed something in this square.
        var wanted: Int
        var used = 0
        var ready: Bool { drawn >= 0 }
        var fresh: Bool { drawn >= 0 && drawn >= wanted }
    }

    private struct Shown {
        let layer: CALayer
        var source: TileKey
        var drawn: Int
    }

    private struct Result {
        let key: TileKey
        let epoch: Int
        let revision: Int
        let image: CGImage?
    }

    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "folio.ink.tiles"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = max(2, min(ProcessInfo.processInfo.activeProcessorCount - 1, 6))
        return q
    }()

    /// Holds the tiles, in page units. The owner scales it.
    let root = CALayer()
    /// Which strokes it draws. Set it before the content.
    var part: InkRenderer.Part
    /// The coarse level that is always kept ready for the whole page, to stand in for missing tiles.
    var baseLevel = 0

    /// Highlights are blended with what's under them (nil: drawn normally).
    var blend: String? {
        didSet {
            guard blend != oldValue else { return }
            for s in shown.values { s.layer.compositingFilter = blend }
        }
    }

    private var bounds: CGRect = .zero
    private var strokes: [InkStroke] = []
    private var hidden: Set<UUID> = []
    private var dark = false
    private var revision = 0
    private var epoch = 0

    private var tiles: [TileKey: Tile] = [:]
    private var busy: Set<TileKey> = []
    private var shown: [TileKey: Shown] = [:]
    private var occupiedBase: Set<TileKey> = []
    private var occupiedAt: (revision: Int, level: Int) = (-1, 0)

    // The part of the page being looked at, rounded out to whole tiles.
    private var visible: CGRect = .null
    private var centre: CGPoint = .zero
    private var target = 0
    // Where you were just before (kept for a moment, so an animated zoom has something to leave from).
    private var previous: CGRect = .null
    private var previousLevel = 0
    private var changedAt: CFTimeInterval = 0
    private var settling = false
    private var clock = 0

    private var waiters: [(rect: CGRect, revision: Int, done: () -> Void)] = []

    private let resultLock = NSLock()
    private var results: [Result] = []

    /// Squares on screen that had nothing at all to show at the last update (used by the tests).
    private(set) var gaps = 0

    init(part: InkRenderer.Part) {
        self.part = part
        root.anchorPoint = .zero
        root.actions = ["position": NSNull(), "bounds": NSNull(), "sublayers": NSNull()]
        NotificationCenter.default.addObserver(self, selector: #selector(memoryLow),
                                               name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    // MARK: Content

    /// The ink to draw. Call `invalidate` for where it changed.
    func setContent(_ s: [InkStroke], hidden h: Set<UUID>, dark d: Bool) {
        revision += 1
        strokes = s
        hidden = h
        dark = d
        if s.isEmpty { clear() }
    }

    func setBounds(_ b: CGRect) {
        guard b != bounds else { return }
        let old = bounds
        bounds = b
        root.bounds = b
        root.position = b.origin
        // Ink is cut off at the page's edge, so only the squares on the old edge change.
        revision += 1
        for (k, t) in tiles where !old.contains(k.rect) {
            var t = t
            t.wanted = revision
            tiles[k] = t
        }
        refresh()
    }

    /// Redraw the ink in `r` (everything when nil). What's there now stays until the new ink is ready.
    func invalidate(_ r: CGRect? = nil) {
        guard !tiles.isEmpty else { refresh(); return }
        let onScreen = Set(shown.values.map(\.source))
        for (k, t) in tiles {
            if let r, !k.rect.insetBy(dx: -1, dy: -1).intersects(r) { continue }
            let inUse = onScreen.contains(k) || busy.contains(k) || k.level == keptLevel
                || (k.level == target && Self.overlap(k.rect, visible))
            if !inUse {
                tiles[k] = nil
            } else {
                var t = t
                t.wanted = revision
                tiles[k] = t
            }
        }
        refresh()
    }

    private func clear() {
        epoch += 1
        tiles = [:]
        busy = []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for s in shown.values { s.layer.removeFromSuperlayer() }
        shown = [:]
        let w = waiters
        waiters = []
        for x in w { x.done() }
        CATransaction.commit()
    }

    /// Calls `done` in the same frame that the ink in `r`, as it is now, comes on screen.
    func whenDrawn(_ r: CGRect, _ done: @escaping () -> Void) {
        guard !strokes.isEmpty, !visible.isNull, visible.intersects(r) else { done(); return }
        var called = false
        let once = { if !called { called = true; done() } }
        waiters.append((r, revision, once))
        // Never wait forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: once)
        refresh()
    }

    // MARK: Viewport

    /// `area` is what's on screen, in page units; `scale` is screen pixels per page unit.
    func look(at area: CGRect, scale: CGFloat) {
        guard scale > 0 else { return }
        let level = min(max(Int((log2(scale) - 0.15).rounded(.up)), Self.rootLevel), Self.maxLevel)
        let seen = area.intersection(bounds)
        var v = CGRect.null
        if !seen.isNull, seen.width > 0, seen.height > 0 {
            let more = area.insetBy(dx: -area.width * 0.15, dy: -area.height * 0.15).intersection(bounds)
            v = Self.aligned(more, level)
            centre = CGPoint(x: seen.midX, y: seen.midY)
        }
        guard v != visible || level != target else { return }
        let now = CACurrentMediaTime()
        if now - changedAt > 0.1 {
            previous = visible
            previousLevel = target
        }
        changedAt = now
        visible = v
        target = level
        refresh()
        settleLater()
    }

    private static func aligned(_ r: CGRect, _ level: Int) -> CGRect {
        let s = TileKey.side(level)
        let x0 = (r.minX / s).rounded(.down) * s, y0 = (r.minY / s).rounded(.down) * s
        let x1 = (r.maxX / s).rounded(.up) * s, y1 = (r.maxY / s).rounded(.up) * s
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    private static func keys(_ r: CGRect, _ level: Int) -> [TileKey] {
        guard !r.isNull, r.width > 0, r.height > 0 else { return [] }
        let s = TileKey.side(level)
        // A hair inside the edges, so a rectangle ending on a tile's edge doesn't take in the next one.
        let x0 = Int((r.minX / s + 0.0001).rounded(.down)), x1 = Int((r.maxX / s - 0.0001).rounded(.down))
        let y0 = Int((r.minY / s + 0.0001).rounded(.down)), y1 = Int((r.maxY / s - 0.0001).rounded(.down))
        guard x1 >= x0, y1 >= y0 else { return [] }
        var out: [TileKey] = []
        out.reserveCapacity((x1 - x0 + 1) * (y1 - y0 + 1))
        for y in y0...y1 { for x in x0...x1 { out.append(TileKey(level: level, x: x, y: y)) } }
        return out
    }

    /// Once the view has been still for a moment, lets go of what's no longer needed.
    private func settleLater() {
        guard !settling else { return }
        settling = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
            guard let self else { return }
            self.settling = false
            if CACurrentMediaTime() - self.changedAt < 0.7 {
                self.settleLater()
            } else {
                self.previous = .null
                self.refresh()
                self.purge(spare: Power.saverOn ? 8 : 32)
            }
        }
    }

    // MARK: Showing

    private var keptLevel: Int { min(baseLevel, target) }

    /// Works out what to show now, shows it in one step, and draws what's missing.
    private func refresh() {
        clock += 1
        var pieces: [TileKey: TileKey] = [:]
        gaps = 0
        if !strokes.isEmpty {
            let area = visible.union(previous)
            for k in Self.keys(area, Self.rootLevel) { cover(k, nil, &pieces) }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (k, s) in shown where pieces[k] == nil {
            s.layer.removeFromSuperlayer()
            shown[k] = nil
        }
        for (k, source) in pieces {
            guard let t = tiles[source], let image = t.image else { continue }
            if var s = shown[k] {
                guard s.source != source || s.drawn != t.drawn else { continue }
                s.layer.contents = image
                s.layer.contentsRect = Self.crop(k, in: source)
                s.source = source
                s.drawn = t.drawn
                shown[k] = s
            } else {
                let l = CALayer()
                l.frame = k.rect
                l.contents = image
                l.contentsRect = Self.crop(k, in: source)
                l.compositingFilter = blend
                root.addSublayer(l)
                shown[k] = Shown(layer: l, source: source, drawn: t.drawn)
            }
        }
        finishWaiting()
        CATransaction.commit()
        drawMissing()
        if tiles.count > 600 { purge(spare: 32) }
    }

    private func cover(_ k: TileKey, _ fallback: TileKey?, _ out: inout [TileKey: TileKey]) {
        let r = k.rect
        let looking = Self.overlap(r, visible)
        let leaving = Self.overlap(r, previous)
        guard looking || leaving, Self.overlap(r, bounds) else { return }
        let own = tiles[k]
        let best = own?.ready == true ? k : fallback
        if k.level < (looking ? target : min(previousLevel, Self.maxLevel)) {
            for c in k.children { cover(c, best, &out) }
            return
        }
        if own?.fresh == true { put(k, k, &out); return }
        // Not ready, or out of date: finer tiles from before show it best.
        if finer(k, best, own?.ready == true, 3, &out) { return }
        if let best { put(k, best, &out) } else if looking { gaps += 1 }
    }

    /// Covers `k` with finer tiles, filling in from `fallback` where there are none. False if there are none at all.
    private func finer(_ k: TileKey, _ fallback: TileKey?, _ onlyFresh: Bool, _ depth: Int,
                       _ out: inout [TileKey: TileKey]) -> Bool {
        guard depth > 0, k.level < Self.maxLevel else { return false }
        var missing: [TileKey] = []
        var any = false
        for c in k.children {
            if let t = tiles[c], onlyFresh ? t.fresh : t.ready {
                put(c, c, &out)
                any = true
            } else if finer(c, fallback, onlyFresh, depth - 1, &out) {
                any = true
            } else {
                missing.append(c)
            }
        }
        guard any else { return false }
        for c in missing where Self.overlap(c.rect, bounds) {
            if let fallback { put(c, fallback, &out) } else if Self.overlap(c.rect, visible) { gaps += 1 }
        }
        return true
    }

    private func put(_ k: TileKey, _ source: TileKey, _ out: inout [TileKey: TileKey]) {
        tiles[source]?.used = clock
        if tiles[source]?.image != nil { out[k] = source }
    }

    /// Overlapping by more than a shared edge.
    private static func overlap(_ a: CGRect, _ b: CGRect) -> Bool {
        guard !a.isNull, !b.isNull else { return false }
        return a.minX < b.maxX - 0.001 && b.minX < a.maxX - 0.001 && a.minY < b.maxY - 0.001 && b.minY < a.maxY - 0.001
    }

    /// Which part of `source`'s picture shows tile `k`.
    private static func crop(_ k: TileKey, in source: TileKey) -> CGRect {
        let a = k.rect, b = source.rect
        let full = pixels + gutter * 2
        let inner = pixels / full, edge = gutter / full
        return CGRect(x: edge + (a.minX - b.minX) / b.width * inner, y: edge + (a.minY - b.minY) / b.height * inner,
                      width: a.width / b.width * inner, height: a.height / b.height * inner)
    }

    private func finishWaiting() {
        guard !waiters.isEmpty else { return }
        let all = waiters
        waiters = []
        for w in all {
            let ready = Self.keys(w.rect.intersection(visible), target).allSatisfy {
                (tiles[$0]?.drawn ?? -1) >= w.revision
            }
            if ready { w.done() } else { waiters.append(w) }
        }
    }

    // MARK: Drawing

    private func drawMissing() {
        guard !strokes.isEmpty else { return }
        let room = 6 - busy.count
        guard room > 0 else { return }
        var want = Self.keys(visible, target).filter { !busy.contains($0) && tiles[$0]?.fresh != true }
        if want.count > 1 {
            let c = centre
            func far(_ k: TileKey) -> CGFloat { let r = k.rect; return hypot(r.midX - c.x, r.midY - c.y) }
            want.sort { far($0) < far($1) }
        }
        if want.count < room {
            // The coarse stand-ins, only where there's ink.
            let level = keptLevel
            if occupiedAt != (revision, level) {
                occupiedAt = (revision, level)
                occupiedBase = []
                for s in strokes { occupiedBase.formUnion(Self.keys(s.bounds.insetBy(dx: -1, dy: -1).intersection(bounds), level)) }
            }
            let taken = Set(want)
            for k in occupiedBase where !busy.contains(k) && !taken.contains(k) && tiles[k]?.fresh != true {
                want.append(k)
                if want.count >= room { break }
            }
        }
        for k in want.prefix(room) { draw(k) }
    }

    private func draw(_ k: TileKey) {
        busy.insert(k)
        if tiles[k] == nil { tiles[k] = Tile(image: nil, wanted: 0, used: clock) }
        let s = strokes, h = hidden, d = dark, b = bounds, rev = revision, e = epoch
        let what = part
        Self.queue.addOperation { [weak self] in
            let image = Self.picture(k, strokes: s, hidden: h, dark: d, part: what, bounds: b)
            self?.finished(Result(key: k, epoch: e, revision: rev, image: image))
        }
    }

    private static func picture(_ k: TileKey, strokes: [InkStroke], hidden: Set<UUID>, dark: Bool,
                                part: InkRenderer.Part, bounds: CGRect) -> CGImage? {
        let scale = pixels / TileKey.side(k.level)
        let r = k.rect.insetBy(dx: -gutter / scale, dy: -gutter / scale)
        let inside = strokes.filter { s in
            guard r.intersects(s.bounds), !hidden.contains(s.id) else { return false }
            switch part {
            case .all: return true
            case .pens: return !s.style.isHighlighter
            case .highlights: return s.style.isHighlighter
            }
        }
        guard !inside.isEmpty else { return nil }
        let px = Int(pixels + gutter * 2)
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: info) else { return nil }
        // Page units, y going down.
        ctx.translateBy(x: 0, y: CGFloat(px))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -r.minX, y: -r.minY)
        ctx.clip(to: bounds)
        InkRenderer.draw(inside, in: ctx, rect: r, dark: dark, part: part)
        return ctx.makeImage()
    }

    /// Finished tiles are taken in together, so many at once cost one update.
    private func finished(_ r: Result) {
        resultLock.lock()
        results.append(r)
        let first = results.count == 1
        resultLock.unlock()
        guard first else { return }
        DispatchQueue.main.async { [weak self] in self?.takeResults() }
    }

    private func takeResults() {
        resultLock.lock()
        let list = results
        results = []
        resultLock.unlock()
        for r in list where r.epoch == epoch {
            busy.remove(r.key)
            guard var t = tiles[r.key] else { continue }
            t.image = r.image
            t.drawn = r.revision
            tiles[r.key] = t
        }
        refresh()
    }

    // MARK: Memory

    private func purge(spare: Int) {
        let onScreen = Set(shown.values.map(\.source))
        let kept = keptLevel
        var extra: [(TileKey, Int)] = []
        for (k, t) in tiles {
            if busy.contains(k) || onScreen.contains(k) || k.level == kept { continue }
            if k.level == target && Self.overlap(k.rect, visible) { continue }
            extra.append((k, t.used))
        }
        guard extra.count > spare else { return }
        extra.sort { $0.1 > $1.1 }
        for (k, _) in extra.dropFirst(spare) { tiles[k] = nil }
    }

    @objc private func memoryLow() { purge(spare: 0) }

    /// Everything on screen is drawn from the ink as it is now (used by the tests).
    var isUpToDate: Bool {
        strokes.isEmpty || (busy.isEmpty && Self.keys(visible, target).allSatisfy { tiles[$0]?.fresh == true })
    }
    var tileCount: Int { tiles.values.filter { $0.image != nil }.count }
}

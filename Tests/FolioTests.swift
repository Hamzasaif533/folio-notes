import XCTest
@testable import Folio

@MainActor
final class FolioTests: XCTestCase {
    private func wait(upTo seconds: TimeInterval, for ok: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !ok(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    private func line(_ a: CGPoint, _ b: CGPoint, style: InkStyle = .ballpoint) -> InkStroke {
        let pts = (0...20).map { i -> InkPoint in
            let t = CGFloat(i) / 20
            return InkPoint(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), w: 3)
        }
        return InkStroke(style: style, color: InkColor(hex: "#000000"), points: pts)
    }

    private func page(_ size: CGSize, style: InkStyle = .ballpoint) -> [InkStroke] {
        stride(from: 10, to: size.height - 10, by: 14).flatMap { y in
            stride(from: 10, to: size.width - 60, by: 60).map { x in
                line(CGPoint(x: x, y: y), CGPoint(x: x + 50, y: y + 6), style: style)
            }
        }
    }

    // MARK: Ink

    /// A full page, zoomed far in and then out in steps: there must always be ink to show.
    func testInkStaysWhileZoomingOut() {
        let size = CGSize(width: 768, height: 1024)
        let sheet = InkTileSheet(part: .all)
        sheet.setBounds(CGRect(origin: .zero, size: size))
        sheet.setContent(page(size), hidden: [], dark: false)
        let centre = CGPoint(x: 380, y: 500)
        func look(_ zoom: CGFloat) {
            let w = 1024 / zoom, h = 1366 / zoom
            sheet.look(at: CGRect(x: centre.x - w / 2, y: centre.y - h / 2, width: w, height: h), scale: zoom * 2)
        }
        look(1)
        wait(upTo: 10) { sheet.isUpToDate }
        XCTAssertTrue(sheet.isUpToDate)
        XCTAssertEqual(sheet.gaps, 0)
        for _ in 0..<3 {
            var z: CGFloat = 1
            while z < 6 { look(z); XCTAssertEqual(sheet.gaps, 0, "zooming in at \(z)"); RunLoop.main.run(until: Date().addingTimeInterval(0.008)); z *= 1.12 }
            wait(upTo: 10) { sheet.isUpToDate }
            // Out faster than new tiles can be drawn.
            while z > 0.4 { look(z); XCTAssertEqual(sheet.gaps, 0, "zooming out at \(z)"); RunLoop.main.run(until: Date().addingTimeInterval(0.004)); z /= 1.2 }
            wait(upTo: 10) { sheet.isUpToDate }
            XCTAssertEqual(sheet.gaps, 0)
        }
        // Still there after what isn't needed was let go.
        RunLoop.main.run(until: Date().addingTimeInterval(1.6))
        look(0.5)
        XCTAssertEqual(sheet.gaps, 0)
        XCTAssertFalse((sheet.root.sublayers ?? []).isEmpty)
    }

    /// Writing more must not take away the ink that's already there.
    func testInkStaysWhileWriting() {
        let size = CGSize(width: 768, height: 1024)
        let sheet = InkTileSheet(part: .all)
        sheet.setBounds(CGRect(origin: .zero, size: size))
        var s = page(size)
        sheet.setContent(s, hidden: [], dark: false)
        sheet.look(at: CGRect(origin: .zero, size: size), scale: 2)
        wait(upTo: 10) { sheet.isUpToDate }
        for i in 0..<20 {
            let new = line(CGPoint(x: 100, y: 40 + i * 30), CGPoint(x: 500, y: 60 + i * 30))
            s.append(new)
            sheet.setContent(s, hidden: [], dark: false)
            sheet.invalidate(new.bounds)
            XCTAssertEqual(sheet.gaps, 0)
            var drawn = false
            sheet.whenDrawn(new.bounds) { drawn = true }
            wait(upTo: 3) { drawn }
            XCTAssertTrue(drawn)
        }
        sheet.setContent([], hidden: [], dark: false)
        XCTAssertTrue((sheet.root.sublayers ?? []).isEmpty)
    }

    func testHighlightsAreMultiplied() {
        let size = CGSize(width: 400, height: 400)
        let v = HighlightTileView(frame: CGRect(origin: .zero, size: size))
        v.tiles.setBounds(CGRect(origin: .zero, size: size))
        v.update(strokes: page(size, style: .highlighter), hidden: [], dark: false, multiply: true)
        v.tiles.look(at: CGRect(origin: .zero, size: size), scale: 2)
        wait(upTo: 10) { v.tiles.isUpToDate }
        let layers = v.tiles.root.sublayers ?? []
        XCTAssertFalse(layers.isEmpty)
        XCTAssertTrue(layers.allSatisfy { ($0.compositingFilter as? String) == "multiplyBlendMode" })
        XCTAssertFalse(v.isHidden)
    }

    // MARK: Taps

    func testUndoNeedsTwoFingersTwice() {
        let store = LibraryStore()
        let nb = store.createNotebook(title: "Test pages", folderId: nil, cover: CoverStyle(paletteIndex: 0, pattern: .plain),
                                      template: .ruled, paper: .white)
        defer { store.deleteNotebook(nb.id) }
        let vc = PagesViewController(store: store, notebook: nb, layout: .vertical)
        vc.loadViewIfNeeded()
        let taps = (vc.view.gestureRecognizers ?? []).compactMap { $0 as? UITapGestureRecognizer }
        XCTAssertTrue(taps.contains { $0.numberOfTouchesRequired == 2 && $0.numberOfTapsRequired == 2 })
        XCTAssertFalse(taps.contains { $0.numberOfTouchesRequired == 2 && $0.numberOfTapsRequired == 1 })
        XCTAssertTrue(taps.contains { $0.numberOfTouchesRequired == 3 && $0.numberOfTapsRequired == 1 })
        let now = Date()
        XCTAssertFalse(DrawingSurfaceController.tapMayUndo(lastMoved: now.addingTimeInterval(-0.2), now: now))
        XCTAssertTrue(DrawingSurfaceController.tapMayUndo(lastMoved: now.addingTimeInterval(-2), now: now))
        func scrolls(_ v: UIView) -> [UIScrollView] { (v is UIScrollView ? [v as! UIScrollView] : []) + v.subviews.flatMap(scrolls) }
        let list = scrolls(vc.view)
        XCTAssertFalse(list.isEmpty)
        XCTAssertTrue(list.allSatisfy { !$0.scrollsToTop })
    }

    // MARK: Canvas

    func testMinimapPlaces() {
        let world = CGRect(x: -500, y: 200, width: 4000, height: 1000)
        let size = CGSize(width: 208, height: 146)
        for p in [CGPoint(x: 0, y: 700), CGPoint(x: 3000, y: 300), CGPoint(x: -400, y: 1100)] {
            let m = CanvasMap.onMap(CGRect(origin: p, size: .zero), world: world, size: size).origin
            let back = CanvasMap.onBoard(m, world: world, size: size)
            XCTAssertEqual(back.x, p.x, accuracy: 0.01)
            XCTAssertEqual(back.y, p.y, accuracy: 0.01)
        }
        let w = CanvasMap.world(content: CGRect(x: 0, y: 0, width: 10, height: 10), viewport: CGRect(x: 900, y: 0, width: 100, height: 100))
        XCTAssertTrue(w.contains(CGRect(x: 0, y: 0, width: 1000, height: 100)))
    }

    /// Getting lost, coming back, going up and left past the old edge, and reopening in the same place.
    func testCanvasFindsNotesAgain() {
        let store = LibraryStore()
        let nb = store.createNotebook(title: "Test board", folderId: nil, cover: CoverStyle(paletteIndex: 0, pattern: .plain),
                                      template: .dotted, paper: .white, kind: .canvas)
        defer { store.deleteNotebook(nb.id) }
        let notes = line(CGPoint(x: 9000, y: 9000), CGPoint(x: 9300, y: 9100))
        store.saveDrawing(InkDrawing(strokes: [notes]), notebookId: nb.id, pageId: nb.pages[0])
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 1366))
        func open() -> CanvasViewController {
            let vc = CanvasViewController(store: store, notebook: nb)
            window.rootViewController = vc
            window.isHidden = false
            vc.view.frame = window.bounds
            vc.view.layoutIfNeeded()
            return vc
        }
        var vc = open()
        XCTAssertFalse(vc.map.lost)
        XCTAssertTrue(vc.map.viewport.intersects(notes.bounds))
        let far = CGPoint(x: -7000, y: -3000)
        vc.go(to: far, animated: false)
        XCTAssertEqual(vc.map.viewport.midX, far.x, accuracy: 2)
        XCTAssertEqual(vc.map.viewport.midY, far.y, accuracy: 2)
        XCTAssertTrue(vc.map.lost)
        vc.saveAll()
        vc = open()
        XCTAssertEqual(vc.map.viewport.midX, far.x, accuracy: 3)
        XCTAssertTrue(vc.map.lost)
        vc.showNotes()
        wait(upTo: 2) { !vc.map.lost }
        XCTAssertTrue(vc.map.viewport.contains(CGPoint(x: notes.bounds.midX, y: notes.bounds.midY)))
        window.isHidden = true
    }

    // MARK: Study

    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2
        return c
    }

    private func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    func testStudySums() {
        let c = utc
        let parts = StudyMath.split(from: date("2026-12-23T23:40:00Z"), to: date("2026-12-24T00:10:00Z"), calendar: c)
        XCTAssertEqual(parts.map(\.seconds), [1200, 600])
        func e(_ s: String, _ m: Double) -> StudyEntry { StudyEntry(start: date(s), seconds: m * 60) }
        let t = StudyMath.totals([e("2026-12-20T10:00:00Z", 25), e("2026-12-22T10:00:00Z", 25), e("2026-12-23T10:00:00Z", 10),
                                  e("2026-12-23T12:00:00Z", 15)], calendar: c)
        XCTAssertEqual(t[date("2026-12-23T00:00:00Z")], 1500)
        XCTAssertEqual(StudyMath.streak(t, today: date("2026-12-24T09:00:00Z"), calendar: c), 2)
        XCTAssertEqual(StudyMath.streak(t, today: date("2026-12-23T09:00:00Z"), calendar: c), 2)
        XCTAssertEqual(StudyMath.streak(t, today: date("2026-12-25T09:00:00Z"), calendar: c), 0)
        let w = StudyMath.week(0, today: date("2026-12-24T09:00:00Z"), calendar: c)
        XCTAssertEqual(w.first, date("2026-12-21T00:00:00Z"))
        XCTAssertEqual(w.last, date("2026-12-27T00:00:00Z"))
        XCTAssertEqual(StudyMath.week(-1, today: date("2026-12-24T09:00:00Z"), calendar: c).first, date("2026-12-14T00:00:00Z"))
        XCTAssertEqual(StudyMath.text(85 * 60), "1 h 25 min")
    }

    /// Stopping early keeps the time but isn't a full session; another notebook starts a new entry.
    func testTimerFillsTheLog() {
        let log = StudyLog.shared, timer = Pomodoro.shared
        let before = Set(log.entries.map(\.id))
        defer { for e in log.entries where !before.contains(e.id) { log.remove(e.id) } }
        let a = UUID(), b = UUID()
        timer.resetAll()
        timer.focusSeconds = 14
        timer.working(in: (a, "A"))
        timer.start()
        RunLoop.main.run(until: Date().addingTimeInterval(6))
        timer.working(in: (b, "B"))
        RunLoop.main.run(until: Date().addingTimeInterval(9))
        var new = log.entries.filter { !before.contains($0.id) }
        XCTAssertEqual(new.map(\.notebook), [a, b])
        XCTAssertEqual(new.map(\.full), [false, true])
        XCTAssertEqual(new.reduce(0) { $0 + $1.seconds }, 14, accuracy: 0.5)
        XCTAssertEqual(timer.sessions, 1)
        XCTAssertEqual(timer.phase, .shortBreak)
        // Skipping one isn't a session.
        timer.select(.focus)
        timer.start()
        RunLoop.main.run(until: Date().addingTimeInterval(6))
        timer.skip()
        new = log.entries.filter { !before.contains($0.id) }
        XCTAssertEqual(new.count, 3)
        XCTAssertFalse(new[2].full)
        XCTAssertEqual(timer.sessions, 1)
        timer.working(in: nil, closing: b)
        timer.focusSeconds = 25 * 60
        timer.resetAll()
    }

    // MARK: Library

    private func cover() -> CoverStyle { CoverStyle(paletteIndex: 0, pattern: .plain) }

    func testDuplicateKeepsPageSizes() {
        let store = LibraryStore()
        let nb = store.createNotebook(title: "Sizes", folderId: nil, cover: cover(), template: .ruled, paper: .white)
        defer { for n in store.notebooks where n.title.hasPrefix("Sizes") { store.deleteNotebook(n.id) }; store.flushAll() }
        store.addSpace(notebookId: nb.id, pageIds: nb.pages, add: PageExtent(top: 0, left: 0, bottom: 300, right: 50))
        store.duplicateNotebook(nb.id)
        let copy = store.notebooks.first { $0.title == "Sizes copy" }
        XCTAssertNotNil(copy)
        XCTAssertEqual(copy.map { $0.extent($0.pages[0]).size }, store.notebook(nb.id).map { $0.extent($0.pages[0]).size })
        XCTAssertNotEqual(copy.map { $0.extent($0.pages[0]).size }, TemplateRenderer.pageSize)
    }

    func testLibraryIsSavedAndADamagedOneIsKept() throws {
        let store = LibraryStore()
        let a = store.createNotebook(title: "Keep me", folderId: nil, cover: cover(), template: .ruled, paper: .white)
        let b = store.createNotebook(title: "Broken", folderId: nil, cover: cover(), template: .ruled, paper: .white)
        store.flushAll()
        XCTAssertNotNil(LibraryStore().notebook(a.id))
        let url = store.root.appendingPathComponent("library.json")
        let good = try Data(contentsOf: url)
        // One notebook that can't be read must not take the others with it.
        let text = String(decoding: good, as: UTF8.self).replacingOccurrences(of: "\"title\":\"Broken\"", with: "\"title\":5")
        XCTAssertNotEqual(Data(text.utf8), good)
        try Data(text.utf8).write(to: url)
        let again = LibraryStore()
        XCTAssertNotNil(again.notebook(a.id))
        XCTAssertNil(again.notebook(b.id))
        let names = try FileManager.default.contentsOfDirectory(atPath: store.root.path)
        let kept = names.filter { $0.hasPrefix("library damaged") }
        XCTAssertFalse(kept.isEmpty)
        for n in kept { try? FileManager.default.removeItem(at: store.root.appendingPathComponent(n)) }
        try good.write(to: url)
        store.reloadFromDisk()
        store.deleteNotebook(a.id)
        store.deleteNotebook(b.id)
        store.flushAll()
    }

    /// Opening and scrolling a very long notebook; ink on every page must turn up.
    func testLongNotebook() {
        let store = LibraryStore()
        let nb = store.createNotebook(title: "Long", folderId: nil, cover: cover(), template: .ruled, paper: .white)
        defer { store.deleteNotebook(nb.id); store.flushAll() }
        var full = store.notebook(nb.id)!
        full.pages = (0..<1000).map { _ in UUID() }
        store.updateNotebook(full)
        for p in full.pages.prefix(40) {
            store.saveDrawing(InkDrawing(strokes: page(CGSize(width: 800, height: 1131))), notebookId: nb.id, pageId: p)
        }
        store.flushInk()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 1366))
        var t = CACurrentMediaTime()
        let loose = (0..<200).map { _ in PageView(pageId: UUID(), template: .ruled, paper: .white, hasImport: false) }
        print("TIMING make 200 far pages: \(Int((CACurrentMediaTime() - t) * 1000)) ms")
        t = CACurrentMediaTime()
        for p in loose { p.apply(zoom: 1) }
        print("TIMING put 200 pages together: \(Int((CACurrentMediaTime() - t) * 1000)) ms")
        t = CACurrentMediaTime()
        let vc = PagesViewController(store: store, notebook: full, layout: .vertical)
        vc.loadViewIfNeeded()
        print("TIMING load 1000 pages: \(Int((CACurrentMediaTime() - t) * 1000)) ms")
        window.rootViewController = vc
        window.isHidden = false
        vc.view.frame = window.bounds
        vc.view.layoutIfNeeded()
        print("TIMING open 1000 pages: \(Int((CACurrentMediaTime() - t) * 1000)) ms")
        t = CACurrentMediaTime()
        CATransaction.flush()
        print("TIMING first frame of 1000 pages: \(Int((CACurrentMediaTime() - t) * 1000)) ms")
        let sv = vc.scrollingView!
        var worst = 0.0, total = 0.0
        let steps = 400
        for i in 0..<steps {
            t = CACurrentMediaTime()
            sv.contentOffset.y = CGFloat(i) * 60
            let d = CACurrentMediaTime() - t
            worst = max(worst, d); total += d
            RunLoop.main.run(until: Date().addingTimeInterval(0.004))
        }
        print("TIMING scroll step: average \(total / Double(steps) * 1000) ms, worst \(worst * 1000) ms")
        let shown = vc.pageViews.filter { sv.convert(sv.bounds, to: $0.superview).intersects($0.frame) }
        XCTAssertFalse(shown.isEmpty)
        XCTAssertTrue(shown.allSatisfy(\.isLoaded))
        XCTAssertTrue(shown.allSatisfy { !$0.ink.drawing.strokes.isEmpty })
        // Only the pages that came near the screen were put together.
        XCTAssertLessThan(vc.pageViews.filter(\.isBuilt).count, 60)
        // Pages far away have been let go, the one coming up is loaded.
        wait(upTo: 3) { vc.pageViews.filter(\.isLoaded).count >= 3 }
        XCTAssertLessThan(vc.pageViews.filter(\.isLoaded).count, 15)
        window.isHidden = true
    }

    /// What's changed while a page is far away must be there when you get to it.
    func testFarPagesCatchUp() {
        let store = LibraryStore()
        let nb = store.createNotebook(title: "Far", folderId: nil, cover: cover(), template: .ruled, paper: .white)
        defer { store.deleteNotebook(nb.id); store.flushAll() }
        var full = store.notebook(nb.id)!
        full.pages = (0..<60).map { _ in UUID() }
        store.updateNotebook(full)
        let last = full.pages[59]
        store.saveDrawing(InkDrawing(strokes: page(CGSize(width: 800, height: 1131))), notebookId: nb.id, pageId: last)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 1366))
        let vc = PagesViewController(store: store, notebook: full, layout: .vertical)
        window.rootViewController = vc
        window.isHidden = false
        vc.view.frame = window.bounds
        vc.view.layoutIfNeeded()
        let far = vc.pageViews[59]
        XCTAssertFalse(far.isBuilt)
        let pen = InkTool.pen(InkPen(style: .ballpoint, colorHex: "#1F3BB3", width: 3))
        vc.setMode(tool: .pen, feel: .standard, readOnly: false)
        vc.setTool(pen)
        var layers = DrawingSurfaceController.LayerState()
        layers.active = 2
        layers.hideBackground = true
        vc.setLayers(layers)
        vc.applyPaper(template: .grid, paper: .dark)
        XCTAssertFalse(far.isBuilt, "changing the paper, tool or layers shouldn't build far pages")
        vc.scrollTo(page: 59, animated: false)
        wait(upTo: 3) { far.isLoaded }
        XCTAssertTrue(far.isBuilt && far.isLoaded)
        XCTAssertEqual(far.ink.drawing.strokes.count, page(CGSize(width: 800, height: 1131)).count)
        XCTAssertEqual(far.ink.tool, pen)
        XCTAssertEqual(far.ink.activeLayer, 2)
        XCTAssertTrue(far.ink.darkSurface)
        XCTAssertTrue(far.ink.isUserInteractionEnabled)
        XCTAssertEqual(far.pdfView.alpha, 0)
        XCTAssertNotNil(far.ink.onCommit)
        XCTAssertGreaterThan(far.zoom, 0)
        // Something written there reaches the file.
        let before = far.ink.drawing
        var after = before
        after.strokes.append(line(CGPoint(x: 20, y: 20), CGPoint(x: 90, y: 90)))
        far.ink.setDrawing(after)
        far.ink.onCommit?(far.ink, before, after)
        vc.saveAll()
        store.flushInk()
        XCTAssertEqual(store.loadDrawingFromDisk(notebookId: nb.id, pageId: last).strokes.count, after.strokes.count)
        window.isHidden = true
    }

    // MARK: Ink files

    func testInkFilesReadBackExactly() {
        XCTAssertEqual(MemoryLayout<InkPoint>.stride, 12)
        var strokes: [InkStroke] = []
        let tip = InkTip(hMin: 1, vMin: 2, slope: 0.5)
        for i in 0..<800 {
            var pts: [InkPoint] = []
            for j in 0..<120 {
                let w: Float = 2 + Float(j % 7) / 3
                pts.append(InkPoint(x: Float(j) * 1.5, y: Float(i), w: w))
            }
            let round = i % 2 == 0
            strokes.append(InkStroke(style: round ? .ballpoint : .oval, color: InkColor(hex: "#1F3BB3"),
                                     points: pts, tip: round ? nil : tip))
        }
        for layered in [false, true] {
            if layered { strokes[3].layer = 2 }
            var t = CACurrentMediaTime()
            let data = InkDrawing(strokes: strokes).dataRepresentation()
            print("TIMING write 800 strokes: \(Int((CACurrentMediaTime() - t) * 1000)) ms")
            // The format older versions read: 4 + 4 bytes, then each stroke.
            let tips = strokes.filter { $0.tip != nil }.count
            let each: Int = layered ? 1451 : 1450
            let size: Int = 8 + strokes.count * each + tips * 12
            XCTAssertEqual(data.count, size)
            t = CACurrentMediaTime()
            let back = InkDrawing(data: data)
            print("TIMING read 800 strokes: \(Int((CACurrentMediaTime() - t) * 1000)) ms")
            XCTAssertEqual(back?.strokes.count, strokes.count)
            for (a, b) in zip(strokes, back?.strokes ?? []) {
                XCTAssertTrue(a.points == b.points)
                XCTAssertEqual(a.tip, b.tip)
                XCTAssertEqual(a.layer, b.layer)
                XCTAssertEqual(a.color, b.color)
                XCTAssertEqual(a.style, b.style)
            }
            XCTAssertNil(InkDrawing(data: data.dropLast(5)))
        }
        // A damaged file that claims four billion strokes is refused, not a crash.
        XCTAssertNil(InkDrawing(data: Data("FNK2".utf8) + Data([255, 255, 255, 255])))
    }
}

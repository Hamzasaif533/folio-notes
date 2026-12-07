import UIKit
import PDFKit

/// Demo content for the 1.19 screenshots (only used with -FolioDemo).
extension DemoMode {
    private static var args119: [String] { ProcessInfo.processInfo.arguments }
    static var reviewPanel: Bool { args119.contains("-FolioReview") }
    static var reviewList: Bool { args119.contains("-FolioReviewList") }
    static var importSheet: Bool { args119.contains("-FolioImportSheet") }
    static var screenshotPanel: Bool { args119.contains("-FolioShot") }
    static var screenshotMode: Bool { args119.contains("-FolioShotMode") }
    static var lassoMenu: Bool { args119.contains("-FolioLassoMenu") }
    static var snap: Bool { args119.contains("-FolioSnap") }
    static var layersPanel: Bool { args119.contains("-FolioLayers") }
    static var reading: Bool { args119.contains("-FolioReading") }

    /// One notebook per new template and paper, and some notebooks being reviewed.
    @MainActor
    static func seed119(_ store: LibraryStore) {
        UserDefaults.standard.set(snap, forKey: "folio.snapPages")
        let specs: [(String, PageTemplate, PaperColor)] = [
            ("T Engineering", .engineering, .white),
            ("T Blueprint", .engineering, .blueprint),
            ("T Drawing Sheet", .drawingSheet, .white),
            ("T Isometric", .isometric, .white),
            ("T Weekly", .weeklyPlanner, .white),
            ("T Term", .termPlanner, .white),
            ("T Todo", .todo, .green),
            ("T Music", .music, .cream),
            ("T Cornell", .cornell, .white),
            ("T Dark Weekly", .weeklyPlanner, .dark)
        ]
        for (i, (title, template, paper)) in specs.enumerated()
        where !store.notebooks.contains(where: { $0.title == title }) {
            let nb = store.createNotebook(title: title, folderId: nil,
                                          cover: CoverStyle(paletteIndex: i % 10, pattern: .plain),
                                          template: template, paper: paper)
            _ = store.insertPage(notebookId: nb.id, at: 1)
        }
        if !store.notebooks.contains(where: { $0.title == "Annotated PDF" }), let url = annotatedPDF() {
            _ = store.importPDFNotebook(title: "Annotated PDF", folderId: nil, url: url)
        }
        seedLayers(store)
        let day: TimeInterval = 86400
        let today = Calendar.current.startOfDay(for: Date())
        func review(_ title: String, due: Date, reps: Int, interval: Double, count: Int) {
            guard let nb = store.notebooks.first(where: { $0.title == title }), nb.review == nil else { return }
            var r = ReviewState.start()
            r.due = due; r.reps = reps; r.interval = interval; r.count = count
            r.last = due.addingTimeInterval(-interval * day)
            store.setReview(nb.id, r)
        }
        review(firstTitle, due: today.addingTimeInterval(-2 * day), reps: 2, interval: 3, count: 2)
        review("Radio Receivers", due: today, reps: 1, interval: 1, count: 1)
        review("Aircraft Structures", due: today.addingTimeInterval(4 * day), reps: 3, interval: 8, count: 3)
        review("Journal", due: today.addingTimeInterval(1 * day), reps: 0, interval: 1, count: 0)
    }

    /// Two small PDFs in the import folder, for the Add File sheet.
    static func importSamples() -> [URL] {
        guard let pdf = samplePDF() else { return [] }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FolioImport", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return ["Lecture 4 Antennas.pdf", "Lab Sheet 3.pdf"].compactMap { name in
            let u = dir.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: u)
            return (try? FileManager.default.copyItem(at: pdf, to: u)) != nil ? u : nil
        }
    }

    /// The sample PDF with a highlight, a typed note and a pen drawing added as annotations
    /// (as another app or an AI would add them).
    static func annotatedPDF() -> URL? {
        guard let src = samplePDF(), let doc = PDFDocument(url: src), let page = doc.page(at: 0) else { return nil }
        let b = page.bounds(for: .cropBox)
        let hl = PDFAnnotation(bounds: CGRect(x: 60, y: b.height - 190, width: 380, height: 20), forType: .highlight, withProperties: nil)
        hl.color = UIColor.yellow.withAlphaComponent(0.5)
        page.addAnnotation(hl)
        let note = PDFAnnotation(bounds: CGRect(x: 320, y: b.height - 120, width: 250, height: 50), forType: .freeText, withProperties: nil)
        note.contents = "Claude: key idea here"
        note.font = UIFont.boldSystemFont(ofSize: 16)
        note.fontColor = .red
        note.color = UIColor(red: 1, green: 0.95, blue: 0.7, alpha: 1)
        page.addAnnotation(note)
        let ink = PDFAnnotation(bounds: b, forType: .ink, withProperties: nil)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 60, y: b.height - 230))
        path.addCurve(to: CGPoint(x: 440, y: b.height - 230), controlPoint1: CGPoint(x: 180, y: b.height - 260),
                      controlPoint2: CGPoint(x: 320, y: b.height - 200))
        ink.add(path)
        ink.color = .blue
        let border = PDFBorder()
        border.lineWidth = 3
        ink.border = border
        page.addAnnotation(ink)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("Annotated.pdf")
        try? FileManager.default.removeItem(at: out)
        return doc.write(to: out) ? out : nil
    }

    /// A notebook with three layers: the lecture, my notes (faded a little) and hidden answers.
    @MainActor
    static func seedLayers(_ store: LibraryStore) {
        guard !store.notebooks.contains(where: { $0.title == "Layers Demo" }) else { return }
        let nb = store.createNotebook(title: "Layers Demo", folderId: nil,
                                      cover: CoverStyle(paletteIndex: 4, pattern: .plain),
                                      template: .ruled, paper: .white)
        func line(_ y: CGFloat, from x0: CGFloat, to x1: CGFloat, hex: String, layer: UInt8, w: Float = 3) -> InkStroke {
            let pts = (0...40).map { i -> InkPoint in
                let t = CGFloat(i) / 40
                let x = x0 + (x1 - x0) * t
                return InkPoint(x: Float(x), y: Float(y + sin(t * 12) * 6), w: w)
            }
            var s = InkStroke(style: .ballpoint, color: InkColor(UIColor(hex: hex)), points: pts)
            s.layer = layer
            return s
        }
        var strokes: [InkStroke] = []
        for i in 0..<6 { strokes.append(line(200 + CGFloat(i) * 64, from: 90, to: 640, hex: "#1C1C1E", layer: 0)) }
        for i in 0..<3 { strokes.append(line(232 + CGFloat(i) * 128, from: 300, to: 700, hex: "#2F6FDE", layer: 1, w: 4)) }
        for i in 0..<4 { strokes.append(line(700 + CGFloat(i) * 64, from: 90, to: 520, hex: "#E53935", layer: 2, w: 4)) }
        store.saveDrawing(InkDrawing(strokes: strokes), notebookId: nb.id, pageId: nb.pages[0])
        var title = PageElement(kind: .text, x: 90, y: 110, w: 500, h: 44, text: "Lecture 5: Antennas",
                                colorHex: "#1C1C1E", fontSize: 30)
        title.layer = 0
        var answer = PageElement(kind: .text, x: 90, y: 640, w: 500, h: 40, text: "Answers (hidden layer)",
                                 colorHex: "#E53935", fontSize: 24)
        answer.layer = 2
        store.saveElements([title, answer], notebookId: nb.id, pageId: nb.pages[0])
        guard var n = store.notebook(nb.id) else { return }
        var lecture = NoteLayer(id: 0, name: "Lecture")
        lecture.locked = true
        var mine = NoteLayer(id: 1, name: "My notes")
        mine.opacity = 0.7
        var answers = NoteLayer(id: 2, name: "Answers")
        answers.visible = false
        n.layers = [lecture, mine, answers]
        n.activeLayer = 1
        store.updateNotebook(n)
    }
}

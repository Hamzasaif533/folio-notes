import UIKit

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
}

import Foundation
import PDFKit

/// The text of every imported PDF page, so the library search finds words inside PDFs.
/// Read in the background the first time you search, then kept in the Caches folder.
@MainActor
final class PDFTextIndex: ObservableObject {
    static let shared = PDFTextIndex()

    /// notebook id → page id → the page's text, lower-cased ("" for pages without a PDF).
    @Published private(set) var texts: [UUID: [String: String]] = [:]
    @Published private(set) var indexing = false
    private var loadedCache = false
    private let queue = DispatchQueue(label: "folio.pdftext", qos: .utility)

    nonisolated private static var dir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FolioText", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// The first page (0-based) containing `query`, or nil.
    func page(in nb: Notebook, matching query: String) -> Int? {
        guard let map = texts[nb.id] else { return nil }
        let needle = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard needle.count >= 2 else { return nil }
        for (i, p) in nb.pages.enumerated() {
            if let t = map[p.uuidString], t.contains(needle) { return i }
        }
        return nil
    }

    private struct PageJob: Sendable { let id: String; let url: URL?; let index: Int }
    private struct Job: Sendable { let nb: UUID; let pages: [PageJob] }

    /// Reads the pages that haven't been read yet.
    func update(store: LibraryStore) {
        guard !indexing else { return }
        // What to read: each notebook's PDF pages that aren't in the index yet.
        var jobs: [Job] = []
        let needCache = !loadedCache
        for nb in store.activeNotebooks where !nb.isCanvas {
            let have = texts[nb.id] ?? [:]
            let missing = nb.pages.filter { have[$0.uuidString] == nil }
            guard !missing.isEmpty else { continue }
            jobs.append(Job(nb: nb.id, pages: missing.map { p -> PageJob in
                let src = store.pdfSource(notebookId: nb.id, pageId: p)
                return PageJob(id: p.uuidString, url: src?.url, index: src?.index ?? 0)
            }))
        }
        guard !jobs.isEmpty else { loadedCache = true; return }
        indexing = true
        let known = texts
        queue.async {
            var results: [UUID: [String: String]] = [:]
            var docs: [URL: PDFDocument] = [:]
            var sinceUpdate = 0
            for job in jobs {
                let file = Self.dir.appendingPathComponent(job.nb.uuidString + ".json")
                var map = known[job.nb] ?? [:]
                if needCache, let data = try? Data(contentsOf: file),
                   let saved = try? JSONDecoder().decode([String: String].self, from: data) {
                    map.merge(saved) { a, _ in a }
                }
                var changed = false
                for p in job.pages where map[p.id] == nil {
                    var text = ""
                    if let url = p.url {
                        if docs[url] == nil { docs[url] = PDFDocument(url: url) }
                        text = docs[url]?.page(at: p.index)?.string?.lowercased() ?? ""
                    }
                    map[p.id] = text
                    changed = true
                }
                if changed, let data = try? JSONEncoder().encode(map) { try? data.write(to: file, options: .atomic) }
                results[job.nb] = map
                docs.removeAll(keepingCapacity: true)
                sinceUpdate += 1
                if sinceUpdate >= 8 {
                    let batch = results
                    results.removeAll()
                    sinceUpdate = 0
                    Task { @MainActor in PDFTextIndex.shared.texts.merge(batch) { _, new in new } }
                }
            }
            let batch = results
            Task { @MainActor in
                PDFTextIndex.shared.texts.merge(batch) { _, new in new }
                PDFTextIndex.shared.loadedCache = true
                PDFTextIndex.shared.indexing = false
            }
        }
    }
}

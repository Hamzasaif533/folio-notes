import Foundation
import PencilKit
import SwiftUI

/// Keeps folders and notebooks on disk in Documents/Folio.
/// Each page's ink is stored in its own file (Folio's own ink format).
@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var folders: [Folder] = []
    @Published private(set) var notebooks: [Notebook] = []

    let root: URL
    private var indexURL: URL { root.appendingPathComponent("library.json") }

    private struct Index: Codable {
        var folders: [Folder]
        var notebooks: [Notebook]
    }

    /// The same, skipping anything that can't be read instead of giving up on the whole library.
    private struct PartialIndex: Decodable {
        struct Item<T: Decodable>: Decodable {
            let value: T?
            init(from decoder: Decoder) throws { value = try? T(from: decoder) }
        }
        var folders: [Item<Folder>]?
        var notebooks: [Item<Notebook>]?
    }

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("Folio", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        load()
    }

    /// After restoring a backup: read the library again from disk.
    func reloadFromDisk() {
        StudyLog.shared.reload()
        saveQueued = false
        touchWaiting = []
        folders = []
        notebooks = []
        load()
    }

    private func load() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: indexURL.path) else { return }
        let data = try? Data(contentsOf: indexURL)
        if let data, let index = try? JSONDecoder().decode(Index.self, from: data) {
            folders = index.folders
            notebooks = index.notebooks
        } else {
            // The list can't be read as it is. Keep it aside before anything is saved over it, and
            // take every notebook and folder that can still be read.
            let aside = root.appendingPathComponent("library damaged \(Int(Date().timeIntervalSince1970)).json")
            try? fm.copyItem(at: indexURL, to: aside)
            if let data, let rest = try? JSONDecoder().decode(PartialIndex.self, from: data) {
                folders = rest.folders?.compactMap(\.value) ?? []
                notebooks = rest.notebooks?.compactMap(\.value) ?? []
            }
        }
        purgeOldTrash()
        usePageCoversOnce()
        usePDFSizesOnce()
    }

    /// 1.14: notebooks made from imported files show their first page on the cover
    /// (unless a colour or photo was picked for them).
    private func usePageCoversOnce() {
        let key = "folio.pageCovers.v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        var changed = false
        for i in notebooks.indices {
            let nb = notebooks[i]
            guard nb.cover.photo == nil, nb.cover.customHex == nil, nb.cover.firstPage == nil,
                  let first = nb.pages.first, hasBackground(notebookId: nb.id, pageId: first) else { continue }
            notebooks[i].cover.firstPage = true
            changed = true
        }
        if changed { persist() }
    }

    /// While true, changes aren't written to disk (many changes in a row); saved once when set back.
    var savingPaused = false {
        didSet { if oldValue && !savingPaused { persist() } }
    }

    nonisolated private static let indexQueue = DispatchQueue(label: "folio.index.save", qos: .userInitiated)
    private var saveQueued = false

    /// Saves the list of notebooks. Several changes in a row are written once, off the main thread
    /// (a big library used to hold up the screen at every change).
    private func persist() {
        guard !savingPaused, !saveQueued else { return }
        saveQueued = true
        DispatchQueue.main.async { [weak self] in self?.writeIndex() }
    }

    private func writeIndex() {
        guard saveQueued else { return }
        saveQueued = false
        let index = Index(folders: folders, notebooks: notebooks)
        let url = indexURL
        Self.indexQueue.async {
            if let data = try? JSONEncoder().encode(index) { try? data.write(to: url, options: .atomic) }
        }
    }

    /// Waits until everything (ink too) has reached its file: before a backup, a restore, or when
    /// the app goes to the background.
    func flushAll() {
        settleTouches()
        flushInk()
        writeIndex()
        Self.indexQueue.sync {}
    }

    // MARK: Queries

    func notebooks(in folderId: UUID?, sort: SortOrder = .modified) -> [Notebook] {
        sorted(notebooks.filter { $0.folderId == folderId && !$0.isTrashed }, by: sort)
    }

    var activeNotebooks: [Notebook] { notebooks.filter { !$0.isTrashed } }
    var starredNotebooks: [Notebook] { activeNotebooks.filter { $0.isStarred } }
    var unfiledNotebooks: [Notebook] { activeNotebooks.filter { $0.folderId == nil } }
    var trashedNotebooks: [Notebook] { notebooks.filter { $0.isTrashed } }
    /// Notebooks on a review schedule, the one due soonest first.
    var reviewNotebooks: [Notebook] {
        activeNotebooks.filter { $0.review != nil }.sorted { $0.review!.due < $1.review!.due }
    }
    /// How many are due today or overdue.
    var dueReviewCount: Int { activeNotebooks.filter { $0.review?.isDue() ?? false }.count }

    /// Starts, updates or (nil) stops a notebook's review schedule.
    func setReview(_ id: UUID, _ review: ReviewState?) {
        guard let i = notebooks.firstIndex(where: { $0.id == id }) else { return }
        notebooks[i].review = review
        persist()
    }

    // MARK: Star & trash

    func setStarred(_ id: UUID, _ value: Bool) {
        guard let i = notebooks.firstIndex(where: { $0.id == id }) else { return }
        notebooks[i].starred = value
        persist()
    }

    func setDone(_ id: UUID, _ value: Bool) {
        guard let i = notebooks.firstIndex(where: { $0.id == id }) else { return }
        notebooks[i].done = value ? true : nil
        persist()
    }

    /// Ticks (or clears) every notebook in a folder and all of its subfolders.
    func setDone(folderTree id: UUID, _ value: Bool) {
        let ids = descendants(of: id).union([id])
        for i in notebooks.indices where !notebooks[i].isTrashed && (notebooks[i].folderId.map(ids.contains) ?? false) {
            notebooks[i].done = value ? true : nil
        }
        persist()
    }

    /// Ticked-off notebooks in this folder and all of its subfolders.
    func doneCount(inTree id: UUID) -> Int {
        let ids = descendants(of: id).union([id])
        return notebooks.filter { !$0.isTrashed && $0.isDone && ($0.folderId.map(ids.contains) ?? false) }.count
    }

    func moveToTrash(_ id: UUID) {
        guard let i = notebooks.firstIndex(where: { $0.id == id }) else { return }
        notebooks[i].trashedAt = Date()
        persist()
    }

    func restore(_ id: UUID) {
        guard let i = notebooks.firstIndex(where: { $0.id == id }) else { return }
        notebooks[i].trashedAt = nil
        if let f = notebooks[i].folderId, folder(f) == nil { notebooks[i].folderId = nil }
        persist()
    }

    func emptyTrash() {
        for nb in trashedNotebooks { removeNotebookFiles(nb.id) }
        notebooks.removeAll { $0.isTrashed }
        persist()
    }

    /// Notebooks stay in the trash for 30 days.
    private func purgeOldTrash() {
        let cutoff = Date().addingTimeInterval(-30 * 24 * 3600)
        let old = notebooks.filter { ($0.trashedAt ?? .distantFuture) < cutoff }
        guard !old.isEmpty else { return }
        for nb in old { removeNotebookFiles(nb.id) }
        notebooks.removeAll { ($0.trashedAt ?? .distantFuture) < cutoff }
        persist()
    }

    func sorted(_ list: [Notebook], by sort: SortOrder) -> [Notebook] {
        switch sort {
        case .modified: return list.sorted { $0.modifiedAt > $1.modifiedAt }
        case .created: return list.sorted { $0.createdAt > $1.createdAt }
        case .title: return list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
    }

    func notebook(_ id: UUID) -> Notebook? { notebooks.first { $0.id == id } }
    func folder(_ id: UUID) -> Folder? { folders.first { $0.id == id } }

    // MARK: Folders

    @discardableResult
    func createFolder(name: String, colorIndex: Int, icon: String, parentId: UUID? = nil) -> Folder {
        var f = Folder(name: name.isEmpty ? "New Folder" : name, colorIndex: colorIndex, icon: icon)
        f.parentId = parentId.flatMap { folder($0) == nil ? nil : $0 }
        folders.append(f)
        persist()
        return f
    }

    func updateFolder(_ folder: Folder) {
        guard let i = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        var f = folder
        // A folder can't sit inside itself or one of its own subfolders.
        if let p = f.parentId, p == f.id || descendants(of: f.id).contains(p) { f.parentId = folders[i].parentId }
        folders[i] = f
        persist()
    }

    /// Folders directly inside `parent` (nil = top level).
    func subfolders(of parent: UUID?) -> [Folder] {
        folders.filter { $0.parentId == parent }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Every folder below this one, at any depth.
    func descendants(of id: UUID) -> Set<UUID> {
        var result = Set<UUID>()
        var queue = [id]
        while let next = queue.popLast() {
            for f in folders where f.parentId == next && !result.contains(f.id) {
                result.insert(f.id)
                queue.append(f.id)
            }
        }
        return result
    }

    /// Folders in tree order with their depth, for the sidebar and pickers.
    func folderTree() -> [(folder: Folder, depth: Int)] {
        var out: [(folder: Folder, depth: Int)] = []
        func walk(_ parent: UUID?, _ depth: Int) {
            for f in subfolders(of: parent) {
                out.append((folder: f, depth: depth))
                if depth < 12 { walk(f.id, depth + 1) }
            }
        }
        walk(nil, 0)
        // Folders whose parent went missing still show up at the top level.
        let shown = Set(out.map { $0.folder.id })
        for f in folders where !shown.contains(f.id) { out.append((folder: f, depth: 0)) }
        return out
    }

    /// "University › Year 2 › Physics"
    func folderPath(_ id: UUID) -> String {
        var names: [String] = []
        var cur: UUID? = id
        var guardCount = 0
        while let c = cur, let f = folder(c), guardCount < 20 {
            names.insert(f.name, at: 0)
            cur = f.parentId
            guardCount += 1
        }
        return names.joined(separator: " › ")
    }

    func moveFolder(_ id: UUID, to parent: UUID?) {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return }
        if let p = parent, p == id || descendants(of: id).contains(p) { return }
        folders[i].parentId = parent
        persist()
    }

    /// Notebooks in this folder and all of its subfolders.
    func notebookCount(inTree id: UUID) -> Int {
        let ids = descendants(of: id).union([id])
        return activeNotebooks.filter { $0.folderId.map(ids.contains) ?? false }.count
    }

    func deleteFolder(_ id: UUID, deleteNotebooks: Bool) {
        let parent = folder(id)?.parentId
        let tree = descendants(of: id).union([id])
        for i in notebooks.indices {
            guard let f = notebooks[i].folderId, tree.contains(f) else { continue }
            if deleteNotebooks {
                notebooks[i].folderId = nil
                if notebooks[i].trashedAt == nil { notebooks[i].trashedAt = Date() }
            } else if f == id {
                notebooks[i].folderId = parent
            }
        }
        if deleteNotebooks {
            folders.removeAll { tree.contains($0.id) }
        } else {
            // Keep the subfolders: they move up one level.
            for i in folders.indices where folders[i].parentId == id { folders[i].parentId = parent }
            folders.removeAll { $0.id == id }
        }
        persist()
    }

    // MARK: Notebooks

    @discardableResult
    func createNotebook(title: String, folderId: UUID?, cover: CoverStyle,
                        template: PageTemplate, paper: PaperColor, kind: NotebookKind = .paged,
                        format: PageFormat? = nil, lineSpacing: Double? = nil) -> Notebook {
        var nb = Notebook(title: title.isEmpty ? (kind == .canvas ? "Untitled Canvas" : "Untitled") : title,
                          folderId: folderId, cover: cover, template: template, paper: paper, pages: [UUID()])
        nb.kind = kind == .canvas ? .canvas : nil
        if kind != .canvas {
            nb.pageFormat = format == .standard ? nil : format
            nb.lineSpacing = lineSpacing == 1 ? nil : lineSpacing
            if let e = nb.newPageExtent { nb.pageExtents = [nb.pages[0].uuidString: e] }
        }
        notebooks.append(nb)
        persist()
        return nb
    }

    /// A notebook whose pages are the pages of an imported file (shown behind the ink).
    func importNotebook(title: String, folderId: UUID?, pages images: [UIImage]) -> Notebook? {
        guard !images.isEmpty else { return nil }
        let nb = createNotebook(title: title, folderId: folderId,
                                cover: CoverStyle(paletteIndex: Int.random(in: 0..<Theme.coverPalettes.count), pattern: .plain, firstPage: true),
                                template: .blank, paper: .white)
        guard let i = notebooks.firstIndex(where: { $0.id == nb.id }) else { return nil }
        var ids = notebooks[i].pages
        while ids.count < images.count { ids.append(UUID()) }
        notebooks[i].pages = ids
        persist()
        for (k, img) in images.enumerated() {
            saveBackground(img.scaledDown(maxSide: 2400), notebookId: nb.id, pageId: ids[k])
        }
        return notebooks[i]
    }

    func updateNotebook(_ nb: Notebook) {
        guard let i = notebooks.firstIndex(where: { $0.id == nb.id }) else { return }
        var copy = nb
        copy.modifiedAt = Date()
        notebooks[i] = copy
        persist()
    }

    func moveNotebook(_ id: UUID, to folderId: UUID?) {
        guard let i = notebooks.firstIndex(where: { $0.id == id }) else { return }
        notebooks[i].folderId = folderId
        persist()
    }

    private var touchedAt: [UUID: Date] = [:]
    private var touchWaiting: Set<UUID> = []

    /// The notebook was written in. While you write this comes every second or so, and each time the
    /// whole library is updated, so it's passed on at most every five seconds.
    func touch(_ id: UUID) {
        if let last = touchedAt[id], Date().timeIntervalSince(last) < 5 {
            if touchWaiting.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.settleTouches() }
            }
            touchWaiting.insert(id)
            return
        }
        markChanged([id])
    }

    /// Passes on the changes still waiting (a notebook was closed).
    func settleTouches() {
        guard !touchWaiting.isEmpty else { return }
        let ids = touchWaiting
        touchWaiting = []
        markChanged(ids)
    }

    private func markChanged(_ ids: Set<UUID>) {
        let now = Date()
        for i in notebooks.indices where ids.contains(notebooks[i].id) {
            notebooks[i].modifiedAt = now
            touchedAt[notebooks[i].id] = now
        }
        persist()
    }

    func deleteNotebook(_ id: UUID) {
        removeNotebookFiles(id)
        notebooks.removeAll { $0.id == id }
        persist()
    }

    func duplicateNotebook(_ id: UUID) {
        guard let src = notebook(id) else { return }
        var copy = src
        copy.id = UUID()
        copy.title = src.title + " copy"
        copy.createdAt = Date()
        copy.modifiedAt = Date()
        copy.pages = src.pages.map { _ in UUID() }
        var map: [UUID: UUID] = [:]
        for (old, new) in zip(src.pages, copy.pages) {
            map[old] = new
            copyPageFiles(from: src.id, page: old, to: copy.id, page: new)
        }
        copy.bookmarks = src.bookmarks?.compactMap { map[$0] }
        copy.outline = src.outline?.compactMap { e in map[e.pageId].map { OutlineEntry(pageId: $0, title: e.title) } }
        // The pages' sizes and added space go with them.
        if let sizes = src.pageExtents {
            var m: [String: PageExtent] = [:]
            for (old, new) in map { m[new.uuidString] = sizes[old.uuidString] }
            copy.pageExtents = m
        }
        notebooks.append(copy)
        persist()
    }

    // MARK: Bookmarks & outline

    func toggleBookmark(notebookId: UUID, pageId: UUID) {
        guard let i = notebooks.firstIndex(where: { $0.id == notebookId }) else { return }
        var list = notebooks[i].bookmarks ?? []
        if let k = list.firstIndex(of: pageId) { list.remove(at: k) } else { list.append(pageId) }
        notebooks[i].bookmarks = list
        persist()
    }

    /// Adds, renames or (with nil) removes a page from the outline.
    func setOutline(notebookId: UUID, pageId: UUID, title: String?) {
        guard let i = notebooks.firstIndex(where: { $0.id == notebookId }) else { return }
        var list = notebooks[i].outline ?? []
        list.removeAll { $0.pageId == pageId }
        if let title, !title.trimmingCharacters(in: .whitespaces).isEmpty {
            list.append(OutlineEntry(pageId: pageId, title: title))
            let order = notebooks[i].pages
            list.sort { (order.firstIndex(of: $0.pageId) ?? 0) < (order.firstIndex(of: $1.pageId) ?? 0) }
        }
        notebooks[i].outline = list
        persist()
    }

    // MARK: Page objects & backgrounds

    nonisolated private func elementsURL(_ nb: UUID, _ page: UUID) -> URL {
        notebookDir(nb).appendingPathComponent(page.uuidString + ".elements.json")
    }

    /// An imported page's picture: HEIC since 1.10, JPEG before.
    nonisolated private func backgroundURL(_ nb: UUID, _ page: UUID, ext: String) -> URL {
        notebookDir(nb).appendingPathComponent(page.uuidString + ".bg." + ext)
    }

    nonisolated private func existingBackgroundURL(_ nb: UUID, _ page: UUID) -> URL? {
        ["heic", "jpg"].map { backgroundURL(nb, page, ext: $0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    nonisolated private func pdfRefURL(_ nb: UUID, _ page: UUID) -> URL {
        notebookDir(nb).appendingPathComponent(page.uuidString + ".pdfpage")
    }

    nonisolated func loadElements(notebookId: UUID, pageId: UUID) -> [PageElement] {
        guard let data = try? Data(contentsOf: elementsURL(notebookId, pageId)),
              let list = try? JSONDecoder().decode([PageElement].self, from: data) else { return [] }
        return list
    }

    /// How often each page has been saved since the app opened, so a page read in the background
    /// can tell that it has changed in the meantime.
    private(set) var pageWrites: [UUID: Int] = [:]

    func saveElements(_ list: [PageElement], notebookId: UUID, pageId: UUID) {
        pageWrites[pageId, default: 0] += 1
        let url = elementsURL(notebookId, pageId)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if list.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: url, options: .atomic)
        }
    }

    nonisolated func loadBackground(notebookId: UUID, pageId: UUID) -> UIImage? {
        existingBackgroundURL(notebookId, pageId).flatMap { UIImage(contentsOfFile: $0.path) }
    }

    /// The page shows an imported page (a picture or a PDF page) instead of lines.
    func hasBackground(notebookId: UUID, pageId: UUID) -> Bool {
        existingBackgroundURL(notebookId, pageId) != nil
            || FileManager.default.fileExists(atPath: pdfRefURL(notebookId, pageId).path)
    }

    /// Every page of a notebook that shows an imported page, found in one go (asking for each page
    /// made long notebooks slow to open).
    func importedPages(notebookId: UUID) -> Set<UUID> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: notebookDir(notebookId).path)) ?? []
        var out: Set<UUID> = []
        for n in names where n.hasSuffix(".pdfpage") || n.hasSuffix(".bg.heic") || n.hasSuffix(".bg.jpg") {
            if let id = UUID(uuidString: String(n.prefix(36))) { out.insert(id) }
        }
        return out
    }

    func saveBackground(_ image: UIImage, notebookId: UUID, pageId: UUID) {
        pageWrites[pageId, default: 0] += 1
        let fm = FileManager.default
        try? fm.createDirectory(at: notebookDir(notebookId), withIntermediateDirectories: true)
        guard let out = image.compactData(quality: 0.8) else { return }
        let ext = out.ext
        let url = backgroundURL(notebookId, pageId, ext: ext)
        guard (try? out.data.write(to: url, options: .atomic)) != nil else { return }
        for other in ["heic", "jpg"] where other != ext {
            try? fm.removeItem(at: backgroundURL(notebookId, pageId, ext: other))
        }
    }

    /// Saves a photo placed on a page; returns the file name to keep in the element.
    func saveImageAsset(_ image: UIImage, notebookId: UUID) -> String? {
        let scaled = image.scaledDown(maxSide: 2200)
        guard let out = scaled.compactData(quality: 0.8) else { return nil }
        let data = out.data
        let name = UUID().uuidString + "." + out.ext
        let url = notebookDir(notebookId).appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try data.write(to: url, options: .atomic) } catch { return nil }
        return name
    }

    nonisolated func loadImageAsset(_ name: String, notebookId: UUID) -> UIImage? {
        UIImage(contentsOfFile: notebookDir(notebookId).appendingPathComponent(name).path)
    }

    // MARK: Imported PDFs

    nonisolated func loadPDF(notebookId: UUID, pageId: UUID) -> PDFBackground? {
        guard let ref = pdfRef(notebookId, pageId),
              let doc = PDFDocuments.open(pdfURL(notebookId, ref.file)),
              ref.index < doc.numberOfPages else { return nil }
        return PDFBackground(ref: ref, document: doc)
    }

    nonisolated private func pdfRef(_ nb: UUID, _ page: UUID) -> PDFPageRef? {
        guard let data = try? Data(contentsOf: pdfRefURL(nb, page)) else { return nil }
        return try? JSONDecoder().decode(PDFPageRef.self, from: data)
    }

    func savePDFRef(_ ref: PDFPageRef, notebookId: UUID, pageId: UUID) {
        pageWrites[pageId, default: 0] += 1
        let url = pdfRefURL(notebookId, pageId)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(ref) { try? data.write(to: url, options: .atomic) }
    }

    /// Copies a PDF into a notebook's folder. Returns its file name and page count,
    /// or nil when it can't be shown as a PDF (locked, damaged).
    func addPDFFile(_ source: URL, notebookId: UUID) -> (file: String, pages: Int)? {
        let fm = FileManager.default
        let name = UUID().uuidString + ".pdf"
        let dst = notebookDir(notebookId).appendingPathComponent(name)
        try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? fm.copyItem(at: source, to: dst)) != nil else { return nil }
        // Highlights and notes added in another app (kept as annotations) become part of the page.
        PDFAnnotations.burnIn(dst)
        guard let doc = PDFDocuments.open(dst) else {
            try? fm.removeItem(at: dst)
            return nil
        }
        return (name, min(doc.numberOfPages, 1000))
    }

    /// A notebook whose pages are the pages of an imported PDF, kept as the PDF itself.
    func importPDFNotebook(title: String, folderId: UUID?, url: URL) -> Notebook? {
        let nb = createNotebook(title: title, folderId: folderId,
                                cover: CoverStyle(paletteIndex: Int.random(in: 0..<Theme.coverPalettes.count), pattern: .plain, firstPage: true),
                                template: .blank, paper: .white)
        guard let added = addPDFFile(url, notebookId: nb.id),
              let i = notebooks.firstIndex(where: { $0.id == nb.id }) else {
            removeNotebookFiles(nb.id)
            notebooks.removeAll { $0.id == nb.id }
            persist()
            return nil
        }
        var ids = notebooks[i].pages
        while ids.count < added.pages { ids.append(UUID()) }
        notebooks[i].pages = ids
        persist()
        for (k, pid) in ids.enumerated() {
            savePDFRef(PDFPageRef(file: added.file, index: k), notebookId: nb.id, pageId: pid)
        }
        usePDFSizes(notebookId: nb.id, pageIds: ids)
        return notebook(nb.id)
    }

    /// Adds every page of a PDF to the end of a notebook (kept as the PDF itself). Returns how many.
    func appendPDF(_ url: URL, to notebookId: UUID) -> Int {
        guard let added = addPDFFile(url, notebookId: notebookId), let nb = notebook(notebookId) else { return 0 }
        var ids: [UUID] = []
        savingPaused = true
        for k in 0..<added.pages {
            guard let pid = insertPage(notebookId: notebookId, at: nb.pages.count + k, formatted: false) else { break }
            savePDFRef(PDFPageRef(file: added.file, index: k), notebookId: notebookId, pageId: pid)
            ids.append(pid)
        }
        savingPaused = false
        usePDFSizes(notebookId: notebookId, pageIds: ids)
        return ids.count
    }

    /// Adds pictures (pages of a Word file, slides, photos) to the end of a notebook. Returns how many.
    func appendImages(_ images: [UIImage], to notebookId: UUID) -> Int {
        guard let nb = notebook(notebookId) else { return 0 }
        var n = 0
        savingPaused = true
        for (k, img) in images.enumerated() {
            guard let pid = insertPage(notebookId: notebookId, at: nb.pages.count + k, formatted: false) else { break }
            saveBackground(img.scaledDown(maxSide: 2400), notebookId: notebookId, pageId: pid)
            n += 1
        }
        savingPaused = false
        return n
    }

    /// The size a PDF page is shown at, in page units (A4 is 800 units wide).
    private func pdfBase(notebookId: UUID, pageId: UUID) -> CGSize? {
        guard let ref = pdfRef(notebookId, pageId), let doc = PDFDocuments.open(pdfURL(notebookId, ref.file)),
              ref.index < doc.numberOfPages else { return nil }
        let s = PDFBackground(ref: ref, document: doc).size
        guard s.width > 1, s.height > 1 else { return nil }
        let k = TemplateRenderer.pageSize.width / 595.28
        return CGSize(width: (s.width * k).rounded(), height: (s.height * k).rounded())
    }

    /// Pages showing a PDF page take that page's own size and shape (slides stay wide).
    func usePDFSizes(notebookId: UUID, pageIds: [UUID]) {
        guard let i = notebooks.firstIndex(where: { $0.id == notebookId }) else { return }
        var map = notebooks[i].pageExtents ?? [:]
        var changed = false
        for pid in pageIds {
            guard let b = pdfBase(notebookId: notebookId, pageId: pid) else { continue }
            var e = map[pid.uuidString] ?? PageExtent()
            e.baseWidth = b.width
            e.baseHeight = b.height
            map[pid.uuidString] = e
            changed = true
        }
        guard changed else { return }
        notebooks[i].pageExtents = map
        persist()
    }

    /// 1.15: PDF pages already in the library take their own size too, unless something is
    /// written on them (the writing would no longer line up with the page).
    private func usePDFSizesOnce() {
        let key = "folio.pdfSizes.v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let fm = FileManager.default
        savingPaused = true
        for nb in notebooks where !nb.isCanvas {
            let ids = nb.pages.filter { pid in
                nb.pageExtents?[pid.uuidString]?.baseWidth == nil
                    && fm.fileExists(atPath: pdfRefURL(nb.id, pid).path)
                    && !fm.fileExists(atPath: inkURL(nb.id, pid).path)
                    && !fm.fileExists(atPath: legacyDrawingURL(nb.id, pid).path)
                    && !fm.fileExists(atPath: elementsURL(nb.id, pid).path)
            }
            if !ids.isEmpty { usePDFSizes(notebookId: nb.id, pageIds: ids) }
        }
        savingPaused = false
    }

    /// PDFs that came with the app are read from inside the app ("bundle:" + path), not copied.
    nonisolated static let bundlePrefix = "bundle:"

    nonisolated private func pdfURL(_ nb: UUID, _ file: String) -> URL {
        if file.hasPrefix(Self.bundlePrefix), let res = Bundle.main.resourceURL {
            return res.appendingPathComponent(String(file.dropFirst(Self.bundlePrefix.count)))
        }
        return notebookDir(nb).appendingPathComponent(file)
    }

    /// The PDF file and page a notebook page shows, if it shows one.
    nonisolated func pdfSource(notebookId: UUID, pageId: UUID) -> (url: URL, index: Int)? {
        guard let ref = pdfRef(notebookId, pageId) else { return nil }
        return (pdfURL(notebookId, ref.file), ref.index)
    }

    /// A notebook showing a PDF that's inside the app (nothing is copied).
    func importBundledPDF(title: String, folderId: UUID?, relativePath: String) -> Notebook? {
        let file = Self.bundlePrefix + relativePath
        guard let doc = PDFDocuments.open(pdfURL(UUID(), file)), doc.numberOfPages > 0 else { return nil }
        let count = min(doc.numberOfPages, 1000)
        let nb = createNotebook(title: title, folderId: folderId,
                                cover: CoverStyle(paletteIndex: Int.random(in: 0..<Theme.coverPalettes.count), pattern: .plain, firstPage: true),
                                template: .blank, paper: .white)
        guard let i = notebooks.firstIndex(where: { $0.id == nb.id }) else { return nil }
        var ids = notebooks[i].pages
        while ids.count < count { ids.append(UUID()) }
        notebooks[i].pages = ids
        persist()
        for (k, pid) in ids.enumerated() {
            savePDFRef(PDFPageRef(file: file, index: k), notebookId: nb.id, pageId: pid)
        }
        usePDFSizes(notebookId: nb.id, pageIds: ids)
        return notebook(nb.id)
    }

    /// Deletes a PDF once no page of the notebook shows it any more.
    private func removeUnusedPDF(_ file: String, notebookId: UUID) {
        guard !file.hasPrefix(Self.bundlePrefix) else { return }
        guard let nb = notebook(notebookId) else { return }
        if nb.pages.contains(where: { pdfRef(notebookId, $0)?.file == file }) { return }
        let url = notebookDir(notebookId).appendingPathComponent(file)
        PDFDocuments.forget(url)
        try? FileManager.default.removeItem(at: url)
    }

    private func copyPageFiles(from srcNb: UUID, page srcPage: UUID, to dstNb: UUID, page dstPage: UUID) {
        flushInk()
        let fm = FileManager.default
        try? fm.createDirectory(at: notebookDir(dstNb), withIntermediateDirectories: true)
        saveDrawing(loadDrawing(notebookId: srcNb, pageId: srcPage), notebookId: dstNb, pageId: dstPage)
        // Files are copied as they are (no re-compressing).
        if let bg = existingBackgroundURL(srcNb, srcPage) {
            let dst = backgroundURL(dstNb, dstPage, ext: bg.pathExtension)
            try? fm.removeItem(at: dst)
            try? fm.copyItem(at: bg, to: dst)
        }
        if let ref = pdfRef(srcNb, srcPage) {
            let dstPDF = notebookDir(dstNb).appendingPathComponent(ref.file)
            if srcNb != dstNb, !ref.file.hasPrefix(Self.bundlePrefix), !fm.fileExists(atPath: dstPDF.path) {
                try? fm.copyItem(at: notebookDir(srcNb).appendingPathComponent(ref.file), to: dstPDF)
            }
            savePDFRef(ref, notebookId: dstNb, pageId: dstPage)
        }
        var elements = loadElements(notebookId: srcNb, pageId: srcPage)
        for i in elements.indices {
            elements[i].id = UUID()
            if let file = elements[i].imageFile, srcNb != dstNb {
                let src = notebookDir(srcNb).appendingPathComponent(file)
                let dst = notebookDir(dstNb).appendingPathComponent(file)
                if !fm.fileExists(atPath: dst.path) { try? fm.copyItem(at: src, to: dst) }
            }
        }
        saveElements(elements, notebookId: dstNb, pageId: dstPage)
    }

    // MARK: Pages

    /// A notebook's recordings and the list of what was written when.
    nonisolated func audioDir(_ id: UUID) -> URL {
        notebookDir(id).appendingPathComponent("Audio", isDirectory: true)
    }

    nonisolated private func notebookDir(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func removeNotebookFiles(_ id: UUID) {
        flushInk()
        try? FileManager.default.removeItem(at: notebookDir(id))
    }

    /// Folio's own ink file for a page.
    nonisolated private func inkURL(_ notebookId: UUID, _ pageId: UUID) -> URL {
        notebookDir(notebookId).appendingPathComponent(pageId.uuidString + ".ink")
    }

    /// Where Folio 1.0–1.5 kept a page's ink (a PencilKit drawing).
    nonisolated private func legacyDrawingURL(_ notebookId: UUID, _ pageId: UUID) -> URL {
        notebookDir(notebookId).appendingPathComponent(pageId.uuidString + ".drawing")
    }

    func loadDrawing(notebookId: UUID, pageId: UUID) -> InkDrawing {
        // Written a moment ago and still on its way to the file.
        if let pending = pendingInk[inkURL(notebookId, pageId)] { return pending.drawing }
        return Self.readDrawing(inkURL(notebookId, pageId), legacy: legacyDrawingURL(notebookId, pageId))
    }

    /// The page's ink if it was written a moment ago and is still on its way to the file.
    func unsavedDrawing(notebookId: UUID, pageId: UUID) -> InkDrawing? {
        pendingInk[inkURL(notebookId, pageId)]?.drawing
    }

    /// A page's ink straight from its file (call `flushInk()` first). Safe off the main thread.
    nonisolated func loadDrawingFromDisk(notebookId: UUID, pageId: UUID) -> InkDrawing {
        Self.readDrawing(inkURL(notebookId, pageId), legacy: legacyDrawingURL(notebookId, pageId))
    }

    nonisolated private static func readDrawing(_ url: URL, legacy: URL) -> InkDrawing {
        if let data = try? Data(contentsOf: url) {
            if let d = InkDrawing(data: data) { return d }
            // Can't be read: keep a copy, so writing on the page doesn't replace what's left of it.
            let copy = url.appendingPathExtension("damaged")
            if !data.isEmpty, !FileManager.default.fileExists(atPath: copy.path) { try? data.write(to: copy) }
        }
        // A page written before Folio had its own pens: convert it (it is saved in the
        // new format the next time the page changes).
        if let data = try? Data(contentsOf: legacy),
           let old = try? PKDrawing(data: data) {
            return InkDrawing(pencilKit: old)
        }
        return InkDrawing()
    }

    /// Saving ink happens off the main thread, so writing on a full page never stutters. Until
    /// the file is written, the ink is kept here and `loadDrawing` hands it back.
    nonisolated private static let inkQueue = DispatchQueue(label: "folio.ink.save", qos: .userInitiated)
    private var pendingInk: [URL: (version: Int, drawing: InkDrawing)] = [:]
    private var inkVersion = 0

    func saveDrawing(_ drawing: InkDrawing, notebookId: UUID, pageId: UUID) {
        let url = inkURL(notebookId, pageId)
        let legacy = legacyDrawingURL(notebookId, pageId)
        pageWrites[pageId, default: 0] += 1
        inkVersion += 1
        let v = inkVersion
        pendingInk[url] = (v, drawing)
        Self.inkQueue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Couldn't be written (no space left?): the ink stays in memory for now.
            guard (try? drawing.dataRepresentation().write(to: url, options: .atomic)) != nil else { return }
            try? fm.removeItem(at: legacy)
            Task { @MainActor [weak self] in
                if self?.pendingInk[url]?.version == v { self?.pendingInk[url] = nil }
            }
        }
    }

    /// Waits until every ink save has reached its file (before copying, deleting or backing up files).
    func flushInk() {
        Self.inkQueue.sync {}
    }

    /// A new page. Blank pages get the notebook's page size; imported pages (`formatted` false)
    /// keep the standard page their picture or PDF page fits.
    func insertPage(notebookId: UUID, at index: Int, formatted: Bool = true) -> UUID? {
        guard let i = notebooks.firstIndex(where: { $0.id == notebookId }) else { return nil }
        let pid = UUID()
        let at = max(0, min(index, notebooks[i].pages.count))
        notebooks[i].pages.insert(pid, at: at)
        if formatted, let e = notebooks[i].newPageExtent {
            var m = notebooks[i].pageExtents ?? [:]
            m[pid.uuidString] = e
            notebooks[i].pageExtents = m
        }
        notebooks[i].modifiedAt = Date()
        persist()
        return pid
    }

    func deletePage(notebookId: UUID, pageId: UUID) {
        guard let i = notebooks.firstIndex(where: { $0.id == notebookId }) else { return }
        notebooks[i].pages.removeAll { $0 == pageId }
        notebooks[i].bookmarks?.removeAll { $0 == pageId }
        notebooks[i].outline?.removeAll { $0.pageId == pageId }
        notebooks[i].pageExtents?[pageId.uuidString] = nil
        notebooks[i].modifiedAt = Date()
        flushInk()
        let fm = FileManager.default
        try? fm.removeItem(at: inkURL(notebookId, pageId))
        try? fm.removeItem(at: legacyDrawingURL(notebookId, pageId))
        try? fm.removeItem(at: elementsURL(notebookId, pageId))
        for ext in ["heic", "jpg"] { try? fm.removeItem(at: backgroundURL(notebookId, pageId, ext: ext)) }
        let pdf = pdfRef(notebookId, pageId)
        try? fm.removeItem(at: pdfRefURL(notebookId, pageId))
        persist()
        if let pdf { removeUnusedPDF(pdf.file, notebookId: notebookId) }
    }

    /// Copies a page (ink, objects and background) and puts the copy right after it.
    func duplicatePage(notebookId: UUID, pageId: UUID) -> UUID? {
        guard let i = notebooks.firstIndex(where: { $0.id == notebookId }),
              let at = notebooks[i].pages.firstIndex(of: pageId) else { return nil }
        let new = UUID()
        copyPageFiles(from: notebookId, page: pageId, to: notebookId, page: new)
        notebooks[i].pages.insert(new, at: at + 1)
        if let e = notebooks[i].pageExtents?[pageId.uuidString] { notebooks[i].pageExtents?[new.uuidString] = e }
        notebooks[i].modifiedAt = Date()
        persist()
        return new
    }

    /// Adds space around pages. When space goes on the top or left, the ink and objects move
    /// with the original page so nothing shifts on the paper.
    func addSpace(notebookId: UUID, pageIds: [UUID], add: PageExtent) {
        guard let i = notebooks.firstIndex(where: { $0.id == notebookId }) else { return }
        var map = notebooks[i].pageExtents ?? [:]
        for pid in pageIds {
            map[pid.uuidString] = (map[pid.uuidString] ?? .zero) + add
            guard add.left != 0 || add.top != 0 else { continue }
            let t = CGAffineTransform(translationX: add.left, y: add.top)
            saveDrawing(loadDrawing(notebookId: notebookId, pageId: pid).transformed(using: t),
                        notebookId: notebookId, pageId: pid)
            var elements = loadElements(notebookId: notebookId, pageId: pid)
            for k in elements.indices {
                elements[k].x += add.left
                elements[k].y += add.top
            }
            saveElements(elements, notebookId: notebookId, pageId: pid)
        }
        notebooks[i].pageExtents = map
        notebooks[i].modifiedAt = Date()
        persist()
    }

    /// Pastes a copy of a page (from any notebook) into a notebook at `index`.
    func copyPage(from srcNb: UUID, pageId: UUID, into dstNb: UUID, at index: Int) -> UUID? {
        guard let i = notebooks.firstIndex(where: { $0.id == dstNb }) else { return nil }
        let new = UUID()
        copyPageFiles(from: srcNb, page: pageId, to: dstNb, page: new)
        notebooks[i].pages.insert(new, at: max(0, min(index, notebooks[i].pages.count)))
        if let e = notebook(srcNb)?.pageExtents?[pageId.uuidString] {
            var m = notebooks[i].pageExtents ?? [:]
            m[new.uuidString] = e
            notebooks[i].pageExtents = m
        }
        notebooks[i].modifiedAt = Date()
        persist()
        return new
    }

    func movePage(notebookId: UUID, from: Int, to: Int) {
        guard let i = notebooks.firstIndex(where: { $0.id == notebookId }) else { return }
        var pages = notebooks[i].pages
        guard pages.indices.contains(from) else { return }
        let p = pages.remove(at: from)
        pages.insert(p, at: max(0, min(to, pages.count)))
        notebooks[i].pages = pages
        persist()
    }

    /// Puts a notebook's pages in a new order (the same pages, rearranged).
    func setPageOrder(notebookId: UUID, pages: [UUID]) {
        guard let i = notebooks.firstIndex(where: { $0.id == notebookId }),
              pages.count == notebooks[i].pages.count, Set(pages) == Set(notebooks[i].pages) else { return }
        notebooks[i].pages = pages
        notebooks[i].modifiedAt = Date()
        persist()
    }
}

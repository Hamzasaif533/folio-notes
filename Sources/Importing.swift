import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Picking files

/// The iOS file picker, shown straight from UIKit. It hands back copies of the picked files
/// (no "security scoped" access needed), which is also what LiveContainer's file picker fix
/// expects. SwiftUI's file importer did nothing at all there.
final class DocumentPicker: NSObject, UIDocumentPickerDelegate {
    private static var current: DocumentPicker?
    private let onPick: ([URL]) -> Void

    private init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

    /// Returns false when there's nothing on screen to show the picker from.
    @discardableResult
    static func present(types: [UTType], multiple: Bool, onPick: @escaping ([URL]) -> Void) -> Bool {
        guard let top = UIApplication.topViewController() else { return false }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = multiple
        picker.shouldShowFileExtensions = true
        let d = DocumentPicker(onPick: onPick)
        current = d
        picker.delegate = d
        top.present(picker, animated: true)
        return true
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        // Copy right away, while the picked files are certainly there.
        let local = urls.compactMap(ImportInbox.localCopy)
        let done = onPick
        Self.current = nil
        DispatchQueue.main.async { done(local) }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Self.current = nil
    }
}

extension UIApplication {
    /// The screen in front, to present from.
    static func topViewController() -> UIViewController? {
        let scenes = shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

// MARK: - Files arriving from outside

/// Files sent to Folio from other apps ("Open in Folio", the share sheet), files dropped in
/// Folio's "Import" folder in the Files app, and PDFs pasted from the clipboard.
/// Each becomes a new notebook.
final class ImportInbox: ObservableObject {
    static let shared = ImportInbox()
    @Published var pending: [URL] = []

    private static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    /// Put a PDF here with the Files app ("On My iPad › Folio › Import") and it's imported next time Folio opens.
    static var importFolder: URL {
        let d = documents.appendingPathComponent("Import", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func isSupported(_ url: URL) -> Bool {
        guard let t = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return FileImporter.types.contains { t.conforms(to: $0) }
    }

    /// A copy of the file in Folio's own temporary folder (so it stays readable).
    static func localCopy(_ url: URL) -> URL? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolioImport", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = url.lastPathComponent.isEmpty ? "Imported.pdf" : url.lastPathComponent
        let dst = dir.appendingPathComponent(name)
        if (try? FileManager.default.copyItem(at: url, to: dst)) != nil { return dst }
        // Some providers only allow reading the data.
        var coordError: NSError?
        var copied = false
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordError) { u in
            if let data = try? Data(contentsOf: u), (try? data.write(to: dst)) != nil { copied = true }
        }
        return copied ? dst : nil
    }

    /// "Open in Folio" / share sheet.
    func receive(_ url: URL) {
        guard url.isFileURL else { return }
        if let copy = Self.localCopy(url) {
            pending.append(copy)
            // iOS leaves its own copy in Documents/Inbox; it's not needed any more.
            if url.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Files waiting in the Import folder (and anything iOS left in Inbox).
    func scan() {
        let fm = FileManager.default
        for dir in [Self.importFolder, Self.documents.appendingPathComponent("Inbox", isDirectory: true)] {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey],
                                                          options: [.skipsHiddenFiles]) else { continue }
            for f in files where Self.isSupported(f) {
                if let copy = Self.localCopy(f) {
                    pending.append(copy)
                    try? fm.removeItem(at: f)
                }
            }
        }
    }

    /// PDFs (or pictures) copied with the share sheet's "Copy", or a file copied in the Files app.
    static func fromClipboard() -> [URL] {
        let pb = UIPasteboard.general
        var out: [URL] = []
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolioImport", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (i, item) in pb.items.enumerated() {
            let n = pb.items.count > 1 ? " \(i + 1)" : ""
            if let fileURL = item.values.compactMap({ $0 as? URL }).first(where: { $0.isFileURL && isSupported($0) }),
               let copy = localCopy(fileURL) {
                out.append(copy)
                continue
            }
            if let entry = item.first(where: { UTType($0.key)?.conforms(to: .pdf) ?? false }) {
                let data = (entry.value as? Data) ?? (entry.value as? String).flatMap { $0.data(using: .utf8) }
                if let data, data.starts(with: Array("%PDF".utf8)) {
                    let dst = dir.appendingPathComponent("Pasted PDF\(n).pdf")
                    if (try? data.write(to: dst)) != nil { out.append(dst); continue }
                }
            }
            if let img = item.values.compactMap({ v -> UIImage? in
                if let i = v as? UIImage { return i }
                if let d = v as? Data { return UIImage(data: d) }
                return nil
            }).first, let png = img.pngData() {
                let dst = dir.appendingPathComponent("Pasted Picture\(n).png")
                if (try? png.write(to: dst)) != nil { out.append(dst) }
            }
        }
        return out
    }
}

// MARK: - Turning a file into a notebook

@MainActor
enum ImportRunner {
    /// A PDF, Word document, PowerPoint or picture as a new notebook. Nil when it can't be read.
    static func notebook(from url: URL, folderId: UUID?, store: LibraryStore, title name: String? = nil) async -> Notebook? {
        let typed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = typed.isEmpty ? url.deletingPathExtension().lastPathComponent : typed
        // A PDF is kept as the PDF itself: sharp at any zoom and small on disk.
        if FileImporter.isPDF(url),
           let nb = FileImporter.withAccess(to: url, { store.importPDFNotebook(title: title, folderId: folderId, url: url) }) {
            return nb
        }
        // Word and PowerPoint files become a PDF: sharp text, slides stay wide, little space.
        if let pdf = await FileImporter.officePDF(url) {
            defer { try? FileManager.default.removeItem(at: pdf) }
            if let nb = store.importPDFNotebook(title: title, folderId: folderId, url: pdf) { return nb }
        }
        let images = await FileImporter.pages(from: url)
        return store.importNotebook(title: title, folderId: folderId, pages: images)
    }

    /// Adds a file's pages to the end of a notebook. Returns how many pages were added.
    static func append(_ url: URL, to notebookId: UUID, store: LibraryStore) async -> Int {
        if FileImporter.isPDF(url) {
            let n = FileImporter.withAccess(to: url) { store.appendPDF(url, to: notebookId) }
            if n > 0 { return n }
        }
        if let pdf = await FileImporter.officePDF(url) {
            defer { try? FileManager.default.removeItem(at: pdf) }
            let n = store.appendPDF(pdf, to: notebookId)
            if n > 0 { return n }
        }
        let images = await FileImporter.pages(from: url)
        return store.appendImages(images, to: notebookId)
    }

    /// Runs what was chosen in the Add File sheet.
    static func run(_ plan: ImportChoice, store: LibraryStore,
                    progress: (String) -> Void) async -> ImportResult {
        var made: [Notebook] = [], failed: [String] = []
        var pagesAdded = 0
        var target: UUID?
        switch plan.destination {
        case .existing(let id): target = id
        case .newNotebook: break
        }
        for (i, url) in plan.urls.enumerated() {
            let name = plan.names.indices.contains(i) ? plan.names[i] : ""
            progress(name.isEmpty ? url.deletingPathExtension().lastPathComponent : name)
            await Task.yield()
            if let t = target {
                let n = await append(url, to: t, store: store)
                if n > 0 { pagesAdded += n } else { failed.append(url.lastPathComponent) }
            } else if let nb = await notebook(from: url, folderId: plan.folderId, store: store,
                                              title: plan.combine ? plan.combinedName : name) {
                made.append(nb)
                // Combining: the other files go into this first notebook.
                if plan.combine { target = nb.id }
            } else {
                failed.append(url.lastPathComponent)
            }
            if url.path.contains("/FolioImport/") { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        }
        if case .existing(let id) = plan.destination, let nb = store.notebook(id) {
            return ImportResult(made: pagesAdded > 0 ? [nb] : [], failed: failed,
                                customTitle: pagesAdded > 0 ? "Added to “\(nb.title)”" : nil,
                                customMessage: pagesAdded > 0 ? "\(pagesAdded) page\(pagesAdded == 1 ? "" : "s") added at the end." : nil)
        }
        if plan.combine, let nb = made.first.flatMap({ store.notebook($0.id) }) {
            return ImportResult(made: [nb], failed: failed, customTitle: "Imported “\(nb.title)”",
                                customMessage: failed.isEmpty ? "\(plan.urls.count) files in one notebook, \(nb.pages.count) pages." : nil)
        }
        return ImportResult(made: made, failed: failed)
    }

    /// Imports several files one after another. `progress` gets each file's name as it starts.
    static func notebooks(from urls: [URL], folderId: UUID?, store: LibraryStore,
                          progress: (String) -> Void) async -> (made: [Notebook], failed: [String]) {
        var made: [Notebook] = [], failed: [String] = []
        for url in urls {
            progress(url.deletingPathExtension().lastPathComponent)
            await Task.yield()
            if let nb = await notebook(from: url, folderId: folderId, store: store) {
                made.append(nb)
            } else {
                failed.append(url.lastPathComponent)
            }
            // Our temporary copy isn't needed once it's in the library.
            if url.path.contains("/FolioImport/") { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        }
        return (made, failed)
    }
}

/// What happened after importing, for the alert.
struct ImportResult: Identifiable {
    let id = UUID()
    let made: [Notebook]
    let failed: [String]
    var customTitle: String? = nil
    var customMessage: String? = nil

    var title: String {
        if let customTitle { return customTitle }
        if made.isEmpty { return "Couldn't Import" }
        return made.count == 1 ? "Imported “\(made[0].title)”" : "Imported \(made.count) Files"
    }

    var message: String {
        if let customMessage { return customMessage }
        if failed.isEmpty { return made.count == 1 ? "It's a new notebook in your library." : "Each one is a new notebook." }
        return "These couldn't be read: " + failed.joined(separator: ", ")
    }
}

// MARK: - Asking where a file goes

/// What to do with files being added: names, and a new notebook (in a folder) or the end of an
/// existing notebook.
struct ImportChoice {
    enum Destination: Equatable { case newNotebook, existing(UUID) }
    var urls: [URL]
    var names: [String]
    var destination: Destination = .newNotebook
    var folderId: UUID?
    /// Several files into one new notebook.
    var combine = false
    var combinedName = ""
}

/// Files waiting for the Add File sheet.
struct ImportPlan: Identifiable {
    let id = UUID()
    let urls: [URL]
    let folderId: UUID?
}

/// Asked whenever files come in: what to call them, and whether each becomes a new notebook (in
/// which folder), all go into one notebook, or the pages are added to a notebook you already have.
struct ImportSheet: View {
    @EnvironmentObject var store: LibraryStore
    let plan: ImportPlan
    let onImport: (ImportChoice) -> Void
    let onCancel: () -> Void

    @State private var names: [String] = []
    @State private var toExisting = false
    @State private var folderId: UUID?
    @State private var combine = false
    @State private var combinedName = ""
    @State private var target: UUID?
    @State private var search = ""

    private var many: Bool { plan.urls.count > 1 }

    private var candidates: [Notebook] {
        let list = store.sorted(store.activeNotebooks.filter { !$0.isCanvas }, by: .modified)
        return search.isEmpty ? list : list.filter { $0.title.localizedCaseInsensitiveContains(search) }
    }

    private var canImport: Bool { !toExisting || target != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Add as", selection: $toExisting) {
                        Text(many ? "New Notebooks" : "New Notebook").tag(false)
                        Text("Add to a Notebook").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                if !toExisting {
                    if many {
                        Section {
                            Toggle("Combine into One Notebook", isOn: $combine.animation())
                        } footer: {
                            Text(combine ? "The files' pages go one after another in a single notebook."
                                         : "Each file becomes its own notebook.")
                        }
                    }
                    if combine {
                        Section("Name") {
                            TextField("Notebook name", text: $combinedName)
                        }
                    } else {
                        Section(many ? "Names" : "Name") { nameFields }
                    }
                    Section("Folder") {
                        Picker("Put it in", selection: $folderId) {
                            Label("Unfiled", systemImage: "tray").tag(UUID?.none)
                            ForEach(store.folderTree(), id: \.folder.id) { item in
                                Text(String(repeating: "   ", count: item.depth) + item.folder.name)
                                    .tag(UUID?.some(item.folder.id))
                            }
                        }
                    }
                } else {
                    Section {
                        TextField("Search notebooks", text: $search)
                        if candidates.isEmpty {
                            Text("No notebooks").foregroundStyle(.secondary)
                        }
                        ForEach(candidates) { nb in
                            Button { target = nb.id } label: {
                                HStack(spacing: 12) {
                                    NotebookCoverView(cover: nb.cover, notebook: nb)
                                        .frame(width: 30, height: 40)
                                        .clipShape(RoundedRectangle(cornerRadius: 3))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(nb.title).foregroundStyle(Color.primary).lineLimit(1)
                                        Text("\(nb.pages.count) pages · " + (nb.folderId.map { store.folderPath($0) } ?? "Unfiled"))
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    if target == nb.id {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.action)
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("Add the pages to the end of")
                    }
                }
            }
            .navigationTitle(many ? "Add \(plan.urls.count) Files" : "Add File")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(toExisting ? "Add" : "Import") {
                        onImport(ImportChoice(urls: plan.urls, names: names,
                                              destination: toExisting ? .existing(target!) : .newNotebook,
                                              folderId: folderId, combine: many && combine,
                                              combinedName: combinedName))
                    }
                    .bold()
                    .disabled(!canImport)
                }
            }
        }
        .onAppear {
            names = plan.urls.map { $0.deletingPathExtension().lastPathComponent }
            combinedName = names.first ?? ""
            folderId = plan.folderId
        }
    }

    @ViewBuilder
    private var nameFields: some View {
        ForEach(names.indices, id: \.self) { i in
            HStack {
                Image(systemName: icon(plan.urls[i])).foregroundStyle(.secondary).frame(width: 22)
                TextField("Name", text: Binding(get: { names.indices.contains(i) ? names[i] : "" },
                                                set: { if names.indices.contains(i) { names[i] = $0 } }))
            }
        }
    }

    private func icon(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "pdf": return "doc.richtext"
        case "doc", "docx": return "doc.text"
        case "ppt", "pptx": return "rectangle.on.rectangle"
        default: return "photo"
        }
    }
}

// MARK: - Showing the Add File sheet from anywhere

/// Shows the Add File sheet on top of whatever is on screen. Files shared to Folio while a
/// notebook is open used to be lost: the sheet belonged to the library, which the notebook covers.
@MainActor
enum ImportSheetHost {
    private static weak var shown: UIViewController?
    private static var urls: [URL] = []
    private static var folderId: UUID?

    static func show(urls new: [URL], folderId f: UUID?, store: LibraryStore,
                     run: @escaping (ImportChoice) -> Void) {
        guard !new.isEmpty else { return }
        if let vc = shown, vc.presentingViewController != nil {
            // Already asking about other files: these join them.
            urls += new
            vc.dismiss(animated: false) { present(store: store, run: run) }
            return
        }
        urls = new
        folderId = f
        present(store: store, run: run)
    }

    private static func present(store: LibraryStore, run: @escaping (ImportChoice) -> Void, attempt: Int = 0) {
        let plan = ImportPlan(urls: urls, folderId: folderId)
        let sheet = ImportSheet(plan: plan,
                                onImport: { choice in close { run(choice) } },
                                onCancel: {
                                    for u in plan.urls where u.path.contains("/FolioImport/") {
                                        try? FileManager.default.removeItem(at: u.deletingLastPathComponent())
                                    }
                                    close {}
                                })
            .environmentObject(store)
        let host = UIHostingController(rootView: AnyView(sheet))
        host.modalPresentationStyle = .formSheet
        host.isModalInPresentation = true
        // iOS quietly refuses to show a sheet while the app is still coming back from the app the
        // file was shared from, or while a notebook is opening or closing: wait and try again.
        func retry() {
            guard attempt < 30 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { present(store: store, run: run, attempt: attempt + 1) }
        }
        guard UIApplication.shared.applicationState == .active,
              let top = UIApplication.topViewController(),
              !top.isBeingPresented, !top.isBeingDismissed, top.transitionCoordinator == nil else {
            retry()
            return
        }
        shown = host
        top.present(host, animated: true)
        // Make sure it really came up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            guard shown === host, host.presentingViewController == nil else { return }
            shown = nil
            retry()
        }
    }

    private static func close(_ then: @escaping () -> Void) {
        let vc = shown
        shown = nil
        urls = []
        if let vc { vc.dismiss(animated: true) { then() } } else { then() }
    }

    /// The outcome of an import, shown over whatever is on screen.
    static func showResult(_ r: ImportResult, open: @escaping (Notebook) -> Void) {
        let alert = UIAlertController(title: r.title, message: r.message, preferredStyle: .alert)
        if r.made.count == 1, r.failed.isEmpty {
            let nb = r.made[0]
            alert.addAction(UIAlertAction(title: "Later", style: .cancel))
            alert.addAction(UIAlertAction(title: "Open", style: .default) { _ in open(nb) })
        } else {
            alert.addAction(UIAlertAction(title: "OK", style: .default))
        }
        UIApplication.topViewController()?.present(alert, animated: true)
    }
}

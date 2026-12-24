import SwiftUI
import UniformTypeIdentifiers

// MARK: - New notebook defaults

/// What a new notebook starts with (Settings > Notebooks).
enum NotebookDefaults {
    static var template: PageTemplate {
        PageTemplate(rawValue: UserDefaults.standard.string(forKey: "folio.defaultTemplate") ?? "") ?? .ruled
    }
    static var paper: PaperColor {
        PaperColor(rawValue: UserDefaults.standard.string(forKey: "folio.defaultPaper") ?? "") ?? .white
    }
    static var format: PageFormat {
        let size = PageSize(rawValue: UserDefaults.standard.string(forKey: "folio.defaultSize") ?? "") ?? .a4
        return PageFormat(size: size, landscape: UserDefaults.standard.bool(forKey: "folio.defaultLandscape"))
    }
}

/// Where each notebook was left, so it opens there next time.
enum LastPages {
    private static let key = "folio.lastPages"
    static var enabled: Bool { UserDefaults.standard.object(forKey: "folio.resumePage") as? Bool ?? true }

    static func page(for id: UUID) -> Int? {
        guard enabled else { return nil }
        return (UserDefaults.standard.dictionary(forKey: key) as? [String: Int])?[id.uuidString]
    }

    static func set(_ page: Int, for id: UUID) {
        var d = (UserDefaults.standard.dictionary(forKey: key) as? [String: Int]) ?? [:]
        guard d[id.uuidString] != page else { return }
        d[id.uuidString] = page
        UserDefaults.standard.set(d, forKey: key)
    }
}

/// What a double-tap on Apple Pencil does.
enum PencilTapAction: String, CaseIterable, Identifiable {
    case eraser, quickMenu, nothing
    var id: String { rawValue }
    var title: String {
        switch self {
        case .eraser: return "Switch to Eraser and Back"
        case .quickMenu: return "Show Quick Menu"
        case .nothing: return "Do Nothing"
        }
    }
    static var current: PencilTapAction {
        PencilTapAction(rawValue: UserDefaults.standard.string(forKey: "folio.pencilTap") ?? "") ?? .eraser
    }
}

// MARK: - Backups

/// Copies the whole library (Documents/Folio) into a folder you pick, e.g. iCloud Drive or
/// On My iPad, so a lost app (or a refresh gone wrong) doesn't lose your notes.
enum AutoBackup {
    enum Frequency: String, CaseIterable, Identifiable {
        case off, daily, weekly
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var interval: TimeInterval { self == .daily ? 86_400 : 7 * 86_400 }
    }

    static let frequencyKey = "folio.backup"
    private static let bookmarkKey = "folio.backupFolder"
    static let lastKey = "folio.backupLast"
    private static let prefix = "Folio Backup "
    private static let keep = 3
    private static var running = false

    static var frequency: Frequency {
        Frequency(rawValue: UserDefaults.standard.string(forKey: frequencyKey) ?? "") ?? .off
    }

    static var lastBackup: Date? {
        let t = UserDefaults.standard.double(forKey: lastKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    /// The picked folder (it keeps working across launches through a bookmark).
    static var folder: URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { return nil }
        if stale, url.startAccessingSecurityScopedResource() {
            if let fresh = try? url.bookmarkData() { UserDefaults.standard.set(fresh, forKey: bookmarkKey) }
            url.stopAccessingSecurityScopedResource()
        }
        return url
    }

    static func setFolder(_ url: URL) -> Bool {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? url.bookmarkData() else { return false }
        UserDefaults.standard.set(data, forKey: bookmarkKey)
        return true
    }

    @MainActor
    static func runIfDue(store: LibraryStore) {
        let f = frequency
        guard f != .off, folder != nil else { return }
        if let last = lastBackup, Date().timeIntervalSince(last) < f.interval { return }
        // Nothing written since the last backup: another full copy would only take up space.
        if let last = lastBackup, let changed = store.notebooks.map(\.modifiedAt).max(), changed < last { return }
        backUp(store: store) { _ in }
    }

    /// Makes a backup now. Calls back on the main thread with an error message, or nil when it worked.
    @MainActor
    static func backUp(store: LibraryStore, done: @escaping (String?) -> Void) {
        guard !running else { done("A backup is already running."); return }
        guard let dest = folder else { done("Pick a backup folder first."); return }
        running = true
        store.flushAll()
        StudyLog.shared.flush()
        let source = store.root
        DispatchQueue.global(qos: .utility).async {
            let error = copyLibrary(from: source, into: dest)
            DispatchQueue.main.async {
                running = false
                if error == nil { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastKey) }
                done(error)
            }
        }
    }

    private static func copyLibrary(from source: URL, into dest: URL) -> String? {
        let ok = dest.startAccessingSecurityScopedResource()
        defer { if ok { dest.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH.mm"
        let target = dest.appendingPathComponent(prefix + df.string(from: Date()), isDirectory: true)
        var failure: String?
        var coordError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordError) { url in
            do {
                if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
                try fm.copyItem(at: source, to: url)
            } catch {
                failure = error.localizedDescription
                // Half a backup would count as one of the three that are kept.
                try? fm.removeItem(at: url)
            }
        }
        if let coordError { return coordError.localizedDescription }
        if let failure { return failure }
        // Keep the newest few.
        if let items = try? fm.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil) {
            let old = items.filter { $0.lastPathComponent.hasPrefix(prefix) }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
                .dropFirst(keep)
            for u in old { try? fm.removeItem(at: u) }
        }
        return nil
    }

    /// Replaces the library with a backup folder. The library as it was is kept first, in
    /// Application Support (iOS never clears that on its own, unlike Caches).
    @MainActor
    static func restore(from backup: URL, store: LibraryStore, done: @escaping (String?) -> Void) {
        store.flushAll()
        StudyLog.shared.flush()
        let root = store.root
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = backup.startAccessingSecurityScopedResource()
            defer { if ok { backup.stopAccessingSecurityScopedResource() } }
            let fm = FileManager.default
            var failure: String?
            var coordError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: backup, options: [], error: &coordError) { src in
                guard fm.fileExists(atPath: src.appendingPathComponent("library.json").path) else {
                    failure = "That folder isn't a Folio backup (it has no library.json)."
                    return
                }
                do {
                    let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    try fm.createDirectory(at: support, withIntermediateDirectories: true)
                    let before = support.appendingPathComponent("Folio before restore", isDirectory: true)
                    if fm.fileExists(atPath: before.path) { try fm.removeItem(at: before) }
                    // An older safety copy left in Caches by Folio 1.17 and before.
                    let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                    try? fm.removeItem(at: caches.appendingPathComponent("Folio before restore", isDirectory: true))
                    try fm.moveItem(at: root, to: before)
                    do {
                        try fm.copyItem(at: src, to: root)
                    } catch {
                        // Put the library back as it was (whatever was copied is in the way).
                        try? fm.removeItem(at: root)
                        try? fm.moveItem(at: before, to: root)
                        throw error
                    }
                    // A backup from before the Study page has no study history: keep the one here.
                    let study = root.appendingPathComponent(StudyLog.fileName)
                    if !fm.fileExists(atPath: study.path) {
                        try? fm.copyItem(at: before.appendingPathComponent(StudyLog.fileName), to: study)
                    }
                } catch {
                    failure = error.localizedDescription
                }
            }
            DispatchQueue.main.async {
                if failure == nil && coordError == nil { store.reloadFromDisk() }
                done(failure ?? coordError?.localizedDescription)
            }
        }
    }
}

// MARK: - Storage

enum StorageInfo {
    static var cacheDirs: [URL] {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return ["FolioCovers", "FolioText"].map { caches.appendingPathComponent($0, isDirectory: true) }
    }

    static func size(of url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in e {
            total += Int64((try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    static func clearCaches() {
        for d in cacheDirs { try? FileManager.default.removeItem(at: d) }
    }

    static func text(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Settings screen

/// App-wide settings, from the notebooks page.
struct LibrarySettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var tools: ToolState
    @EnvironmentObject var themes: ThemeCenter
    @ObservedObject private var power = Power.shared

    @AppStorage("folio.lazyPages") private var lazyPages = true
    @AppStorage("folio.pageLayout") private var pageLayout: PageLayout = PageLayout.saved
    @AppStorage("folio.resumePage") private var resumePage = true
    @AppStorage("folio.startFitPage") private var startFitPage = false
    @AppStorage("folio.defaultTemplate") private var defaultTemplate: PageTemplate = .ruled
    @AppStorage("folio.defaultPaper") private var defaultPaper: PaperColor = .white
    @AppStorage("folio.defaultSize") private var defaultSize: PageSize = .a4
    @AppStorage("folio.defaultLandscape") private var defaultLandscape = false
    @AppStorage("folio.pencilTap") private var pencilTap: PencilTapAction = .eraser
    @AppStorage("folio.scribbleErase") private var scribbleErase = true
    @AppStorage("folio.circleLasso") private var circleLasso = true
    @AppStorage("folio.holdToSnap") private var holdToSnap = true
    @AppStorage("folio.straightHighlighter") private var straightHighlighter = false
    @AppStorage(AutoBackup.frequencyKey) private var backupFrequency: AutoBackup.Frequency = .off
    @AppStorage(AutoBackup.lastKey) private var lastBackup: Double = 0

    private enum FolderPick { case backupFolder, restore }
    @State private var folderPick: FolderPick = .backupFolder
    @State private var pickingFolder = false
    @State private var restoreURL: URL?
    @State private var backupMessage: String?
    @State private var working = false
    @State private var librarySize: Int64?
    @State private var cacheSize: Int64?
    @State private var folderName = AutoBackup.folder?.lastPathComponent

    var body: some View {
        NavigationStack {
            Form {
                batterySection
                meterSection
                lookSection
                writingSection
                notebooksSection
                filesSection
                performanceSection
                aboutSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await measureStorage() }
            .task {
                while !Task.isCancelled {
                    power.refreshMeter()
                    try? await Task.sleep(for: .seconds(20))
                }
            }
            // One picker for both (two file pickers on one screen don't both work).
            .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
                guard case .success(let url) = result else { return }
                if folderPick == .restore {
                    restoreURL = url
                } else if AutoBackup.setFolder(url) {
                    folderName = url.lastPathComponent
                    if backupFrequency == .off { backupFrequency = .daily }
                }
            }
            .confirmationDialog("Replace all your notebooks with this backup?",
                                isPresented: Binding(get: { restoreURL != nil }, set: { if !$0 { restoreURL = nil } }),
                                titleVisibility: .visible) {
                Button("Replace Library", role: .destructive) {
                    guard let url = restoreURL else { return }
                    working = true
                    AutoBackup.restore(from: url, store: store) { error in
                        working = false
                        backupMessage = error ?? "Backup restored."
                    }
                    restoreURL = nil
                }
            } message: {
                Text("Your library as it is now is kept inside the app until the next restore.")
            }
            .alert("Backup", isPresented: Binding(get: { backupMessage != nil }, set: { if !$0 { backupMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(backupMessage ?? "")
            }
        }
    }

    // MARK: Battery

    private var batterySection: some View {
        Section {
            Picker("Battery Saver", selection: $power.mode) {
                ForEach(SaverMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if power.mode == .auto {
                Stepper("Turn on below \(power.threshold)% battery", value: $power.threshold, in: 10...60, step: 5)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Dim Screen")
                    Spacer()
                    Text(power.dim < 0.01 ? "Off" : "\(Int((power.dim * 100).rounded()))% darker")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $power.dim, in: 0...0.5, step: 0.05)
            }
            HStack {
                Text("Right Now")
                Spacer()
                Label(power.active ? "Saving battery" : "Off", systemImage: power.active ? "leaf.fill" : "leaf")
                    .foregroundStyle(power.active ? .green : .secondary)
            }
        } header: {
            Text("Battery Saver")
        } footer: {
            Text("Dims the screen while Folio is open (the screen uses the most battery), uses plain bars instead of Liquid Glass, turns off animations, keeps fewer pages loaded and draws PDFs a little less sharp when you zoom far in. Your pen feels the same. Automatic also turns on in Low Power Mode. Notebooks you have open pick up the change when you open them again.")
        }
    }

    private var meterSection: some View {
        Section {
            HStack {
                Text("This Session")
                Spacer()
                Text(power.meterText).foregroundStyle(.secondary).monospacedDigit()
            }
            Button("Start Measuring Again") { power.resetMeter() }
        } header: {
            Text("Battery Meter")
        } footer: {
            Text("Counts only the time Folio is on screen and not charging. Use it to compare days: with Battery Saver on or off, in LiveContainer or installed on its own. iPadOS reports battery in whole steps, so give it at least 20 minutes.")
        }
    }

    // MARK: Look

    private var lookSection: some View {
        Section {
            Picker("Glass", selection: $power.glassStyle) {
                ForEach(GlassStyle.allCases) { Text($0.title).tag($0) }
            }
            Picker("Appearance", selection: $themes.appearance) {
                ForEach(Appearance.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Reduce Animations", isOn: $power.reduceMotion)
        } header: {
            Text("Look")
        } footer: {
            Text("Clear glass is the most see-through. Solid uses no glass at all and is the lightest on battery.")
        }
    }

    // MARK: Writing

    private var writingSection: some View {
        Section("Writing") {
            Picker("Stylus", selection: $tools.inputMode) {
                ForEach(DrawingInput.allCases) { Text($0.title).tag($0) }
            }
            Picker("Pencil Double-Tap", selection: $pencilTap) {
                ForEach(PencilTapAction.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Back to Pen After Erasing", isOn: $tools.eraserReturns)
            Toggle("Hold to Snap Shapes", isOn: $holdToSnap)
            Toggle("Scribble to Erase", isOn: $scribbleErase)
            Toggle("Circle Then Tap to Select", isOn: $circleLasso)
            Toggle("Straight Highlighter", isOn: $straightHighlighter)
        }
    }

    // MARK: Notebooks

    private var notebooksSection: some View {
        Section {
            Picker("Page Layout", selection: $pageLayout) {
                ForEach(PageLayout.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
            }
            Toggle("Open Where I Left Off", isOn: $resumePage)
            Picker("Start Zoom", selection: $startFitPage) {
                Text("Fit Width").tag(false)
                Text("Fit Whole Page").tag(true)
            }
            Picker("New Notebook Paper", selection: $defaultTemplate) {
                ForEach(PageTemplate.allCases) { Text($0.title).tag($0) }
            }
            Picker("New Notebook Colour", selection: $defaultPaper) {
                ForEach(PaperColor.allCases) { Text($0.title).tag($0) }
            }
            Picker("New Notebook Size", selection: $defaultSize) {
                ForEach(PageSize.allCases) { Text($0.title).tag($0) }
            }
            Toggle("New Notebooks Sideways", isOn: $defaultLandscape)
        } header: {
            Text("Notebooks")
        } footer: {
            Text("Start Zoom applies to Vertical layout. New notebooks start with this paper, colour and size; you can still change them when you make one.")
        }
    }

    // MARK: Files

    private var filesSection: some View {
        Section {
            Picker("Auto Backup", selection: $backupFrequency) {
                ForEach(AutoBackup.Frequency.allCases) { Text($0.title).tag($0) }
            }
            Button {
                folderPick = .backupFolder
                pickingFolder = true
            } label: {
                HStack {
                    Text("Backup Folder")
                    Spacer()
                    Text(folderName ?? "Choose…").foregroundStyle(.secondary)
                }
            }
            Button {
                working = true
                AutoBackup.backUp(store: store) { error in
                    working = false
                    backupMessage = error ?? "Your library was copied to \(folderName ?? "the backup folder")."
                }
            } label: {
                HStack {
                    Text("Back Up Now")
                    Spacer()
                    if working { ProgressView() }
                }
            }
            .disabled(folderName == nil || working)
            Button("Restore From Backup…") { folderPick = .restore; pickingFolder = true }
                .disabled(working)
            HStack {
                Text("Last Backup")
                Spacer()
                Text(lastBackup > 0 ? Date(timeIntervalSince1970: lastBackup).formatted(date: .abbreviated, time: .shortened) : "Never")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Notebooks")
                Spacer()
                Text(librarySize.map(StorageInfo.text) ?? "…").foregroundStyle(.secondary)
            }
            HStack {
                Text("Covers and Search")
                Spacer()
                Text(cacheSize.map(StorageInfo.text) ?? "…").foregroundStyle(.secondary)
            }
            Button("Clear Covers and Search Cache") {
                StorageInfo.clearCaches()
                Task { await measureStorage() }
            }
        } header: {
            Text("Your Files")
        } footer: {
            Text("Backups go to a folder you pick (iCloud Drive or On My iPad) and the newest 3 are kept. Restoring replaces every notebook with the backup. This is also the way to move your notes to a new install. Files that came with the app aren't copied, since the app already has them. The cache refills by itself.")
        }
    }

    private func measureStorage() async {
        let root = store.root
        let sizes = await Task.detached(priority: .utility) {
            (StorageInfo.size(of: root), StorageInfo.cacheDirs.reduce(Int64(0)) { $0 + StorageInfo.size(of: $1) })
        }.value
        librarySize = sizes.0
        cacheSize = sizes.1
    }

    // MARK: Performance

    private var performanceSection: some View {
        Section {
            Toggle("Load Only Nearby Pages", isOn: $lazyPages)
        } header: {
            Text("Performance")
        } footer: {
            Text("Only the pages around the one you're on are kept in memory, so big notebooks and PDFs open faster and use less battery. Turn it off if pages take a moment to appear when you scroll quickly. Takes effect the next time you open a notebook.")
        }
    }

    // MARK: About

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }

    private var aboutSection: some View {
        Section("About") {
            HStack {
                Text("Version")
                Spacer()
                Text(version).foregroundStyle(.secondary)
            }
            NavigationLink("What's New") { WhatsNewView() }
        }
    }
}

private struct WhatsNewView: View {
    private let latest: [(String, String)] = [
        ("hand.tap", "Undo is now two fingers tapped twice, so zooming no longer undoes by accident. Redo is still one tap with three fingers."),
        ("arrow.up.to.line", "Tapping the top of the screen no longer jumps to the beginning of a notebook or PDF."),
        ("scribble.variable", "Ink stays on the page while you zoom out: the old ink only goes once the new ink is ready."),
        ("chart.bar.fill", "Study: focus time from the Pomodoro timer, a daily goal, your streak, each week as a chart, and time per notebook. It's in the sidebar and in the timer's panel."),
        ("map", "Canvas minimap: see your notes and where you are, tap or drag to go there. If you get lost, tap Back to My Notes. A canvas also opens where you left it."),
        ("sparkles", "Redesigned menus, library, sidebar and timer that follow your theme, with smoother animations. A notebook opens out of its cover."),
        ("doc.text", "Word and PowerPoint files are added as sharp PDF pages, and slides keep their wide shape."),
        ("bolt", "Long notebooks and PDFs open much faster and scroll more smoothly, and saving no longer holds up the screen."),
    ]
    private let layers: [(String, String)] = [
        ("square.3.layers.3d", "Layers: write on separate layers, and show, hide, lock or fade each one. Tap the layer chip, or ••• › Layers. The eraser and lasso only touch the layer you're on."),
        ("doc.plaintext", "Hide the paper: turn off the lines, PDF or picture under your writing (Layers › Show Paper)."),
        ("eyeglasses", "Reading mode opens full screen."),
        ("square.and.arrow.up", "PDFs and page pictures leave out hidden layers."),
        ("app.badge", "A new black-and-white glass icon. With the Clear home screen look on, it turns see-through like the system apps."),
    ]
    private let previous: [(String, String)] = [
        ("calendar.badge.clock", "Review: Folio tells you when to go over a notebook again (spaced repetition). Find it in a notebook's More menu, or the Review list in the library."),
        ("square.grid.3x3", "New templates: Engineering Grid, Drawing Sheet, Isometric, Weekly Planner, 2026–27 Planner, To-Do List and Music, plus Blueprint and Green paper."),
        ("rectangle.split.1x2", "Snap to Pages (in a notebook's ••• menu): scroll freely, and when it stops the nearest page settles in the middle of the screen."),
        ("tray.and.arrow.down", "Adding files asks where they go: rename them, pick a folder, make one notebook from several files, or add them to a notebook you already have."),
        ("camera.viewfinder", "Lasso Screenshot: tap the lasso again, drag over part of the page, then copy, save, share or add the picture."),
        ("safari", "The floating browser moves and resizes smoothly."),
        ("rectangle.portrait", "1.19.1: the Review and Screenshot panels open full size, so nothing is cut off."),
        ("hand.draw", "1.19.2: Snap to Pages scrolls normally, even with a gentle push, then settles on a page. The switch moved to the ••• menu."),
        ("hand.tap", "1.19.3: two- and three-finger taps no longer trigger iPadOS's own undo after a menu or sheet closes."),
        ("square.and.arrow.down", "1.19.3: files shared to Folio (from Google Drive, say) arrive even while a notebook is open."),
        ("highlighter", "1.19.3: highlights, notes and drawings added to a PDF in another app (or by an AI) now show on its pages."),
    ]
    private let items: [(String, String)] = [
        ("leaf", "Battery Saver: dims the screen, plain bars, no animations, fewer pages loaded. Plus a battery meter."),
        ("book", "Two Pages layout, and a layout menu on the bottom-left of a notebook."),
        ("doc.richtext", "PDF pages no longer blink when you zoom in and out."),
        ("checkmark.circle", "Selected pages are clearly ticked in the pages panel."),
        ("hand.raised", "Three-finger tap to redo no longer turns into an iPadOS undo."),
        ("square.on.square", "Clearer Liquid Glass, with Clear, Regular or Solid in Settings."),
        ("externaldrive", "Auto backup to a folder you pick, and restore from a backup."),
        ("gearshape", "More settings: Pencil double-tap, default paper and size, open where you left off."),
    ]

    var body: some View {
        List {
            Section("1.21") {
                ForEach(latest.indices, id: \.self) { i in
                    Label(latest[i].1, systemImage: latest[i].0)
                }
            }
            Section("1.20") {
                ForEach(layers.indices, id: \.self) { i in
                    Label(layers[i].1, systemImage: layers[i].0)
                }
            }
            Section("1.19") {
                ForEach(previous.indices, id: \.self) { i in
                    Label(previous[i].1, systemImage: previous[i].0)
                }
            }
            Section("1.16") {
                ForEach(items.indices, id: \.self) { i in
                    Label(items[i].1, systemImage: items[i].0)
                }
            }
        }
        .navigationTitle("What's New")
    }
}

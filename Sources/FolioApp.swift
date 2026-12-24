import SwiftUI

@main
struct FolioApp: App {
    @StateObject private var store = LibraryStore()
    @StateObject private var tools = ToolState()
    @StateObject private var themes = ThemeCenter()
    @Environment(\.scenePhase) private var scenePhase

    init() { Power.shared.start() }

    var body: some Scene {
        WindowGroup {
            LibraryView()
                // A new theme redraws the whole library in its colours.
                .id(themes.appearanceKey)
                .environmentObject(store)
                .environmentObject(tools)
                .environmentObject(themes)
                .tint(Theme.accent)
                .modifier(PowerAnimations())
                .preferredColorScheme(themes.appearance.scheme)
                // Shown from up here so it stays open while the library behind it changes theme.
                .sheet(isPresented: $themes.showPicker) {
                    ThemePickerView()
                        .environmentObject(themes)
                        .preferredColorScheme(themes.appearance.scheme)
                }
                // "Open in Folio" and the share sheet.
                .onOpenURL { url in ImportInbox.shared.receive(url) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        ImportInbox.shared.scan()
                        AutoBackup.runIfDue(store: store)
                    }
                    // Make sure the last ink saves have reached their files before iOS may close the app.
                    if phase == .background { store.flushAll(); StudyLog.shared.flush() }
                }
        }
    }
}

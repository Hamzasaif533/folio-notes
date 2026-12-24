import SwiftUI

/// The app's few ways of moving, so everything feels the same.
enum Motion {
    /// Things that open, close or are picked: quick, with a little spring.
    static let pop = Animation.spring(response: 0.36, dampingFraction: 0.78)
    /// Things that slide or change size.
    static let smooth = Animation.spring(response: 0.42, dampingFraction: 0.9)
    /// Small changes of colour or a tick.
    static let quick = Animation.snappy(duration: 0.22)
}

extension View {
    /// A menu or panel in the app's theme, light or dark like the rest of the app
    /// (inside a notebook the bars follow the paper instead, so this puts it back).
    func themedPanel() -> some View { modifier(ThemedPanel()) }
}

private struct ThemedPanel: ViewModifier {
    func body(content: Content) -> some View {
        let dark = Theme.isDark
        let fill = Color(uiColor: Theme.panelColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)))
        content
            .background(fill.ignoresSafeArea())
            .environment(\.colorScheme, dark ? .dark : .light)
            .presentationBackground(fill)
    }
}

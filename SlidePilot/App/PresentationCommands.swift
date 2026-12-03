import SwiftUI

/// Starts the presentation of the focused document window (DOC-05, changed).
struct StartPresentationAction {
    let perform: () -> Void

    func callAsFunction() {
        perform()
    }
}

extension FocusedValues {
    @Entry var startPresentation: StartPresentationAction?
}

extension EnvironmentValues {
    /// The same action for the presenter's toolbar, which focused values do not reliably reach.
    @Entry var startPresentation: StartPresentationAction?
}

/// The Presentation menu: Start Presentation first, then the slides, the curtain and the
/// zoom (product-owner decision 2026-12-03, #302). The pointer, drawing, time and break are
/// in the Tools menu.
struct PresentationCommands: Commands {
    var body: some Commands {
        CommandMenu("Presentation") {
            #if os(macOS)
            StartPresentationButton()
            Divider()
            #endif
            SlideNavigationMenuItems()
            Divider()
            CurtainMenuItems()
            Divider()
            ZoomMenuItems()
        }
    }
}

private struct StartPresentationButton: View {
    @FocusedValue(\.startPresentation) private var startPresentation

    var body: some View {
        Button("Start Presentation") {
            startPresentation?()
        }
        .keyboardShortcut("p", modifiers: [.command, .option])
        .disabled(startPresentation == nil)
    }
}

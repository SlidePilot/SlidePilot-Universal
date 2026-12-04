import SlidePilotCore
import SwiftUI

/// Show Navigator in the View menu with the plain **O** (LAY-06).
struct NavigatorMenuItems: View {
    @FocusedValue(\.slideNavigator) private var session

    var body: some View {
        Toggle("Show Navigator", isOn: isOn)
            .plainKeyShortcut("o")
            // Layout changes are locked in draw mode (DRAW-05).
            .disabled(session == nil || session?.drawing.isActive == true)
    }

    private var isOn: Binding<Bool> {
        Binding {
            session?.isNavigatorDisplayed ?? false
        } set: {
            session?.isNavigatorDisplayed = $0
        }
    }
}

/// Search Slides, Next Match and Previous Match in the View menu, with the system's Find,
/// Find Next and Find Previous shortcuts (#169); the app's Edit menu has no Find items.
/// Search Slides opens the navigator and puts the keyboard into its field. The other two
/// move the highlight; Return in the field shows the slide.
struct NavigatorSearchMenuItems: View {
    @FocusedValue(\.slideNavigator) private var presenter
    @FocusedValue(\.navigatorMatches) private var session

    var body: some View {
        Button("Search Slides…") {
            guard let presenter else { return }
            presenter.isNavigatorDisplayed = true
            presenter.navigatorSearch.isFocusRequested = true
        }
        .keyboardShortcut("f")
        // The navigator is locked in draw mode (DRAW-05).
        .disabled(presenter == nil || presenter?.drawing.isActive == true)

        Button("Next Match") {
            guard let session else { return }
            session.navigatorSearch.step(forward: true, in: session)
        }
        .keyboardShortcut("g")
        .disabled(session == nil)

        Button("Previous Match") {
            guard let session else { return }
            session.navigatorSearch.step(forward: false, in: session)
        }
        .keyboardShortcut("g", modifiers: [.command, .shift])
        .disabled(session == nil)
    }
}

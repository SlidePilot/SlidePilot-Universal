import SlidePilotCore
import SwiftUI

/// Show Navigator in the View menu with the plain **O** (LAY-06).
struct NavigatorMenuItems: View {
    @FocusedValue(\.windowCommands) private var commands

    /// Off in draw mode, which locks the layout (DRAW-05), in the Mac presentation window and
    /// while text is typed or a sheet is open (`CommandRules`).
    private var session: PresentationSession? {
        commands?.session(for: .showNavigator)
    }

    var body: some View {
        Toggle("Show Navigator", isOn: isOn)
            .plainKeyShortcut("o")
            .disabled(session == nil)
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
    @FocusedValue(\.windowCommands) private var commands
    @FocusedValue(\.navigatorMatches) private var matches

    var body: some View {
        // The navigator is locked in draw mode (DRAW-05) and stays in the presenter; Search
        // Slides is off under a sheet (`CommandRules`).
        let presenter = commands?.session(for: .searchSlides)
        Button("Search Slides…") {
            guard let presenter else { return }
            presenter.isNavigatorDisplayed = true
            presenter.navigatorSearch.isFocusRequested = true
        }
        .keyboardShortcut("f")
        .disabled(presenter == nil)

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

    /// The session with matches to step through, while the command rules allow it.
    private var session: PresentationSession? {
        commands?.isEnabled(.stepMatches) == true ? matches : nil
    }
}

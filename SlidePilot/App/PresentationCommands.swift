import SwiftUI

/// Starts the presentation of the focused document window, or ends it while it runs
/// (DOC-05, changed 2026-12-03).
struct StartPresentationAction {
    /// Whether the action ends the presentation.
    var isPresenting = false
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

/// The Presentation menu.
struct PresentationCommands: Commands {
    var body: some Commands {
        CommandMenu("Presentation") {
            SlideNavigationMenuItems()
            Divider()
            CurtainMenuItems()
            BreakMenuItems()
            Divider()
            PointerMenuItems()
            Divider()
            ZoomMenuItems()
            #if os(macOS)
            Divider()
            StartPresentationButton()
            PresentationDisplayMenu()
            #endif
        }
    }
}

/// Start Presentation, or End Presentation while it runs, with the same shortcut (DOC-05).
private struct StartPresentationButton: View {
    @FocusedValue(\.startPresentation) private var startPresentation

    var body: some View {
        Button(startPresentation?.isPresenting == true ? "End Presentation" : "Start Presentation") {
            startPresentation?()
        }
        .keyboardShortcut("p", modifiers: [.command, .option])
        .disabled(startPresentation == nil)
    }
}

#if os(macOS)
/// The display of the presentation, while more than one is connected (DOC-12).
private struct PresentationDisplayMenu: View {
    @FocusedValue(\.presentationDisplays) private var choice

    var body: some View {
        if let choice {
            Menu("Presentation Display") {
                Picker("Presentation Display", selection: Binding { choice.selected } set: { $0.map(choice.choose) }) {
                    ForEach(choice.displays) { display in
                        Text(verbatim: display.name).tag(Optional(display.id))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
    }
}
#endif

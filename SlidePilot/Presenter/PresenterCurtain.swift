import SlidePilotCore
import SwiftUI

extension View {
    /// The old app's hidden "." shortcut for the black screen (CUR-01); presentation
    /// clickers send it. A key press instead of a menu item, since SwiftUI cannot hide a
    /// menu item and keep its shortcut. Must wrap `slideNavigationKeys(_:)`, which holds
    /// the keyboard focus.
    func blackCurtainKey(_ session: PresentationSession) -> some View {
        onKeyPress(keys: ["."]) { press in
            // Plain "." only; ⌘. and other combinations stay with the system.
            // Typed into the notes while they are edited (NOTES-04).
            guard press.modifiers.isEmpty, !session.notes.isEditing else { return .ignored }
            session.curtain.toggle(.black)
            return .handled
        }
    }
}

extension View {
    /// Plain F freezes the audience screen or ends the freeze in the Mac presentation window
    /// (CUR-05), where the Presentation menu's items are off; the presenter uses the menu's
    /// shortcut.
    func freezeKey(_ session: PresentationSession) -> some View {
        onKeyPress(keys: ["f"]) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            session.toggleFreeze()
            return .handled
        }
    }
}

/// The Curtain button in the presenter's and the remote's toolbar (CUR-01, REM-07;
/// product-owner decision 2026-11-25, #189): a click or tap shows the curtain in the color
/// shown last, black until white is chosen, or hides it.
///
/// Its menu differs per platform (same decision): on iPad and iPhone it shows or hides
/// black or white. On the Mac the split button's two halves split the jobs: the left one
/// shows and hides, the menu only picks the color, with a checkmark on the current one.
///
/// `state` is the presenter's curtain, or for the remote one whose changes go to the host.
struct CurtainToolbarMenu: View {
    @Binding var state: CurtainState

    var body: some View {
        Menu {
            #if os(macOS)
            Picker("Curtain Color", selection: colorBinding) {
                Label("Black Screen", systemImage: Curtain.black.curtainSymbol).tag(Curtain.black)
                Label("White Screen", systemImage: Curtain.white.curtainSymbol).tag(Curtain.white)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            #else
            toggle(.black, title: "Black Screen")
            toggle(.white, title: "White Screen")
            #endif
            // The third way to hold the audience screen (CUR-05); not a color, so its own
            // section on the Mac too.
            Section {
                Toggle(isOn: $state.isFrozen) {
                    Label("Freeze Screen", systemImage: HiddenScreenWarning.freezeSymbol)
                }
            }
        } label: {
            Label("Curtain", systemImage: state.color.curtainSymbol)
        } primaryAction: {
            state.toggle()
        }
        .help(state.helpText)
        // VoiceOver on iOS does not read the help text: the hint says what a tap does.
        .accessibilityHint(state.helpText)
        // The symbol shows the color; the warning next to the title shows that it is on.
        .accessibilityValue(state.accessibilityValue)
    }

    #if os(macOS)
    private var colorBinding: Binding<Curtain> {
        Binding { state.color } set: { state.setColor($0) }
    }
    #else
    /// Like `CurtainToggle` in the Presentation menu.
    private func toggle(_ curtain: Curtain, title: LocalizedStringKey) -> some View {
        Toggle(isOn: Binding { state.shown == curtain } set: { state.shown.set(curtain, shown: $0) }) {
            Label(title, systemImage: curtain.curtainSymbol)
        }
    }
    #endif
}

/// Tells the presenter that the audience sees a curtain instead of the slide (CUR-02) or a
/// frozen slide (CUR-05), in the presenter and the remote (REM-07). Replaces the old app's
/// custom warning banner. A click or tap hides the curtain or ends the freeze (product-owner
/// decisions 2026-11-25, #189, and 2026-12-03, #298).
struct HiddenScreenWarning: View {
    /// Whether the screen is frozen rather than covered.
    var isFrozen = false
    let showSlides: () -> Void
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        Button(action: showSlides) {
            // Toolbars show labels icon-only on iPad (also with .titleAndIcon); the warning
            // needs its text. Only the icon is orange: orange text is too faint in light mode.
            HStack {
                Image(systemName: isFrozen ? Self.freezeSymbol : "eye.slash")
                    .foregroundStyle(.orange)
                if showsText {
                    title
                }
            }
            .fixedSize()
        }
        // A status that can be clicked, not a toolbar button: no bezel around it.
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(hint)
        .help(hint)
    }

    /// The symbol of Freeze Screen in the menus and of this warning (CUR-05).
    static let freezeSymbol = "snowflake"

    private var title: Text {
        isFrozen ? Text("Screen is frozen") : Text("Screen is hidden")
    }

    private var hint: Text {
        isFrozen ? Text("End the freeze and show the current slide") : Text("Hide the curtain and show the slides")
    }

    /// A compact bar (iPhone, narrow iPad window) has no room for the text: the crossed-out
    /// eye alone.
    private var showsText: Bool {
        #if os(iOS)
        sizeClass != .compact
        #else
        true
        #endif
    }

    #if os(macOS)
    /// The center of the title bar.
    static let placement = ToolbarItemPlacement.status
    #else
    /// The iPad has no status area in its top toolbar; next to the document title.
    static let placement = ToolbarItemPlacement.topBarLeading
    #endif
}

extension Curtain {
    /// The symbol of a curtain color, shared by the presenter and the remote (CUR-01, REM-07).
    var curtainSymbol: String {
        switch self {
        case .none: "rectangle.dashed"
        case .black: "rectangle.fill"
        case .white: "rectangle"
        }
    }
}

extension CurtainState {
    var helpText: Text {
        switch toggled {
        case .none: Text("Show the slides again")
        case .black: Text("Cover the presentation with a black screen")
        case .white: Text("Cover the presentation with a white screen")
        }
    }

    var accessibilityValue: Text {
        if isFrozen { return Text("Frozen") }
        return switch shown {
        case .none: Text("Off")
        case .black: Text("Black Screen")
        case .white: Text("White Screen")
        }
    }
}

/// Covers the whole presentation in black or white while a curtain is shown (CUR-01).
/// Part of the slide surface, so the colors are the content, not UI colors.
struct CurtainCover: View {
    let curtain: Curtain

    var body: some View {
        switch curtain {
        case .none:
            EmptyView()
        case .black:
            Color.black
                .accessibilityElement()
                .accessibilityLabel(Text("Screen is hidden"))
        case .white:
            Color.white
                .accessibilityElement()
                .accessibilityLabel(Text("Screen is hidden"))
        }
    }
}

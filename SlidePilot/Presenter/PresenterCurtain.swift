import SlidePilotCore
import SwiftUI

extension View {
    /// The "." shortcut for the black screen (CUR-01); presentation
    /// clickers send it. A key press instead of a menu item, since SwiftUI cannot hide a
    /// menu item and keep its shortcut. Must wrap `slideNavigationKeys(_:)`, which holds
    /// the keyboard focus. `windowHasNotes` is false for the Mac presentation window.
    func blackCurtainKey(_ session: PresentationSession, windowHasNotes: Bool = true) -> some View {
        modifier(BlackCurtainKey(session: session, windowHasNotes: windowHasNotes))
    }
}

private struct BlackCurtainKey: ViewModifier {
    let session: PresentationSession
    let windowHasNotes: Bool
    @FocusedValue(\.isEditingText) private var isEditingText
    @FocusedValue(\.hasAttachedModal) private var hasAttachedModal

    func body(content: Content) -> some View {
        content.onKeyPress(keys: ["."]) { press in
            // Plain "." only; ⌘. and other combinations stay with the system. SwiftUI offers
            // the press here before a text field inside: it is typed into the notes while
            // they are edited (NOTES-04) and into the navigator's field (LAY-06). Off under
            // a sheet, like the plain-letter shortcuts.
            guard press.modifiers.isEmpty, !(windowHasNotes && session.notes.isEditing),
                  !TextFieldTyping.isTyping(isEditingText), hasAttachedModal != true else { return .ignored }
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

/// The Curtain button in the presenter's and the remote's toolbar (CUR-01, CUR-05, REM-07;
/// changed 2026-12-03): a click or tap turns the curtain or the freeze on or off, its menu
/// only chooses the kind, with a checkmark on the current one. Its symbol shows whether the
/// curtain is closed; the status next to the title says which kind is on (CUR-02).
///
/// `state` is the presenter's curtain, or for the remote one whose changes go to the host.
struct CurtainToolbarMenu: View {
    @Binding var state: CurtainState

    var body: some View {
        Menu {
            #if os(iOS)
            // In the iPhone's overflow menu the button becomes a submenu and loses its tap
            // action: the first item does the button's job there (and on a long press).
            Section {
                Button(state.isOn ? "Turn Off" : "Turn On", systemImage: state.isOn ? "curtains.open" : "curtains.closed") {
                    state.toggle()
                }
            }
            #endif
            Picker("Curtain", selection: choiceBinding) {
                ForEach(CurtainChoice.allCases, id: \.self) { choice in
                    Label(choice.title, systemImage: choice.symbol).tag(choice)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label("Curtain", systemImage: state.isOn ? "curtains.closed" : "curtains.open")
        } primaryAction: {
            state.toggle()
        }
        .help(state.helpText)
        // VoiceOver on iOS does not read the help text: the hint says what a tap does.
        .accessibilityHint(state.helpText)
        .accessibilityValue(state.accessibilityValue)
        .toolbarMenuIdentity(state.choice)
    }

    private var choiceBinding: Binding<CurtainChoice> {
        Binding { state.choice } set: { state.choose($0) }
    }
}

extension CurtainChoice {
    /// The same titles as the Presentation menu's items (CUR-01, CUR-05).
    var title: LocalizedStringKey {
        switch self {
        case .black: "Black Curtain"
        case .white: "White Curtain"
        case .freeze: "Freeze Screen"
        }
    }

    var symbol: String {
        switch self {
        case .black: Curtain.black.curtainSymbol
        case .white: Curtain.white.curtainSymbol
        case .freeze: HiddenScreenWarning.freezeSymbol
        }
    }
}

/// Tells the presenter that the audience sees a curtain instead of the slide (CUR-02) or a
/// frozen slide (CUR-05), in the presenter and the remote (REM-07). A click or tap hides the
/// curtain or ends the freeze.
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
        if isOn { return Text("Show the slides again") }
        return switch choice {
        case .black: Text("Cover the presentation with a black screen")
        case .white: Text("Cover the presentation with a white screen")
        case .freeze: Text("Freeze the audience screen at the current slide")
        }
    }

    var accessibilityValue: Text {
        if isFrozen { return Text("Frozen") }
        return switch shown {
        case .none: Text("Off")
        case .black: Text("Black Curtain")
        case .white: Text("White Curtain")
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

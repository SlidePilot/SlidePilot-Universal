import SwiftUI

extension FocusedValues {
    /// `true` while a text field of the focused window has the keyboard, e.g. the
    /// navigator's page field (LAY-06).
    @Entry var isEditingText: Bool?
    /// `true` while a sheet, an alert or a file panel is attached to the focused presenter
    /// window, also one of the system such as the Export panel.
    @Entry var hasAttachedModal: Bool?
}

extension View {
    /// A menu shortcut without modifiers (e.g. **O** for the navigator). It is off while a
    /// text field of the focused window has the keyboard, so typing there never fires it,
    /// and while a sheet, an alert or a file panel is attached: a typed file name must never
    /// hide the slides or reset the time.
    func plainKeyShortcut(_ key: KeyEquivalent) -> some View {
        modifier(PlainKeyShortcut(key: key))
    }

    /// Publishes `hasAttachedModal` for the presenter window: one condition for every sheet,
    /// alert and file panel instead of a flag per sheet.
    func attachedModalTracking(_ session: PresentationSession) -> some View {
        modifier(AttachedModalTracking(session: session))
    }
}

private struct PlainKeyShortcut: ViewModifier {
    let key: KeyEquivalent
    @FocusedValue(\.isEditingText) private var isEditingText
    @FocusedValue(\.hasAttachedModal) private var hasAttachedModal

    func body(content: Content) -> some View {
        content
            .keyboardShortcut(key, modifiers: [])
            .disabled(isEditingText == true || hasAttachedModal == true)
    }
}

private struct AttachedModalTracking: ViewModifier {
    let session: PresentationSession
    @State private var hasModal = false

    func body(content: Content) -> some View {
        content
            .background {
                AttachedModalReader { hasModal = $0 }
                    .accessibilityHidden(true)
            }
            // Set only while one is attached, like `isEditingText`.
            .focusedSceneValue(\.hasAttachedModal, hasModal && !isNavigatorSheet ? true : nil)
    }

    /// The compact navigator sheet is part of the presenter: its keys keep working, and O
    /// closes it again (LAY-06).
    private var isNavigatorSheet: Bool {
        session.isNavigatorDisplayed && session.navigatorUsesSheet
    }
}

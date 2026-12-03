import SwiftUI

extension View {
    /// Rebuilds a toolbar menu whenever `state`, what its items show, changes (#323).
    ///
    /// The Mac toolbar builds the menu of a split button (a `Menu` with a `primaryAction`) once
    /// and keeps it: a checkmark or a disabled item would stay as it was when the menu was
    /// built. A new identity makes the toolbar build it again. iPad and iPhone rebuild their
    /// menus themselves, so the modifier does nothing there.
    func toolbarMenuIdentity(_ state: some Hashable) -> some View {
        #if os(macOS)
        id(state)
        #else
        self
        #endif
    }
}

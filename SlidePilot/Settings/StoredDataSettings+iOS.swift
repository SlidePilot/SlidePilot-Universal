#if os(iOS)
import SwiftUI

/// The iPad's and iPhone's part of the stored data overview (SET-07): a page of the
/// settings sheet, edit mode, the Delete key of a hardware keyboard, the actions in the
/// bottom bar and the export hint as the section footer.
struct StoredDataLink: View {
    var body: some View {
        // A value link: the sheet's stack has a typed path (`SettingsView`).
        NavigationLink(value: SettingsTab.storedData) {
            Label("Stored Document Data", systemImage: "externaldrive")
        }
    }
}

extension StoredDataList {
    static let showsHintInFooter = true
    /// Delete… and the More menu: the navigation bar is too narrow next to the title.
    static let actionsPlacement = ToolbarItemPlacement.bottomBar
    /// The bar shows the symbols only.
    static let actionLabelStyle = DefaultLabelStyle()
    /// Sync All with This Account (SYNC-08): in a section above the entries.
    static let showsTakeOverSection = true
    /// Confirmations point at the bar button that asked for them.
    static let confirmsAtControls = true
}

/// Edit mode and the Delete key of a hardware keyboard.
struct StoredDataListChrome: ViewModifier {
    let hasItems: Bool
    let hint: Text
    /// Leaving edit mode clears the selection, so Delete… and the menu never act on rows
    /// selected while editing that may be out of view now. A row tapped outside edit mode
    /// shows as selected, and the actions work on it.
    @Binding var selection: Set<UUID>
    /// Asks to delete the selection; `false` when nothing is selected.
    let deleteSelection: () -> Bool

    @Environment(\.editMode) private var editMode

    func body(content: Content) -> some View {
        content
            .onKeyPress(keys: [.delete, .deleteForward]) { _ in
                deleteSelection() ? .handled : .ignored
            }
            .onChange(of: editMode?.wrappedValue.isEditing == true) { _, isEditing in
                if !isEditing { selection.removeAll() }
            }
            .toolbar {
                if hasItems {
                    ToolbarItem(placement: .topBarTrailing) {
                        EditButton()
                    }
                }
            }
    }
}
#endif

#if os(iOS)
import SwiftUI

/// The iPad's and iPhone's part of the stored data overview (SET-07): a page of the
/// settings sheet, edit mode, the Delete key of a hardware keyboard, the delete buttons in
/// the bottom bar and the export hint as the section footer.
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
    /// The navigation bar is too narrow for the delete buttons next to the title.
    static let deletePlacement = ToolbarItemPlacement.bottomBar
}

/// Delete… for the selection, while editing: a list selects only in edit mode here.
struct DeleteSelectionButton: View {
    let isDisabled: Bool
    let action: () -> Void

    @Environment(\.editMode) private var editMode

    var body: some View {
        if editMode?.wrappedValue.isEditing == true {
            Button("Delete…", role: .destructive, action: action)
                .disabled(isDisabled)
        }
    }
}

/// Edit mode and the Delete key of a hardware keyboard.
struct StoredDataListChrome: ViewModifier {
    let hasItems: Bool
    let hint: Text
    /// Asks to delete the selection; `false` when nothing is selected.
    let deleteSelection: () -> Bool

    func body(content: Content) -> some View {
        content
            .onKeyPress(keys: [.delete, .deleteForward]) { _ in
                deleteSelection() ? .handled : .ignored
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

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
    /// Sync All with This Account (SYNC-08): in a section above the entries.
    static let showsTakeOverSection = true
    /// Sync with This Account for the selection.
    static let takeOverPlacement = ToolbarItemPlacement.bottomBar
}

/// An action on the selection (Delete…, Sync with This Account), while editing: a list selects only in edit mode here.
struct SelectionButton: View {
    let title: LocalizedStringKey
    var role: ButtonRole?
    let isDisabled: Bool
    let action: () -> Void

    init(_ title: LocalizedStringKey, role: ButtonRole? = nil, isDisabled: Bool, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.isDisabled = isDisabled
        self.action = action
    }

    @Environment(\.editMode) private var editMode

    var body: some View {
        if editMode?.wrappedValue.isEditing == true {
            Button(title, role: role, action: action)
                .disabled(isDisabled)
        }
    }
}

/// Edit mode and the Delete key of a hardware keyboard.
struct StoredDataListChrome: ViewModifier {
    let hasItems: Bool
    let hints: [Text]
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

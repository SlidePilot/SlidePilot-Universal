#if os(macOS)
import SwiftUI

/// The Mac's part of the stored data overview (SET-07): a sheet from the General pane, like
/// Trusted Devices, the Delete key, the delete buttons in the sheet's button row and the
/// export hint below the list.
struct StoredDataLink: View {
    @State private var isShowingStoredData = false

    var body: some View {
        Button("Stored Document Data…") {
            isShowingStoredData = true
        }
        .sheet(isPresented: $isShowingStoredData) {
            NavigationStack {
                StoredDataList()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { isShowingStoredData = false }
                        }
                    }
            }
            .frame(minWidth: 480, minHeight: 360)
            .onExitCommand { isShowingStoredData = false }
        }
    }
}

extension StoredDataList {
    /// A Mac list cuts its section footers off after one line: the hint goes below it.
    static let showsHintInFooter = false
    /// In the sheet's button row.
    static let deletePlacement = ToolbarItemPlacement.destructiveAction
    /// Sync All with This Account (SYNC-08): in the toolbar.
    static let showsTakeOverSection = false
    /// Sync with This Account for the selection.
    static let takeOverPlacement = ToolbarItemPlacement.primaryAction
}

/// An action on the selection (Delete…, Sync with This Account): always shown on the Mac, where a list selects without an
/// edit mode.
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

    var body: some View {
        Button(title, role: role, action: action)
            .disabled(isDisabled)
    }
}

/// The Delete key and the export hint below the list.
struct StoredDataListChrome: ViewModifier {
    let hasItems: Bool
    let hints: [Text]
    /// Asks to delete the selection; `false` when nothing is selected.
    let deleteSelection: () -> Bool

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom) {
                if hasItems {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(hints.indices, id: \.self) { hints[$0] }
                    }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                        .background(.bar)
                }
            }
            .onDeleteCommand { _ = deleteSelection() }
    }
}
#endif

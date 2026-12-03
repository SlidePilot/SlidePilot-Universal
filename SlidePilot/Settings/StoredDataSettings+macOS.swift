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
}

/// Delete… for the selection: always shown on the Mac, where a list selects without an
/// edit mode.
struct DeleteSelectionButton: View {
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button("Delete…", role: .destructive, action: action)
            .disabled(isDisabled)
    }
}

/// The Delete key and the export hint below the list.
struct StoredDataListChrome: ViewModifier {
    let hasItems: Bool
    let hint: Text
    /// Asks to delete the selection; `false` when nothing is selected.
    let deleteSelection: () -> Bool

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom) {
                if hasItems {
                    hint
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

#if os(macOS)
import SlidePilotCore
import SwiftUI

/// The Mac's part of the stored data overview (SET-07): a sheet from the General pane, like
/// Trusted Devices, the Delete key, the actions in the sheet's button row and the export
/// hint below the list.
struct StoredDataLink: View {
    @State private var isShowingStoredData = false

    var body: some View {
        Button("Stored Document Data…") {
            isShowingStoredData = true
        }
        .sheet(isPresented: $isShowingStoredData) {
            StoredDataSheet { isShowingStoredData = false }
        }
    }
}

/// The sheet with the overview and Done; on its own so the Mac snapshots show the same sheet.
struct StoredDataSheet: View {
    var store: CompanionStore? = .app
    let done: () -> Void

    var body: some View {
        NavigationStack {
            StoredDataList(store: store)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: done)
                    }
                }
        }
        .frame(minWidth: 480, minHeight: 360)
        .onExitCommand(perform: done)
    }
}

extension StoredDataList {
    /// A Mac list cuts its section footers off after one line: the hint goes below it.
    static let showsHintInFooter = false
    /// Delete… and the More menu, at the leading end of the sheet's button row, Done at the
    /// trailing end. Not `destructiveAction`: it shows one item only, and `primaryAction` shows
    /// none in a sheet.
    static let actionsPlacement = ToolbarItemPlacement.automatic
    /// Titles only, as Done next to them: a sheet's buttons have no symbols, and the More menu
    /// would show an ellipsis, its title and the pull-down arrow.
    static let actionLabelStyle = TitleOnlyLabelStyle()
    /// Sync All with This Account (SYNC-08): in the More menu.
    static let showsTakeOverSection = false
    /// Confirmations are sheets of the window wherever they are attached; they stay on the
    /// list, as before.
    static let confirmsAtControls = false
}

/// The Delete key and the export hint below the list.
struct StoredDataListChrome: ViewModifier {
    let hasItems: Bool
    let hint: Text
    /// Selected without an edit mode on the Mac; unused here.
    @Binding var selection: Set<UUID>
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

import SlidePilotCore
import SwiftUI

/// The General pane's link to the stored data overview (SET-07): a sheet on the Mac, like
/// Trusted Devices, a page of the settings sheet on iPad and iPhone (`StoredDataLink`).
struct StoredDataSection: View {
    var body: some View {
        Section {
            StoredDataLink()
        } footer: {
            Text("Notes, drawings and settings of your PDFs stay stored when a PDF is deleted. Review and delete them here.")
        }
    }
}

/// The stored data overview (SET-07): one row per companion entry, deleting single entries,
/// the selection or all entries whose PDF is not found, each after a confirmation. Nothing
/// is deleted automatically. The platform differences are in `StoredDataSettings+macOS.swift`
/// and `StoredDataSettings+iOS.swift`.
struct StoredDataList: View {
    /// What the confirmation dialog asks to delete.
    private enum Deletion: Equatable {
        case items(Set<UUID>)
        case notFound
    }

    /// The control a confirmation came from, so on iPad and iPhone it opens from that control
    /// and not from the middle of the list: the trash button for Delete…, the More button for
    /// its items, the list for the context menu, swipe and the Delete key.
    private enum Origin {
        case list
        case deleteButton
        case moreMenu
    }

    /// An entry being exported as a `.slidepilot` file (NOTES-11).
    private struct ExportRequest: Hashable {
        let id: UUID
        let pdfFileName: String?
    }

    /// The open documents, so their windows drop deleted data too.
    @Environment(OpenCompanions.self) private var openCompanions: OpenCompanions?
    /// iCloud sync, for the reach of a deletion (ADR 0025, Deleting); missing in snapshots and
    /// previews, which then delete on this device only.
    @Environment(SyncService.self) private var sync: SyncService?
    @Environment(\.scenePhase) private var scenePhase
    /// The store to list; another one only in snapshots.
    var store: CompanionStore? = .app
    @State private var overview: StoredDataOverview?
    @State private var selection = Set<UUID>()
    @State private var deletion: Deletion?
    @State private var deletionOrigin = Origin.list
    /// The entries the Sync as New Copy confirmation asks about (SYNC-08).
    @State private var newCopy: Set<UUID>?
    @State private var newCopyOrigin = Origin.list
    /// The running export (`fileExport`).
    @State private var exportRequest: ExportRequest?

    private var hasItems: Bool { overview?.items?.isEmpty == false }

    /// The debug rows of every note (`StoredDataNoteSamples`); never in Release builds.
    private var showsNoteSamples: Bool {
        #if DEBUG
        StoredDataNoteSamples.isShown || sync?.debugOverride?.showsNoteSamples == true
        #else
        false
        #endif
    }

    /// Listed entries of another iCloud account that this account can take now (SYNC-08):
    /// none while the account can't take entries, so no action shows that does nothing.
    private var takeableIDs: Set<UUID> {
        guard let sync, sync.canTakeOverEntries else { return [] }
        let takeable = sync.takeableEntryIDs
        guard !takeable.isEmpty else { return [] }
        return Set(overview?.items?.lazy.map(\.id).filter(takeable.contains) ?? [])
    }

    private var takeableCount: Int { takeableIDs.count }

    /// The selected entries that this account can take.
    private var takeableSelection: Set<UUID> { selection.intersection(takeableIDs) }

    /// Listed entries whose copy in iCloud is damaged and that Sync as New Copy can upload now.
    private var newCopyIDs: Set<UUID> {
        guard let sync, sync.canTakeOverEntries else { return [] }
        let ids = sync.newCopyEntryIDs
        guard !ids.isEmpty else { return [] }
        return Set(overview?.items?.lazy.map(\.id).filter(ids.contains) ?? [])
    }

    private var newCopySelection: Set<UUID> { selection.intersection(newCopyIDs) }

    var body: some View {
        confirmations(from: .list, on: list)
            .fileExport($exportRequest, failureTitle: "The SlidePilot File Couldn’t Be Exported") { request in
                guard let file = await overview?.exportFile(for: request.id) else { return nil }
                return try await .slidePilotFile(file, named: ExportFileName.slidePilotFile(forPDFNamed: request.pdfFileName))
            }
            .task {
                if overview == nil {
                    overview = StoredDataOverview(store: store) { [openCompanions] in openCompanions?.all ?? [] }
                }
                await overview?.reload()
            }
            // Sync writes the store without telling this list (the store has one observer,
            // the sync engine), but a fetch or send that changes entries also changes the
            // status (Syncing… and back). Returning to the app catches edits made meanwhile.
            // No polling: a read resolves every bookmark inside the store actor.
            .task(id: sync?.status) {
                await overview?.reload()
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await overview?.reload() }
            }
            .onChange(of: overview?.items) { _, items in
                // Rows that sync removed leave the selection, so no action works on them.
                let listed = Set(items?.map(\.id) ?? [])
                if !selection.isSubset(of: listed) { selection.formIntersection(listed) }
            }
    }

    private var list: some View {
        List(selection: $selection) {
            if let items = overview?.items, !items.isEmpty {
                if Self.showsTakeOverSection, takeableCount > 0 {
                    // One action for all documents of another iCloud account (SYNC-08).
                    Section {
                        syncAllButton
                    }
                }
                Section {
                    ForEach(items) { item in
                        StoredDataRow(item: item, note: sync?.note(for: item))
                            .contextMenu {
                                if takeableIDs.contains(item.id) {
                                    // Like Delete…: the selection when the row is part of it.
                                    Button("Sync with This Account", systemImage: "icloud.and.arrow.up") {
                                        sync?.takeOverEntries(selection.contains(item.id) ? takeableSelection : [item.id])
                                    }
                                }
                                if newCopyIDs.contains(item.id) {
                                    Button("Sync as New Copy…", systemImage: "doc.on.doc") {
                                        confirmNewCopy(selection.contains(item.id) ? newCopySelection : [item.id], from: .list)
                                    }
                                }
                                exportButton(for: item)
                                Button("Delete…", systemImage: "trash", role: .destructive) {
                                    confirm(.items(selection.contains(item.id) ? selection : [item.id]), from: .list)
                                }
                            }
                    }
                    .onDelete { offsets in
                        confirm(.items(Set(offsets.map { items[$0].id })), from: .list)
                    }
                } footer: {
                    if Self.showsHintInFooter {
                        exportHint
                    }
                }
            }
            #if DEBUG
            if showsNoteSamples {
                Section {
                    ForEach(StoredDataNoteSamples.rows, id: \.item.id) { row in
                        StoredDataRow(item: row.item, note: row.note)
                    }
                } header: {
                    Text(verbatim: "Note samples (Debug)")
                }
            }
            #endif
        }
        // The Delete key, edit mode, and the hint below the list where footers are cut off.
        .modifier(StoredDataListChrome(hasItems: hasItems, hint: exportHint, selection: $selection) {
            guard !selection.isEmpty else { return false }
            confirm(.items(selection), from: .list)
            return true
        })
        .overlay {
            if overview?.items?.isEmpty == true, !showsNoteSamples {
                ContentUnavailableView(
                    "No Stored Data",
                    systemImage: "doc.text",
                    description: Text("Notes, drawings and settings of the PDFs you open appear here.")
                )
            }
        }
        .navigationTitle("Stored Document Data")
        .toolbar {
            // Two items that never change, so the system has nothing to collapse into its own
            // overflow and the bar never jumps: Delete… for the selection, and one menu with
            // every other action, those that do not apply today left out.
            ToolbarItemGroup(placement: Self.actionsPlacement) {
                if Self.confirmsAtControls {
                    confirmations(from: .deleteButton, on: deleteButton)
                    confirmations(from: .moreMenu, on: moreMenu)
                } else {
                    deleteButton
                    moreMenu
                }
            }
        }
    }

    private var deleteButton: some View {
        Button("Delete…", systemImage: "trash", role: .destructive) {
            confirm(.items(selection), from: .deleteButton)
        }
        .labelStyle(Self.actionLabelStyle)
        .disabled(selection.isEmpty)
    }

    private func confirm(_ deletion: Deletion, from origin: Origin) {
        deletionOrigin = Self.confirmsAtControls ? origin : .list
        self.deletion = deletion
    }

    private func confirmNewCopy(_ ids: Set<UUID>, from origin: Origin) {
        newCopyOrigin = Self.confirmsAtControls ? origin : .list
        newCopy = ids
    }

    private func isConfirmingDeletion(from origin: Origin) -> Binding<Bool> {
        Binding { deletion != nil && deletionOrigin == origin } set: { if !$0 { deletion = nil } }
    }

    private func isConfirmingNewCopy(from origin: Origin) -> Binding<Bool> {
        Binding { newCopy != nil && newCopyOrigin == origin } set: { if !$0 { newCopy = nil } }
    }

    /// Attaches the confirmations to the control `origin` names; each shows there only for a
    /// request from it.
    private func confirmations(from origin: Origin, on view: some View) -> some View {
        view
            .queuedPresentation(isConfirmingDeletion(from: origin)) { view, isPresented in
                view.confirmationDialog(
                    dialogTitle,
                    isPresented: isPresented,
                    titleVisibility: .visible,
                    presenting: deletion
                ) { deletion in
                    Button("Delete", role: .destructive) {
                        delete(deletion)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { deletion in
                    switch (deletion, deletionReach(of: deletion)) {
                    case (.items, .thisDevice):
                        Text("The notes, drawings and settings that SlidePilot stores are deleted. This can’t be undone.")
                    case (.items, .allDevices):
                        Text("The notes, drawings and settings are deleted on this device and on your other devices that sync with iCloud. This can’t be undone.")
                    case (.notFound, .thisDevice):
                        Text("These PDFs may have been deleted, or they are on a drive that isn’t connected or in iCloud and not downloaded. Their notes, drawings and settings are deleted. This can’t be undone.")
                    case (.notFound, .allDevices):
                        Text("These PDFs may have been deleted, or they are on a drive that isn’t connected or in iCloud and not downloaded. Their notes, drawings and settings are deleted on this device and on your other devices that sync with iCloud. This can’t be undone.")
                    case (.items, .otherAccount):
                        Text("The notes, drawings and settings are deleted on this device. Another iCloud account keeps its copy. This can’t be undone.")
                    case (.notFound, .otherAccount):
                        Text("These PDFs may have been deleted, or they are on a drive that isn’t connected or in iCloud and not downloaded. Their notes, drawings and settings are deleted on this device. Another iCloud account keeps its copy. This can’t be undone.")
                    case (.items, .partlyOtherAccount):
                        Text("The notes, drawings and settings are deleted on this device, and on your other devices where they sync with this iCloud account. This can’t be undone.")
                    case (.notFound, .partlyOtherAccount):
                        Text("These PDFs may have been deleted, or they are on a drive that isn’t connected or in iCloud and not downloaded. Their notes, drawings and settings are deleted on this device, and on your other devices where they sync with this iCloud account. This can’t be undone.")
                    }
                }
            }
            .queuedPresentation(isConfirmingNewCopy(from: origin)) { view, isPresented in
                view.confirmationDialog(
                    newCopyTitle,
                    isPresented: isPresented,
                    titleVisibility: .visible,
                    presenting: newCopy
                ) { ids in
                    Button("Sync as New Copy") {
                        sync?.syncAsNewCopy(ids)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in
                    Text("The unreadable copy in iCloud is kept, and this device’s data is uploaded as a new copy. Do the same on your other devices that show this note.")
                }
            }
    }

    private var exportHint: Text {
        Text("To keep the notes, drawings and settings of a PDF, choose Export… in its context menu before deleting its data.")
    }


    /// Every action besides Delete…, in a fixed order; also reachable from the keyboard, unlike
    /// the context menu. Shown with only Delete Data of Missing PDFs…, too, so the bar keeps
    /// its two items.
    private var moreMenu: some View {
        Menu {
            if takeableCount > 0 {
                Button("Sync with This Account", systemImage: "icloud.and.arrow.up") {
                    sync?.takeOverEntries(takeableSelection)
                }
                .disabled(takeableSelection.isEmpty)
                if !Self.showsTakeOverSection {
                    syncAllButton
                }
            }
            if !newCopyIDs.isEmpty {
                Button("Sync as New Copy…", systemImage: "doc.on.doc") {
                    confirmNewCopy(newCopySelection, from: .moreMenu)
                }
                .disabled(newCopySelection.isEmpty)
            }
            if takeableCount > 0 || !newCopyIDs.isEmpty {
                Divider()
            }
            Button("Delete Data of Missing PDFs…", systemImage: "trash", role: .destructive) {
                confirm(.notFound, from: .moreMenu)
            }
            .disabled(overview?.notFoundItems.isEmpty ?? true)
        } label: {
            Label("More", systemImage: "ellipsis")
                .labelStyle(Self.actionLabelStyle)
        }
        // From the bottom bar the system would put the first item next to the button, last.
        .menuOrder(.fixed)
    }

    private var syncAllButton: some View {
        Button("Sync All with This Account", systemImage: "icloud.and.arrow.up") {
            sync?.takeOverEntries(takeableIDs)
        }
    }

    /// Exports the entry as a `.slidepilot` file (NOTES-11): a save panel on the Mac, the
    /// share sheet on iPad and iPhone. A button, not a `ShareLink`: the context menu is gone
    /// when the share sheet would open, so the link showed nothing (#255).
    private func exportButton(for item: StoredDataItem) -> some View {
        Button("Export…", systemImage: FileTransferSymbols.exportSlidePilotFile) {
            if exportRequest == nil {
                exportRequest = ExportRequest(id: item.id, pdfFileName: item.fileName)
            }
        }
    }

    /// With sync on, a deletion removes what was synced on the other devices too (SET-07); an
    /// entry of another account is deleted on this device only.
    private func deletionReach(of deletion: Deletion) -> StoredDataDeletionReach {
        sync?.deletionReach(for: ids(of: deletion)) ?? .thisDevice
    }

    private func ids(of deletion: Deletion) -> Set<UUID> {
        switch deletion {
        case .items(let ids): ids
        case .notFound: Set(overview?.notFoundItems.map(\.id) ?? [])
        }
    }

    private var newCopyTitle: Text {
        guard let ids = newCopy, ids.count == 1 else { return Text("Sync the Selected PDFs as New Copies?") }
        let name = overview?.items?.first { ids.contains($0.id) }?.displayName ?? ""
        return Text("Sync “\(name)” as a New Copy?")
    }

    private var dialogTitle: Text {
        switch deletion {
        case .items(let ids) where ids.count == 1:
            let name = overview?.items?.first { ids.contains($0.id) }?.displayName ?? ""
            return Text("Delete the Data of “\(name)”?")
        case .items:
            return Text("Delete the Data of the Selected PDFs?")
        case .notFound:
            let count = overview?.notFoundItems.count ?? 0
            return Text("Delete the Data of \(count) PDFs Not Found?")
        case nil:
            return Text(verbatim: "")
        }
    }

    private func delete(_ deletion: Deletion) {
        guard let overview else { return }
        let ids = switch deletion {
        case .items(let ids): ids
        case .notFound: Set(overview.notFoundItems.map(\.id))
        }
        selection.subtract(ids)
        Task { await overview.delete(ids) }
    }
}

/// One entry: PDF name, what it holds, last opened, size and whether the PDF is found.
struct StoredDataRow: View {
    let item: StoredDataItem
    /// Only where the entry does not sync like the rest (SYNC-08); `nil` while sync is off or
    /// paused.
    var note: SyncEntryNote?

    var body: some View {
        LabeledContent {
            Text(item.byteCount, format: .byteCount(style: .file))
        } label: {
            Text(item.displayName)
            if !item.kinds.isEmpty {
                Text(item.kinds.map { String(localized: $0.title) }.formatted(.list(type: .and)))
            }
            Text("Last opened \(item.lastOpened, format: .dateTime.day().month().year())")
            if !item.isPDFFound {
                // One line: a `Label` here puts its icon on a line of its own.
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .accessibilityHidden(true)
                    Text("PDF not found")
                }
            }
            if let note {
                // Secondary like the iCloud section's lines, not tertiary as the fourth line of
                // a label would be: it is the one line that may ask for something. The color,
                // not the hierarchical style, which on iOS would step down from the label's
                // already secondary lines.
                Text(note.text)
                    .foregroundStyle(Color.secondary)
            }
        }
        .labeledContentStyle(TrailingValueStyle())
        .accessibilityElement(children: .combine)
    }
}

/// The automatic style puts the size below the label whenever a line of the label wraps (on
/// iOS), so rows with a long note looked unlike the others. This keeps the size at the trailing
/// edge in every row, and below the label in every row at accessibility text sizes.
private struct TrailingValueStyle: LabeledContentStyle {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeBody(configuration: Configuration) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading) {
                LabeledContent { EmptyView() } label: { configuration.label }
                    // The automatic style formats the label lines as before.
                    .labeledContentStyle(.automatic)
                configuration.content
                    .foregroundStyle(.secondary)
            }
        } else {
            HStack {
                LabeledContent { EmptyView() } label: { configuration.label }
                    // The automatic style formats the label lines as before.
                    .labeledContentStyle(.automatic)
                Spacer(minLength: 8)
                configuration.content
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
    }
}

extension StoredDataKind {
    var title: LocalizedStringResource {
        switch self {
        case .notes: "Notes"
        case .drawings: "Drawings"
        case .settings: "Settings"
        }
    }
}

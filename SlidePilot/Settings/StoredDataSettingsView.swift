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
    @State private var overview: StoredDataOverview?
    @State private var selection = Set<UUID>()
    @State private var deletion: Deletion?
    /// The running export (`fileExport`).
    @State private var exportRequest: ExportRequest?

    private var hasItems: Bool { overview?.items?.isEmpty == false }

    /// Listed documents of another iCloud account that this account can take (SYNC-08).
    private var takeableCount: Int {
        guard let takeable = sync?.takeableEntryIDs, !takeable.isEmpty else { return 0 }
        return overview?.items?.count { takeable.contains($0.id) } ?? 0
    }

    var body: some View {
        List(selection: $selection) {
            if let items = overview?.items, !items.isEmpty {
                if takeableCount > 0 {
                    // One action for all documents of another iCloud account (SYNC-08).
                    Section {
                        Button("Sync All with This Account", systemImage: "icloud.and.arrow.up") {
                            sync?.takeOverEntries()
                        }
                        .disabled(sync?.canTakeOverEntries != true)
                    } footer: {
                        Text("\(takeableCount) documents belong to another iCloud account. Sync them with the iCloud account you’re signed in to now.")
                    }
                }
                Section {
                    ForEach(items) { item in
                        StoredDataRow(item: item, exception: sync?.exception(forEntry: item.id))
                            .contextMenu {
                                if sync?.takeableEntryIDs.contains(item.id) == true {
                                    Button("Sync with This Account", systemImage: "icloud.and.arrow.up") {
                                        sync?.takeOverEntries(Set([item.id]))
                                    }
                                    .disabled(sync?.canTakeOverEntries != true)
                                }
                                exportButton(for: item)
                                Button("Delete…", systemImage: "trash", role: .destructive) {
                                    deletion = .items(selection.contains(item.id) ? selection : [item.id])
                                }
                            }
                    }
                    .onDelete { offsets in
                        deletion = .items(Set(offsets.map { items[$0].id }))
                    }
                } footer: {
                    if Self.showsHintInFooter {
                        exportHint
                    }
                }
            }
        }
        // The Delete key, edit mode, and the hint below the list where footers are cut off.
        .modifier(StoredDataListChrome(hasItems: hasItems, hint: exportHint) {
            guard !selection.isEmpty else { return false }
            deletion = .items(selection)
            return true
        })
        .overlay {
            if overview?.items?.isEmpty == true {
                ContentUnavailableView(
                    "No Stored Data",
                    systemImage: "doc.text",
                    description: Text("Notes, drawings and settings of the PDFs you open appear here.")
                )
            }
        }
        .navigationTitle("Stored Document Data")
        .toolbar {
            ToolbarItemGroup(placement: Self.deletePlacement) {
                // A visible way to delete the selection.
                DeleteSelectionButton(isDisabled: selection.isEmpty) {
                    deletion = .items(selection)
                }
                Button("Delete Not Found…", role: .destructive) {
                    deletion = .notFound
                }
                .disabled(overview?.notFoundItems.isEmpty ?? true)
            }
        }
        .queuedPresentation($deletion.isPresented) { view, isPresented in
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
                switch (deletion, deletionReach) {
                case (.items, .thisDevice):
                    Text("The notes, drawings and settings that SlidePilot stores are deleted. This can’t be undone.")
                case (.items, .allDevices):
                    Text("The notes, drawings and settings that SlidePilot stores are deleted on this device and on your other devices that sync with iCloud. Changes on those devices that haven’t synced yet are kept. This can’t be undone.")
                case (.notFound, .thisDevice):
                    Text("These PDFs may have been deleted, or they are on a drive that isn’t connected or in iCloud and not downloaded. Their notes, drawings and settings are deleted. This can’t be undone.")
                case (.notFound, .allDevices):
                    Text("These PDFs may have been deleted, or they are on a drive that isn’t connected or in iCloud and not downloaded. Their notes, drawings and settings are deleted on this device and on your other devices that sync with iCloud. Changes on those devices that haven’t synced yet are kept. This can’t be undone.")
                }
            }
        }
        .fileExport($exportRequest, failureTitle: "The SlidePilot File Couldn’t Be Exported") { request in
            guard let file = await overview?.exportFile(for: request.id) else { return nil }
            return try await .slidePilotFile(file, named: ExportFileName.slidePilotFile(forPDFNamed: request.pdfFileName))
        }
        .task {
            if overview == nil {
                overview = StoredDataOverview(store: .app) { [openCompanions] in openCompanions?.all ?? [] }
            }
            await overview?.reload()
        }
    }

    private var exportHint: Text {
        Text("To keep the notes, drawings and settings of a PDF, choose Export… in its context menu before deleting its data.")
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

    /// With sync on, a deletion removes what was synced on the other devices too (SET-07).
    private var deletionReach: StoredDataDeletionReach {
        sync?.deletionReach ?? .thisDevice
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
private struct StoredDataRow: View {
    let item: StoredDataItem
    /// Only where the entry deviates from the rest (SYNC-08); `nil` while sync is off or paused.
    var exception: SyncEntryException?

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
            switch exception {
            case .otherAccount?:
                Text("Belongs to another iCloud account")
            case .waitingForAnswer?:
                Text("Waits for your answer")
            case nil:
                EmptyView()
            }
        }
        .accessibilityElement(children: .combine)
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

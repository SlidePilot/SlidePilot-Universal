import Foundation
import Observation

/// The companion entry of one open document (NOTES-10, SET-02).
///
/// Loads the entry when the document opens, saves every change shortly afterwards and
/// tracks whether user edits (notes) are still unsaved, for the document-edited indicator
/// (DOC-09). Without a store (previews, tests) nothing is persisted.
///
/// Every write goes through one chain of tasks (`saveChain`): each link waits for the one
/// before it, so writes reach the store in order and `flush()` calls never overtake each other.
@MainActor
@Observable
public final class DocumentCompanion {
    /// `nil` until the document's entry was loaded, and when no store is available.
    public private(set) var entry: CompanionEntry?
    /// An entry whose PDF is not found and that looks like this PDF (NOTES-12). The app
    /// offers to take it over; `nil` once accepted or declined.
    public private(set) var orphan: CompanionEntry?
    /// Whether user content (notes) changed and is not saved yet (DOC-09). Settings
    /// changes do not count.
    public private(set) var isEdited = false
    /// `true` while the orphaned entry's data is taken over (NOTES-12); notes must not be
    /// edited meanwhile, because the takeover replaces them.
    public private(set) var isTakingOver = false
    /// Whether the user deleted this document's stored data while it is open (SET-07): a
    /// legacy notes file next to the PDF is then not picked up again until the next open
    /// (NOTES-08), so the deleted notes do not come back.
    public private(set) var hasDeletedStoredData = false

    @ObservationIgnored private let store: CompanionStore?
    @ObservationIgnored private let saveDelay: Duration
    @ObservationIgnored private var isStored = false
    /// The last link of the save chain.
    @ObservationIgnored private var saveChain: Task<Void, Never>?
    /// The delayed save that has not started writing yet; cancelling it skips the wait.
    @ObservationIgnored private var delayedSave: Task<Void, Never>?
    /// Counts edits, so a save only clears `isEdited` when no edit came in meanwhile.
    @ObservationIgnored private var editCount = 0
    /// Called when the stored data was deleted (SET-07), after the entry was emptied, so the
    /// window also drops what it keeps itself, such as the drawings (DRAW-07). Changes it
    /// makes then go to the empty entry and are not written back.
    @ObservationIgnored public var onStoredDataDeleted: (@MainActor () -> Void)?
    /// Asked first when iCloud sync changes or deletes the entry (SYNC-02): `false` while the
    /// document must not change under the user, e.g. during a stroke or while an input method
    /// has marked text. A refused change is what a changed entry is to sync. Once that state
    /// ends, the app calls `syncedChangesMayFollow()`, so the change is tried again.
    @ObservationIgnored public var acceptsSyncedChange: (@MainActor () -> Bool)?
    /// A synced change was refused since the last `syncedChangesMayFollow()`.
    @ObservationIgnored private var hasRefusedSyncedChange = false
    /// Called after iCloud sync changed the entry (SYNC-02), so the window takes over the new
    /// notes, drawings and settings.
    @ObservationIgnored public var onSyncedChange: (@MainActor () -> Void)?
    /// The document closed (`close()`): the store owns the entry again, and sync does not change
    /// it through this document any more.
    /// After `close()`: the entry is the store's again, and nothing of sync applies here any more.
    @ObservationIgnored public private(set) var isReleased = false
    /// The `close()` that is writing and releasing, until it ended.
    @ObservationIgnored private var closing: Task<Void, Never>?
    /// `open` calls of a closed document that have not ended yet, and whether a `close()` came
    /// after the last of them.
    @ObservationIgnored private var reopenings = 0
    @ObservationIgnored private var closesAgain = false
    /// What this document last wrote to or read from the store.
    @ObservationIgnored private var written: CompanionEntry?
    /// `close()` handed the entry back: a later save may meet a change sync made meanwhile.
    @ObservationIgnored private var hasLeftStore = false
    /// The `open` calls of a closed document that have not ended yet, for tests.
    var reopeningCount: Int { reopenings }
    /// Settings changes made before the entry was loaded; applied to it when it arrives.
    @ObservationIgnored private var changesBeforeLoad: [(inout DocumentSettings) -> Void] = []
    /// With iCloud sync on, the app sets this before `open`: the store's NOTES-12 candidate is
    /// held back until `applySyncOutcome(_:)` tells what sync found for the PDF.
    @ObservationIgnored public var holdsOrphanOfferForSync = false
    /// The store's NOTES-12 candidate while it is held back.
    @ObservationIgnored private var heldOrphan: CompanionEntry?

    public init(store: CompanionStore?, saveDelay: Duration = .milliseconds(500)) {
        self.store = store
        self.saveDelay = saveDelay
    }

    public var settings: DocumentSettings { entry?.settings ?? DocumentSettings() }

    /// Loads the entry of the PDF at `url` and returns the settings to apply at the end of
    /// opening (SET-02). They include changes made while the entry was loading.
    ///
    /// Called again when the open PDF was renamed or moved: then pending changes are saved
    /// first, only the PDF reference is taken over and `nil` is returned, because the
    /// settings on screen are already current.
    @discardableResult
    public func open(pdfAt url: URL, pageCount: Int) async -> DocumentSettings? {
        guard let store else { return nil }
        // Shown again after `close()` (iPadOS keeps a closed document's state): the document
        // holds its entry again, or its changes would not be saved and sync would change the
        // entry behind it. iPadOS never shows one PDF in two windows at once.
        if isReleased {
            // A close that still writes ends first, so its release never follows this open.
            // The newest call wins: a close while this open waits keeps it closed.
            reopenings += 1
            closesAgain = false
            await closing?.value
            await reopen(pdfAt: url, pageCount: pageCount, from: store)
            let closedAgain = closesAgain
            reopenings -= 1
            if reopenings == 0 { closesAgain = false }
            // Opened again, closed again, or another open did it: only a document whose entry
            // never loaded loads it now.
            guard isReleased, !closedAgain, entry == nil else { return nil }
            isReleased = false
            hasLeftStore = false
        }
        if let current = entry {
            await flush()
            guard let opening = await store.open(pdfAt: url, pageCount: pageCount, owner: owner) else { return nil }
            if opening.entry.id == current.id {
                entry?.pdf = opening.entry.pdf
                entry?.lastOpened = opening.entry.lastOpened
            }
            // Not held by this document when it is another entry, or when the document closed
            // while the store opened it (the close released the entry before).
            if opening.entry.id != current.id || isReleased {
                await store.release(opening.entry.id, owner: self)
            }
            return nil
        }
        guard let opening = await store.open(pdfAt: url, pageCount: pageCount, owner: owner) else {
            changesBeforeLoad = []
            return nil
        }
        var loaded = opening.entry
        let changes = changesBeforeLoad
        changesBeforeLoad = []
        for change in changes {
            change(&loaded.settings)
        }
        entry = loaded
        written = opening.entry
        isStored = opening.isStored
        // Assigned only on a real change: every assignment of an observed property redraws
        // the views that read it, here the whole document window right after it appeared.
        if holdsOrphanOfferForSync {
            heldOrphan = opening.orphan
        } else if orphan != opening.orphan {
            orphan = opening.orphan
        }
        if loaded != opening.entry {
            scheduleSave()
        }
        // Closed while the store opened it: the close found no entry to release yet.
        if isReleased {
            await store.release(loaded.id, owner: self)
        }
        return loaded.settings
    }

    /// Opens the entry of a closed document again. A link of the save chain: the saves before it
    /// have written, so `written` is what the store holds of this document, and the saves after
    /// it write to the entry it took.
    private func reopen(pdfAt url: URL, pageCount: Int, from store: CompanionStore) async {
        // The link saves pending changes itself.
        delayedSave?.cancel()
        delayedSave = nil
        let previous = saveChain
        let link = Task { [self] in
            await previous?.value
            // A change made while closed is written only over what this document wrote.
            await save()
            guard isReleased, !closesAgain, entry != nil else { return }
            let opening = await store.open(pdfAt: url, pageCount: pageCount, owner: self)
            if let opening { take(opening) }
            if closesAgain {
                if let opening { await store.release(opening.entry.id, owner: self) }
            } else {
                isReleased = false
                hasLeftStore = false
            }
        }
        saveChain = link
        await link.value
    }

    /// Takes the entry the store opened again after `close()`. While the document was closed,
    /// the store owned the entry: what it holds beyond what this document wrote is a change by
    /// sync or a deletion (then the store opened a new entry), and wins. Opening the PDF itself
    /// only sets the PDF reference and the open date, so edits made meanwhile are kept then.
    private func take(_ opening: CompanionStore.Opening) {
        guard let local = entry else { return }
        let stored = opening.entry
        let lastWritten = written
        let wasStored = isStored
        written = stored
        isStored = opening.isStored
        if stored.id != local.id {
            // Deleted while closed (SET-07, or by sync): as in `clearStoredData`, the document
            // continues with the PDF's new entry. One that was never stored had nothing to delete.
            entry = stored
            editCount += 1
            isEdited = false
            if wasStored {
                hasDeletedStoredData = true
                onStoredDataDeleted?()
            }
            return
        }
        if let lastWritten, stored.isOpened(lastWritten) {
            entry?.pdf = stored.pdf
            entry?.lastOpened = stored.lastOpened
            if entry != stored { scheduleSave() }
            return
        }
        if local != lastWritten {
            companionLog.info("A change made while a closed document opened again was not kept: sync changed its entry")
        }
        isEdited = false
        guard stored != local else { return }
        let changed = SyncedDeck(stored, includingDrawings: true) != SyncedDeck(local, includingDrawings: true)
        entry = stored
        if changed { onSyncedChange?() }
    }

    /// Changes the per-document settings and saves them (SET-02). Changes made before the
    /// entry is loaded are applied to it once it arrives.
    public func updateSettings(_ change: @escaping (inout DocumentSettings) -> Void) {
        guard var entry else {
            if store != nil {
                changesBeforeLoad.append(change)
            }
            return
        }
        change(&entry.settings)
        guard entry != self.entry else { return }
        self.entry = entry
        scheduleSave()
    }

    /// The stored text notes (NOTES-10); convert them with `CompanionNotesRTF`.
    public var notes: CompanionNotes? { entry?.notes }

    /// Stores new text notes, marks the document edited and saves shortly afterwards
    /// (NOTES-07, DOC-09). Before the entry is loaded there is nothing to change.
    public func setNotes(_ notes: CompanionNotes) {
        guard entry != nil, entry?.notes != notes else { return }
        entry?.notes = notes
        markEdited()
    }

    /// The stored drawings (DRAW-07).
    public var drawings: CompanionDrawings? { entry?.drawings }

    /// Stores the drawings and saves them shortly afterwards (DRAW-07); `nil` or empty
    /// drawings remove them. Drawing does not mark the document edited. Before the entry is
    /// loaded there is nothing to change.
    public func setDrawings(_ drawings: CompanionDrawings?) {
        let drawings = drawings?.isEmpty == false ? drawings : nil
        guard entry != nil, entry?.drawings != drawings else { return }
        entry?.drawings = drawings
        scheduleSave()
    }

    /// The document's data as a `.slidepilot` file (NOTES-11), or `nil` before the entry is
    /// loaded.
    public func exportFile(at date: Date = Date()) -> SlidePilotFile? {
        entry.map { SlidePilotFile(entry: $0, exportedAt: date) }
    }

    /// Takes over the data of a `.slidepilot` file (NOTES-11): its notes replace the stored
    /// ones, its settings override the stored ones, and with `includingDrawings` its drawings
    /// replace the stored ones. Returns the settings to apply, or `nil` before the entry is
    /// loaded. The import is saved shortly afterwards and marks the document edited until then.
    public func importFile(_ file: SlidePilotFile, includingDrawings: Bool) -> DocumentSettings? {
        guard var entry else { return nil }
        entry.importFile(file, includingDrawings: includingDrawings)
        self.entry = entry
        markEdited()
        return entry.settings
    }

    /// Records an edit of user content and saves it shortly afterwards. The document shows
    /// as edited until then (DOC-09). `setNotes(_:)` calls it; use it directly only for
    /// edits that are stored another way.
    public func markEdited() {
        isEdited = true
        editCount += 1
        scheduleSave()
    }

    /// Takes over the orphaned entry's data (NOTES-12). Returns the settings to apply.
    public func takeOverOrphan() async -> DocumentSettings? {
        guard let orphan else { return nil }
        // Cleared before the first suspension, so the alert closes at once.
        self.orphan = nil
        let settings = await takeOver(orphan.id)
        if settings == nil { await settleOrphan() }
        return settings
    }

    /// Carries out what iCloud sync found for this PDF (`SyncEngine.pdfDidOpen`, NOTES-12 with
    /// sync), after an `open` with `holdsOrphanOfferForSync`. Returns the settings to apply after a
    /// takeover. Then the app calls `pdfDidOpen` again for the entry that took over the PDF.
    public func applySyncOutcome(_ outcome: SyncOpenOutcome) async -> DocumentSettings? {
        // A closed document takes over nothing: its entry is the store's again.
        guard !isReleased else { return nil }
        let held = heldOrphan
        heldOrphan = nil
        let settings: DocumentSettings?
        switch outcome {
        case .none:
            setOrphan(held)
            settings = nil
        case .synced:
            setOrphan(nil)
            settings = nil
        case .offer(let id):
            // A declined orphan is not offered again; the store's candidate is then offered.
            if let current = entry, !current.declinedOrphans.contains(id), let store,
               let offered = await store.entry(withID: id), !isReleased, entry?.id == current.id {
                setOrphan(offered)
            } else {
                setOrphan(held)
            }
            settings = nil
        case .takeOver(let id):
            setOrphan(nil)
            // Only while this PDF's own entry holds nothing; otherwise both entries stay.
            if let current = entry, !current.hasStoredData, !isEdited, current.id != id {
                settings = await takeOver(id)
            } else {
                settings = nil
            }
        }
        // Nothing left to decide for NOTES-12 (no offer shown, no takeover): sync decides the
        // entry as any other from now on. A takeover replaced it; an offer waits for the user.
        if settings == nil, orphan == nil {
            await settleOrphan()
        }
        return settings
    }

    private func settleOrphan() async {
        guard !isReleased, let store, let id = entry?.id else { return }
        await store.orphanSettled(id)
    }

    private func setOrphan(_ orphan: CompanionEntry?) {
        if self.orphan != orphan {
            self.orphan = orphan
        }
    }

    private func takeOver(_ orphanID: UUID) async -> DocumentSettings? {
        guard !isReleased, let store, entry != nil else { return nil }
        isTakingOver = true
        defer { isTakingOver = false }
        await flush()
        guard let current = entry, let merged = await store.takeOver(orphanID, for: current),
              // Not when the stored data was deleted (SET-07) or the document closed meanwhile.
              entry?.id == current.id, !isReleased
        else { return nil }
        entry = merged
        isStored = true
        return merged.settings
    }

    /// Keeps both entries and does not offer this orphan again for this PDF (NOTES-12).
    public func declineOrphan() async {
        guard let orphan else { return }
        self.orphan = nil
        guard let store, let current = entry else { return }
        let updated = await store.decline(orphan.id, for: current)
        // Not when the stored data was deleted meanwhile (SET-07).
        guard entry?.id == current.id else { return }
        // Only the decline is taken over; changes made meanwhile stay.
        entry?.declinedOrphans = updated.declinedOrphans
        isStored = true
        await settleOrphan()
    }

    /// The PDF was reloaded (DOC-08): refresh the bookmark, so a recompile that replaced
    /// the file keeps the match (ADR 0013). A reload does not mark the document edited.
    public func pdfDidReload(at url: URL, pageCount: Int) async {
        guard let store, let current = entry else { return }
        let updated = await store.pdfDidChange(current, at: url, pageCount: pageCount, isStored: isStored)
        // Changes made while the store worked win over the snapshot it updated.
        entry?.pdf = updated.pdf
    }

    /// Deletes the stored entry of this document from the stored data overview (SET-07).
    ///
    /// The document continues with empty notes, drawings and settings that are not stored, so
    /// a later save does not write the deleted data back; new changes are stored as a new
    /// entry. The settings already applied in the window stay on screen until they change;
    /// the window clears its drawings in `onStoredDataDeleted`.
    public func deleteStoredData() async {
        await clearStoredData(cause: .user)
    }

    private func clearStoredData(cause: CompanionDeletionCause) async {
        guard let store, let current = entry else { return }
        delayedSave?.cancel()
        delayedSave = nil
        entry = CompanionEntry(pdf: current.pdf, lastOpened: current.lastOpened)
        isStored = false
        editCount += 1
        isEdited = false
        hasDeletedStoredData = true
        onStoredDataDeleted?()
        // In the save chain, so a save that is already writing finishes before the delete.
        let previous = saveChain
        let link = Task {
            await previous?.value
            await store.delete(current.id, cause: cause)
        }
        saveChain = link
        await link.value
    }

    /// The document closes: writes pending changes and hands the entry back to the store, so
    /// iCloud sync changes it there from now on (SYNC-02). An `open` meanwhile waits for it.
    public func close() async {
        // The newest call wins: an `open` that has not ended yet stays closed, also when an
        // earlier `open` already opened the document again.
        if reopenings > 0 { closesAgain = true }
        guard !isReleased else { return }
        isReleased = true
        let closing = Task { [self] in
            await flush()
            hasLeftStore = true
            guard let store, let id = entry?.id else { return }
            await store.release(id, owner: self)
        }
        self.closing = closing
        await closing.value
        if self.closing == closing { self.closing = nil }
    }

    /// Writes pending changes now, e.g. when the window closes or the app quits or goes to
    /// the background. Returns when they are on disk.
    public func flush() async {
        delayedSave?.cancel()
        delayedSave = nil
        await enqueueSave(after: nil).value
    }

    /// Waits until the changes made so far are saved, without skipping the delay.
    public func waitUntilSaved() async {
        await saveChain?.value
    }

    /// Registered with the store while the document is open.
    private var owner: (any CompanionEntryOwner)? { isReleased ? nil : self }

    private func scheduleSave() {
        delayedSave?.cancel()
        let delay = saveDelay
        let wait = Task<Void, Never> {
            try? await Task.sleep(for: delay)
        }
        delayedSave = wait
        _ = enqueueSave(after: wait)
    }

    /// Appends a save to the chain. With `wait`, the save runs after that delay, unless the
    /// delay is cancelled because a newer change or `flush()` saves instead.
    @discardableResult
    private func enqueueSave(after wait: Task<Void, Never>?) -> Task<Void, Never> {
        let previous = saveChain
        // Holds the companion until the save ran, so an edit made while its window
        // closes is still written after the window released it.
        let link = Task { [self] in
            await previous?.value
            if let wait {
                await wait.value
                if wait.isCancelled { return }
            }
            await save()
        }
        saveChain = link
        return link
    }

    private func save() async {
        guard let store, let entry else { return }
        let savedEdits = editCount
        // A PDF without any stored data gets no file, e.g. when its window just closes.
        if entry.hasStoredData || isStored {
            if hasLeftStore {
                // Closed: sync may have changed the stored entry since this document wrote it.
                guard await store.save(entry, ifStoredIs: isStored ? written : nil) else {
                    companionLog.info("A change of a closed document was not saved: sync changed its entry meanwhile")
                    return
                }
            } else {
                await store.save(entry, owner: owner)
            }
            written = entry
            // Not when the stored data was deleted during the write (SET-07).
            if self.entry?.id == entry.id {
                isStored = true
            }
        }
        if editCount == savedEdits {
            isEdited = false
        }
    }
}

extension DocumentCompanion: CompanionEntryOwner {
    public func applySynced(_ deck: SyncedDeck, toEntry id: UUID, expected: SyncedDeck, includingDrawings: Bool) async -> Bool {
        guard acceptsSynced(), !isReleased, let current = entry, current.id == id,
              SyncedDeck(current, includingDrawings: includingDrawings) == expected
        else { return false }
        let updated = deck.applied(to: current)
        if updated != current {
            entry = updated
            onSyncedChange?()
        }
        // Saved before sync commits, so a crash cannot leave the state ahead of the entry.
        await flush()
        return entry?.id == id
    }

    public func deleteSynced(entry id: UUID, expected: SyncedDeck, includingDrawings: Bool) async -> Bool {
        guard acceptsSynced(), !isReleased, let current = entry, current.id == id,
              SyncedDeck(current, includingDrawings: includingDrawings) == expected
        else { return false }
        await clearStoredData(cause: .sync)
        return true
    }

    private func acceptsSynced() -> Bool {
        if acceptsSyncedChange?() == false {
            hasRefusedSyncedChange = true
            return false
        }
        return true
    }

    /// The state that refused synced changes ended (`acceptsSyncedChange`). A save tells sync
    /// that the entry may change again, so a refused change is tried again. Without stored
    /// data there is nothing to save yet; sync then waits for the next change of the entry.
    public func syncedChangesMayFollow() async {
        guard hasRefusedSyncedChange, !isReleased else { return }
        hasRefusedSyncedChange = false
        await flush()
    }

    public func storeEntry(_ id: UUID) async -> Bool {
        guard !isReleased, entry?.id == id else { return false }
        isStored = true
        await flush()
        return entry?.id == id
    }
}

private extension CompanionEntry {
    /// Whether this is `entry` as opening its PDF stores it: only the PDF reference and the open
    /// date may differ.
    func isOpened(_ entry: CompanionEntry) -> Bool {
        var opened = entry
        opened.pdf = pdf
        opened.lastOpened = lastOpened
        return opened == self
    }
}

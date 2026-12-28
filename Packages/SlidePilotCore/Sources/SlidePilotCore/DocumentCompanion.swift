import Foundation
import Observation

/// The companion entry of one open document (NOTES-10, SET-02).
///
/// Loads the entry when the document opens, saves every change shortly afterwards and
/// tracks whether user edits (notes) are still unsaved, for the document-edited indicator
/// (DOC-09). Without a store (previews, tests) nothing is persisted.
///
/// ## One chain for everything that reaches the store
///
/// Every request that reads or writes the document's entry in the store is a link of one chain
/// (`chain`): saves, `open`, `close`, deleting the stored data (also by sync), taking an orphan
/// over and declining it (NOTES-12) and a reload of the PDF (DOC-08). Each link starts once the
/// link before it ended, so a request starts from a settled `lifecycle`, and a
/// request made while another runs runs after it: the newest request wins by order alone. Edits
/// (`setNotes`, `updateSettings`, ...) change `entry` at once, also while a link runs, and
/// schedule a save link; a link that waits for the store keeps what was edited meanwhile.
/// A delayed save is never waited for: a request that replaces or deletes the entry (a newer
/// save, a takeover, a deletion) supersedes it, and schedules it again if it then does nothing;
/// every other request (open, close, decline, reload, flush) makes it write at once.
///
/// ## Lifecycle
///
/// | State \ request    | `open`                                                    | `close`                     |
/// |--------------------|-----------------------------------------------------------|-----------------------------|
/// | `notLoaded`        | Load: the store opens the entry for this document, `open`. No bookmark: stays, returns `nil`. | `closed`, holds nothing. |
/// | `open`             | Renamed or moved PDF: changes saved, the PDF reference and open date taken over; another entry the store finds is released. Stays `open`, returns `nil`. | Changes saved, entry released, `closed`. |
/// | `closed`, no entry | Load, as from `notLoaded`.                                | Nothing.                    |
/// | `closed`, with entry | Reopen: the store opens the PDF's entry and holds it for this document, `take` merges the local changes onto it (the write rule), `open`. No bookmark: stays `closed`. | Nothing. |
///
/// One write rule, open or closed (`write`): a document writes over what it last wrote or read
/// (`written`). If the store holds something else (another window, sync, an import, or another
/// entry that belongs to the PDF of one never stored), what this document changed since `written`
/// is merged onto it and written, and the document takes its ID. If its entry was deleted, it
/// continues with a new entry that keeps only what changed since `written`. Saves write as the
/// entry's owner while `open`, without one while `closed`, and nothing while `notLoaded`.
///
/// Invariants once the chain is idle (`invariantViolations()`, asserted in debug builds after
/// every lifecycle link): `open` means the store holds the entry for this document (or does not
/// know it at all: a new entry after a deletion, held from its first save) and never a deleted
/// entry; `closed` means the store does not hold it for this document; `notLoaded` has no entry.
/// They rely on one contract with the callers: while a document shows its PDF, its stored data
/// is deleted only through it (`deleteStoredData()`, `deleteSynced`), never in the store alone.
@MainActor
@Observable
public final class DocumentCompanion {
    /// `nil` until the document's entry was loaded, and when no store is available.
    public private(set) var entry: CompanionEntry?
    /// An entry whose PDF is not found and that looks like this PDF (NOTES-12). The app
    /// offers to take it over; `nil` once accepted or declined.
    public private(set) var orphan: CompanionEntry?
    /// Whether user content (notes) changed and is not on disk yet (DOC-09). Settings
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
    /// The last link of the chain (see the type's documentation).
    @ObservationIgnored private var chain: Task<Void, Never>?
    /// The delayed save that still waits for its delay (`scheduleSave`); see `enqueue`.
    @ObservationIgnored private var delayedSave: PendingSave?
    /// Counts edits, so a save only clears `isEdited` when no edit came in meanwhile.
    @ObservationIgnored private var editCount = 0
    /// Called when the stored data was deleted (SET-07), after the entry was emptied, so the
    /// window also drops what it keeps itself, such as the drawings (DRAW-07). Changes it
    /// makes then go to the empty entry and are not written back.
    @ObservationIgnored public var onStoredDataDeleted: (@MainActor () -> Void)?
    /// Asked first when iCloud sync changes or deletes the entry (SYNC-02), and when a delayed
    /// save finds it changed or deleted elsewhere: `false` while the document must not change
    /// under the user, e.g. during a stroke or while an input method has marked text. A refused
    /// change is what a changed entry is to sync. Once that state ends, the app calls
    /// `syncedChangesMayFollow()`, so the change is tried again.
    @ObservationIgnored public var acceptsSyncedChange: (@MainActor (SyncedChange) -> Bool)?
    /// What sync wants to do to the open document.
    public enum SyncedChange: Sendable {
        case newContent
        /// Everything stored for the PDF was deleted on another device (SET-07), also when
        /// something this device had not synced yet stays.
        case deletion
    }
    /// A synced change was refused since the last `syncedChangesMayFollow()`.
    @ObservationIgnored private var hasRefusedSyncedChange = false
    /// Called after the entry changed elsewhere (SYNC-02), so the window shows the change.
    @ObservationIgnored public var onStoredChange: (@MainActor (ChangeSource) -> Void)?
    /// Where a change of the entry that this document did not make comes from.
    public enum ChangeSource: Sendable {
        /// iCloud sync, or the store while the document was closed: the window takes the notes,
        /// drawings and settings.
        case sync
        /// Another window on the same PDF: the window takes only the notes and drawings. Its
        /// layout, navigator, pointer, notes display and timer stay as it shows them.
        case otherWindow
    }
    /// Where the document is in its lifecycle (see the type's documentation).
    enum Lifecycle: Equatable {
        /// No entry yet, and the store holds nothing for this document.
        case notLoaded
        /// The store holds the entry for this document; sync changes it only through it.
        case open
        /// `close()` handed the entry back to the store; saves only write over what this
        /// document wrote.
        case closed
    }

    @ObservationIgnored private(set) var lifecycle = Lifecycle.notLoaded
    /// After `close()`: the entry is the store's again, and nothing of sync applies here any more.
    public var isReleased: Bool { lifecycle == .closed }
    /// `close()` requests whose link has not run yet.
    @ObservationIgnored private var pendingCloses = 0
    /// The settings a load returned went to an `open` that a `close()` followed at once, so
    /// its window never applied them: the next reopen returns them.
    @ObservationIgnored private var hasUnappliedSettings = false
    /// What this document last wrote to or read from the store.
    @ObservationIgnored private var written: CompanionEntry?
    /// Settings changes made before the entry was loaded; applied to it when it arrives.
    @ObservationIgnored private var changesBeforeLoad: [(inout DocumentSettings) -> Void] = []
    /// While documents connect to sync (also in builds that cannot sync), the app sets this before
    /// `open`: the store's NOTES-12 candidate is held back until `applySyncOutcome(_:)` tells what
    /// sync found for the PDF.
    @ObservationIgnored public var holdsOrphanOfferForSync = false
    /// The store's NOTES-12 candidate while it is held back.
    @ObservationIgnored private var heldOrphan: CompanionEntry?

    /// Joins two texts of a page's notes when an edit is merged (`TextNotes.joined` of
    /// SlidePilotRendering); without it, a page both sides changed cannot be merged.
    @ObservationIgnored private let joinNotes: SyncMerge.JoinNotes

    public init(store: CompanionStore?, saveDelay: Duration = .milliseconds(500), joiningNotes: SyncMerge.JoinNotes? = nil) {
        self.store = store
        self.saveDelay = saveDelay
        joinNotes = joiningNotes ?? { _, _ in nil }
    }

    public var settings: DocumentSettings { entry?.settings ?? DocumentSettings() }

    /// Loads the entry of the PDF at `url` and returns the settings to apply at the end of
    /// opening (SET-02). They include changes made while the entry was loading.
    ///
    /// Called again when the open PDF was renamed or moved: then pending changes are saved
    /// first, only the PDF reference is taken over and `nil` is returned, because the
    /// settings on screen are already current. Shown again after `close()` (iPadOS keeps a
    /// closed document's state), it holds its entry again and returns `nil` too, unless the
    /// settings of its load never reached a window.
    @discardableResult
    public func open(pdfAt url: URL, pageCount: Int) async -> DocumentSettings? {
        await requestOpen(pdfAt: url, pageCount: pageCount).value
    }

    /// Appends an `open` to the chain; tests call it to place requests in a fixed order.
    func requestOpen(pdfAt url: URL, pageCount: Int) -> Task<DocumentSettings?, Never> {
        enqueue { [self] in
            guard let store else { return nil }
            let settings: DocumentSettings?
            switch lifecycle {
            case .notLoaded:
                settings = await load(pdfAt: url, pageCount: pageCount, from: store)
            case .closed where entry == nil:
                settings = await load(pdfAt: url, pageCount: pageCount, from: store)
            case .closed:
                settings = await reopen(pdfAt: url, pageCount: pageCount, from: store)
            case .open:
                await renameOpen(pdfAt: url, pageCount: pageCount, from: store)
                settings = nil
            }
            await assertInvariants()
            return settings
        }
    }

    /// The document closes: writes pending changes and hands the entry back to the store, so
    /// iCloud sync changes it there from now on (SYNC-02).
    public func close() async {
        await requestClose().value
    }

    /// Appends a `close()` to the chain; tests call it to place requests in a fixed order.
    func requestClose() -> Task<Void, Never> {
        pendingCloses += 1
        return enqueue { [self] in
            pendingCloses -= 1
            switch lifecycle {
            case .notLoaded:
                lifecycle = .closed
            case .closed:
                break
            case .open:
                await save()
                lifecycle = .closed
                if let store, let id = entry?.id {
                    await store.release(id, owner: self)
                }
            }
            await assertInvariants()
        }
    }

    private func load(pdfAt url: URL, pageCount: Int, from store: CompanionStore) async -> DocumentSettings? {
        guard let opening = await store.open(pdfAt: url, pageCount: pageCount, owner: self) else {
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
        lifecycle = .open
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
        // Its window closed while it loaded: the window that shows it again applies them.
        hasUnappliedSettings = pendingCloses > 0
        return loaded.settings
    }

    private func renameOpen(pdfAt url: URL, pageCount: Int, from store: CompanionStore) async {
        await save()
        guard let current = entry,
              let opening = await store.open(pdfAt: url, pageCount: pageCount, owner: self)
        else { return }
        if opening.entry.id == current.id, entry?.id == current.id {
            // Another window on the PDF may have stored the entry since the save.
            await take(opening, isDeleted: false, from: .otherWindow)
        } else if opening.entry.id != current.id {
            // Another entry for this PDF: not this document's. The store keeps another
            // document's hold, so this releases only what the open held for this one.
            await store.release(opening.entry.id, owner: self)
        }
    }

    /// Opens the entry of a closed document again: the store holds it for this document first,
    /// then `take` merges what changed here since `written` onto what it opened.
    private func reopen(pdfAt url: URL, pageCount: Int, from store: CompanionStore) async -> DocumentSettings? {
        guard let id = entry?.id,
              let opening = await store.open(pdfAt: url, pageCount: pageCount, owner: self)
        else { return nil }
        // Asked after the open, and only for another ID: an entry the open holds is not deleted.
        let isDeleted = opening.entry.id != id ? await store.isDeleted(id) : false
        // Open before `take` may wait: the store holds the entry already, so sync may ask for it.
        lifecycle = .open
        await take(opening, isDeleted: isDeleted, from: .sync)
        defer { hasUnappliedSettings = false }
        return hasUnappliedSettings ? entry?.settings : nil
    }

    /// Takes the entry the store opened (a reopen, a renamed PDF) by the write rule (see the type's
    /// documentation): what this document changed since `written` is merged onto it. A stored
    /// entry that is merely not found for the PDF any more keeps all of its content in the new one.
    /// Only an entry the store deleted counts as deleted.
    private func take(_ opening: CompanionStore.Opening, isDeleted: Bool, from source: ChangeSource) async {
        guard let local = entry else { return }
        let lastWritten = written ?? local
        if isDeleted {
            continueAfterDeletion(of: local, keepingChangesSince: lastWritten, onto: opening.entry, from: source)
            isStored = opening.isStored
            return
        }
        let base = isStored && !opening.isStored ? CompanionEntry(pdf: local.pdf, lastOpened: local.lastOpened) : lastWritten
        show(merge(local, since: base, onto: opening.entry), over: local, from: source)
        written = opening.entry
        isStored = opening.isStored
        await resumeSupersededSave()
    }

    /// What breaks the invariants of the type's documentation; empty while they hold. Only
    /// meaningful while the chain is idle.
    func invariantViolations() async -> [String] {
        guard let store else { return [] }
        switch lifecycle {
        case .notLoaded:
            return entry == nil ? [] : ["notLoaded with an entry"]
        case .closed:
            guard let id = entry?.id else { return [] }
            return await store.ownership(of: id, by: self).isHeld ? ["closed but holding its entry"] : []
        case .open:
            guard let id = entry?.id else { return ["open without an entry"] }
            let ownership = await store.ownership(of: id, by: self)
            var violations: [String] = []
            if ownership.isDeleted { violations.append("open with a deleted entry") }
            // Another open document may hold it: the same PDF in two windows, e.g. under two paths
            // of one file. Then both save the entry, each merging what the other stored (`write`).
            if ownership.isKnown, !ownership.isHeld, !ownership.isHeldByAnother {
                violations.append("open without holding its entry")
            }
            return violations
        }
    }

    private func assertInvariants() async {
        #if DEBUG
        let violations = await invariantViolations()
        assert(violations.isEmpty, "DocumentCompanion: \(violations.joined(separator: ", "))")
        #endif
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
        // Not requested (a takeover runs already): that one decides, nothing to settle.
        guard let taking = requestTakeOver(orphan.id) else { return nil }
        let settings = await taking.value
        if settings == nil { await settleOrphan() }
        return settings
    }

    /// Carries out what iCloud sync found for this PDF (`SyncEngine.pdfDidOpen`, NOTES-12 with
    /// sync), after an `open` with `holdsOrphanOfferForSync`. Returns the settings to apply after a
    /// takeover. Then the app calls `pdfDidOpen` again for the entry that took over the PDF.
    public func applySyncOutcome(_ outcome: SyncOpenOutcome) async -> DocumentSettings? {
        // A closed document takes over nothing: its entry is the store's again.
        guard lifecycle == .open else { return nil }
        // An outcome can arrive long after the open. Data the user has entered meanwhile is not
        // offered to be replaced: as in the store, an offer is only for an entry without any.
        let canOffer = !isEdited && entry?.holdsUserContent != true
        let held = canOffer ? heldOrphan : nil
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
            if canOffer, let current = entry, !current.declinedOrphans.contains(id), let store,
               let offered = await store.entry(withID: id), lifecycle == .open, entry?.id == current.id {
                setOrphan(offered)
            } else {
                setOrphan(held)
            }
            settings = nil
        case .takeOver(let id):
            setOrphan(nil)
            // Only while this PDF's own entry holds nothing; otherwise both entries stay.
            if let current = entry, !current.hasStoredData, !isEdited, current.id != id {
                // Not requested: a takeover runs already and decides, nothing to settle.
                guard let taking = requestSyncTakeOver(id) else { return nil }
                settings = await taking.value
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
        guard lifecycle == .open, let store, let id = entry?.id else { return }
        await store.orphanSettled(id)
    }

    private func setOrphan(_ orphan: CompanionEntry?) {
        if self.orphan != orphan {
            self.orphan = orphan
        }
    }

    /// The takeover sync decided (NOTES-12 with sync): only while this PDF's own entry holds
    /// nothing, also when the link runs, as the user may edit meanwhile. Otherwise both entries
    /// stay, since no user chose to replace what the document has.
    func requestSyncTakeOver(_ orphanID: UUID) -> Task<DocumentSettings?, Never>? {
        requestTakeOver(orphanID) { [self] current in !current.hasStoredData && !isEdited }
    }

    /// Takes the orphan over as a link of the chain: a close, a deletion or a save requested
    /// meanwhile runs after it. `applies` is checked when the link runs. `nil` when nothing is
    /// requested (not open, or a takeover runs already).
    func requestTakeOver(
        _ orphanID: UUID, if applies: @escaping @MainActor (CompanionEntry) -> Bool = { _ in true }
    ) -> Task<DocumentSettings?, Never>? {
        guard lifecycle == .open, !isTakingOver, let id = entry?.id, id != orphanID else { return nil }
        isTakingOver = true
        // Supersedes a delayed save: the orphan's data replaces the entry, and a write just
        // before its deletion only feeds sync a change of an entry that is gone.
        return enqueue(supersedingPendingSave: true) { [self] () -> DocumentSettings? in
            defer { isTakingOver = false }
            guard lifecycle == .open, let store, let current = entry, current.id == id, applies(current),
                  let merged = await store.takeOver(orphanID, for: current, owner: self)
            else {
                // Not taken over: the entry stays.
                await resumeSupersededSave()
                return nil
            }
            endPendingSave(replaced: true)
            if current.hasStoredData {
                companionLog.info("A change made before an orphan was taken over was not kept: the orphan's data replaces the entry")
            }
            // What the user changed while the store took the orphan over is merged over its data.
            let taken = merge(entry ?? current, since: current, onto: merged)
            entry = taken
            written = merged
            isStored = true
            // An edit before it was superseded with the replaced entry; one merged in is saved.
            editCount += 1
            if taken == merged {
                isEdited = false
            } else {
                scheduleSave()
            }
            await assertInvariants()
            return taken.settings
        }
    }

    /// Keeps both entries and does not offer this orphan again for this PDF (NOTES-12).
    public func declineOrphan() async {
        guard let orphan else { return }
        self.orphan = nil
        // A link of the chain: the store writes the entry as this document holds it.
        let declined = await enqueue { [self] () -> Bool in
            guard lifecycle == .open, let store, let current = entry else { return false }
            let updated = await store.decline(orphan.id, for: current)
            guard entry?.id == current.id else { return false }
            // Only the decline is taken over; changes made meanwhile stay. What another window
            // stored is not in `written`, so the next save merges it (`write`).
            entry?.declinedOrphans = updated.declinedOrphans
            written = (written ?? updated).with { $0.declinedOrphans = updated.declinedOrphans }
            isStored = true
            return true
        }.value
        if declined { await settleOrphan() }
    }

    /// The PDF was reloaded (DOC-08): refresh the bookmark, so a recompile that replaced
    /// the file keeps the match (ADR 0013). A reload does not mark the document edited.
    /// Only while open: a closed document's entry is the store's, and its next open refreshes
    /// a stale bookmark.
    public func pdfDidReload(at url: URL, pageCount: Int) async {
        await enqueue { [self] in
            guard lifecycle == .open, let store, let current = entry else { return }
            let updated = await store.pdfDidChange(current, at: url, pageCount: pageCount, isStored: isStored)
            // Changes made while the store worked win over the snapshot it updated.
            entry?.pdf = updated.pdf
            written = written?.with { $0.pdf = updated.pdf }
        }.value
    }

    /// Deletes the stored entry of this document from the stored data overview (SET-07).
    ///
    /// The document continues with empty notes, drawings and settings that are not stored, so
    /// a later save does not write the deleted data back; new changes are stored as a new
    /// entry. The settings already applied in the window stay on screen until they change;
    /// the window clears its drawings in `onStoredDataDeleted`.
    ///
    /// While a document shows its PDF, the stored data is deleted only through it (the overview
    /// asks the open documents first, sync's `deleteSynced` too), so a deletion never comes
    /// between the store opening the entry and the document taking it.
    public func deleteStoredData() async {
        _ = await requestDeleteStoredData().value
    }

    /// Deletes the stored data of the entry with this ID, if the document still shows it when
    /// the request runs: the overview's choice (SET-07), never an entry that replaced it
    /// meanwhile (a takeover). Returns whether it deleted.
    @discardableResult
    public func deleteStoredData(ofEntry id: UUID) async -> Bool {
        await requestDeleteStoredData(ofEntry: id).value
    }

    /// Appends `deleteStoredData()` to the chain; tests call it to place requests in a fixed order.
    func requestDeleteStoredData() -> Task<Bool, Never> {
        requestClear(cause: .user)
    }

    /// Appends `deleteStoredData(ofEntry:)` to the chain.
    func requestDeleteStoredData(ofEntry id: UUID) -> Task<Bool, Never> {
        requestClear(cause: .user) { $0.id == id }
    }

    /// Empties the entry and deletes the stored one, as a link of the chain, if `applies` still
    /// holds when the link runs. Returns whether it deleted.
    private func requestClear(
        cause: CompanionDeletionCause, if applies: @escaping @MainActor (CompanionEntry) -> Bool = { _ in true }
    ) -> Task<Bool, Never> {
        enqueue(supersedingPendingSave: true) { [self] in
            guard let store, let current = entry, applies(current) else {
                await resumeSupersededSave()
                return false
            }
            // A save of an edit made after the request: the deletion empties the entry.
            endPendingSave(replaced: true)
            continueAfterDeletion(of: current, from: .sync)
            await store.delete(current.id, cause: cause)
            return true
        }
    }

    /// The stored data of `current` is deleted: the document continues with `fresh`, by default an
    /// empty entry that is not stored (SET-07). With `base`, what changed from it to `current` was
    /// made after what was deleted and stays, and is then saved.
    private func continueAfterDeletion(
        of current: CompanionEntry, keepingChangesSince base: CompanionEntry? = nil, onto fresh: CompanionEntry? = nil, from source: ChangeSource
    ) {
        let fresh = fresh ?? CompanionEntry(pdf: current.pdf, lastOpened: current.lastOpened)
        let kept = base.map { merge(current, since: $0, onto: fresh) } ?? fresh
        entry = kept
        written = fresh
        isStored = false
        editCount += 1
        isEdited = false
        hasDeletedStoredData = true
        onStoredDataDeleted?()
        if kept.hasStoredData { onStoredChange?(source) }
        if kept != fresh {
            isEdited = true
            scheduleSave()
        }
    }

    /// `target` with what changed from `base` to `edited` (`merging`). Where they cannot be merged
    /// (data sync cannot hold), each of the notes, drawings, settings and declined orphans that
    /// `edited` changed replaces `target`'s, so this document keeps its change and nothing else goes.
    private func merge(_ edited: CompanionEntry, since base: CompanionEntry, onto target: CompanionEntry) -> CompanionEntry {
        guard edited != base else { return target }
        if let merged = target.merging(changesFrom: base, to: edited, joiningNotes: joinNotes) { return merged }
        companionLog.info("A change could not be merged with the stored entry: what this document changed replaces it")
        return target.replacingChanges(from: base, to: edited)
    }

    /// Shows `merged` in place of `shown`, what the document held when it asked the store; an edit
    /// made since is merged over it. Tells the window when more than the PDF reference changed.
    private func show(_ merged: CompanionEntry, over shown: CompanionEntry, from source: ChangeSource) {
        guard merged != shown, let current = entry, current.id == shown.id else { return }
        let updated = merge(current, since: shown, onto: merged)
        entry = updated
        if !updated.isOpened(current) { onStoredChange?(source) }
    }

    /// A request that superseded a delayed save did nothing: the save is scheduled again, or, with
    /// nothing left to write (edits returned the entry to what was written), the edit ends.
    private func resumeSupersededSave() async {
        guard let entry else { return }
        if entry != written {
            scheduleSave()
        } else {
            await endEdit(savedAt: editCount)
        }
    }

    /// The store has everything edited up to `savedEdits`: the document is not edited any more
    /// (DOC-09) once that is on disk; until then it is saved again. An edit made since goes on, and
    /// any change made since has scheduled its own save, which comes sooner.
    private func endEdit(savedAt savedEdits: Int) async {
        guard isEdited, let store, let id = entry?.id else { return }
        let isOnDisk = await store.isWritten(id)
        guard editCount == savedEdits else { return }
        if isOnDisk {
            isEdited = false
        } else if entry == written {
            scheduleSave(after: store.retryDelay)
        }
    }

    /// Writes pending changes now, e.g. when the window closes or the app quits or goes to
    /// the background. Returns when they are on disk, or when the store keeps them because the
    /// write failed and tries again (`CompanionStore.isWritten`).
    public func flush() async {
        await enqueueSave(after: nil).value
    }

    /// Waits until the changes made so far are saved, without skipping the delay.
    public func waitUntilSaved() async {
        await chain?.value
    }

    private func scheduleSave(after delay: Duration? = nil) {
        let delay = delay ?? saveDelay
        let pending = PendingSave(wait: Task<Void, Never> {
            try? await Task.sleep(for: delay)
        })
        _ = enqueueSave(after: pending)
        delayedSave = pending
    }

    /// Appends a save to the chain; it supersedes a delayed save still waiting. With `pending`,
    /// it writes after that delay, or at once when a later request ends the delay (`enqueue`).
    @discardableResult
    private func enqueueSave(after pending: PendingSave?) -> Task<Void, Never> {
        enqueue(supersedingPendingSave: true) { [self] in
            if let pending {
                await pending.wait.value
                if pending.isSuperseded { return }
            }
            await save(delayed: pending != nil)
        }
    }

    /// A delayed save in the chain, until its delay ends.
    @MainActor
    private final class PendingSave {
        let wait: Task<Void, Never>
        /// A later request writes instead or replaces the entry: this save writes nothing.
        var isSuperseded = false

        init(wait: Task<Void, Never>) {
            self.wait = wait
        }
    }

    /// Ends the delay of the delayed save still waiting, if any: it writes at once, or nothing
    /// if `replaced`.
    private func endPendingSave(replaced: Bool) {
        guard let pending = delayedSave else { return }
        delayedSave = nil
        pending.isSuperseded = replaced
        pending.wait.cancel()
    }

    /// Appends `work` to the chain. The link holds the companion until it ran, so an edit
    /// made while its window closes is still written after the window released it.
    ///
    /// The one place of the save rule (see the type's documentation): a request behind a
    /// delayed save ends its delay, so the save writes at once and the request never waits
    /// for it; a request that writes instead or replaces the entry (`supersedingPendingSave`)
    /// makes it write nothing, and schedules it again itself if it then does nothing.
    private func enqueue<Result: Sendable>(
        supersedingPendingSave: Bool = false, _ work: @escaping @MainActor () async -> Result
    ) -> Task<Result, Never> {
        endPendingSave(replaced: supersedingPendingSave)
        let previous = chain
        let link = Task {
            await previous?.value
            return await work()
        }
        chain = Task { _ = await link.value }
        return link
    }

    /// `delayed`: a scheduled save, which waits while the window refuses changes (`write`).
    private func save(delayed: Bool = false) async {
        guard let store, let entry else { return }
        let savedEdits = editCount
        // A PDF without any stored data gets no file, e.g. when its window just closes.
        if lifecycle != .notLoaded, entry.hasStoredData || isStored {
            guard await write(entry, to: store, delayed: delayed) else { return }
        }
        await endEdit(savedAt: savedEdits)
    }

    /// Writes `entry` by the write rule (see the type's documentation), open or closed. A delayed
    /// save that finds the stored entry changed or deleted while the window refuses changes
    /// (`acceptsSyncedChange`) writes nothing: `syncedChangesMayFollow()` saves again. Returns
    /// whether it wrote.
    private func write(_ entry: CompanionEntry, to store: CompanionStore, delayed: Bool) async -> Bool {
        let isOpen = lifecycle == .open
        // While open, the store holds the entry for this document: only another window writes it.
        // Closed, it may write over an entry another window holds, which merges at its next save.
        let source: ChangeSource = isOpen ? .otherWindow : .sync
        var (saving, base) = (entry, written ?? entry)
        var wrote = false
        while true {
            let result = await store.save(saving, over: base, owner: isOpen ? self : nil)
            if result == .written {
                wrote = true
                break
            }
            // Refused, the document may stay on a deleted entry until a later save.
            if delayed, isOpen, !accepts(.newContent) { break }
            guard case .changed(let stored) = result else {
                if let current = self.entry, current.id == entry.id {
                    continueAfterDeletion(of: current, keepingChangesSince: written ?? entry, from: source)
                }
                break
            }
            (saving, base) = (merge(saving, since: base, onto: stored), stored)
        }
        if wrote {
            written = saving
            // Not when the stored data was deleted during the write (SET-07).
            if self.entry?.id == entry.id {
                isStored = true
                show(saving, over: entry, from: source)
            }
        }
        // Merged into the entry that belongs to the PDF: the one never stored goes once the
        // document left it, also when that entry was deleted meanwhile.
        if isOpen, saving.id != entry.id, self.entry?.id != entry.id {
            await store.release(entry.id, owner: self, replacedBy: saving.id)
        }
        return wrote
    }
}

extension DocumentCompanion: CompanionEntryOwner {
    public func applySynced(
        _ deck: SyncedDeck, toEntry id: UUID, expected: SyncedDeck, includingDrawings: Bool, change: SyncedChange
    ) async -> Bool {
        guard accepts(change), lifecycle == .open, let current = entry, current.id == id,
              SyncedDeck(current, includingDrawings: includingDrawings) == expected
        else { return false }
        let updated = deck.applied(to: current)
        if updated != current {
            entry = updated
            onStoredChange?(.sync)
        }
        // Saved before sync commits, so a crash cannot leave the state ahead of the entry; sync
        // checks that it is on disk (`CompanionStore.isWritten`).
        await flush()
        return entry?.id == id
    }

    public func deleteSynced(entry id: UUID, expected: SyncedDeck, includingDrawings: Bool) async -> Bool {
        // Checked again when the deletion's link runs: an edit or a close may come first.
        guard accepts(.deletion), lifecycle == .open, entry?.id == id else { return false }
        return await requestClear(cause: .sync) { [self] current in
            accepts(.deletion) && lifecycle == .open && current.id == id
                && SyncedDeck(current, includingDrawings: includingDrawings) == expected
        }.value
    }

    private func accepts(_ change: SyncedChange) -> Bool {
        if acceptsSyncedChange?(change) == false {
            hasRefusedSyncedChange = true
            return false
        }
        return true
    }

    /// The state that refused synced changes ended (`acceptsSyncedChange`). A save tells sync
    /// that the entry may change again, so a refused change is tried again. Without stored
    /// data there is nothing to save yet; sync then waits for the next change of the entry.
    public func syncedChangesMayFollow() async {
        guard hasRefusedSyncedChange, lifecycle == .open else { return }
        hasRefusedSyncedChange = false
        await flush()
    }

    public func storeEntry(_ id: UUID) async -> Bool {
        guard lifecycle == .open, entry?.id == id else { return false }
        isStored = true
        await flush()
        return entry?.id == id
    }
}

private extension CompanionEntry {
    func with(_ change: (inout CompanionEntry) -> Void) -> CompanionEntry {
        var entry = self
        change(&entry)
        return entry
    }

    /// This entry with what changed from `base` to `edited`, by the three-way merge of sync
    /// (`SyncMerge`, ADR 0025): a unit only `edited` changed takes its value, one both changed the
    /// edit's, and a page's notes both changed keep both texts, the edit's first. `nil` if an entry
    /// holds what sync cannot (`SyncedDeck`) or such notes cannot be joined.
    func merging(changesFrom base: CompanionEntry, to edited: CompanionEntry, joiningNotes join: SyncMerge.JoinNotes) -> CompanionEntry? {
        let fingerprint = DeckFingerprint(unreadAt: DeckLocation(fileName: ""))
        func record(_ entry: CompanionEntry) -> SyncRecord? {
            SyncedDeck(entry, includingDrawings: true).map { SyncRecord(fingerprint: fingerprint, pdfModified: nil, content: $0, dates: SyncChangeDates()) }
        }
        // Without dates, the remote side wins where both changed: the edit.
        guard let baseRecord = record(base), let own = record(self), let edit = record(edited),
              let merged = try? SyncMerge.merge(base: baseRecord, local: own, remote: edit, joiningNotes: join)
        else { return nil }
        var result = merged.record.content.applied(to: self)
        result.settings = result.settings.mergingUnsynced(from: base.settings, to: edited.settings)
        return result
    }

    /// Whether this is `entry` as opening its PDF stores it: only the PDF reference and the open
    /// date may differ.
    func isOpened(_ entry: CompanionEntry) -> Bool {
        var opened = entry
        opened.pdf = pdf
        opened.lastOpened = lastOpened
        return opened == self
    }

    /// This entry with each of the settings, notes, drawings and declined orphans that differ
    /// between `base` and `edited` taken from `edited`.
    func replacingChanges(from base: CompanionEntry, to edited: CompanionEntry) -> CompanionEntry {
        var entry = self
        if base.settings != edited.settings { entry.settings = edited.settings }
        if base.notes != edited.notes { entry.notes = edited.notes }
        if base.drawings != edited.drawings { entry.drawings = edited.drawings }
        if base.declinedOrphans != edited.declinedOrphans { entry.declinedOrphans = edited.declinedOrphans }
        return entry
    }
}

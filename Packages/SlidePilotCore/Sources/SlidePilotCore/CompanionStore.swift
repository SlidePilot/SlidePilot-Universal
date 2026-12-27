import Foundation

/// The companion entries in the app container: one JSON file per PDF (NOTES-10, ADR 0012).
///
/// An actor, because every call reads or writes files and resolves bookmarks. One store
/// serves all document windows, so their writes never interleave.
public actor CompanionStore {
    /// What the store knows about a PDF that is being opened.
    public struct Opening: Sendable, Equatable {
        /// The PDF's entry: the stored one, or a new one that is written on its first change.
        public var entry: CompanionEntry
        /// Whether `entry` is already on disk.
        public var isStored: Bool
        /// An entry whose PDF is not found and that looks like this PDF (NOTES-12).
        public var orphan: CompanionEntry?
    }

    private struct Stored {
        var entry: CompanionEntry
        /// Written by a later app version: used, but never overwritten.
        var isReadOnly: Bool
    }

    /// Weak, so a document that closes without `release` does not stay in memory. It is only
    /// released after its last save ran, as its pending saves hold it.
    private struct Owner {
        weak var owner: (any CompanionEntryOwner)?
    }

    private let directory: URL
    private let locator: any PDFLocator
    private let now: @Sendable () -> Date
    /// Loaded from disk on first use. The store is the only writer of its directory.
    private var cache: [UUID: Stored]?
    /// Entries deleted in this run. They are never written again, so a document that still
    /// holds a deleted entry (it was loading or closing during the delete) cannot bring the
    /// deleted data back (SET-07).
    private var deletedIDs: Set<UUID> = []
    /// Why each entry of `deletedIDs` was deleted, for iCloud sync.
    private var deletionCauses: [UUID: CompanionDeletionCause] = [:]
    /// Entries never stored whose document let them go in this run, for iCloud sync.
    private var releasedUnstored: Set<UUID> = []
    /// The open documents that hold entries in memory (SYNC-02): while a document is open, its
    /// entry may only be changed through it.
    private var owners: [UUID: Owner] = [:]
    /// New entries that `open` created for a document and that are not stored yet, while the
    /// document holds them: iCloud sync may attach a record to them, and its first merge, applied
    /// through the document, stores them (ADR 0025: the entry is created from the record).
    private var unstored: [UUID: CompanionEntry] = [:]
    private var observer: (@Sendable (CompanionChange) -> Void)?
    private var observerOwner: ObjectIdentifier?
    /// For tests only (`setOpenHook`): never set in the app, where `open` has no suspension point.
    private var openHook: (@Sendable (OpenStep) async -> Void)?

    public init(directory: URL, locator: any PDFLocator = FileBookmarkLocator(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.locator = locator
        self.now = now
    }

    /// The app's store in Application Support.
    public static func appContainer() throws -> CompanionStore {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return CompanionStore(directory: support.appending(path: "Documents", directoryHint: .isDirectory))
    }

    // MARK: - Opening a PDF

    /// Finds the entry of the PDF at `url` and records the open (SET-03).
    ///
    /// The match uses the document identifier where the system has one, then the stored
    /// bookmarks, so renames and moves keep the match. A stale bookmark (the PDF was
    /// replaced, e.g. by a recompile) is refreshed. `nil` when no bookmark can be created
    /// for the PDF; the document then opens without stored data.
    ///
    /// `owner` is the open document that holds the entry from now on, until it calls `release`.
    public func open(pdfAt url: URL, pageCount: Int, owner: (any CompanionEntryOwner)? = nil) async -> Opening? {
        await open(pdfAt: url, pageCount: pageCount, owner: owner, saving: nil, ifStoredIs: nil).opening
    }

    /// `open`, after writing `entry` by compare-and-swap (`save(_:ifStoredIs:)`) in the same step,
    /// so nothing is stored in between: a closed document that opens again. Returns whether it wrote.
    func open(
        pdfAt url: URL, pageCount: Int, owner: (any CompanionEntryOwner)?, saving entry: CompanionEntry?, ifStoredIs expected: CompanionEntry?
    ) async -> (opening: Opening?, saved: Bool) {
        if let openHook { await openHook(.started) }
        let saved = entry.map { save($0, ifStoredIs: expected) } ?? false
        let opening = openNow(pdfAt: url, pageCount: pageCount, owner: owner)
        if let openHook { await openHook(.opened) }
        return (opening, saved)
    }

    /// Where `open` and `takeOver` await the test hook (`setOpenHook`).
    enum OpenStep: Sendable {
        /// Before the store looks at its entries.
        case started
        /// After the entry was opened and held, before it is returned.
        case opened
        /// In `takeOver`, after the orphan was taken over, before it is returned.
        case tookOver
    }

    /// For tests: `hook` is awaited inside every `open`, before and after the store opens the entry,
    /// and at the end of every `takeOver`, so a test can act at a fixed point while one is under
    /// way. Other calls of the store run meanwhile. Without a hook (the app), neither suspends, and
    /// `open` stays atomic with `applySynced`.
    func setOpenHook(_ hook: (@Sendable (OpenStep) async -> Void)?) {
        openHook = hook
    }

    private func openNow(pdfAt url: URL, pageCount: Int, owner: (any CompanionEntryOwner)?) -> Opening? {
        let entries = storedEntries()
        let documentIdentifier = locator.documentIdentifier(of: url)
        // Filled while scanning the bookmarks; `nil` after a document-identifier match.
        var notFound: [CompanionEntry]?
        var match: (stored: Stored, isStale: Bool)?

        if let documentIdentifier, let stored = entries.first(where: { $0.entry.pdf.documentIdentifier == documentIdentifier }) {
            match = (stored, locator.resolve(stored.entry.pdf.bookmark)?.isStale ?? true)
        } else {
            notFound = []
            for stored in entries {
                guard let resolved = locator.resolve(stored.entry.pdf.bookmark) else {
                    notFound?.append(stored.entry)
                    continue
                }
                if match == nil, locator.isSameFile(resolved.url, url) {
                    match = (stored, resolved.isStale)
                }
            }
        }

        if let match {
            var entry = match.stored.entry
            if match.isStale, let bookmark = try? locator.bookmark(for: url) {
                entry.pdf.bookmark = bookmark
            }
            entry.pdf.fileName = url.lastPathComponent
            entry.pdf.pageCount = pageCount
            entry.pdf.documentIdentifier = documentIdentifier ?? entry.pdf.documentIdentifier
            entry.lastOpened = now()
            hold(entry.id, by: owner)
            write(entry)
            // NOTES-12 applies only to PDFs without stored data.
            let orphan = entry.hasStoredData ? nil : orphan(among: notFoundEntries(in: entries, scanned: notFound), for: entry)
            return Opening(entry: entry, isStored: true, orphan: orphan)
        }

        let bookmark: Data
        do {
            bookmark = try locator.bookmark(for: url)
        } catch {
            companionLog.error("No bookmark for the opened PDF, its data is not stored: \(error.localizedDescription, privacy: .private)")
            return nil
        }
        let entry = CompanionEntry(
            pdf: PDFReference(bookmark: bookmark, fileName: url.lastPathComponent, pageCount: pageCount, documentIdentifier: documentIdentifier),
            lastOpened: now()
        )
        hold(entry.id, by: owner)
        if owner != nil {
            unstored[entry.id] = entry
        }
        return Opening(entry: entry, isStored: false, orphan: orphan(among: notFoundEntries(in: entries, scanned: notFound), for: entry))
    }

    /// Moves the orphaned entry's data to `entry`'s PDF (NOTES-12). The orphan keeps its ID,
    /// `entry` is removed. Returns the entry that now belongs to the PDF.
    ///
    /// `owner` is the document asking. An entry another open document holds is not taken over
    /// for it: that document would sit on a deleted entry, and its edits would be lost.
    public func takeOver(
        _ orphanID: UUID, for entry: CompanionEntry, owner asking: (any CompanionEntryOwner)? = nil
    ) async -> CompanionEntry? {
        // An entry never takes itself over: the takeover would delete it.
        guard orphanID != entry.id, var orphan = cache?[orphanID]?.entry else { return nil }
        if let holder = owners[entry.id]?.owner, holder !== asking { return nil }
        // Another open document holds it already (two windows taking over the same entry):
        // both would save it and overwrite each other's edits.
        if let holder = owners[orphanID]?.owner, holder !== owners[entry.id]?.owner { return nil }
        orphan.pdf = entry.pdf
        orphan.lastOpened = now()
        let owner = owners.removeValue(forKey: entry.id)
        if cache?[entry.id] != nil {
            delete(entry.id, cause: .replaced(by: orphanID))
        } else if unstored.removeValue(forKey: entry.id) != nil {
            // Never stored, so no deletion; the cause still tells sync that the orphan took its
            // PDF over (`goneReport`), so what it kept about the PDF passes on.
            deletionCauses[entry.id] = .replaced(by: orphanID)
            observer?(.released(entry.id))
        }
        // Also when the replaced entry was not held yet (new after a deletion): the asking document holds it.
        hold(orphanID, by: owner?.owner ?? asking)
        write(orphan)
        if let openHook { await openHook(.tookOver) }
        return orphan
    }

    /// Remembers that the orphan should not be offered to `entry`'s PDF again (NOTES-12). Only
    /// that changes in the stored entry, which another window may have changed (`save(_:owner:over:)`).
    public func decline(_ orphanID: UUID, for entry: CompanionEntry) -> CompanionEntry {
        _ = storedEntries()
        var entry = cache?[entry.id]?.entry ?? entry
        entry.declinedOrphans.insert(orphanID)
        write(entry)
        return entry
    }

    /// Creates the bookmark of `entry`'s PDF again after a reload replaced the file
    /// (DOC-08, ADR 0013), and stores the new page count. Returns the updated entry.
    /// Only the PDF reference changes in a stored entry, which another window may have changed.
    public func pdfDidChange(_ entry: CompanionEntry, at url: URL, pageCount: Int, isStored: Bool) -> CompanionEntry {
        _ = storedEntries()
        var entry = isStored ? cache?[entry.id]?.entry ?? entry : entry
        if let bookmark = try? locator.bookmark(for: url) {
            entry.pdf.bookmark = bookmark
        }
        entry.pdf.pageCount = pageCount
        if isStored {
            write(entry)
        }
        return entry
    }

    // MARK: - Saving

    /// Writes `entry`. Entries from a later app version are not overwritten. `owner` is the open
    /// document that holds it (see `open`).
    public func save(_ entry: CompanionEntry, owner: (any CompanionEntryOwner)? = nil) {
        hold(entry.id, by: owner)
        write(entry)
    }

    /// Writes `entry` for its open document `owner` if the stored entry is still `base`, what that
    /// document last wrote or read. Otherwise returns the stored entry, to merge with: the same PDF
    /// is open in another window, which wrote it. Writes nothing for an entry deleted in this run.
    public func save(_ entry: CompanionEntry, owner: any CompanionEntryOwner, over base: CompanionEntry?) -> (written: Bool, stored: CompanionEntry?) {
        _ = storedEntries()
        if deletedIDs.contains(entry.id) { return (false, nil) }
        if let stored = cache?[entry.id]?.entry, let base, stored != base { return (false, stored) }
        save(entry, owner: owner)
        return (true, nil)
    }

    /// Writes `entry` only if the stored entry is still `expected` (nil: none is stored, neither
    /// with its ID nor for its PDF), so a closed document never writes over a stored entry it did
    /// not write. Returns whether it was written.
    public func save(_ entry: CompanionEntry, ifStoredIs expected: CompanionEntry?) -> Bool {
        let entries = storedEntries()
        guard cache?[entry.id]?.entry == expected else { return false }
        // Never stored: "none is stored" holds for the PDF, not only for this ID. An entry that
        // belongs to the PDF meanwhile (an import, another window, sync) wins over this one.
        if expected == nil, anotherEntry(belongsToPDFOf: entry, among: entries) { return false }
        write(entry)
        return true
    }

    /// Whether a stored entry other than `entry` belongs to `entry`'s PDF, by the rule of
    /// `openNow`: the document identifier, else the bookmarks.
    private func anotherEntry(belongsToPDFOf entry: CompanionEntry, among entries: [Stored]) -> Bool {
        let others = entries.lazy.map(\.entry).filter { $0.id != entry.id }
        if let documentIdentifier = entry.pdf.documentIdentifier,
           others.contains(where: { $0.pdf.documentIdentifier == documentIdentifier }) {
            return true
        }
        guard let url = locator.resolve(entry.pdf.bookmark)?.url else { return false }
        return others.contains { other in
            locator.resolve(other.pdf.bookmark).map { locator.isSameFile($0.url, url) } ?? false
        }
    }

    public func entries() -> [CompanionEntry] {
        storedEntries().map(\.entry)
    }

    /// Imports a `.slidepilot` file into the entry of a PDF that is not open (NOTES-11) and
    /// stores it. `entry` comes from `open(pdfAt:pageCount:)`. Returns the stored entry, or
    /// `nil` when the entry was deleted meanwhile (SET-07).
    public func importFile(_ file: SlidePilotFile, into entry: CompanionEntry, includingDrawings: Bool) -> CompanionEntry? {
        _ = storedEntries()
        guard !deletedIDs.contains(entry.id) else { return nil }
        var entry = cache?[entry.id]?.entry ?? entry
        entry.importFile(file, includingDrawings: includingDrawings)
        write(entry)
        return entry
    }

    /// The stored entry with this ID, e.g. to export it (NOTES-11).
    public func entry(withID id: UUID) -> CompanionEntry? {
        _ = storedEntries()
        return cache?[id]?.entry
    }

    /// The entries with the size of their files, for the stored data overview (SET-07).
    func entriesWithFileSizes() -> [(entry: CompanionEntry, byteCount: Int64)] {
        storedEntries().map { stored in
            let size = (try? FileManager.default.attributesOfItem(atPath: fileURL(of: stored.entry.id).path(percentEncoded: false))[.size] as? NSNumber)?.int64Value
            return (stored.entry, size ?? 0)
        }
    }

    /// Where the entry's PDF is now, or where it was last seen when it is not found.
    func pdfLocation(of entry: CompanionEntry) -> (url: URL?, isFound: Bool) {
        if let resolved = locator.resolve(entry.pdf.bookmark) {
            return (resolved.url, true)
        }
        return (locator.lastKnownURL(of: entry.pdf.bookmark), false)
    }

    /// Deletes the entry. `cause` tells iCloud sync whether to delete its record too (SYNC-02).
    public func delete(_ id: UUID, cause: CompanionDeletionCause = .user) {
        _ = storedEntries()
        deletedIDs.insert(id)
        if cache?[id] != nil {
            deletionCauses[id] = cause
        }
        owners[id] = nil
        if unstored.removeValue(forKey: id) != nil {
            releasedUnstored.insert(id)
        }
        let wasStored = cache?.removeValue(forKey: id) != nil
        try? FileManager.default.removeItem(at: fileURL(of: id))
        if wasStored {
            observer?(.deleted(id, cause: cause))
        }
    }

    /// Deletes the entry for the stored data overview (SET-07), unless an open document holds
    /// it: its data is deleted only through that document (`DocumentCompanion`). Returns `false`
    /// then, and deletes nothing.
    public func deleteUnlessHeld(_ id: UUID) -> Bool {
        if owners[id]?.owner != nil { return false }
        delete(id)
        return true
    }

    /// Removes the drawings of every entry, when "Save drawings" is turned off (DRAW-06).
    /// Entries from a later app version are left alone. Returns the IDs of the changed entries.
    /// With sync, call `SyncEngine.setCarriesDrawings(false)` instead: it strips the sync bases
    /// first and then calls this in the same step. Called alone, a send in between would read
    /// the removal as the user's and delete the drawings on every device.
    @discardableResult
    public func removeAllDrawings() -> [UUID] {
        var changed: [UUID] = []
        for stored in storedEntries() where !stored.isReadOnly && stored.entry.drawings != nil {
            var entry = stored.entry
            entry.drawings = nil
            write(entry)
            changed.append(entry.id)
        }
        return changed
    }

    /// Removes settings-only entries that were not opened for 12 months (SET-03). Runs at
    /// launch. Returns the IDs of the removed entries.
    @discardableResult
    public func removeExpiredEntries() -> [UUID] {
        let date = now()
        let expired = storedEntries().filter { !$0.isReadOnly && $0.entry.isExpired(at: date) }.map(\.entry.id)
        for id in expired {
            delete(id, cause: .expired)
        }
        return expired
    }

    // MARK: - iCloud sync

    /// Reports every write and deletion with its cause, and every document that releases its
    /// entry (SYNC-02). Called on the store's actor, so it must return at once.
    func setObserver(_ observer: @escaping @Sendable (CompanionChange) -> Void, owner: ObjectIdentifier) {
        self.observer = observer
        observerOwner = owner
    }

    /// Removes the observer only if `owner` set it, so a stopped engine never detaches a newer one.
    func removeObserver(owner: ObjectIdentifier) {
        guard observerOwner == owner else { return }
        observer = nil
        observerOwner = nil
    }

    /// What the store reported about the entry if it is gone in this run; `nil` while it exists
    /// or if it is merely not found (`CompanionGoneReport`).
    func goneReport(of id: UUID) -> CompanionGoneReport? {
        if let cause = deletionCauses[id] { return .deleted(cause) }
        return releasedUnstored.contains(id) ? .released : nil
    }

    /// The document `owner` closed: the store owns its entry again.
    public func release(_ id: UUID, owner: any CompanionEntryOwner) {
        guard owners[id]?.owner === owner else { return }
        owners[id] = nil
        // Never stored: it does not exist for sync any more.
        if unstored.removeValue(forKey: id) != nil {
            releasedUnstored.insert(id)
        }
        observer?(.released(id))
    }

    /// The stored entry and the open document that holds it, if any. An open document may hold
    /// changes that are not saved yet; the stored entry is what it saved last. An entry that was
    /// never stored is a target only while its document holds it.
    func syncTarget(_ id: UUID) -> SyncTarget? {
        _ = storedEntries()
        if let stored = cache?[id] {
            return SyncTarget(entry: stored.entry, isReadOnly: stored.isReadOnly, owner: owners[id]?.owner)
        }
        guard let entry = unstored[id], let owner = owners[id]?.owner else { return nil }
        return SyncTarget(entry: entry, isReadOnly: false, owner: owner, isStored: false)
    }

    /// The open document of `id` has no NOTES-12 decision left (`CompanionChange.orphanSettled`).
    func orphanSettled(_ id: UUID) {
        observer?(.orphanSettled(id))
    }

    /// The IDs of the entries sync knows: the stored ones and those that open documents hold
    /// before their first save.
    func syncEntryIDs() -> [UUID] {
        let stored = storedEntries().map(\.entry.id)
        let held = unstored.keys.filter { owners[$0]?.owner != nil && cache?[$0] == nil }
        return stored + held
    }

    /// The stored entries whose PDF is not found (NOTES-12), except `id`. Resolves every bookmark,
    /// so it is costly: sync asks only when a PDF without stored data opens.
    func entriesWithLostPDF(except id: UUID) -> [CompanionEntry] {
        storedEntries().map(\.entry).filter { $0.id != id && locator.resolve($0.pdf.bookmark) == nil }
    }

    /// Writes `deck` to the stored entry if its synced content still is `expected` and no open
    /// document holds it. Atomic with `open`, so an apply and an open never cross.
    func applySynced(_ deck: SyncedDeck, to id: UUID, expected: SyncedDeck, includingDrawings: Bool) -> SyncApplyOutcome {
        _ = storedEntries()
        guard let stored = cache?[id], !stored.isReadOnly else { return .missing }
        if owners[id]?.owner != nil { return .held }
        guard SyncedDeck(stored.entry, includingDrawings: includingDrawings) == expected else { return .changed }
        let entry = deck.applied(to: stored.entry)
        if entry != stored.entry {
            write(entry)
        }
        return .applied
    }

    /// Deletes the entry because another device deleted the deck's data (a deletion mark), if its
    /// synced content still is `expected` and no open document holds it: then the document has to
    /// clear its data itself.
    func deleteSynced(_ id: UUID, expected: SyncedDeck, includingDrawings: Bool) -> SyncApplyOutcome {
        _ = storedEntries()
        guard let stored = cache?[id], !stored.isReadOnly else { return .missing }
        if owners[id]?.owner != nil { return .held }
        guard SyncedDeck(stored.entry, includingDrawings: includingDrawings) == expected else { return .changed }
        delete(id, cause: .sync)
        return .applied
    }

    /// Another live document's hold is kept: a document only releases what it holds itself,
    /// so an open that found another document's entry never takes that document's hold.
    private func hold(_ id: UUID, by owner: (any CompanionEntryOwner)?) {
        guard let owner, !deletedIDs.contains(id) else { return }
        if let holder = owners[id]?.owner, holder !== owner { return }
        owners[id] = Owner(owner: owner)
    }

    /// For the invariants of `DocumentCompanion`: whether `owner` holds the entry, whether another
    /// open document holds it, whether the store knows it (stored, or new and held), and whether
    /// it was deleted in this run.
    func ownership(of id: UUID, by owner: any CompanionEntryOwner) -> (isHeld: Bool, isHeldByAnother: Bool, isKnown: Bool, isDeleted: Bool) {
        _ = storedEntries()
        let holder = owners[id]?.owner
        return (holder === owner, holder != nil && holder !== owner, cache?[id] != nil || unstored[id] != nil, deletedIDs.contains(id))
    }

    // MARK: - Files

    private func storedEntries() -> [Stored] {
        if let cache { return Array(cache.values) }
        var loaded: [UUID: Stored] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == CompanionFileFormat.fileExtension {
            guard let data = try? Data(contentsOf: file),
                  let decoded = try? CompanionFileFormat.decode(data),
                  file.deletingPathExtension().lastPathComponent == decoded.entry.id.uuidString
            else { continue }
            loaded[decoded.entry.id] = Stored(entry: decoded.entry, isReadOnly: decoded.isFromNewerVersion)
        }
        cache = loaded
        return Array(loaded.values)
    }

    private func write(_ entry: CompanionEntry) {
        _ = storedEntries()
        guard !deletedIDs.contains(entry.id) else { return }
        if cache?[entry.id]?.isReadOnly == true {
            cache?[entry.id]?.entry = entry
            return
        }
        cache?[entry.id] = Stored(entry: entry, isReadOnly: false)
        unstored[entry.id] = nil
        // Stored after all (never a deleted one, see above): it exists for sync again.
        releasedUnstored.remove(entry.id)
        deletionCauses[entry.id] = nil
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try CompanionFileFormat.encode(entry).write(to: fileURL(of: entry.id), options: .atomic)
        } catch {
            // The entry stays in memory for this run; the next save tries again.
            companionLog.error("Writing a companion entry failed: \(error.localizedDescription, privacy: .private)")
        }
        observer?(.written(entry.id))
    }

    private func fileURL(of id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).\(CompanionFileFormat.fileExtension)", directoryHint: .notDirectory)
    }

    /// The entries whose PDF is not found. After a document-identifier match the bookmarks
    /// were not resolved yet.
    private func notFoundEntries(in entries: [Stored], scanned: [CompanionEntry]?) -> [CompanionEntry] {
        if let scanned { return scanned }
        return entries.map(\.entry).filter { locator.resolve($0.pdf.bookmark) == nil }
    }

    /// The single not-found entry with the same file name and page count that the user has
    /// not declined for this PDF. With several candidates the app does not guess (NOTES-12).
    private func orphan(among notFound: [CompanionEntry], for entry: CompanionEntry) -> CompanionEntry? {
        let candidates = notFound.filter {
            $0.id != entry.id
                && $0.hasStoredData
                && $0.pdf.fileName == entry.pdf.fileName
                && $0.pdf.pageCount == entry.pdf.pageCount
                && !entry.declinedOrphans.contains($0.id)
        }
        return candidates.count == 1 ? candidates[0] : nil
    }
}

extension CompanionEntry {
    /// Whether the entry holds anything worth taking over: settings, notes or drawings.
    public var hasStoredData: Bool {
        holdsUserContent || !settings.isEmpty || notes?.separatePages.isEmpty == false
    }
}

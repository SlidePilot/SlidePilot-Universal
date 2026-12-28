import Foundation

/// The companion entries in the app container: one JSON file per PDF (NOTES-10, ADR 0012).
///
/// An actor, because every call reads or writes files and resolves bookmarks. One store
/// serves all document windows, so their writes never interleave.
///
/// `cache` is what the entries are now; the files follow it (`persist`). A file that could not be
/// written or removed is `unwritten` and tried again until it matches, so nothing is lost while
/// the app runs, and whoever needs an entry to outlive the app asks `isWritten(_:)`.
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
    /// The entries whose file does not match `cache`, because the last write or removal failed.
    private var unwritten: [UUID: Unwritten] = [:]
    private struct Unwritten {
        /// The entry as its file still has it; `nil` without a file.
        let onDisk: CompanionEntry?
        /// Why the last try failed.
        var problem: CompanionSaveProblem
    }
    /// Runs while anything is `unwritten`.
    private var retry: Task<Void, Never>?
    /// Also how long a document waits to save an edit again that did not reach the disk.
    nonisolated let retryDelay: Duration
    /// Tests make writes and removals fail here, by the file's URL.
    private let writeError: @Sendable (URL) -> (any Error)?
    /// The problem the user should know of (`saveProblems()`).
    private var reportedProblem: CompanionSaveProblem? {
        didSet { if reportedProblem != oldValue { problemReports?.yield(reportedProblem) } }
    }
    private var problemReports: AsyncStream<CompanionSaveProblem?>.Continuation?
    /// The entries gone in this run, and what iCloud sync learns about them (`goneReport`).
    private var gone: [UUID: Gone] = [:]
    private enum Gone {
        /// Never written again, so a document that still holds it (it was loading or closing
        /// during the delete) cannot bring the deleted data back (SET-07).
        case deleted(CompanionGoneReport?)
        /// Never stored, and released or taken over: a later write stores it after all.
        case unstored(CompanionGoneReport)
    }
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
        self.init(directory: directory, locator: locator, now: now, retryDelay: .seconds(10), writeError: { _ in nil })
    }

    init(
        directory: URL, locator: any PDFLocator, now: @escaping @Sendable () -> Date = { Date() },
        retryDelay: Duration, writeError: @escaping @Sendable (URL) -> (any Error)?
    ) {
        self.directory = directory
        self.locator = locator
        self.now = now
        self.retryDelay = retryDelay
        self.writeError = writeError
    }

    deinit {
        retry?.cancel()
        problemReports?.finish()
    }

    /// The app's store in Application Support. `writeError` lets a debug build act as on a full disk.
    public static func appContainer(writeError: @escaping @Sendable (URL) -> (any Error)? = { _ in nil }) throws -> CompanionStore {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return CompanionStore(
            directory: support.appending(path: "Documents", directoryHint: .isDirectory),
            locator: FileBookmarkLocator(), retryDelay: .seconds(10), writeError: writeError
        )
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
        if let openHook { await openHook(.started) }
        let opening = openNow(pdfAt: url, pageCount: pageCount, owner: owner)
        if let openHook { await openHook(.opened) }
        return opening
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
        let search = search(entries, documentIdentifier: documentIdentifier, url: url)
        let notFound = search.notFound

        if let match = search.match {
            var entry = match.entry
            let isStale = search.isStale ?? locator.resolve(entry.pdf.bookmark)?.isStale ?? true
            if isStale, let bookmark = try? locator.bookmark(for: url) {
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
            gone[entry.id] = .unstored(.deleted(.replaced(by: orphanID)))
            observer?(.released(entry.id))
        }
        // Also when the replaced entry was not held yet (new after a deletion): the asking document holds it.
        hold(orphanID, by: owner?.owner ?? asking)
        write(orphan)
        if let openHook { await openHook(.tookOver) }
        return orphan
    }

    /// Remembers that the orphan should not be offered to `entry`'s PDF again (NOTES-12). Only
    /// that changes in the stored entry, which another window may have changed (`save(_:over:owner:)`).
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

    /// What `save(_:over:owner:)` found.
    public enum SaveResult: Sendable, Equatable {
        /// The entry is the store's now; `isWritten(_:)` tells whether it is on disk too.
        case written
        /// Not written: the stored entry is not the base (another window or sync wrote it), or,
        /// for an entry never stored, this stored entry belongs to its PDF (an import, another
        /// window, sync). The document merges its changes onto it and saves again.
        case changed(CompanionEntry)
        /// Not written: deleted in this run, and never written again (SET-07).
        case deleted
    }

    /// Writes `entry` if the stored entry is still `base`, what its document last wrote or read, so
    /// no document writes over what it did not see. `owner` is the open document that holds it,
    /// `nil` for a closed one. One PDF never gets two entries.
    public func save(_ entry: CompanionEntry, over base: CompanionEntry, owner: (any CompanionEntryOwner)?) -> SaveResult {
        let entries = storedEntries()
        if isDeleted(entry.id) { return .deleted }
        if let stored = cache?[entry.id]?.entry {
            guard stored == base else { return .changed(stored) }
        } else if let other = storedEntry(ofPDFOf: entry, among: entries) {
            return .changed(other)
        }
        save(entry, owner: owner)
        return .written
    }

    /// The stored entry other than `entry` that belongs to `entry`'s PDF.
    private func storedEntry(ofPDFOf entry: CompanionEntry, among entries: [Stored]) -> CompanionEntry? {
        search(
            entries.filter { $0.entry.id != entry.id }, documentIdentifier: entry.pdf.documentIdentifier,
            url: locator.resolve(entry.pdf.bookmark)?.url
        ).match?.entry
    }

    private struct PDFSearch {
        var match: Stored?
        /// Whether the match's bookmark is out of date; `nil` if it was not resolved.
        var isStale: Bool?
        /// The entries whose PDF is not found; `nil` if the bookmarks were not scanned.
        var notFound: [CompanionEntry]?
    }

    /// The entry a PDF belongs to: by the document identifier, else by the bookmarks.
    private func search(_ entries: [Stored], documentIdentifier: Int?, url: @autoclosure () -> URL?) -> PDFSearch {
        if let documentIdentifier, let stored = entries.first(where: { $0.entry.pdf.documentIdentifier == documentIdentifier }) {
            return PDFSearch(match: stored)
        }
        guard let url = url() else { return PDFSearch() }
        var search = PDFSearch(notFound: [])
        for stored in entries {
            guard let resolved = locator.resolve(stored.entry.pdf.bookmark) else {
                search.notFound?.append(stored.entry)
                continue
            }
            if search.match == nil, locator.isSameFile(resolved.url, url) {
                search.match = stored
                search.isStale = resolved.isStale
            }
        }
        return search
    }

    public func entries() -> [CompanionEntry] {
        storedEntries().map(\.entry)
    }

    /// Imports a `.slidepilot` file into the entry of a PDF that is not open (NOTES-11) and
    /// stores it. `entry` comes from `open(pdfAt:pageCount:)`. Returns the stored entry, or
    /// `nil` when the entry was deleted meanwhile (SET-07).
    public func importFile(_ file: SlidePilotFile, into entry: CompanionEntry, includingDrawings: Bool) -> CompanionEntry? {
        _ = storedEntries()
        guard !isDeleted(entry.id) else { return nil }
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
        owners[id] = nil
        let wasUnstored = unstored.removeValue(forKey: id) != nil
        let previous = cache?.removeValue(forKey: id)?.entry
        let wasStored = previous != nil
        gone[id] = .deleted(wasStored ? .deleted(cause) : wasUnstored ? .released : goneReport(of: id))
        persist(id, replacing: previous)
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
        switch gone[id] {
        case .deleted(let report): report
        case .unstored(let report): report
        case nil: nil
        }
    }

    /// Whether the entry was deleted in this run: never written again (SET-07).
    func isDeleted(_ id: UUID) -> Bool {
        if case .deleted = gone[id] { true } else { false }
    }

    /// The document `owner` closed: the store owns its entry again. With `successor`, the document
    /// merged the entry, never stored, into the entry that belongs to its PDF; sync passes on what
    /// it kept about the PDF, as after a takeover.
    public func release(_ id: UUID, owner: any CompanionEntryOwner, replacedBy successor: UUID? = nil) {
        guard owners[id]?.owner === owner else { return }
        owners[id] = nil
        // Never stored: it does not exist for sync any more.
        if unstored.removeValue(forKey: id) != nil {
            gone[id] = .unstored(successor.map { .deleted(.replaced(by: $0)) } ?? .released)
        }
        observer?(.released(id))
    }

    /// The stored entry and the open document that holds it, if any. An open document may hold
    /// changes that are not saved yet; the stored entry is what it saved last. An entry that was
    /// never stored is a target only while its document holds it.
    func syncTarget(_ id: UUID) -> SyncTarget? {
        _ = storedEntries()
        if let stored = cache?[id] {
            return SyncTarget(entry: stored.entry, isReadOnly: stored.isReadOnly, owner: owners[id]?.owner, isWritten: isWritten(id))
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
        guard let owner, !isDeleted(id) else { return }
        if let holder = owners[id]?.owner, holder !== owner { return }
        owners[id] = Owner(owner: owner)
    }

    /// For the invariants of `DocumentCompanion`: whether `owner` holds the entry, whether another
    /// open document holds it, whether the store knows it (stored, or new and held), and whether
    /// it was deleted in this run.
    func ownership(of id: UUID, by owner: any CompanionEntryOwner) -> (isHeld: Bool, isHeldByAnother: Bool, isKnown: Bool, isDeleted: Bool) {
        _ = storedEntries()
        let holder = owners[id]?.owner
        return (holder === owner, holder != nil && holder !== owner, cache?[id] != nil || unstored[id] != nil, isDeleted(id))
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
        guard !isDeleted(entry.id) else { return }
        if cache?[entry.id]?.isReadOnly == true {
            cache?[entry.id]?.entry = entry
            return
        }
        let previous = cache?.updateValue(Stored(entry: entry, isReadOnly: false), forKey: entry.id)?.entry
        unstored[entry.id] = nil
        // Stored after all (never a deleted one, see above): it exists for sync again.
        gone[entry.id] = nil
        persist(entry.id, replacing: previous)
        observer?(.written(entry.id))
    }

    /// Makes the entry's file match `cache`: writes the entry, or removes the file of one that is
    /// gone. The only place that changes a file. What fails is tried again (`retryLater`).
    /// `previous` is what `cache` had before; of an unwritten entry the file is older than that.
    private func persist(_ id: UUID, replacing previous: CompanionEntry? = nil) {
        let url = fileURL(of: id)
        do {
            if let error = writeError(url) { throw error }
            if let stored = cache?[id] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try CompanionFileFormat.encode(stored.entry).write(to: url, options: .atomic)
            } else if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: url)
            }
            unwritten[id] = nil
            if saveProblem == nil { reportedProblem = nil }
        } catch {
            companionLog.error("Writing a companion entry failed: \(error.localizedDescription, privacy: .private)")
            let problem = CompanionSaveProblem(error)
            if unwritten[id] == nil {
                unwritten[id] = Unwritten(onDisk: previous, problem: problem)
            } else {
                unwritten[id]?.problem = problem
            }
            retryLater()
        }
    }

    /// Whether the entry as it is now is on disk, so it outlives the app. iCloud sync neither
    /// commits nor sends anything of an entry before that: after the next launch the older file
    /// would look like a new change and replace newer data in iCloud. `true` for an entry the
    /// store does not have: there is nothing to write.
    func isWritten(_ id: UUID) -> Bool {
        cache?[id] == nil || unwritten[id] == nil
    }

    /// Whether every entry is on disk and every deleted one removed.
    var isEverythingWritten: Bool { unwritten.isEmpty }

    /// Tries every failed write and removal again, also before the app quits or leaves the
    /// foreground. What is done now is reported to iCloud sync, which waited for it.
    /// Returns whether everything is on disk.
    @discardableResult
    public func retryFailedWrites() -> Bool {
        for id in unwritten.keys.sorted() {
            persist(id)
            if unwritten[id] == nil { observer?(cache?[id] != nil ? .written(id) : .released(id)) }
        }
        return unwritten.isEmpty
    }

    /// Why notes or drawings would be lost if the app ended now; `nil` while none would. Other
    /// data that is not on disk (settings, a removal) does not count: no work is lost with it.
    /// If several causes meet, a full disk comes first, as the user can remedy it. Notes that
    /// iCloud sync brought in count too: the store does not know where a change came from.
    public var saveProblem: CompanionSaveProblem? {
        let problems = unwritten.compactMap { id, file -> CompanionSaveProblem? in
            guard let entry = cache?[id]?.entry, !entry.hasSameUserContent(as: file.onDisk) else { return nil }
            return file.problem
        }
        return problems.contains(.storageFull) ? .storageFull : problems.first
    }

    /// The problem the user should know of (NOTES-16), now and with every change: `saveProblem`
    /// once a retry failed too, so a short failure stays silent, and `nil` when it is over.
    /// For one reader: a new stream ends the one before.
    public func saveProblems() -> AsyncStream<CompanionSaveProblem?> {
        let (stream, continuation) = AsyncStream.makeStream(of: CompanionSaveProblem?.self, bufferingPolicy: .bufferingNewest(1))
        problemReports?.finish()
        problemReports = continuation
        continuation.yield(reportedProblem)
        return stream
    }

    private func retryLater() {
        guard retry == nil else { return }
        retry = Task { [weak self, retryDelay] in
            repeat {
                try? await Task.sleep(for: retryDelay)
                if Task.isCancelled { return }
            } while await self?.retryAgain() == true
        }
    }

    /// Returns whether something is still left. Ends the retry in the same step otherwise, so a
    /// write that fails right after starts a new one.
    private func retryAgain() -> Bool {
        if !retryFailedWrites() {
            reportedProblem = saveProblem
            return true
        }
        retry = nil
        return false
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

    /// Whether the notes and drawings are those of `other`; none are the same as empty ones.
    fileprivate func hasSameUserContent(as other: CompanionEntry?) -> Bool {
        notes.flatMap { $0.isEmpty ? nil : $0 } == other?.notes.flatMap { $0.isEmpty ? nil : $0 }
            && drawings.flatMap { $0.isEmpty ? nil : $0 } == other?.drawings.flatMap { $0.isEmpty ? nil : $0 }
    }
}

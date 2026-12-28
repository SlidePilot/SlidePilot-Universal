import Foundation

/// Keeps the companion entries of this device and their iCloud records in step (SYNC-02,
/// ADR 0025).
///
/// A reconciler: every trigger (a write or deletion in the companion store, a fetched change, a
/// send result, an account or setting change, the launch) only marks links and runs the same
/// reconcile step for them. They run strictly one after another on one queue, so no two
/// interleave at an `await`. A link is one companion entry with one record: an entry is linked
/// to at most one record in at most one iCloud account, a record to at most one entry.
///
/// It exists whenever the app runs, also while sync is off or paused: changes are dated all the
/// time, only talking to the transport stops.
public actor SyncEngine: SyncTransportDelegate {
    public typealias JoinNotes = @Sendable (_ first: Data, _ second: Data) -> Data?
    /// The fingerprint of an entry's PDF when the app has none: a full one, or names only if the
    /// PDF is not found or not downloaded (`DeckFingerprint(unreadAt:pageCount:)`).
    /// Runs outside the engine's queue, for one entry after another (`readPDFs`).
    public typealias FingerprintSource = @Sendable (CompanionEntry) async -> SyncPDF

    /// Points in the apply where a test can stop the engine as if the app crashed.
    enum Checkpoint: Sendable, Equatable {
        /// (a) The state notes the apply.
        case applyNoted
        /// (b) The entry holds the merged content.
        case entryWritten
        /// (c) The state is committed.
        case committed
        /// At launch: documents may open, the state is not loaded yet (`waitUntilObserving()`).
        case observing
    }

    private struct LinkRef: Hashable, Sendable {
        var account: String
        var name: String
    }

    private enum HoldReason: Sendable, Equatable {
        /// The record is of a later format version, or damaged.
        case unreadableRecord(isLaterVersion: Bool)
        /// The notes of a page could not be joined; `nil` if the merge did not name one.
        case cannotMerge(page: Int?)
        /// The entry is of a later companion version, or holds data a record cannot hold.
        case cannotSync(SyncEntryBlock)
        /// The record (or the deletion mark) could not be encoded; deterministic, so only a change
        /// of the content or an update of the app ends it.
        case notEncodable
        /// The record's payload did not arrive (its asset was missing when it was fetched): it is
        /// fetched again. No note: nothing for the user to do, and never Sync as New Copy.
        case notDownloaded

        /// What Stored Document Data says about an entry held for this reason (SYNC-08), in the
        /// current account or in another one; `nil` for no note.
        func exception(inCurrentAccount: Bool) -> SyncEntryException? {
            guard inCurrentAccount else {
                if case .cannotSync(let block) = self { return .otherAccountCannotSync(block) }
                // Taking it over decides it anew in the current account.
                return .otherAccount
            }
            return switch self {
            case .unreadableRecord(let isLaterVersion): isLaterVersion ? .recordOfLaterVersion : .damagedRecord
            case .cannotMerge(let page): .notesNotJoined(page: page)
            case .cannotSync(let block): .cannotSync(block)
            case .notEncodable: .notEncodable
            case .notDownloaded: nil
            }
        }

        /// Why a deletion of this device waits (SYNC-03); `nil` if the iCloud section says nothing.
        var deletionHold: SyncDeletionHold? {
            switch self {
            case .unreadableRecord(let isLaterVersion): isLaterVersion ? .recordOfLaterVersion : .damagedRecord
            case .cannotMerge: .notesNotJoined
            case .notEncodable: .notEncodable
            // An entry's own reason; a deletion has no entry.
            case .cannotSync: nil
            // Fetched again; nothing to say yet.
            case .notDownloaded: nil
            }
        }
    }

    /// The fetched record of a link as this version reads it.
    private enum Fetched {
        case nothing
        case record(SyncRecord)
        case deletionMark
        /// Kept and never overwritten.
        case unreadable(HoldReason)
    }

    private static func fetched(of link: SyncLink) -> Fetched {
        guard let fetched = link.fetched else { return .nothing }
        return switch fetched.decoding {
        case .record(let record): .record(record)
        case .deletionMark: .deletionMark
        case .laterVersion: .unreadable(.unreadableRecord(isLaterVersion: true))
        case .damaged: .unreadable(isNotDownloaded(link) ? .notDownloaded : .unreadableRecord(isLaterVersion: false))
        }
    }

    /// An entry as a record holds it, or why it cannot sync.
    private enum EntryDeck {
        case deck(SyncedDeck)
        case blocked(SyncEntryBlock)
    }

    /// The page a failed merge names (`SyncMergeError`).
    private static func page(of error: any Error) -> Int? {
        if case .notesNotJoined(let page)? = error as? SyncMergeError, page >= 0 { return page }
        return nil
    }

    /// An entry without a link whose decision is to ask about a record (SYNC-04).
    private struct Waiting: Sendable, Equatable {
        var recordName: String
        var fileName: String
        var joinsData: Bool
        /// An open document holds the entry: only then is the user asked.
        var isOpen: Bool
        var hasSyncedContent: Bool
    }

    /// A candidate of matching: a record without an entry, or an entry whose PDF is not found.
    private enum CandidateID: Sendable, Hashable {
        case record(String)
        case entry(UUID)
    }

    private enum Trigger: Sendable {
        case store(CompanionChange)
        case barrier(UUID)
    }

    /// Callers of `waitForStoredChanges()` whose barrier is still in the trigger stream. Resumed when
    /// it is handled, or all at once when the engine stops (the stream is dropped then).
    private var barriers: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// The engine stopped inside a step (`pass`, a test's crash). The only error a step can throw:
    /// it ends the engine for the rest of the run, so the compiler keeps every other error out of
    /// the queue (#464) and it is handled where it arises.
    private struct Stopped: Error {}

    // MARK: - Dependencies

    private let companions: CompanionStore
    private let stateStore: SyncStateStore
    private let transport: any SyncTransport
    private let join: JoinNotes
    private let fingerprints: FingerprintSource
    private let now: @Sendable () -> Date
    private let checkpoint: (@Sendable (Checkpoint) async -> Bool)?

    // MARK: - State

    private var accounts: [String: SyncAccountState] = [:]
    /// `nil` until the transport's first status: the engine shows that it is syncing (the launch).
    private var transportStatus: SyncTransportStatus?
    private var transportHealth = SyncTransportHealth.fine
    /// Records whose save keeps failing, by account (`SyncTransportEvent.recordsFailing`).
    private var failingRecords: [String: Set<String>] = [:]
    private var isEnabled: Bool
    private var carriesDrawings: Bool
    private var isStarted = false
    /// The companion store reports its changes (`waitUntilObserving()`).
    private var isObserving = false
    private var observingWaiters: [CheckedContinuation<Void, Never>] = []
    private var isStopped = false
    /// Fingerprints of entries without a link: from `pdfDidOpen`, from an ended link, or from the
    /// `FingerprintSource`, which is asked at most once per entry and run. The full ones are kept
    /// in the sync state for later runs (`SyncStateStore.saveUnlinkedPDFs` drops those of names
    /// only), and one of names only never replaces a full one (`noteUnlinked`).
    private var unlinkedPDFs: [UUID: SyncPDF] = [:]
    /// The account a takeover released an entry for (SYNC-08), stored with `unlinkedPDFs`: written
    /// before the link is released, and gone once the entry has a link. Such an entry is decided
    /// only in that account and counts as an entry of another account everywhere else, exactly
    /// as a linked one. While the entry still has its old link, the link wins.
    private var released: [UUID: String] = [:]
    /// The damaged link files whose hidden entries were stamped at a launch (`load`), stored with
    /// `released`: each stamps once, so an entry created later is not taken for one it hid.
    private var stampedDamagedFiles: Set<String> = []
    /// `unlinkedPDFs` changed since the last write, but no stamp: such a change can wait
    /// (`saveReadPDFs`), as a fingerprint that is not on disk is read again.
    private var hasUnsavedPDFs = false
    /// The file of `unlinkedPDFs` and `released` is of a later version: never written, sync paused.
    private var isUnlinkedStateOfLaterVersion = false
    /// Entries that can only be decided with their fingerprint, which is not known: `pdfReader`
    /// reads them one after another. The first is the one being read; until none is left the
    /// status is never Up to Date.
    private var unreadPDFs = SyncMarks<UUID>()
    private var pdfReader: Task<Void, Never>?
    /// Callers of `waitUntilIdle()` waiting for `pdfReader`.
    private var pdfWaiters: [CheckedContinuation<Void, Never>] = []
    /// Entries without a link that wait for an answer (SYNC-04).
    private var waiting: [UUID: Waiting] = [:]
    /// Open PDFs without stored data whose match is an entry with a lost PDF, or ambiguous with
    /// one (NOTES-12): while they stay so, the document decides and they get no record.
    private var lostMatches: Set<UUID> = []
    /// Record names known in this run to hold a deletion mark: never the name of a new record.
    private var markedNames: Set<LinkRef> = []
    private var held: [LinkRef: HoldReason] = [:]
    /// Entries that could not be decided as entries without a link when last read (`isTakeable`).
    private var notTakeable: Set<UUID> = []
    /// Accounts whose state could not be read in full: every record is fetched again once the
    /// account can sync (`scheduleAllPending`).
    private var needsFullFetch: Set<String> = []
    /// Links `endLink` kept because the stamp of their entry could not be written, with that
    /// entry: if the link belongs to another one by then, the end is not for it.
    private var deferredEndLinks: [LinkRef: (entry: UUID, stamp: StampAfterLink, record: RecordAfterLink, isEntryGone: Bool)] = [:]
    /// Per account, whether a fetch finished since sync last became able to run in this process,
    /// and whether one is under way (from its first change until it finished). Entries without a
    /// link are decided only when one finished and none runs: the record list of an earlier run,
    /// of the time before a pause, or a partial one could turn an ambiguous match into a wrong
    /// single one. Not stored: records other devices created meanwhile arrive first.
    private var fetches: [String: (hasFinished: Bool, isRunning: Bool)] = [:]
    /// State that could not be written yet: kept in memory and tried again at every step, and until
    /// then the status is never Up to Date.
    private var hasUnstoredState = false
    /// Links whose noted apply (`SyncLink.apply`) the entry took in this run, though it was not on
    /// disk yet: `finishApply` commits it exactly as noted, whatever the user changed since.
    private var takenApplies: Set<LinkRef> = []
    private var dirtyLinks = SyncMarks<LinkRef>()
    private var dirtyEntries = SyncMarks<UUID>()

    /// The queue: one reconcile at a time, in the order the triggers came.
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let triggers: AsyncStream<Trigger>
    private let triggerContinuation: AsyncStream<Trigger>.Continuation
    private var consumer: Task<Void, Never>?

    public nonisolated let statusUpdates: AsyncStream<SyncStatus>
    private let statusContinuation: AsyncStream<SyncStatus>.Continuation
    private var publishedStatus: SyncStatus?

    /// The open questions (SYNC-04), the newest value.
    public nonisolated let questionUpdates: AsyncStream<[SyncJoinQuestion]>
    private let questionContinuation: AsyncStream<[SyncJoinQuestion]>.Continuation
    private var publishedQuestions: [SyncJoinQuestion]?

    /// - Parameters:
    ///   - isEnabled: The user's switch.
    ///   - carriesDrawings: Save drawings (DRAW-06).
    ///   - joiningNotes: `TextNotes.joined(first:second:)` of SlidePilotRendering.
    public init(
        companions: CompanionStore, state: SyncStateStore, transport: any SyncTransport, isEnabled: Bool, carriesDrawings: Bool,
        joiningNotes: @escaping JoinNotes, fingerprints: @escaping FingerprintSource, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            companions: companions, state: state, transport: transport, isEnabled: isEnabled, carriesDrawings: carriesDrawings,
            joiningNotes: joiningNotes, fingerprints: fingerprints, now: now, checkpoint: nil
        )
    }

    init(
        companions: CompanionStore, state: SyncStateStore, transport: any SyncTransport, isEnabled: Bool, carriesDrawings: Bool,
        joiningNotes: @escaping JoinNotes, fingerprints: @escaping FingerprintSource, now: @escaping @Sendable () -> Date,
        checkpoint: (@Sendable (Checkpoint) async -> Bool)?
    ) {
        self.companions = companions
        stateStore = state
        self.transport = transport
        self.isEnabled = isEnabled
        self.carriesDrawings = carriesDrawings
        join = joiningNotes
        self.fingerprints = fingerprints
        self.now = now
        self.checkpoint = checkpoint
        (triggers, triggerContinuation) = AsyncStream.makeStream()
        (statusUpdates, statusContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        (questionUpdates, questionContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    // MARK: - Calls of the app

    /// Returns once the engine hears every change of the companion store. Documents wait for this
    /// before they open their entry, but not for the state, which can take seconds to load with
    /// many drawings: what they change meanwhile waits in `triggers`, and what the app calls waits
    /// in the queue, behind the launch.
    public func waitUntilObserving() async {
        guard !isObserving, !isStopped else { return }
        await withCheckedContinuation { observingWaiters.append($0) }
    }

    private func endObservingWait() {
        let waiters = observingWaiters
        observingWaiters = []
        for continuation in waiters { continuation.resume() }
    }

    /// Loads the state, finishes an apply that a crash interrupted, and starts listening to the
    /// companion store and the transport. Call once, before any other call but
    /// `waitUntilObserving()`.
    public func start() async {
        await perform { () throws(Stopped) in try await self.load() }
        guard !isStopped else { return }
        // A transport starts inactive: without this it would never sync, or sync while off.
        await transport.setActive(isEnabled)
        await transport.start(delegate: self)
    }

    /// Stops all work once the step that runs now is done; a new engine can then start from the
    /// stored state. The transport stops calling this engine.
    public func stop() async {
        await perform { await self.halt() }
    }

    /// Stops at once, also inside a step (a test's crash). Never takes the queue.
    private func halt() async {
        guard !isStopped else { return }
        isStopped = true
        triggerContinuation.finish()
        consumer?.cancel()
        let waiting = barriers.values
        barriers = [:]
        for continuation in waiting { continuation.resume() }
        endReadingPDFs()
        endObservingWait()
        statusContinuation.finish()
        questionContinuation.finish()
        await companions.removeObserver(owner: ObjectIdentifier(self))
        await transport.stop(delegate: self)
    }

    /// The user's switch. Turning it on also ends the pause after the user removed the app's data
    /// from iCloud (`SyncPauseReason.removedFromICloud`): the entries then upload as new records.
    public func setEnabled(_ isEnabled: Bool) async {
        await perform { () throws(Stopped) in
            // Turning sync on answers the removal of the current account only; another account
            // waits until the user turns sync on while it is signed in.
            let removed = self.currentAccountID.flatMap { self.accounts[$0] }.map { [$0] }?.filter(\.isRemovedFromICloud) ?? []
            guard self.isEnabled != isEnabled || (isEnabled && !removed.isEmpty) else { return }
            if isEnabled {
                for account in removed {
                    await self.updateAccount(account.accountID) { $0.isRemovedFromICloud = false }
                }
            }
            self.isEnabled = isEnabled
            if isEnabled { self.fetches = [:] }
            await self.transport.setActive(isEnabled)
            await self.markEverything()
            await self.scheduleAllPending()
            try await self.drain()
        }
    }

    /// Save drawings (DRAW-06). With sync, this is the one call that turns it off: in one step
    /// every base loses its drawings and then the store removes the entries' drawings, so no
    /// payload is built in between and the drawings this device removed never count as removed
    /// in iCloud. The store's `removeAllDrawings()` alone would let a send remove them everywhere.
    public func setCarriesDrawings(_ carriesDrawings: Bool) async {
        await perform { () throws(Stopped) in
            if !carriesDrawings {
                self.carriesDrawings = false
                await self.removeDrawingsFromState()
                await self.companions.removeAllDrawings()
            } else {
                guard !self.carriesDrawings else { return }
                self.carriesDrawings = true
            }
            await self.markEverything()
            try await self.drain()
        }
    }

    /// A PDF opened or reloaded with this fingerprint. A change of the fingerprint alone is sent
    /// when the document closes or the app leaves the foreground. Also call it for the entry that
    /// took over this PDF (NOTES-12).
    ///
    /// Returns what the document has to do about NOTES-12. A single strong match among this
    /// device's entries whose PDF is lost is taken over at any time, offline too. Anything else is
    /// decided only when an entry without a link may be matched (sync on, a fetch finished since
    /// sync became able to run, no fetch under way); else `.none`, and NOTES-12 works as without sync. The app passes every
    /// outcome, `.none` too, to `DocumentCompanion.applySyncOutcome`: until the document has no
    /// NOTES-12 decision left, an entry without stored data takes no record.
    @discardableResult
    public func pdfDidOpen(entry id: UUID, pdf: SyncPDF) async -> SyncOpenOutcome {
        var outcome = SyncOpenOutcome.none
        await perform { () throws(Stopped) in
            if case .linked(let ref) = self.account(of: id), var link = self.link(ref) {
                if link.ownPDF != pdf {
                    link.ownPDF = pdf
                    await self.save(link, ref)
                    self.mark(ref)
                    try await self.drain()
                }
                outcome = self.openOutcome(of: id)
                return
            }
            self.noteUnlinked(pdf, for: id)
            self.lostMatches.remove(id)
            let mayDecide = self.decidingAccount() != nil
            let lost = await self.matchLostEntries(for: id, pdf: pdf)
            if lost == nil, !mayDecide, await self.mayGetOrphanOffer(id) {
                // The document may offer a lost entry by name (NOTES-12); a record attached
                // later would be replaced if the user takes the offer.
                self.lostMatches.insert(id)
            }
            self.mark(entry: id)
            try await self.drain()
            if let lost {
                outcome = lost
            } else if mayDecide {
                outcome = self.openOutcome(of: id)
            }
        }
        return outcome
    }

    /// The open questions (SYNC-04).
    public var questions: [SyncJoinQuestion] { currentQuestions() }

    /// The user's answer to a question that still holds: yes links the entry and the record (the
    /// first merge), no keeps them apart for good on this device and decides the entry again.
    public func answer(_ question: SyncJoinQuestion, use: Bool) async {
        await perform { () throws(Stopped) in
            guard self.currentQuestions().contains(question), let accountID = self.currentAccountID else { return }
            let id = question.entryID
            self.waiting[id] = nil
            if use {
                await self.attach(entry: id, toRecord: LinkRef(account: accountID, name: question.recordName))
            } else if self.accounts[accountID] != nil {
                await self.updateAccount(accountID) { $0.declined.insert(SyncDeclinedPair(entryID: id, recordName: question.recordName)) }
                // Stored, so the PDF keeps this entry and the no holds after the document closes.
                if let target = await self.companions.syncTarget(id), !target.isStored, let owner = target.owner {
                    _ = await owner.storeEntry(id)
                }
                self.mark(entry: id)
            }
            try await self.drain()
        }
    }

    /// Syncs entries that are linked to records of another iCloud account with the current one
    /// (SYNC-08): all of them, or those in `ids`. Each link in the other account is released and
    /// the entry is decided in the current account as any entry without a link (attach, ask, or
    /// a new record). Nothing else: the entry's data is not touched, and the released record
    /// stays in that account's state without an entry, never deleted or marked, so signing in to
    /// that account later finds it unchanged. Changes not uploaded there yet go to the current
    /// account only.
    ///
    /// An entry this account could not decide (read-only, or holding data a record cannot hold)
    /// is not released and stays with its account.
    ///
    /// Returns `false` and changes nothing while `accountID` (`SyncStatus.accountID` where the
    /// user was asked) cannot decide entries: another account is signed in, sync is off or paused,
    /// or no fetch finished since sync became able to run. The caller offers it again then.
    @discardableResult
    public func takeOverOtherAccountEntries(_ ids: Set<UUID>? = nil, into accountID: String) async -> Bool {
        var isTaken = false
        await perform { () throws(Stopped) in
            guard self.decidingAccount() == accountID else { return }
            isTaken = true
            for ref in self.otherAccountRefs(than: accountID) {
                guard let link = self.link(ref), let id = link.entryID, ids?.contains(id) ?? true,
                      await self.refreshTakeable(id)
                else { continue }
                await self.release(ref, link: link, entry: id, for: accountID)
            }
            // Released for another account earlier and not decided there: stamped anew.
            for id in self.releasedEntries(otherThan: accountID) where ids?.contains(id) ?? true {
                guard await self.refreshTakeable(id) else { continue }
                self.released[id] = accountID
                await self.saveUnlinked()
                self.mark(entry: id)
            }
            try await self.drain()
        }
        return isTaken
    }

    /// Sync as New Copy (SYNC-08): entries linked to a damaged record of `accountID` give it up, as
    /// a takeover releases a link, and are decided again as entries without a link. The damaged
    /// record is never overwritten, deleted or marked; its link keeps it without an entry. It is
    /// never a match candidate (`freeRecord` needs a readable record) and its name stays taken,
    /// so the entry uploads as a new record; another device that does the same attaches to that
    /// one by the usual matching and merges without a base, which keeps everything.
    /// A record of a later version, a held deletion mark and a record that turned readable are
    /// left alone. Refused while `accountID` cannot decide; returns whether it ran.
    @discardableResult
    public func syncAsNewCopy(_ ids: Set<UUID>, in accountID: String) async -> Bool {
        var isDone = false
        await perform { () throws(Stopped) in
            guard self.decidingAccount() == accountID else { return }
            isDone = true
            for ref in self.refs(inAccount: accountID) {
                guard let link = self.link(ref), let id = link.entryID, ids.contains(id) else { continue }
                _ = await self.refreshTakeable(id)
                guard self.newCopyEntry(of: ref) != nil else { continue }
                await self.release(ref, link: link, entry: id, for: accountID)
            }
            try await self.drain()
        }
        return isDone
    }

    /// Releases an entry from its link in another account for `accountID` (SYNC-08).
    private func release(_ ref: LinkRef, link: SyncLink, entry id: UUID, for accountID: String) async {
        await endLink(ref, link: link, entry: id, stamp: .account(accountID), record: .keptIfSent)
    }

    /// What becomes of the record when an entry loses its link (`endLink`).
    private enum RecordAfterLink {
        /// It stays in the sync state without an entry if the account may hold something of the
        /// entry (a fetched version or a send); otherwise the link goes.
        case keptIfSent
        /// It stays without an entry.
        case kept
        /// The account holds nothing of it any more: the link goes.
        case dropped
        /// This version of the server replaces it, without an entry.
        case replaced(by: SyncServerRecord)
    }

    /// Which account an entry that loses its link is stamped for (`released`).
    private enum StampAfterLink {
        case none
        /// Decided only in this account from now on (a takeover, Sync as New Copy).
        case account(String)
        /// The account it belonged to, unless a takeover stamped it already: its records went
        /// (the data removed from iCloud, the encrypted data reset), and anywhere else it counts
        /// as an entry of that account, exactly as while it was linked.
        case ownUnlessStamped(String)
    }

    /// The one way an entry loses its link (ADR 0025); every caller passes what differs. The
    /// entry's fingerprint is kept, so it decides the entry's next record (the derived name, or a
    /// match); an entry that is gone forgets it when it is decided next. Stamp and fingerprint are
    /// written before the link changes, so a crash at any point leaves the old link or the stamp:
    /// an entry never ends up free for whichever account comes next.
    /// `isEntryGone`: the entry was deleted; it keeps no fingerprint.
    private func endLink(
        _ ref: LinkRef, link: SyncLink, entry id: UUID, stamp: StampAfterLink, record: RecordAfterLink, isEntryGone: Bool = false
    ) async {
        let stampBefore = released[id]
        var isChanged = false
        switch stamp {
        case .none:
            break
        case .account(let accountID):
            isChanged = released[id] != accountID
            released[id] = accountID
        case .ownUnlessStamped(let accountID):
            if released[id] == nil {
                released[id] = accountID
                isChanged = true
            }
        }
        let isLinkedElsewhere = accounts.contains { accountID, account in
            !account.isFromLaterVersion && account.links.names(ofEntry: id).contains { LinkRef(account: accountID, name: $0) != ref }
        }
        if !isEntryGone, let own = link.ownPDF, !isLinkedElsewhere {
            if noteUnlinked(own, for: id) { isChanged = true }
        }
        let isOnDisk = isChanged ? await saveUnlinked() : !isUnlinkedStateOfLaterVersion
        if released[id] != nil, !isOnDisk {
            // The link goes on disk only after the stamp that keeps its entry in its account:
            // until the stamp can be written, the link stays and this is tried again (`perform`).
            released[id] = stampBefore
            deferredEndLinks[ref] = (id, stamp, record, isEntryGone)
            return
        }
        deferredEndLinks[ref] = nil
        held[ref] = nil
        var link = link
        switch record {
        case .keptIfSent where !link.mayBeInICloud, .dropped:
            await remove(ref)
        case .keptIfSent, .kept:
            link.unlink()
            await save(link, ref)
        case .replaced(let fetched):
            await save(SyncLink(name: ref.name, fetched: fetched), ref)
        }
        mark(entry: id)
    }

    /// The answer Not Now to the question whether entries of another iCloud account sync with
    /// the current one (SYNC-08): stored for the current account, which never asks again. The
    /// entries keep working on this device.
    /// `accountID` is the one where the user was asked; nothing is stored if another is current.
    public func declineOtherAccountEntries(in accountID: String) async {
        await perform {
            guard accountID == self.currentAccountID else { return }
            await self.updateAccount(accountID) { $0.declinesOtherAccountEntries = true }
        }
    }

    public func documentDidClose(entry id: UUID) async {
        await perform { () throws(Stopped) in
            guard let ref = self.ref(ofEntry: id) else { return }
            await self.makeFingerprintDue(ref)
            try await self.drain()
        }
    }

    /// Also writes the sync state that could not be written before (each step does).
    public func appDidEnterBackground() async {
        await perform { () throws(Stopped) in
            if self.hasUnsavedPDFs { await self.saveUnlinked() }
            for ref in self.refs(inAccount: self.currentAccountID) {
                await self.makeFingerprintDue(ref)
            }
            try await self.drain()
        }
    }

    public var status: SyncStatus { currentStatus() }

    /// The records of the current account in the sync state, each with its entry on this device.
    func links() -> [String: UUID?] {
        guard let accountID = currentAccountID else { return [:] }
        return (accounts[accountID]?.links.byName ?? [:]).mapValues(\.entryID)
    }

    /// The answers no of the current account (SYNC-04).
    func declinedPairs() -> Set<SyncDeclinedPair> {
        currentAccountID.flatMap { accounts[$0]?.declined } ?? []
    }

    /// Returns once nothing is left to do: also every fingerprint is read and its entry decided.
    public func waitUntilIdle() async {
        await waitForStoredChanges()
        while pdfReader != nil {
            await withCheckedContinuation { pdfWaiters.append($0) }
            await waitForStoredChanges()
        }
    }

    /// Returns once every change the companion store reported so far is handled. An entry may
    /// still wait for its fingerprint, which can take long: the app leaving the foreground does
    /// not wait for that before it sends.
    public func waitForStoredChanges() async {
        guard !isStopped else { return }
        let id = UUID()
        await withCheckedContinuation { continuation in
            barriers[id] = continuation
            triggerContinuation.yield(.barrier(id))
        }
    }

    /// Asks the transport for one send now and waits for it: as the app leaves the foreground,
    /// after `appDidEnterBackground()`. Outside the queue, since the transport calls back into it.
    public func sendNow() async {
        guard !isStopped else { return }
        await transport.sendNow()
    }

    // MARK: - Calls of the transport

    public func transport(didReport event: SyncTransportEvent) async throws {
        var isStored = true
        let isHandled = await perform { () throws(Stopped) in
            try await self.handle(event)
            // Kept in memory and written again at the next step, but not on disk now: a launch
            // would not know the event, so the transport must not count it as stored.
            isStored = !(await self.stateStore.hasFailedWrites)
        }
        guard isHandled else { throw SyncEngineStopped() }
        if !isStored { throw SyncEventNotStored() }
    }

    /// Rule 4 of ADR 0025, Deleting, checked again when the deletion goes out: the record as
    /// fetched now must still be expired. Otherwise, or for a mark, an unreadable or a missing
    /// record, nothing is deleted.
    public func transport(shouldDeleteRecord name: String, accountID: String) async throws -> Bool {
        var shouldDelete = false
        let isHandled = await perform {
            guard accountID == self.currentAccountID, self.isActive else { return }
            let ref = LinkRef(account: accountID, name: name)
            guard var link = self.link(ref), link.due == .deletion else { return }
            let decoded = link.fetched?.decoding
            if case .record(let record) = decoded, Self.isExpired(record, at: self.now()) {
                shouldDelete = true
                return
            }
            if case .deletionMark = decoded {
                await self.remove(ref)
                return
            }
            link.due = nil
            await self.save(link, ref)
        }
        guard isHandled else { throw SyncEngineStopped() }
        return shouldDelete
    }

    public func transport(payloadForRecord name: String, accountID: String) async throws -> SyncOutgoingRecord? {
        var outgoing: SyncOutgoingRecord?
        let isHandled = await perform { () throws(Stopped) in
            guard accountID == self.currentAccountID, self.isActive else { return }
            let ref = LinkRef(account: accountID, name: name)
            if self.link(ref)?.due == .deletionMark {
                outgoing = await self.deletionPayload(ref)
                return
            }
            // Built by the same step from the current state, never from a stored snapshot, and
            // only after its content was applied to the entry.
            guard let record = try await self.reconcile(ref, forPayload: true), var link = self.link(ref) else { return }
            let lineage = SyncLineage.replacing(link.fetched?.lineage)
            // What the entry held: a device without drawings passes the record's strokes through
            // in the payload, but they never become its base through this send.
            guard let payload = try? record.encoded(lineage: lineage),
                  let sent = try? SyncSentRecord(record: self.carriesDrawings ? record : record.withoutDrawings(), lineage: lineage)
            else {
                // Nothing goes out and nothing is lost: the link still needs its send, and every
                // later reconcile tries again.
                self.held[ref] = .notEncodable
                return
            }
            link.sentOwnPDF = link.ownPDF
            link.unconfirmed = Array((link.unconfirmed + [sent]).suffix(Self.unconfirmedLimit))
            await self.save(link, ref)
            outgoing = SyncOutgoingRecord(name: name, payload: payload, changeTag: link.fetched?.record.changeTag)
        }
        guard isHandled else { throw SyncEngineStopped() }
        return outgoing
    }

    // MARK: - The queue

    /// Runs `body` alone on the queue. A stop (a test's crash) leaves the state as it is.
    /// Returns `false` if the engine stopped before or during `body`.
    @discardableResult
    private func perform(_ body: () async throws(Stopped) -> Void) async -> Bool {
        if isBusy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            isBusy = true
        }
        defer {
            if waiters.isEmpty {
                isBusy = false
            } else {
                waiters.removeFirst().resume()
            }
        }
        guard !isStopped else { return false }
        // State that could not be written before goes to disk first, with its latest content.
        await stateStore.retryFailedWrites()
        await endDeferredLinks()
        do {
            try await body()
        } catch {
            await halt()
            return false
        }
        await saveReadPDFs()
        let isStateWritten = !(await stateStore.hasFailedWrites)
        let areEntriesWritten = await companions.isEverythingWritten
        hasUnstoredState = !isStateWritten || !areEntriesWritten
        publishStatus()
        publishQuestions()
        return true
    }

    private func pass(_ point: Checkpoint) async throws(Stopped) {
        if let checkpoint, await checkpoint(point) {
            throw Stopped()
        }
    }

    private func handle(_ trigger: Trigger) async {
        switch trigger {
        case .store(let change):
            await perform { () throws(Stopped) in try await self.handle(change) }
        case .barrier(let id):
            await perform {}
            barriers.removeValue(forKey: id)?.resume()
        }
    }

    private func mark(_ ref: LinkRef) { dirtyLinks.insert(ref) }

    private func mark(entry id: UUID) {
        if let ref = self.ref(ofEntry: id) {
            mark(ref)
        } else {
            dirtyEntries.insert(id)
        }
    }

    private func markEverything() async {
        for account in accounts.keys.sorted() {
            for ref in refs(inAccount: account) { mark(ref) }
        }
        await markUnlinkedEntries()
    }

    /// Every entry without a link is decided again, as a record without an entry arrived,
    /// changed or went away. Cheap: the decisions use kept fingerprints.
    private func markUnlinkedEntries() async {
        for id in await companions.syncEntryIDs().sorted() where ref(ofEntry: id) == nil {
            mark(entry: id)
        }
    }

    /// Reconciles every marked link and entry, including those marked meanwhile.
    private func drain() async throws(Stopped) {
        while true {
            if let ref = dirtyLinks.popFirst() {
                _ = try await reconcile(ref, forPayload: false)
            } else if let id = dirtyEntries.popFirst() {
                try await considerUnlinked(id)
            } else {
                return
            }
        }
    }

    // MARK: - Launch

    private func load() async throws(Stopped) {
        guard !isStarted else { return }
        isStarted = true
        let continuation = triggerContinuation
        await companions.setObserver({ change in continuation.yield(.store(change)) }, owner: ObjectIdentifier(self))
        let triggers = triggers
        consumer = Task { [weak self] in
            for await trigger in triggers {
                guard let self else { return }
                await self.handle(trigger)
            }
        }
        // As the last run left them: the stored state is about these, not about what a document
        // creates, opens, edits or deletes from now on.
        let entries = await storedEntries()
        let entryIDs = Set(entries.keys)
        isObserving = true
        endObservingWait()
        try await pass(.observing)
        let loaded = await stateStore.loadState()
        for account in loaded.accounts {
            accounts[account.accountID] = account
        }
        needsFullFetch = loaded.incomplete
        if !carriesDrawings {
            await removeDrawingsFromState()
        }
        unlinkedPDFs = await stateStore.loadUnlinkedPDFs()
        if let stamps = await stateStore.loadReleasedAccounts() {
            released = stamps
            stampedDamagedFiles = await stateStore.loadStampedDamagedFiles()
        } else {
            isUnlinkedStateOfLaterVersion = true
        }
        await useLinks(of: accounts.keys.sorted(), entries: entries)
        let (keptBefore, releasedBefore, stampedBefore) = (unlinkedPDFs, released, stampedDamagedFiles)
        // Linked in an account whose file cannot be read: they belong to that account, which is
        // not known until it signs in again; until then they count as another account's.
        if !isUnlinkedStateOfLaterVersion {
            for id in loaded.entriesOfUnknownAccounts.sorted()
            where entryIDs.contains(id) && account(of: id) == .noAccount {
                released[id] = Self.unknownAccount
            }
            stampDamagedFiles(loaded.damagedFiles, entries: entryIDs)
        }
        unlinkedPDFs = unlinkedPDFs.filter { entryIDs.contains($0.key) && ref(ofEntry: $0.key) == nil }
        // A stamp stays while the old link does: the link wins until the release (`reconcile`).
        released = released.filter { entryIDs.contains($0.key) }
        if unlinkedPDFs != keptBefore || released != releasedBefore || stampedDamagedFiles != stampedBefore { await saveUnlinked() }
        // A no whose entry was never stored (a crash between the two writes) answers nothing.
        await updateEveryAccount { $0.declined = $0.declined.filter { entryIDs.contains($0.entryID) } }
        await markEverything()
        try await drain()
    }

    /// The stamp of an entry linked in an account folder whose account file cannot be read: no
    /// account is ever this one (account IDs are hashes), so it is decided nowhere until that
    /// account's links are loaded again or the user takes it over.
    static let unknownAccount = ""

    /// A link file that cannot be read hides which entry it linked: every entry without a link or
    /// stamp may be it, so it stays with that file's account (with an unknown one if the files are
    /// of several accounts, or of a folder whose account file cannot be read either) until the
    /// full fetch links it again (`scheduleAllPending`). Once per damaged file, written with the
    /// stamps: an entry created after that launch was not linked in it.
    private func stampDamagedFiles(_ damaged: [SyncDamagedFile], entries entryIDs: Set<UUID>) {
        // A file that heals or goes and is damaged again later stamps again.
        stampedDamagedFiles.formIntersection(damaged.map(\.id))
        let new = damaged.filter { !stampedDamagedFiles.contains($0.id) }
        guard let first = new.first else { return }
        let stamp = new.allSatisfy({ $0.accountID == first.accountID }) ? first.accountID ?? Self.unknownAccount : Self.unknownAccount
        for id in entryIDs where account(of: id) == .noAccount {
            released[id] = stamp
        }
        stampedDamagedFiles.formUnion(new.map(\.id))
    }

    /// Takes links loaded from disk into use: at launch, and for an account whose file could not
    /// be read then once it signs in again (`recovered`, `SyncStateStore.recoverAccount`).
    private func useLinks(of accountIDs: [String], entries: [UUID: CompanionEntry], recovered: Bool = false) async {
        for ref in accountIDs.flatMap(refs(inAccount:)) {
            guard var link = self.link(ref) else { continue }
            // At launch `entries` is what was on disk. For an account recovered later in the run
            // an entry may not be there yet: `reconcile` does it then.
            var isOnDisk = true
            if recovered, let id = link.entryID { isOnDisk = await companions.isWritten(id) }
            if link.apply != nil, isOnDisk {
                recoverApply(&link, entry: link.entryID.flatMap { entries[$0] })
                await save(link, ref)
            }
            // Missing without a deletion notice: never a deletion, the record only loses its link.
            // One the store reports gone (deleted earlier in this run while the link was not
            // loaded) is left to the reconcile step, which handles it with its cause.
            if let id = link.entryID, entries[id] == nil, await companions.goneReport(of: id) == nil {
                await endLink(ref, link: link, entry: id, stamp: .none, record: .kept)
                continue
            }
            // A mark that was applied before a crash: nothing left to do with it.
            if link.entryID == nil, link.due != .deletionMark, case .deletionMark? = link.fetched?.decoding {
                await remove(ref)
            }
        }
        // An entry has at most one link; two can come from state that could not be read once.
        // The first by account and record name stays, the others lose the entry and keep their
        // record. Links loaded before a recovered account stay (a takeover made meanwhile is the
        // user's choice), so only its duplicates go.
        var linked: Set<UUID> = []
        let order = accounts.keys.sorted().filter { !recovered || !accountIDs.contains($0) } + (recovered ? accountIDs : [])
        for ref in order.flatMap(refs(inAccount:)) {
            guard let link = self.link(ref), let id = link.entryID, !linked.insert(id).inserted else { continue }
            await endLink(ref, link: link, entry: id, stamp: .none, record: .kept)
        }
        // Linked entries stamped for an unknown account (its file could not be read) are its own again.
        for ref in accountIDs.flatMap(refs(inAccount:)) {
            guard let entry = link(ref)?.entryID, released[entry] == Self.unknownAccount else { continue }
            await endStamp(of: entry, linkedAt: ref)
        }
    }

    /// An apply that was noted and not committed, because its entry was not on disk (`isWritten`)
    /// or is deleted meanwhile. Whether the entry took it is known in this run, else recovered.
    private func finishApply(_ link: inout SyncLink, _ ref: LinkRef, entry: CompanionEntry?) {
        guard let apply = link.apply else { return }
        guard takenApplies.remove(ref) != nil else {
            recoverApply(&link, entry: entry)
            return
        }
        link.base = apply.base
        link.local = apply.local
        link.apply = nil
    }

    /// After a crash between noting an apply and committing it: a unit that the apply changes
    /// tells whether the entry was written. `entry` is the one the crash left: a document that
    /// opened since has changed it, which says nothing about the apply.
    private func recoverApply(_ link: inout SyncLink, entry: CompanionEntry?) {
        guard let apply = link.apply else { return }
        link.apply = nil
        guard let entry, let content = SyncedDeck(entry, includingDrawings: apply.local.content.drawings != nil)
        else {
            link.base = nil
            return
        }
        switch SyncApplyCheck.state(of: content, expected: apply.expected, applied: apply.local.content) {
        case .applied:
            link.base = apply.base
            link.local = apply.local
        case .notApplied:
            break
        case .unknown:
            // A merge without a base drops nothing.
            link.base = nil
        }
    }

    private func storedEntries() async -> [UUID: CompanionEntry] {
        Dictionary(await companions.entries().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func removeDrawingsFromState() async {
        for (accountID, account) in accounts where !account.isFromLaterVersion {
            for (name, link) in account.links.byName {
                var stripped = link
                stripped.removeDrawings()
                guard stripped != link else { continue }
                await save(stripped, LinkRef(account: accountID, name: name))
            }
        }
    }

    // MARK: - Triggers

    private func handle(_ change: CompanionChange) async throws(Stopped) {
        switch change {
        case .written(let id), .released(let id):
            mark(entry: id)
        case .orphanSettled(let id):
            lostMatches.remove(id)
            mark(entry: id)
        case .deleted(let id, let cause):
            try await entryDeleted(id, cause: cause)
        }
        try await drain()
    }

    private func handle(_ event: SyncTransportEvent) async throws(Stopped) {
        switch event {
        case .status(let status):
            // Available again, or another account: entries without a link wait for the next fetch.
            if status != transportStatus { fetches = [:] }
            transportStatus = status
            if let id = status.accountID, accounts[id] == nil {
                if let recovered = await stateStore.recoverAccount(id) {
                    // Its account file could not be read at launch: the links are loaded now,
                    // before a fresh account file is written beside them, and every record is
                    // fetched again for what that file held.
                    accounts[id] = recovered
                    if !recovered.isFromLaterVersion { needsFullFetch.insert(id) }
                    await stateStore.saveAccount(recovered)
                    await useLinks(of: [id], entries: await storedEntries(), recovered: true)
                } else {
                    let account = SyncAccountState(accountID: id)
                    accounts[id] = account
                    await stateStore.saveAccount(account)
                }
            }
            await markEverything()
            await scheduleAllPending()

        case .fetched(let changed, let deleted, let accountID):
            guard accountID == currentAccountID, let account = accounts[accountID] else { return }
            let isRemoved = account.isRemovedFromICloud
            fetches[accountID, default: (false, false)].isRunning = true
            // While paused after a removal from iCloud, records that other devices upload again are
            // only kept, with no entry, so they can be linked once sync is on again (the transport
            // does not fetch them a second time).
            for record in changed.lazy.map(SyncServerRecord.init) {
                let ref = LinkRef(account: accountID, name: record.name)
                let isMark = if case .deletionMark = record.decoding { true } else { false }
                if isMark { markedNames.insert(ref) }
                if isRemoved {
                    // A link that still has its entry: its end waited for the stamp of that
                    // entry (`deferredEndLinks`). Replaced now, the entry would have neither on
                    // disk; it stays until sync is on again.
                    guard self.link(ref)?.entryID == nil else { continue }
                    if isMark { await remove(ref) } else { await save(SyncLink(name: record.name, fetched: record), ref) }
                    continue
                }
                if let known = self.link(ref) {
                    if isMark, known.entryID == nil {
                        // Nothing on this device to delete; the mark stays in iCloud.
                        await remove(ref)
                        continue
                    }
                    guard var link = await take(record, into: known, at: ref) else { continue }
                    // A pending expiry deletion of a record that got content or was opened stops
                    // here already, not only when the transport asks (rule 4).
                    if link.due == .deletion, case .record(let fetched) = record.decoding,
                       !Self.isExpired(fetched, at: now()) {
                        link.due = nil
                    }
                    await save(link, ref)
                    mark(ref)
                    continue
                }
                // A mark of a record this device never linked deletes nothing here.
                guard !isMark else { continue }
                // Entries without a link are decided again once the fetch finished.
                var free = SyncLink(name: record.name, fetched: record)
                if record.isNotDownloaded { free.missingPayloadFetches = 1 }
                await save(free, ref)
            }
            await askForPayloads(of: changed, in: accountID)
            for name in deleted {
                if isRemoved {
                    guard self.link(LinkRef(account: accountID, name: name))?.entryID == nil else { continue }
                    await remove(LinkRef(account: accountID, name: name))
                } else {
                    await recordDisappeared(LinkRef(account: accountID, name: name))
                }
            }

        case .fullRefetchFinished(let accountID):
            guard accountID == currentAccountID, var account = accounts[accountID], !account.damagedFiles.isEmpty else { return }
            // Every record they may have held came back: the next launch is complete.
            await stateStore.removeDamagedLinkFiles(account.damagedFiles, accountID: accountID)
            account.damagedFiles = []
            accounts[accountID] = account

        case .fetchFinished(let accountID):
            guard accountID == currentAccountID, let account = accounts[accountID] else { return }
            fetches[accountID, default: (false, false)].isRunning = false
            guard !account.isRemovedFromICloud else { return }
            fetches[accountID]?.hasFinished = true
            await checkExpiredRecords(in: accountID)
            await markEverything()

        case .saved(let records, let accountID):
            for record in records.lazy.map(SyncServerRecord.init) {
                let ref = LinkRef(account: accountID, name: record.name)
                guard var link = self.link(ref) else { continue }
                if link.due == .deletionMark {
                    if case .deletionMark = record.decoding {
                        // The mark is in iCloud: this device is done with the record.
                        await remove(ref)
                        continue
                    }
                    guard case .record(let confirmed) = record.decoding, confirmed.withoutPassThrough() == link.local else {
                        // A send from before the deletion: this device knows it, so it is the base
                        // of what the deletion removes; the mark is still to go.
                        if case .record(let sent) = record.decoding {
                            link.base = confirmedBase(sent, lineage: record.lineage, of: link)
                        }
                        link.fetched = record
                        link.unconfirmed = []
                        await save(link, ref)
                        mark(ref)
                        continue
                    }
                    // What iCloud held beyond what this device deleted stays, without an entry here.
                    Self.endDeletionMark(&link)
                }
                link.fetched = record
                link.isNew = false
                // What the server confirmed is what this device has in common with it now; sends
                // made after it stay unconfirmed.
                if case .record(let confirmed) = record.decoding, link.entryID != nil {
                    link.base = confirmedBase(confirmed, lineage: record.lineage, of: link)
                    link.syncedOwnPDF = link.sentOwnPDF ?? link.syncedOwnPDF
                    link.isFingerprintDue = false
                }
                link.sentOwnPDF = nil
                if let revision = record.lineage?.revision,
                   let index = link.unconfirmed.lastIndex(where: { $0.lineage.revision == revision }) {
                    link.unconfirmed.removeFirst(index + 1)
                } else {
                    link.unconfirmed = []
                }
                if link.due == .send { link.due = nil }
                await save(link, ref)
                mark(ref)
            }

        case .saveConflicts(let records, let accountID):
            for record in records.lazy.map(SyncServerRecord.init) {
                let ref = LinkRef(account: accountID, name: record.name)
                guard let known = self.link(ref) else { continue }
                if case .deletionMark = record.decoding { markedNames.insert(ref) }
                guard var link = await take(record, into: known, at: ref) else { continue }
                link.sentOwnPDF = nil
                await save(link, ref)
                mark(ref)
            }
            await askForPayloads(of: records, in: accountID)

        case .savedRecordsMissing(let names, let accountID):
            for name in names {
                await recordDisappeared(LinkRef(account: accountID, name: name))
            }

        case .removedFromICloud(let accountID):
            // Nothing on the device changes; the entries upload again once the app turns sync on.
            await recordsWentAway(in: accountID, isRemovedByUser: true)

        case .health(let health):
            transportHealth = health

        case .recordsFailing(let names, let accountID):
            failingRecords[accountID] = names.isEmpty ? nil : names

        case .encryptedDataReset(let accountID):
            await recordsWentAway(in: accountID, isRemovedByUser: false)

        case .deleted(let names, let accountID):
            for name in names {
                let ref = LinkRef(account: accountID, name: name)
                guard let link = self.link(ref), link.due == .deletion else { continue }
                await remove(ref)
            }
        }
        try await drain()
    }

    /// Every record of the account is gone: the user removed the app's data from iCloud (sync
    /// then waits for Turn On Again), or the encrypted data was reset. Nothing on the device
    /// changes. Each entry stays with that account (`endLink`): back there it uploads again or
    /// meets the record another device uploaded first, and nothing of it goes into another
    /// account without a takeover.
    private func recordsWentAway(in accountID: String, isRemovedByUser: Bool) async {
        guard let account = accounts[accountID], !account.isFromLaterVersion else { return }
        for ref in refs(inAccount: accountID) {
            guard let link = self.link(ref) else { continue }
            if let id = link.entryID {
                await endLink(ref, link: link, entry: id, stamp: .ownUnlessStamped(accountID), record: .dropped)
            } else {
                await remove(ref)
            }
        }
        if isRemovedByUser { await updateAccount(accountID) { $0.isRemovedFromICloud = true } }
        // Entries wait for the next full fetch, so records another device uploads first are
        // linked instead of uploaded twice.
        fetches[accountID]?.hasFinished = false
        await markEverything()
    }

    private func makeFingerprintDue(_ ref: LinkRef) async {
        guard var link = self.link(ref), link.ownPDF != nil, !link.isFingerprintDue else { return }
        link.isFingerprintDue = true
        await save(link, ref)
        mark(ref)
    }

    // MARK: - Deletions

    /// The rules of ADR 0025, "Deleting": content leaves a device only through a user action on a
    /// device that had seen it. When in doubt, keep.
    private func entryDeleted(_ id: UUID, cause: CompanionDeletionCause) async throws(Stopped) {
        if case .replaced(let successor) = cause {
            await passDeclined(from: id, to: successor)
            await passPDF(from: id, to: successor)
        }
        await forgetUnlinked(id)
        guard cause != .sync, let ref = self.ref(ofEntry: id), var link = self.link(ref) else { return }
        held[ref] = nil
        switch cause {
        case .user where isEnabled && currentAccountID != nil && ref.account != currentAccountID:
            // An entry of another account (SET-07): deleted on this device only, released as a
            // takeover would. A mark would wait until that account signs in here, maybe months
            // later, and then delete on its devices by surprise.
            await endLink(ref, link: link, entry: id, stamp: .none, record: .keptIfSent, isEntryGone: true)
        case .user where isEnabled:
            guard link.mayBeInICloud else {
                // Never sent: iCloud holds nothing of it.
                await remove(ref)
                return
            }
            // What the entry took last was seen and is deleted too, also if never on disk.
            if takenApplies.contains(ref) { finishApply(&link, ref, entry: nil) }
            // A deletion mark goes up; only another device's deletion mark deletes there (SET-07).
            link.unlinkForDeletionMark()
            await save(link, ref)
            await scheduleSave(ref)
        case .expired:
            // The record is deleted only if it expired too after the next fetch (SET-03).
            link.unlink()
            link.due = .expiryCheck
            await save(link, ref)
        case .user, .replaced, .sync:
            // With the switch off, after a take-over or for any other reason the entry is gone:
            // the record stays in iCloud and only loses its link.
            await endLink(ref, link: link, entry: id, stamp: .none, record: .kept, isEntryGone: true)
        }
    }

    /// An entry `syncTarget` did not find. Only what the store reported makes it gone, never the
    /// absence alone: the engine may look after the store changed while an older change of the
    /// entry is still handled (a save queued before a takeover, NOTES-12). A deletion is handled
    /// with its cause now (its notice, still queued, then finds nothing left to do); an entry never
    /// stored that its document let go is forgotten. One merely missing keeps its link, stamp,
    /// fingerprint and noes (ADR 0025: when in doubt, keep); only its question goes, as a
    /// question needs an entry.
    private func entryNotFound(_ id: UUID) async throws(Stopped) {
        switch await companions.goneReport(of: id) {
        case .deleted(let cause)?:
            try await entryDeleted(id, cause: cause)
        case .released?:
            if let ref = self.ref(ofEntry: id), let link = self.link(ref) {
                await endLink(ref, link: link, entry: id, stamp: .none, record: .kept)
            } else {
                await forgetUnlinked(id)
            }
        case nil:
            waiting[id] = nil
            noteTakeable(id, nil)
        }
    }

    /// After a fetch: an expired entry's record is deleted plainly if it expired as well. Never a
    /// mark, so no other device deletes anything because of it.
    private func checkExpiredRecords(in accountID: String) async {
        let date = now()
        var deletions: [SyncPendingChange] = []
        for ref in refs(inAccount: accountID) {
            guard var link = self.link(ref), link.due == .expiryCheck else { continue }
            link.due = nil
            if case .record(let record)? = link.fetched?.decoding, Self.isExpired(record, at: date) {
                link.due = .deletion
                deletions.append(.delete(ref.name))
            }
            await save(link, ref)
        }
        if !deletions.isEmpty, isActive {
            await transport.schedule(deletions, accountID: accountID)
        }
    }

    /// The rule of SET-03 for a record: no notes or drawings, not opened anywhere for 12 months.
    static func isExpired(_ record: SyncRecord, at date: Date) -> Bool {
        guard !record.content.hasNotesOrDrawings,
              let expiry = Calendar(identifier: .gregorian).date(byAdding: CompanionEntry.settingsLifetime, to: record.content.lastOpened.date)
        else { return false }
        return date >= expiry
    }

    /// The record is gone from iCloud without a mark: never a deletion on this device. A linked
    /// entry keeps all its data and gets a record again.
    ///
    /// It keeps the record's name and goes up as a new record of that name, so other devices that
    /// do the same meet in one record (a refused save, merged without a base, which keeps
    /// everything) instead of splitting the deck into several.
    private func recordDisappeared(_ ref: LinkRef) async {
        guard var link = self.link(ref) else { return }
        guard link.entryID != nil, link.due != .deletionMark, link.due != .deletion else {
            await remove(ref)
            return
        }
        // What the entry took last keeps its dates: it is no change of this device.
        if takenApplies.contains(ref) { finishApply(&link, ref, entry: nil) }
        link.fetched = nil
        link.base = nil
        link.unconfirmed = []
        link.apply = nil
        link.isNew = false
        await save(link, ref)
        mark(ref)
    }

    /// The empty side of a deletion: no content and no change dates, so it never wins over a
    /// change it did not know. Without drawings on a device that does not carry them, so such a
    /// device never deletes drawings.
    private func deletedSide(like record: SyncRecord) -> SyncRecord {
        SyncRecord(
            fingerprint: record.fingerprint, pdfModified: record.pdfModified,
            content: SyncedDeck(settings: [:], drawings: carriesDrawings ? [:] : nil, lastOpened: record.content.lastOpened), dates: SyncChangeDates()
        )
    }

    /// What goes up for an entry the user deleted: the mark, or what iCloud holds that this device
    /// never saw (`merge(base, empty, fetched)`), which then stays without an entry here. `nil` if
    /// nothing needs to go up.
    private func deletionPayload(_ ref: LinkRef) async -> SyncOutgoingRecord? {
        guard var link = self.link(ref) else { return nil }
        let markPayload = try? SyncRecord.deletionMark(
            deletedAt: SyncTimestamp(now()),
            lineage: SyncLineage.replacing(link.fetched?.lineage)
        )
        let remote: SyncRecord
        switch Self.fetched(of: link) {
        case .nothing:
            // Sent but never confirmed: the mark; if the server holds a version, it refuses the
            // save and the deletion is computed again with that one.
            guard let markPayload else {
                held[ref] = .notEncodable
                return nil
            }
            return SyncOutgoingRecord(name: ref.name, payload: markPayload, changeTag: nil)
        case .deletionMark:
            await remove(ref)
            return nil
        case .unreadable(let reason):
            // Never overwritten; waits for a readable version.
            held[ref] = reason
            return nil
        case .record(let record):
            remote = record
        }
        held[ref] = nil
        let changeTag = link.fetched?.record.changeTag
        if remote.withoutPassThrough() == link.local {
            // What this device sent for the deletion is in iCloud (its confirmation was lost).
            Self.endDeletionMark(&link)
            await save(link, ref)
            return nil
        }
        let result: SyncMerge.Result
        do {
            guard let base = link.base else { throw SyncMergeError.notesNotJoined(page: -1) }
            result = try SyncMerge.merge(base: base, local: deletedSide(like: base), remote: remote, joiningNotes: join)
        } catch {
            if link.base == nil {
                // Without a base this device cannot tell what it saw: nothing is removed.
                Self.endDeletionMark(&link)
                await save(link, ref)
            } else {
                held[ref] = .cannotMerge(page: Self.page(of: error))
            }
            return nil
        }
        if result.record == remote {
            // iCloud holds only what this device never saw (also: what it sent for this deletion).
            Self.endDeletionMark(&link)
            link.unconfirmed = []
            await save(link, ref)
            return nil
        }
        if !result.record.content.hasContent {
            guard let markPayload else {
                held[ref] = .notEncodable
                return nil
            }
            return SyncOutgoingRecord(name: ref.name, payload: markPayload, changeTag: changeTag)
        }
        let lineage = SyncLineage.replacing(link.fetched?.lineage)
        guard let payload = try? result.record.encoded(lineage: lineage) else {
            held[ref] = .notEncodable
            return nil
        }
        // Kept apart from `unconfirmed`, which may make a record the base: this one never is.
        link.local = result.record
        await save(link, ref)
        return SyncOutgoingRecord(name: ref.name, payload: payload, changeTag: changeTag)
    }

    /// Another device deleted the deck's data: what this device has synced goes, what it changed
    /// and had not synced yet stays (`merge(base, local, empty)`). An entry left empty is deleted,
    /// through its owner; otherwise it keeps that rest, loses its link and gets a record again.
    /// Never a pending deletion of this device's own.
    private func applyDeletionMark(
        _ ref: LinkRef, link: SyncLink, entryID id: UUID, target: SyncTarget, current: SyncedDeck, local: SyncRecord
    ) async throws(Stopped) {
        let empty = deletedSide(like: local)
        let result: SyncRecord
        do {
            result = try SyncMerge.merge(base: link.base, local: local, remote: empty, joiningNotes: join).local
        } catch {
            held[ref] = .cannotMerge(page: Self.page(of: error))
            return
        }
        held[ref] = nil
        // With Save drawings off the drawings of the entry are not in `current`; they stay.
        let keepsDrawings = !carriesDrawings && target.entry.drawings?.isEmpty == false
        if !result.content.hasContent, !keepsDrawings {
            let isDeleted: Bool
            if let owner = target.owner {
                isDeleted = await owner.deleteSynced(entry: id, expected: current, includingDrawings: carriesDrawings)
            } else {
                // `held`: a document opened meanwhile; its open marks the link again.
                isDeleted = await companions.deleteSynced(id, expected: current, includingDrawings: carriesDrawings) == .applied
            }
            // Otherwise the entry changed meanwhile or a closing window still holds it: its next
            // write or release marks the link again.
            guard isDeleted else { return }
            await forgetUnlinked(id)
            await remove(ref)
            return
        }
        if result.content != current {
            guard await write(result.content, toEntry: id, expected: current, owner: target.owner, change: .deletion),
                  await companions.isWritten(id)
            else { return }
        }
        try await pass(.entryWritten)
        // Without a link again: its fingerprint decides its next record, in this account only
        // (an account change before the fetch ends must not take it along).
        await endLink(ref, link: link, entry: id, stamp: .ownUnlessStamped(ref.account), record: .dropped)
    }

    // MARK: - Entries without a link

    /// Decides which record an entry without a link belongs to (ADR 0025, "How a match is carried
    /// out"): one decision of `SyncMatching` among the records without an entry, carried out here.
    private func considerUnlinked(_ id: UUID) async throws(Stopped) {
        if case .linked = account(of: id) { return }
        guard let target = await companions.syncTarget(id) else {
            try await entryNotFound(id)
            return
        }
        let entryDeck = deck(of: target)
        noteTakeable(id, entryDeck)
        guard mayDecide(id, in: currentAccountID) else {
            // Released for another account: decided only there.
            waiting[id] = nil
            return
        }
        guard let accountID = decidingAccount(), case .deck(let deck) = entryDeck else { return }
        if lostMatches.contains(id) {
            // NOTES-12 decides while the document is open and the entry holds nothing.
            if target.owner != nil, !target.entry.hasStoredData { return }
            lostMatches.remove(id)
        }
        let candidates = freeRecords(for: id, inAccount: accountID)
        guard !candidates.isEmpty || deck.hasSyncedContent else {
            // Nothing to match and nothing to send.
            waiting[id] = nil
            return
        }
        guard let pdf = unlinkedPDFs[id] else {
            // Decided again once it is read.
            readPDF(of: id)
            return
        }
        let decision = SyncMatching.decide(fingerprint: pdf.fingerprint, hasNotesOrDrawings: deck.hasNotesOrDrawings, candidates: candidates)
        switch decision {
        case (let candidate, .attach)?:
            waiting[id] = nil
            await attach(entry: id, toRecord: LinkRef(account: accountID, name: candidate.id))
        case (let candidate, .ask(let joinsData))?:
            // No link and no record until the answer; asked only while a document holds it.
            waiting[id] = Waiting(
                recordName: candidate.id, fileName: candidate.fingerprint.location.fileName, joinsData: joinsData,
                isOpen: target.owner != nil, hasSyncedContent: deck.hasSyncedContent
            )
        case nil:
            waiting[id] = nil
            // A new record only for synced content; an empty entry may still get one later.
            guard deck.hasSyncedContent else { return }
            if let derived = SyncRecordName.derived(from: pdf.fingerprint),
               isUnreadableFreeRecord(LinkRef(account: accountID, name: derived)) {
                // The record of this file, which this version cannot read (yet): the entry joins
                // it and waits instead of starting a second record beside it.
                await attach(entry: id, toRecord: LinkRef(account: accountID, name: derived))
                return
            }
            let ref = LinkRef(account: accountID, name: newRecordName(for: pdf, inAccount: accountID))
            var link = SyncLink(name: ref.name, entryID: id)
            link.ownPDF = removeUnlinked(id)
            link.isNew = true
            await save(link, ref)
            mark(ref)
        }
    }

    /// The account in which entries without a link may be decided now: sync on, a fetch finished
    /// since sync last became able to run in this process, and no fetch under way.
    private func decidingAccount() -> String? {
        guard isActive, let accountID = currentAccountID, let fetch = fetches[accountID], fetch.hasFinished, !fetch.isRunning
        else { return nil }
        return accountID
    }

    /// Records in the sync state without an entry on this device that can be matched: readable,
    /// not waiting for a deletion, an expiry check or a deletion mark, and not declined for `id`.
    /// In no order: the decision does not depend on it, and this runs for every such entry.
    private func freeRecords(for id: UUID, inAccount accountID: String) -> [SyncMatching.Candidate<String>] {
        guard let account = accounts[accountID], !account.isFromLaterVersion else { return [] }
        return account.links.values.compactMap { link in
            guard let record = Self.freeRecord(of: link), !account.declined.contains(SyncDeclinedPair(entryID: id, recordName: link.name))
            else { return nil }
            return SyncMatching.Candidate(id: link.name, fingerprint: record.fingerprint, hasNotesOrDrawings: record.content.hasNotesOrDrawings)
        }
    }

    private static func freeRecord(of link: SyncLink) -> SyncRecord? {
        guard link.isFree, case .record(let record) = fetched(of: link) else { return nil }
        return record
    }

    /// A fetched record without an entry, not waiting for a deletion, whose payload this version
    /// cannot read yet: written by a later version, or not downloaded. It cannot be matched by its
    /// fingerprint, only by its name. A damaged record is not joined: the entry would only wait
    /// for Sync as New Copy, which a new record under another name does without asking.
    private func isUnreadableFreeRecord(_ ref: LinkRef) -> Bool {
        guard let link = self.link(ref), link.isFree, case .unreadable(let reason) = Self.fetched(of: link) else { return false }
        return reason != .unreadableRecord(isLaterVersion: false)
    }

    /// A deletion mark that is not needed any more: nothing this device saw is left in iCloud,
    /// or it cannot tell what it saw. The link keeps the record without a base or local side.
    private static func endDeletionMark(_ link: inout SyncLink) {
        link.due = nil
        link.base = nil
        link.local = nil
    }

    /// Links the entry and the record; the reconcile step then does the first merge.
    private func attach(entry id: UUID, toRecord ref: LinkRef) async {
        guard var link = self.link(ref), link.entryID == nil else { return }
        link.entryID = id
        link.ownPDF = removeUnlinked(id)
        await save(link, ref)
        mark(ref)
        recordTaken(ref)
    }

    /// Entries that waited for an answer about this record are decided again: it got an entry or
    /// went away.
    private func recordTaken(_ ref: LinkRef) {
        guard ref.account == currentAccountID else { return }
        for (id, waits) in waiting.sorted(by: { $0.key < $1.key }) where waits.recordName == ref.name {
            mark(entry: id)
        }
    }

    /// The name of a new record: derived from the PDF's file hash, so another device that creates
    /// a record for the same file uses the same name, and its save is refused and merged instead
    /// of a second record. Random for names only, or when the derived name is taken here or known
    /// to hold a deletion mark.
    private func newRecordName(for pdf: SyncPDF, inAccount accountID: String) -> String {
        if let derived = SyncRecordName.derived(from: pdf.fingerprint), let account = accounts[accountID],
           account.links[derived].map(Self.holdsNothing) ?? true, !markedNames.contains(LinkRef(account: accountID, name: derived)),
           !account.laterVersionFiles.contains(SyncStateStore.fileName(of: derived)) {
            return derived
        }
        return UUID().uuidString
    }

    /// A link that keeps nothing: no entry, no fetched record, no send that may have arrived, and
    /// nothing to send or delete. Left by a takeover of a first send that never arrived; it does
    /// not keep the name from a new record. Should that send have arrived after all, the save
    /// of the new record is refused and merged as a first conflict (`matchFirstConflict`).
    private static func holdsNothing(_ link: SyncLink) -> Bool {
        link.isFree && !link.mayBeInICloud
    }

    /// A version of the server, fetched or in a refused save, becomes the link's fetched record.
    /// `nil` if it is another device's first record under the name of this device's new one and
    /// the entry gave the name up (`matchFirstConflict`).
    private func take(_ record: SyncServerRecord, into link: SyncLink, at ref: LinkRef) async -> SyncLink? {
        var link = link
        // A delivery again after `SyncEventNotStored` counts too: one refetch less is fine.
        link.missingPayloadFetches = record.isNotDownloaded ? link.missingPayloadFetches + 1 : 0
        if link.isNew, link.entryID != nil, !Self.descendsFromSend(record, of: link) {
            // Not matched without the server's version: it stays new until its payload arrives.
            guard !record.isNotDownloaded else {
                link.fetched = record
                return link
            }
            guard await matchFirstConflict(ref, link: link, server: record) else { return nil }
        }
        link.isNew = false
        link.fetched = record
        adoptSentAncestor(&link)
        return link
    }

    /// Records that arrived without their payload, fetched or with a conflict, are fetched again:
    /// asked for once per arrival, within the limit (`isNotDownloaded`).
    private func askForPayloads(of records: [SyncFetchedRecord], in accountID: String) async {
        let names = Set(records.map(\.name).filter { self.link(LinkRef(account: accountID, name: $0)).map(Self.isNotDownloaded) == true })
        guard !names.isEmpty, isActive else { return }
        await transport.refetch(names, accountID: accountID)
    }

    /// A version of the server under the name of a new record that this device did not send:
    /// another device created a record of the same name (the same file) first. Decided with the
    /// table of `SyncMatching` as if it had just arrived as a record without an entry. Returns
    /// whether the entry keeps the name and merges as usual; otherwise the entry gives the name up,
    /// the record stays without an entry here, and the entry is decided again. The name is taken
    /// then, so this cannot repeat. A version this app cannot read keeps the name and the link.
    private func matchFirstConflict(_ ref: LinkRef, link: SyncLink, server record: SyncServerRecord) async -> Bool {
        guard let id = link.entryID else { return true }
        switch record.decoding {
        case .laterVersion, .damaged:
            // The same name is the same file. Kept as any unreadable record of a linked entry:
            // held, nothing sent or overwritten; a readable version later merges as usual.
            return true
        case .record, .deletionMark:
            break
        }
        if case .record(let remote) = record.decoding,
           !(accounts[ref.account]?.declined.contains(SyncDeclinedPair(entryID: id, recordName: ref.name)) ?? false) {
            let target = await companions.syncTarget(id)
            let content = target.flatMap { SyncedDeck($0.entry, includingDrawings: carriesDrawings) } ?? link.local?.content
            let fingerprint = link.ownPDF?.fingerprint ?? link.local?.fingerprint
            if let fingerprint {
                let candidate = SyncMatching.Candidate(id: ref.name, fingerprint: remote.fingerprint, hasNotesOrDrawings: remote.content.hasNotesOrDrawings)
                let decision = SyncMatching.decide(
                    fingerprint: fingerprint, hasNotesOrDrawings: content?.hasNotesOrDrawings ?? false, candidates: [candidate]
                )
                if decision?.decision == .attach { return true }
            }
        }
        if case .deletionMark = record.decoding {
            // As a mark without a base: nothing is removed, the link goes.
            markedNames.insert(ref)
            await endLink(ref, link: link, entry: id, stamp: .ownUnlessStamped(ref.account), record: .dropped)
        } else {
            await endLink(ref, link: link, entry: id, stamp: .ownUnlessStamped(ref.account), record: .replaced(by: record))
        }
        return false
    }

    /// Whether a version of the server holds one of this device's unconfirmed sends.
    private static func descendsFromSend(_ record: SyncServerRecord, of link: SyncLink) -> Bool {
        guard let lineage = record.lineage else { return false }
        return link.unconfirmed.contains { lineage.descends(from: $0.lineage.revision) }
    }

    // MARK: - Lost bookmarks (NOTES-12)

    /// For an open PDF whose own entry holds no data: whether its match is an entry of this device
    /// whose PDF is not found. First among those entries alone, whether or not records may be
    /// decided: a single strong match is this device's own entry of the PDF and is taken over.
    /// Otherwise, when records may be decided, lost entries and records without an entry are
    /// candidates of one decision. `nil` when a record wins, nothing is lost or nothing can be
    /// decided yet, so the record path or NOTES-12 by name decides.
    private func matchLostEntries(for id: UUID, pdf: SyncPDF) async -> SyncOpenOutcome? {
        guard let target = await companions.syncTarget(id), !target.entry.hasStoredData,
              let deck = SyncedDeck(target.entry, includingDrawings: carriesDrawings)
        else { return nil }
        var candidates: [SyncMatching.Candidate<CandidateID>] = []
        var lostIDs: [(id: UUID, fingerprint: DeckFingerprint)] = []
        for lost in await companions.entriesWithLostPDF(except: id) where !target.entry.declinedOrphans.contains(lost.id) {
            guard let fingerprint = lostFingerprint(of: lost.id) else { continue }
            let hasNotesOrDrawings = SyncedDeck(lost, includingDrawings: true)?.hasNotesOrDrawings ?? lost.holdsUserContent
            candidates.append(SyncMatching.Candidate(id: .entry(lost.id), fingerprint: fingerprint, hasNotesOrDrawings: hasNotesOrDrawings))
            lostIDs.append((lost.id, fingerprint))
        }
        guard !candidates.isEmpty else { return nil }
        // Needs only fingerprints this device holds, so it works offline too; the entry taken
        // over is then decided against the records as any other.
        if let own = pdf.fingerprint.bestMatch(among: lostIDs), own.match == .strong {
            lostMatches.insert(id)
            return .takeOver(own.id)
        }
        guard let accountID = decidingAccount() else { return nil }
        candidates += freeRecords(for: id, inAccount: accountID).map {
            SyncMatching.Candidate(id: .record($0.id), fingerprint: $0.fingerprint, hasNotesOrDrawings: $0.hasNotesOrDrawings)
        }
        switch SyncMatching.decide(fingerprint: pdf.fingerprint, hasNotesOrDrawings: deck.hasNotesOrDrawings, candidates: candidates) {
        case (let candidate, let decision)?:
            guard case .entry(let lostID) = candidate.id else { return nil }
            lostMatches.insert(id)
            return decision == .attach ? .takeOver(lostID) : .offer(lostID)
        case nil:
            // No match, or ambiguous with a lost entry: no record is guessed, NOTES-12 as before.
            lostMatches.insert(id)
            return SyncOpenOutcome.none
        }
    }

    /// Whether the open entry holds nothing yet and some other entry's PDF is lost.
    private func mayGetOrphanOffer(_ id: UUID) async -> Bool {
        guard let target = await companions.syncTarget(id), target.owner != nil, !target.entry.hasStoredData else { return false }
        return !(await companions.entriesWithLostPDF(except: id)).isEmpty
    }

    /// The fingerprint of an entry whose PDF is not found: of its link's own PDF, else of its
    /// record, else a full one kept for it. `nil` if there is none: NOTES-12 then works by name
    /// and pages.
    private func lostFingerprint(of id: UUID) -> DeckFingerprint? {
        if let ref = ref(ofEntry: id), let link = link(ref) {
            if let own = link.ownPDF { return own.fingerprint }
            if let base = link.base { return base.fingerprint }
            if case .record(let record)? = link.fetched?.decoding { return record.fingerprint }
        }
        return unlinkedPDFs[id].map(\.fingerprint).flatMap { $0.isContentRead ? $0 : nil }
    }

    /// What the document of an entry that just opened has to do about NOTES-12.
    private func openOutcome(of id: UUID) -> SyncOpenOutcome {
        if let ref = ref(ofEntry: id), case .record(let record)? = link(ref)?.fetched?.decoding, record.content.hasSyncedContent {
            return .synced
        }
        return currentQuestions().contains { $0.entryID == id } ? .synced : .none
    }

    // MARK: - Fingerprints of entries without a link

    /// Asks the `FingerprintSource` for the PDF of the entry, after those asked for before.
    private func readPDF(of id: UUID) {
        unreadPDFs.insert(id)
        if pdfReader == nil { pdfReader = Task { await readPDFs() } }
    }

    /// Reads the PDFs in `unreadPDFs`. The source runs outside the queue, so an open or a write
    /// never waits for it; each answer is one step of the queue, which decides the entry anew. By
    /// then the entry may have gone, have a link or a fingerprint of its open document: the
    /// answer counts only if none of that happened. While nothing may be decided (sync off or
    /// paused, a fetch under way) none is read: the next finished fetch marks every entry again.
    private func readPDFs() async {
        while let id = unreadPDFs.first {
            var pdf: SyncPDF?
            if decidingAccount() != nil, unlinkedPDFs[id] == nil, ref(ofEntry: id) == nil, let entry = await companions.syncTarget(id)?.entry {
                pdf = await fingerprints(entry)
            }
            let isRunning = await perform { () throws(Stopped) in
                _ = self.unreadPDFs.popFirst()
                if let pdf, self.unlinkedPDFs[id] == nil, self.ref(ofEntry: id) == nil, await self.companions.syncTarget(id) != nil {
                    self.noteUnlinked(pdf, for: id)
                }
                self.mark(entry: id)
                try await self.drain()
            }
            guard isRunning else { return }
        }
        endReadingPDFs()
    }

    /// Nothing is left to read, or the engine stops.
    private func endReadingPDFs() {
        pdfReader?.cancel()
        pdfReader = nil
        unreadPDFs = SyncMarks()
        let waiters = pdfWaiters
        pdfWaiters = []
        for continuation in waiters { continuation.resume() }
    }

    /// Notes the fingerprint of an entry without a link, unless it is of names only and a full
    /// one is known. Returns whether there is one to write: at the end of the step, unless the
    /// caller needs it on disk before something else.
    @discardableResult
    private func noteUnlinked(_ pdf: SyncPDF, for id: UUID) -> Bool {
        guard unlinkedPDFs[id] != pdf, pdf.fingerprint.isContentRead || unlinkedPDFs[id]?.fingerprint.isContentRead != true
        else { return false }
        unlinkedPDFs[id] = pdf
        if pdf.fingerprint.isContentRead { hasUnsavedPDFs = true }
        return pdf.fingerprint.isContentRead
    }

    /// Removes a kept fingerprint, on disk at the end of the step.
    private func removeUnlinked(_ id: UUID) -> SyncPDF? {
        let pdf = unlinkedPDFs.removeValue(forKey: id)
        if pdf?.fingerprint.isContentRead == true { hasUnsavedPDFs = true }
        return pdf
    }

    /// At the end of each step, but once for all PDFs that are read one after another: the file
    /// holds the fingerprints of every entry, so a write per PDF would take longer with each one.
    private func saveReadPDFs() async {
        if hasUnsavedPDFs, unreadPDFs.isEmpty { await saveUnlinked() }
    }

    /// Whether the stamps and fingerprints are on disk now.
    @discardableResult
    private func saveUnlinked() async -> Bool {
        // A later version's file keeps its stamps: overwriting it would free its entries.
        guard !isUnlinkedStateOfLaterVersion else { return false }
        hasUnsavedPDFs = false
        return await stateStore.saveUnlinkedPDFs(unlinkedPDFs, releasedFor: released, stampedFor: stampedDamagedFiles)
    }

    /// Ends the links whose stamp could not be written before, once nothing waits for a write.
    private func endDeferredLinks() async {
        guard !deferredEndLinks.isEmpty, !(await stateStore.hasFailedWrites) else { return }
        for (ref, deferred) in deferredEndLinks.sorted(by: { $0.key.name < $1.key.name }) {
            deferredEndLinks[ref] = nil
            // The entry was deleted meanwhile, or the link went and another entry has it now.
            guard let link = self.link(ref), link.entryID == deferred.entry else { continue }
            await endLink(ref, link: link, entry: deferred.entry, stamp: deferred.stamp, record: deferred.record, isEntryGone: deferred.isEntryGone)
        }
    }

    /// Entries without a link that a takeover released for an account other than `accountID`.
    private func releasedEntries(otherThan accountID: String) -> [UUID] {
        released.keys.filter { if case .stamped(let stamp) = account(of: $0) { stamp != accountID } else { false } }.sorted()
    }

    /// A no is about the PDF (SYNC-04): when its entry gives way in a takeover (NOTES-12), the
    /// entry that took the PDF over keeps it, in every account and before the old one is forgotten.
    private func passDeclined(from id: UUID, to successor: UUID) async {
        await updateEveryAccount { account in
            let passed = account.declined.filter { $0.entryID == id }.map { SyncDeclinedPair(entryID: successor, recordName: $0.recordName) }
            account.declined = account.declined.filter { $0.entryID != id }.union(passed)
        }
    }

    /// The PDF of an entry that gives way in a takeover (NOTES-12) is now the successor's: its
    /// fingerprint passes on as `pdfDidOpen` for the successor sets it, also when the window closed
    /// first, unless the successor has one of the same place that is not older.
    private func passPDF(from id: UUID, to successor: UUID) async {
        guard let pdf = ref(ofEntry: id).flatMap({ link($0)?.ownPDF }) ?? unlinkedPDFs[id] else { return }
        func keeps(_ own: SyncPDF?) -> Bool {
            guard let own else { return false }
            return own.fingerprint.location == pdf.fingerprint.location && !pdf.modified.isLater(than: own.modified)
        }
        if let ref = ref(ofEntry: successor), var link = link(ref) {
            guard !keeps(link.ownPDF) else { return }
            link.ownPDF = pdf
            await save(link, ref)
            mark(ref)
        } else if !keeps(unlinkedPDFs[successor]), noteUnlinked(pdf, for: successor) {
            await saveUnlinked()
        }
    }

    /// The entry is gone, as the store reported (`entryDeleted`, `entryNotFound`): everything
    /// kept for it goes too.
    private func forgetUnlinked(_ id: UUID) async {
        waiting[id] = nil
        lostMatches.remove(id)
        notTakeable.remove(id)
        _ = removeUnlinked(id)
        if released.removeValue(forKey: id) != nil { await saveUnlinked() }
        await updateEveryAccount { $0.declined = $0.declined.filter { $0.entryID != id } }
    }

    // MARK: - Questions (SYNC-04)

    /// A question holds while its entry has no link, an open document holds the entry, its
    /// decision is to ask about that record, and the record is still free.
    private func currentQuestions() -> [SyncJoinQuestion] {
        guard isActive, let accountID = currentAccountID else { return [] }
        let declined = accounts[accountID]?.declined ?? []
        return waiting.sorted { $0.key < $1.key }.compactMap { id, waits in
            guard waits.isOpen, mayDecide(id, in: accountID), link(LinkRef(account: accountID, name: waits.recordName)).flatMap(Self.freeRecord(of:)) != nil,
                  !declined.contains(SyncDeclinedPair(entryID: id, recordName: waits.recordName))
            else { return nil }
            return SyncJoinQuestion(entryID: id, recordName: waits.recordName, fileName: waits.fileName, joinsData: waits.joinsData)
        }
    }

    private func publishQuestions() {
        let questions = currentQuestions()
        guard questions != publishedQuestions else { return }
        publishedQuestions = questions
        questionContinuation.yield(questions)
    }

    // MARK: - The reconcile step

    /// Reconciles one link. Returns the record to send if it has to be sent.
    private func reconcile(_ ref: LinkRef, forPayload: Bool) async throws(Stopped) -> SyncRecord? {
        if link(ref)?.due == .deletionMark {
            if !forPayload { await scheduleSave(ref) }
            return nil
        }
        guard var link = self.link(ref), let id = link.entryID, link.due != .deletion else { return nil }
        // 1. Read the entry from its owner: what the open document saved last, or the stored one.
        // What is not on disk yet does not exist for sync: nothing of it is dated, committed or
        // sent. The store reports the entry once it is written, which marks the link again.
        let found = await companions.syncTarget(id)
        if let found, !found.isWritten { return nil }
        if link.apply != nil, let found {
            finishApply(&link, ref, entry: found.entry)
            await save(link, ref)
        }
        if let stamp = released[id], let deciding = decidingAccount() {
            if deciding == ref.account {
                // Back in its account before the release went through: it stays here.
                await endStamp(of: id, linkedAt: ref)
            } else if deciding == stamp {
                // A takeover stopped between its stamp and the release: it goes on.
                await release(ref, link: link, entry: id, for: stamp)
                return nil
            }
        }

        guard let target = found else {
            try await entryNotFound(id)
            return nil
        }
        let entryDeck = deck(of: target)
        noteTakeable(id, entryDeck)
        let current: SyncedDeck
        switch entryDeck {
        case .deck(let deck): current = deck
        case .blocked(let block):
            held[ref] = .cannotSync(block)
            return nil
        }

        // 2. A record this version cannot read is kept and never overwritten.
        let fetched = Self.fetched(of: link)
        let remote: SyncRecord? = if case .record(let record) = fetched { record } else { nil }
        let unreadable: HoldReason? = if case .unreadable(let reason) = fetched { reason } else { nil }

        // 3. Date the changes, in every state.
        let dates = link.local.map { $0.dates.stamped(from: $0.content, to: current, at: now()) } ?? SyncChangeDates()
        // 4. The local side, with the fingerprint of the base unless this device's PDF changed.
        let pdf = localPDF(of: &link, entry: target.entry, reference: link.base ?? remote)
        let local = SyncRecord(fingerprint: pdf.fingerprint, pdfModified: pdf.modified, content: current, dates: dates)
        let previous = self.link(ref)
        if link.local != local { link.local = local }

        // Nothing fetched is applied, and nothing sent, unless sync is on in this account.
        guard unreadable == nil, isEnabled, ref.account == currentAccountID, accounts[ref.account]?.isFromLaterVersion == false else {
            held[ref] = unreadable
            if link != previous { await save(link, ref) }
            return nil
        }
        if case .deletionMark = fetched {
            try await applyDeletionMark(ref, link: link, entryID: id, target: target, current: current, local: local)
            return nil
        }

        // 5. Without a record on the server yet, the local side is the record.
        guard let remote else {
            held[ref] = nil
            link.due = .send
            if link != previous { await save(link, ref) }
            if !forPayload { await scheduleSave(ref) }
            return local
        }
        let result: SyncMerge.Result
        do {
            result = try SyncMerge.merge(base: link.base, local: local, remote: remote, joiningNotes: join)
        } catch {
            held[ref] = .cannotMerge(page: Self.page(of: error))
            if link != previous { await save(link, ref) }
            return nil
        }
        held[ref] = nil

        // 6. Apply and commit in this order. The new base is the fetched record, not the result:
        // the result becomes the base only when the server confirms it.
        let base = carriesDrawings ? remote : remote.withoutDrawings()
        if result.needsApply {
            link.apply = SyncLink.Apply(base: base, local: result.local, expected: current)
            await save(link, ref)
            try await pass(.applyNoted)
            guard await write(result.local.content, toEntry: id, expected: current, owner: target.owner, change: .newContent) else {
                // Changed meanwhile: its write or release marks the link again.
                link.apply = nil
                await save(link, ref)
                return nil
            }
            // Taken but not on disk: the apply stays noted until it is, or a launch rolls it back.
            guard await companions.isWritten(id) else {
                takenApplies.insert(ref)
                return nil
            }
            try await pass(.entryWritten)
            link.apply = nil
        }
        link.base = base
        link.local = result.local
        if !result.needsSend {
            // The record already holds what this device's PDF says.
            link.syncedOwnPDF = link.ownPDF ?? link.syncedOwnPDF
        }

        // 7. Mark a send, unless only small or deferred things differ.
        let needsSend = result.needsSend && !Self.isDeferrable(result.record, remote: remote, isFingerprintDue: link.isFingerprintDue)
        link.due = needsSend ? .send : nil
        if link != previous { await save(link, ref) }
        if result.needsApply { try await pass(.committed) }
        if needsSend, !forPayload { await scheduleSave(ref) }
        return needsSend ? result.record : nil
    }

    /// At most this many sent records wait for a confirmation; older ones are forgotten.
    static let unconfirmedLimit = 8

    /// The base after the server confirmed `confirmed`: the send as this device keeps it, which
    /// lost its drawings if Save drawings was turned off since. Without that send its drawings
    /// are left out, so they merge as a first merge and are never taken as removed here.
    private func confirmedBase(_ confirmed: SyncRecord, lineage: SyncLineage?, of link: SyncLink) -> SyncRecord {
        if let sent = link.unconfirmed.last(where: { $0.lineage.revision == lineage?.revision })?.record {
            return carriesDrawings ? sent : sent.withoutDrawings()
        }
        return confirmed.withoutDrawings()
    }

    /// A fetched, conflicting or confirmed version whose lineage holds one of this device's
    /// unconfirmed sends descends from it: the newest such send is what both sides have in common,
    /// so it becomes the base, and it and every older send are done. A send that no fetched version
    /// descends from stays unconfirmed and changes nothing (it may still be on its way, or refused).
    private func adoptSentAncestor(_ link: inout SyncLink) {
        guard link.entryID != nil || link.due == .deletionMark, let lineage = link.fetched?.lineage,
              let index = link.unconfirmed.lastIndex(where: { lineage.descends(from: $0.lineage.revision) })
        else { return }
        let sent = link.unconfirmed[index].record
        link.base = carriesDrawings ? sent : sent.withoutDrawings()
        link.unconfirmed.removeFirst(index + 1)
    }

    /// Writes `deck` through the entry's owner, by compare-and-swap against `expected`.
    private func write(
        _ deck: SyncedDeck, toEntry id: UUID, expected: SyncedDeck, owner: (any CompanionEntryOwner)?, change: DocumentCompanion.SyncedChange
    ) async -> Bool {
        if let owner {
            return await owner.applySynced(deck, toEntry: id, expected: expected, includingDrawings: carriesDrawings, change: change)
        }
        // `held`: a document opened meanwhile; its open marks the link again.
        return await companions.applySynced(deck, to: id, expected: expected, includingDrawings: carriesDrawings) == .applied
    }

    /// The fingerprint of the local side (contract at `SyncMerge.merge`): that of `reference` (the
    /// base, or the record before the first merge) unless this device's own PDF changed since its
    /// last sync. Never compared with the record's fingerprint for this.
    private func localPDF(of link: inout SyncLink, entry: CompanionEntry, reference: SyncRecord?) -> SyncPDF {
        guard let reference else {
            return link.ownPDF ?? SyncPDF(
                fingerprint: DeckFingerprint(unreadAt: DeckLocation(fileName: entry.pdf.fileName), pageCount: entry.pdf.pageCount),
                modified: nil as SyncTimestamp?
            )
        }
        let referencePDF = SyncPDF(fingerprint: reference.fingerprint, modified: reference.pdfModified)
        guard let own = link.ownPDF else { return referencePDF }
        if let synced = link.syncedOwnPDF {
            return own.isChanged(from: synced) ? own : referencePDF
        }
        // The first own fingerprint since the link is where changes count from, unless it read
        // a PDF that the record knows by its names only.
        if own.fingerprint.isContentRead, !reference.fingerprint.isContentRead { return own }
        link.syncedOwnPDF = own
        return referencePDF
    }

    /// Whether `record` differs from `remote` only in things that wait for the next real send: a
    /// `lastOpened` less than a day apart, or a fingerprint that is not due yet.
    static func isDeferrable(_ record: SyncRecord, remote: SyncRecord, isFingerprintDue: Bool) -> Bool {
        let gap = abs(record.content.lastOpened.milliseconds - remote.content.lastOpened.milliseconds)
        let content = gap < 24 * 60 * 60 * 1000 ? record.content.with(lastOpened: remote.content.lastOpened) : record.content
        let rest = SyncRecord(
            fingerprint: remote.fingerprint, pdfModified: remote.pdfModified, content: content, dates: record.dates,
            passThrough: record.passThrough
        )
        guard rest == remote else { return false }
        let isFingerprintChanged = record.fingerprint != remote.fingerprint || record.pdfModified != remote.pdfModified
        return !(isFingerprintChanged && isFingerprintDue)
    }

    // MARK: - Transport

    private var currentAccountID: String? { transportStatus?.accountID }

    private var isActive: Bool {
        guard isEnabled, case .available(let id)? = transportStatus, !hasLaterVersionState else { return false }
        return accounts[id]?.isFromLaterVersion == false && accounts[id]?.isRemovedFromICloud == false
    }

    /// A sync state file on this device of a later app version (an account, a link, or the stamps
    /// of entries without a link) pauses sync as a whole: this version cannot read it, so it
    /// cannot know which entries belong to which account, and nothing is decided, sent or asked
    /// (SYNC-08).
    private var hasLaterVersionState: Bool {
        isUnlinkedStateOfLaterVersion
            || accounts.values.contains { $0.isFromLaterVersion || !$0.laterVersionFiles.isEmpty }
    }

    private func scheduleSave(_ ref: LinkRef) async {
        guard isActive, ref.account == currentAccountID else { return }
        await transport.schedule([.save(ref.name)], accountID: ref.account)
    }

    private func scheduleAllPending() async {
        guard isActive, let accountID = currentAccountID else { return }
        let changes = refs(inAccount: accountID).compactMap { ref -> SyncPendingChange? in
            guard let link = self.link(ref) else { return nil }
            switch link.due {
            case .deletion: return .delete(ref.name)
            case .deletionMark, .send: return .save(ref.name)
            case .expiryCheck, nil: return nil
            }
        }
        if !changes.isEmpty {
            await transport.schedule(changes, accountID: accountID)
        }
        if needsFullFetch.remove(accountID) != nil {
            // The state of the account is incomplete: its records come back, those without a
            // link as records without an entry, and are decided as usual.
            await transport.refetchAll(accountID: accountID)
        }
        // Also those past the refetch limit, which count as damaged: once more at each launch and
        // whenever the account becomes available, not after each answer (`.fetched`). A payload
        // that arrives heals the record.
        let notDownloaded = refs(inAccount: accountID).filter { self.link($0)?.fetched?.isNotDownloaded == true }
        if !notDownloaded.isEmpty {
            await transport.refetch(Set(notDownloaded.map(\.name)), accountID: accountID)
        }
    }

    /// How many refetches of a record without its payload are asked for before it counts as
    /// damaged (the note and Sync as New Copy), so it never shows Syncing for good.
    static let notDownloadedRefetchLimit = 3

    /// The link's record is not downloaded yet and is fetched again: within the limit.
    private static func isNotDownloaded(_ link: SyncLink) -> Bool {
        link.fetched?.isNotDownloaded == true && link.missingPayloadFetches <= notDownloadedRefetchLimit
    }

    // MARK: - State access

    private func link(_ ref: LinkRef) -> SyncLink? { accounts[ref.account]?.links[ref.name] }

    private func refs(inAccount accountID: String?) -> [LinkRef] {
        guard let accountID, let account = accounts[accountID], !account.isFromLaterVersion else { return [] }
        return account.links.byName.keys.sorted().map { LinkRef(account: accountID, name: $0) }
    }

    /// The entry as a record holds it, unless it is of a later companion version or holds data a
    /// record cannot hold.
    private func deck(of target: SyncTarget) -> EntryDeck {
        if target.isReadOnly { return .blocked(.laterAppVersion) }
        if let deck = SyncedDeck(target.entry, includingDrawings: carriesDrawings) { return .deck(deck) }
        // A later version wrote the entry, or its notes in a format this one does not sync.
        return .blocked(target.entry.notes.map { $0.format != .rtf } == true ? .laterAppVersion : .unsupportedData)
    }

    /// Notes for `isTakeable` whether the entry could be decided as an entry without a link: it
    /// exists for sync (`deck` is not `nil`) and is not blocked.
    private func noteTakeable(_ id: UUID, _ deck: EntryDeck?) {
        if case .deck? = deck {
            notTakeable.remove(id)
        } else {
            notTakeable.insert(id)
        }
    }

    /// Whether an entry could be decided as an entry without a link (SYNC-08): it exists for sync,
    /// is not of a later companion version, and holds only data a record can hold. The one rule
    /// for what the status offers and what a takeover or Sync as New Copy does: both read it, an
    /// action after `refreshTakeable`. Noted by every reconcile and decision of the entry.
    private func isTakeable(_ id: UUID) -> Bool { !notTakeable.contains(id) }

    /// `isTakeable`, read from the entry as it is now.
    private func refreshTakeable(_ id: UUID) async -> Bool {
        noteTakeable(id, await companions.syncTarget(id).map(deck(of:)))
        return isTakeable(id)
    }

    /// The entry of a link that Sync as New Copy releases (SYNC-08): its record is damaged, it
    /// waits for no deletion mark, and it could be decided anew. The one rule for the status and
    /// the action.
    private func newCopyEntry(of ref: LinkRef) -> UUID? {
        guard held[ref] == .unreadableRecord(isLaterVersion: false), let link = link(ref), let id = link.entryID,
              link.due != .deletionMark, isTakeable(id)
        else { return nil }
        return id
    }

    /// Links of the accounts other than `accountID` that this version can read, with or without an
    /// entry.
    private func otherAccountRefs(than accountID: String) -> [LinkRef] {
        accounts.keys.sorted().filter { $0 != accountID }.flatMap { refs(inAccount: $0) }
    }

    /// Which account an entry belongs to (ADR 0025, "Account changes").
    private enum EntryAccount: Equatable {
        /// Also when it is stamped too: the link wins until the release (`reconcile`).
        case linked(LinkRef)
        /// Released for that account by a takeover, or for an unknown one (`unknownAccount`).
        case stamped(String)
        case noAccount
    }

    private func account(of id: UUID) -> EntryAccount {
        if let ref = ref(ofEntry: id) { return .linked(ref) }
        return released[id].map(EntryAccount.stamped) ?? .noAccount
    }

    /// Whether the entry is one without a link that may be decided in `accountID`.
    private func mayDecide(_ id: UUID, in accountID: String?) -> Bool {
        switch account(of: id) {
        case .linked: false
        case .stamped(let stamp): stamp == accountID
        case .noAccount: true
        }
    }

    /// The link of an entry, in whichever account it is.
    private func ref(ofEntry id: UUID) -> LinkRef? {
        for (accountID, account) in accounts where !account.isFromLaterVersion {
            if let name = account.links.names(ofEntry: id).min() {
                return LinkRef(account: accountID, name: name)
            }
        }
        return nil
    }

    /// The one way the state of an account this version can read changes: in memory and, if it
    /// changed, on disk.
    private func updateAccount(_ accountID: String, _ change: (inout SyncAccountState) -> Void) async {
        guard var account = accounts[accountID], !account.isFromLaterVersion else { return }
        let before = account
        change(&account)
        guard account != before else { return }
        accounts[accountID] = account
        await stateStore.saveAccount(account)
    }

    private func updateEveryAccount(_ change: (inout SyncAccountState) -> Void) async {
        for accountID in accounts.keys.sorted() {
            await updateAccount(accountID, change)
        }
    }

    private func save(_ link: SyncLink, _ ref: LinkRef) async {
        accounts[ref.account]?.links[ref.name] = link
        let isStored = await stateStore.save(link, accountID: ref.account)
        // Linked in the account it was stamped for: the takeover ended. A link of another
        // account never ends a stamp (it wins while it lasts, `reconcile`).
        if isStored, let id = link.entryID, released[id] == ref.account {
            await endStamp(of: id, linkedAt: ref)
        }
    }

    /// Ends the stamp of an entry now linked at `ref`, only once that link is on disk, so the
    /// entry always has one of the two there (ADR 0025): a crash in between leaves both, and the
    /// link wins. Otherwise the stamp stays, and the next save or reconcile of the link ends it.
    private func endStamp(of id: UUID, linkedAt ref: LinkRef) async {
        guard released[id] != nil, link(ref)?.entryID == id, await stateStore.isStored(ref.name, accountID: ref.account) else { return }
        released[id] = nil
        await saveUnlinked()
    }

    private func remove(_ ref: LinkRef) async {
        if link(ref)?.entryID == nil { recordTaken(ref) }
        accounts[ref.account]?.links[ref.name] = nil
        held[ref] = nil
        await stateStore.remove(ref.name, accountID: ref.account)
    }

    // MARK: - Status

    private func currentStatus() -> SyncStatus {
        let state: SyncStatus.State
        let isNotResponding = transportHealth == .notResponding
        if !isEnabled {
            state = .paused(.switchedOff)
        } else if let transportStatus {
            switch transportStatus {
            case .paused(let reason, _):
                switch reason {
                // Known before attempts that fail now, so no longer the cause: while there is no
                // network, the transport reports no other failure.
                case .signedOut, .accountNeedsConfirmation, .restricted, .switchedOff, .noNetwork:
                    state = isNotResponding ? .notResponding : .paused(reason)
                case .storageFull, .unavailable, .needsNewerVersion, .removedFromICloud:
                    state = .paused(reason)
                }
            case .available(let id):
                let links = accounts[id]?.links.byName ?? [:]
                // A record held back waits for something else than a send; one not downloaded
                // waits to be fetched again.
                let waitsToSend = links.contains { name, link in
                    let reason = held[LinkRef(account: id, name: name)]
                    return reason == .notDownloaded
                        || (link.due != nil && link.due != .expiryCheck && reason == nil)
                }
                // A record whose save keeps failing is retried; once that has gone on for a while
                // (`recordsFailing`) the account shows that iCloud does not take it, as for any
                // other failure. Never a note on its entry: nothing for the user to do there.
                let recordsFail = !(failingRecords[id] ?? []).isEmpty
                if accounts[id]?.isFromLaterVersion != false || hasLaterVersionState {
                    state = .paused(.needsNewerVersion)
                } else if accounts[id]?.isRemovedFromICloud == true {
                    state = .paused(.removedFromICloud)
                } else if isNotResponding || recordsFail {
                    state = .notResponding
                } else if decidingAccount() == nil || waitsToSend || hasUnstoredState || !unreadPDFs.isEmpty
                    || transportHealth == .retrying {
                    state = .syncing
                } else {
                    state = .upToDate
                }
            }
        } else {
            // The launch: until the first account status, unless the check does not answer.
            state = isNotResponding ? .notResponding : .syncing
        }
        var otherAccountEntries: [UUID] = []
        var takeableEntries: Set<UUID> = []
        if let current = currentAccountID {
            for ref in otherAccountRefs(than: current) {
                guard let id = link(ref)?.entryID else { continue }
                otherAccountEntries.append(id)
                if isTakeable(id) { takeableEntries.insert(id) }
            }
            for id in releasedEntries(otherThan: current) {
                otherAccountEntries.append(id)
                if isTakeable(id) { takeableEntries.insert(id) }
            }
        }
        let waitingEntries = waiting.filter { id, waits in
            waits.hasSyncedContent && mayDecide(id, in: currentAccountID)
        }.keys
        // Every entry that does not sync like the rest, with its reason (SYNC-08): the iCloud
        // section counts these, Stored Document Data shows a note for each (`SyncEntryNote`).
        var exceptions: [UUID: SyncEntryException] = [:]
        if isActive, let current = currentAccountID {
            for id in waitingEntries { exceptions[id] = .waitingForAnswer }
            for (ref, reason) in held {
                guard let id = link(ref)?.entryID else { continue }
                exceptions[id] = reason.exception(inCurrentAccount: ref.account == current)
            }
            for id in otherAccountEntries where exceptions[id] == nil { exceptions[id] = .otherAccount }
        }
        // Deletions whose entry is gone and that wait: the user was told they reach the other
        // devices, so the iCloud section says that they have not yet, and why.
        var heldDeletions: [SyncDeletionHold: Int] = [:]
        if isActive, let current = currentAccountID {
            for (ref, reason) in held where ref.account == current {
                guard let link = link(ref), link.entryID == nil, link.due == .deletionMark, let hold = reason.deletionHold else { continue }
                heldDeletions[hold, default: 0] += 1
            }
        }
        // Entries whose deletion sends a deletion mark (SET-07): linked to a record that iCloud
        // may hold, in the current account, or in any while no account is signed in (the mark
        // waits for its account, `entryDeleted`).
        var markedOnDeletion: Set<UUID> = []
        for accountID in currentAccountID.map({ [$0] }) ?? accounts.keys.sorted() {
            for ref in refs(inAccount: accountID) {
                guard let link = link(ref), let id = link.entryID, link.mayBeInICloud else { continue }
                markedOnDeletion.insert(id)
            }
        }
        let deciding = decidingAccount()
        var newCopyEntries: Set<UUID> = []
        if let deciding {
            for ref in held.keys where ref.account == deciding {
                if let id = newCopyEntry(of: ref) { newCopyEntries.insert(id) }
            }
        }
        var questionCount = 0
        if let deciding, accounts[deciding]?.declinesOtherAccountEntries == false {
            questionCount = takeableEntries.count
        }
        return SyncStatus(
            state: state, exceptions: exceptions, otherAccountQuestionCount: questionCount,
            accountID: currentAccountID, takeableEntryIDs: takeableEntries, otherAccountEntryIDs: Set(otherAccountEntries),
            newCopyEntryIDs: newCopyEntries, canTakeOver: deciding != nil, heldDeletions: heldDeletions,
            markedOnDeletionEntryIDs: markedOnDeletion
        )
    }

    private func publishStatus() {
        let status = currentStatus()
        guard status != publishedStatus else { return }
        publishedStatus = status
        statusContinuation.yield(status)
    }
}

extension SyncLink {
    /// The account may hold something of it: a version was fetched, or a send may have arrived.
    /// Otherwise it was never sent.
    var mayBeInICloud: Bool { fetched != nil || !unconfirmed.isEmpty }

    /// Without an entry and nothing due: its record may be matched (`freeRecord`,
    /// `isUnreadableFreeRecord`), or it holds nothing (`holdsNothing`).
    var isFree: Bool { entryID == nil && due == nil }
}

extension SyncedDeck {
    /// Whether anything is left after a deletion: a synced setting, a note with text or the
    /// separate flag, or a stroke or background on a page.
    var hasContent: Bool {
        !settings.isEmpty
            || notes.values.contains { !$0.text.isEmpty || $0.isSeparate }
            || drawings?.values.contains { !$0.isEmpty } == true
    }

    /// Whether there is anything to sync: a synced setting, a note or a drawing. `lastOpened` alone
    /// gives an entry no record.
    var hasSyncedContent: Bool {
        !settings.isEmpty || !notes.isEmpty || drawings?.isEmpty == false
    }

    func with(lastOpened: SyncTimestamp) -> SyncedDeck {
        SyncedDeck(settings: settings, notes: notes, drawings: drawings, lastOpened: lastOpened)
    }
}

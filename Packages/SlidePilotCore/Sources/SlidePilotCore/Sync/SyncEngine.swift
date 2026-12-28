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
///
/// The actor carries out, the rules are apart: `SyncMemory` holds what they read and decides
/// (entries without a link, deletions, the status), `SyncLink+Rules.swift` has those of one link,
/// `SyncDeletionPayload` what a deletion sends. This file has the calls of the app and the
/// transport, the queue and the state access; the steps are in `SyncEngine+….swift` (launch,
/// events, entries, reconcile). What is not `private` here is for those files only.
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

    enum Trigger: Sendable {
        case store(CompanionChange)
        case barrier(UUID)
    }

    /// Callers of `waitForStoredChanges()` whose barrier is still in the trigger stream. Resumed when
    /// it is handled, or all at once when the engine stops (the stream is dropped then).
    private var barriers: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// The engine stopped inside a step (`pass`, a test's crash). The only error a step can throw:
    /// it ends the engine for the rest of the run, so the compiler keeps every other error out of
    /// the queue (#464) and it is handled where it arises.
    struct Stopped: Error {}

    // MARK: - Dependencies

    let companions: CompanionStore
    let stateStore: SyncStateStore
    let transport: any SyncTransport
    let join: JoinNotes
    let fingerprints: FingerprintSource
    let now: @Sendable () -> Date
    private let checkpoint: (@Sendable (Checkpoint) async -> Bool)?

    // MARK: - State

    /// What the rules read; everything else here is about carrying them out.
    var memory: SyncMemory

    var isStarted = false
    /// The companion store reports its changes (`waitUntilObserving()`).
    var isObserving = false
    private var observingWaiters: [CheckedContinuation<Void, Never>] = []
    private var isStopped = false
    /// The damaged link files whose hidden entries were stamped at a launch (`load`), stored with
    /// `released`: each stamps once, so an entry created later is not taken for one it hid.
    var stampedDamagedFiles: Set<String> = []
    /// `unlinkedPDFs` changed since the last write, but no stamp: such a change can wait
    /// (`saveReadPDFs`), as a fingerprint that is not on disk is read again.
    var hasUnsavedPDFs = false
    var pdfReader: Task<Void, Never>?
    /// Callers of `waitUntilIdle()` waiting for `pdfReader`.
    var pdfWaiters: [CheckedContinuation<Void, Never>] = []
    /// Open PDFs without stored data whose match is an entry with a lost PDF, or ambiguous with
    /// one (NOTES-12): while they stay so, the document decides and they get no record.
    var lostMatches: Set<UUID> = []
    /// Accounts whose state could not be read in full: every record is fetched again once the
    /// account can sync (`scheduleAllPending`).
    var needsFullFetch: Set<String> = []
    /// Links `endLink` kept because the stamp of their entry could not be written, with that
    /// entry: if the link belongs to another one by then, the end is not for it.
    var deferredEndLinks: [SyncLinkRef: (entry: UUID, stamp: StampAfterLink, record: RecordAfterLink, isEntryGone: Bool)] = [:]
    /// Links whose noted apply (`SyncLink.apply`) the entry took in this run, though it was not on
    /// disk yet: `finishApply` commits it exactly as noted, whatever the user changed since.
    var takenApplies: Set<SyncLinkRef> = []
    private var dirtyLinks = SyncMarks<SyncLinkRef>()
    private var dirtyEntries = SyncMarks<UUID>()

    /// The queue: one reconcile at a time, in the order the triggers came.
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    let triggers: AsyncStream<Trigger>
    let triggerContinuation: AsyncStream<Trigger>.Continuation
    var consumer: Task<Void, Never>?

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
        memory = SyncMemory(isEnabled: isEnabled, carriesDrawings: carriesDrawings)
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

    func endObservingWait() {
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
        await transport.setActive(memory.isEnabled)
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
        let calls = barriers.values
        barriers = [:]
        for continuation in calls { continuation.resume() }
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
            let removed = self.memory.currentAccountID.flatMap { self.memory.accounts[$0] }.map { [$0] }?.filter(\.isRemovedFromICloud) ?? []
            guard self.memory.isEnabled != isEnabled || (isEnabled && !removed.isEmpty) else { return }
            if isEnabled {
                for account in removed {
                    await self.updateAccount(account.accountID) { $0.isRemovedFromICloud = false }
                }
            }
            self.memory.isEnabled = isEnabled
            if isEnabled { self.memory.fetches = [:] }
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
                self.memory.carriesDrawings = false
                await self.removeDrawingsFromState()
                await self.companions.removeAllDrawings()
            } else {
                guard !self.memory.carriesDrawings else { return }
                self.memory.carriesDrawings = true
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
            if case .linked(let ref) = self.memory.account(of: id), var link = self.memory.link(ref) {
                if link.ownPDF != pdf {
                    link.ownPDF = pdf
                    await self.save(link, ref)
                    self.mark(ref)
                    try await self.drain()
                }
                outcome = self.memory.openOutcome(of: id)
                return
            }
            self.noteUnlinked(pdf, for: id)
            self.lostMatches.remove(id)
            let mayDecide = self.memory.decidingAccount() != nil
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
                outcome = self.memory.openOutcome(of: id)
            }
        }
        return outcome
    }

    /// The open questions (SYNC-04).
    public var questions: [SyncJoinQuestion] { memory.currentQuestions() }

    /// The user's answer to a question that still holds: yes links the entry and the record (the
    /// first merge), no keeps them apart for good on this device and decides the entry again.
    public func answer(_ question: SyncJoinQuestion, use: Bool) async {
        await perform { () throws(Stopped) in
            guard self.memory.currentQuestions().contains(question), let accountID = self.memory.currentAccountID else { return }
            let id = question.entryID
            self.memory.waiting[id] = nil
            if use {
                await self.attach(entry: id, toRecord: SyncLinkRef(account: accountID, name: question.recordName))
            } else if self.memory.accounts[accountID] != nil {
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
            guard self.memory.decidingAccount() == accountID else { return }
            isTaken = true
            for ref in self.memory.otherAccountRefs(than: accountID) {
                guard let link = self.memory.link(ref), let id = link.entryID, ids?.contains(id) ?? true,
                      await self.refreshTakeable(id)
                else { continue }
                await self.release(ref, link: link, entry: id, for: accountID)
            }
            // Released for another account earlier and not decided there: stamped anew.
            for id in self.memory.releasedEntries(otherThan: accountID) where ids?.contains(id) ?? true {
                guard await self.refreshTakeable(id) else { continue }
                self.memory.released[id] = accountID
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
            guard self.memory.decidingAccount() == accountID else { return }
            isDone = true
            for ref in self.memory.refs(inAccount: accountID) {
                guard let link = self.memory.link(ref), let id = link.entryID, ids.contains(id) else { continue }
                _ = await self.refreshTakeable(id)
                guard self.memory.newCopyEntry(of: ref) != nil else { continue }
                await self.release(ref, link: link, entry: id, for: accountID)
            }
            try await self.drain()
        }
        return isDone
    }

    /// The answer Not Now to the question whether entries of another iCloud account sync with
    /// the current one (SYNC-08): stored for the current account, which never asks again. The
    /// entries keep working on this device.
    /// `accountID` is the one where the user was asked; nothing is stored if another is current.
    public func declineOtherAccountEntries(in accountID: String) async {
        await perform {
            guard accountID == self.memory.currentAccountID else { return }
            await self.updateAccount(accountID) { $0.declinesOtherAccountEntries = true }
        }
    }

    public func documentDidClose(entry id: UUID) async {
        await perform { () throws(Stopped) in
            guard let ref = self.memory.ref(ofEntry: id) else { return }
            await self.makeFingerprintDue(ref)
            try await self.drain()
        }
    }

    /// Also writes the sync state that could not be written before (each step does).
    public func appDidEnterBackground() async {
        await perform { () throws(Stopped) in
            if self.hasUnsavedPDFs { await self.saveUnlinked() }
            for ref in self.memory.refs(inAccount: self.memory.currentAccountID) {
                await self.makeFingerprintDue(ref)
            }
            try await self.drain()
        }
    }

    public var status: SyncStatus { memory.currentStatus() }

    /// The records of the current account in the sync state, each with its entry on this device.
    func links() -> [String: UUID?] {
        guard let accountID = memory.currentAccountID else { return [:] }
        return (memory.accounts[accountID]?.links.byName ?? [:]).mapValues(\.entryID)
    }

    /// The answers no of the current account (SYNC-04).
    func declinedPairs() -> Set<SyncDeclinedPair> {
        memory.currentAccountID.flatMap { memory.accounts[$0]?.declined } ?? []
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
            guard accountID == self.memory.currentAccountID, self.memory.isActive else { return }
            let ref = SyncLinkRef(account: accountID, name: name)
            guard var link = self.memory.link(ref), link.due == .deletion else { return }
            let decoded = link.fetched?.decoding
            if case .record(let record) = decoded, record.content.isExpired(at: self.now()) {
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
            guard accountID == self.memory.currentAccountID, self.memory.isActive else { return }
            let ref = SyncLinkRef(account: accountID, name: name)
            if self.memory.link(ref)?.due == .deletionMark {
                outgoing = await self.deletionPayload(ref)
                return
            }
            // Built by the same step from the current state, never from a stored snapshot, and
            // only after its content was applied to the entry.
            guard let record = try await self.reconcile(ref, forPayload: true), var link = self.memory.link(ref) else { return }
            let lineage = SyncLineage.replacing(link.fetched?.lineage)
            // What the entry held: a device without drawings passes the record's strokes through
            // in the payload, but they never become its base through this send.
            guard let payload = try? record.encoded(lineage: lineage),
                  let sent = try? SyncSentRecord(record: self.memory.carriesDrawings ? record : record.withoutDrawings(), lineage: lineage)
            else {
                // Nothing goes out and nothing is lost: the link still needs its send, and every
                // later reconcile tries again.
                self.memory.held[ref] = .notEncodable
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
    func perform(_ body: () async throws(Stopped) -> Void) async -> Bool {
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
        memory.hasUnstoredState = !isStateWritten || !areEntriesWritten
        publishStatus()
        publishQuestions()
        return true
    }

    func pass(_ point: Checkpoint) async throws(Stopped) {
        if let checkpoint, await checkpoint(point) {
            throw Stopped()
        }
    }

    func handle(_ trigger: Trigger) async {
        switch trigger {
        case .store(let change):
            await perform { () throws(Stopped) in try await self.handle(change) }
        case .barrier(let id):
            await perform {}
            barriers.removeValue(forKey: id)?.resume()
        }
    }

    func mark(_ ref: SyncLinkRef) { dirtyLinks.insert(ref) }

    func mark(entry id: UUID) {
        if let ref = self.memory.ref(ofEntry: id) {
            mark(ref)
        } else {
            dirtyEntries.insert(id)
        }
    }

    func markEverything() async {
        for account in memory.accounts.keys.sorted() {
            for ref in memory.refs(inAccount: account) { mark(ref) }
        }
        await markUnlinkedEntries()
    }

    /// Every entry without a link is decided again, as a record without an entry arrived,
    /// changed or went away. Cheap: the decisions use kept fingerprints.
    private func markUnlinkedEntries() async {
        for id in await companions.syncEntryIDs().sorted() where memory.ref(ofEntry: id) == nil {
            mark(entry: id)
        }
    }

    /// Reconciles every marked link and entry, including those marked meanwhile.
    func drain() async throws(Stopped) {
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

    // MARK: - Triggers

    func handle(_ change: CompanionChange) async throws(Stopped) {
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

    // MARK: - Questions (SYNC-04)

    private func publishQuestions() {
        let questions = memory.currentQuestions()
        guard questions != publishedQuestions else { return }
        publishedQuestions = questions
        questionContinuation.yield(questions)
    }

    // MARK: - State access

    /// The one way the state of an account this version can read changes: in memory and, if it
    /// changed, on disk.
    func updateAccount(_ accountID: String, _ change: (inout SyncAccountState) -> Void) async {
        guard var account = memory.accounts[accountID], !account.isFromLaterVersion else { return }
        let before = account
        change(&account)
        guard account != before else { return }
        memory.accounts[accountID] = account
        await stateStore.saveAccount(account)
    }

    func updateEveryAccount(_ change: (inout SyncAccountState) -> Void) async {
        for accountID in memory.accounts.keys.sorted() {
            await updateAccount(accountID, change)
        }
    }

    func save(_ link: SyncLink, _ ref: SyncLinkRef) async {
        memory.accounts[ref.account]?.links[ref.name] = link
        let isStored = await stateStore.save(link, accountID: ref.account)
        // Linked in the account it was stamped for: the takeover ended. A link of another
        // account never ends a stamp (it wins while it lasts, `reconcile`).
        if isStored, let id = link.entryID, memory.released[id] == ref.account {
            await endStamp(of: id, linkedAt: ref)
        }
    }

    /// Ends the stamp of an entry now linked at `ref`, only once that link is on disk, so the
    /// entry always has one of the two there (ADR 0025): a crash in between leaves both, and the
    /// link wins. Otherwise the stamp stays, and the next save or reconcile of the link ends it.
    func endStamp(of id: UUID, linkedAt ref: SyncLinkRef) async {
        guard memory.released[id] != nil, memory.link(ref)?.entryID == id, await stateStore.isStored(ref.name, accountID: ref.account) else { return }
        memory.released[id] = nil
        await saveUnlinked()
    }

    func remove(_ ref: SyncLinkRef) async {
        if memory.link(ref)?.entryID == nil { recordTaken(ref) }
        memory.accounts[ref.account]?.links[ref.name] = nil
        memory.held[ref] = nil
        await stateStore.remove(ref.name, accountID: ref.account)
    }

    // MARK: - Status

    private func publishStatus() {
        let status = memory.currentStatus()
        guard status != publishedStatus else { return }
        publishedStatus = status
        statusContinuation.yield(status)
    }
}

import Foundation

/// What the Settings row of iCloud sync shows (SYNC-02, #402).
public struct SyncStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case upToDate
        case syncing
        case paused(SyncPauseReason)
    }

    public var state: State
    /// Entries that were synced with another iCloud account and do not sync with this one.
    public var otherAccountEntryCount: Int
    /// Entries that do not sync now: their record is of a later version or damaged, it cannot be
    /// merged, or the entry holds data a record cannot hold.
    public var heldEntryCount: Int
}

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
    /// Runs while the engine holds its queue: it must not call the engine or wait for anything
    /// that does.
    public typealias FingerprintSource = @Sendable (CompanionEntry) async -> SyncPDF

    /// The two seams of matching (#400 part 2c). Both are called only with readable records.
    struct Linking: Sendable {
        /// The record an entry without a link gets: the name of one of `unlinkedRecords`, or `nil`
        /// for a new record.
        var recordForEntry: @Sendable (_ entry: CompanionEntry, _ unlinkedRecords: [(name: String, record: SyncRecord)]) -> String?
        /// The entry a fetched record without a link gets: one of `unlinkedEntries`, or `nil`.
        var entryForRecord: @Sendable (_ record: SyncRecord, _ unlinkedEntries: [CompanionEntry]) -> UUID?

        static let none = Linking(recordForEntry: { _, _ in nil }, entryForRecord: { _, _ in nil })
    }

    /// Points in the apply where a test can stop the engine as if the app crashed.
    enum Checkpoint: Sendable, Equatable {
        /// (a) The state notes the apply.
        case applyNoted
        /// (b) The entry holds the merged content.
        case entryWritten
        /// (c) The state is committed.
        case committed
    }

    private struct LinkRef: Hashable, Sendable {
        var account: String
        var name: String
    }

    private enum HoldReason: Sendable {
        /// The record is of a later format version or damaged.
        case unreadableRecord
        /// The notes of a page could not be joined.
        case cannotMerge
        /// The entry holds data a record cannot hold, or is of a later companion version.
        case cannotSync
    }

    private enum Trigger: Sendable {
        case store(CompanionChange)
        case barrier(UUID)
    }

    /// Callers of `waitUntilIdle()` whose barrier is still in the trigger stream. Resumed when
    /// it is handled, or all at once when the engine stops (the stream is dropped then).
    private var barriers: [UUID: CheckedContinuation<Void, Never>] = [:]

    private struct Stopped: Error {}

    // MARK: - Dependencies

    private let companions: CompanionStore
    private let stateStore: SyncStateStore
    private let transport: any SyncTransport
    private let join: JoinNotes
    private let fingerprints: FingerprintSource
    private let now: @Sendable () -> Date
    private let linking: Linking
    private let checkpoint: (@Sendable (Checkpoint) async -> Bool)?

    // MARK: - State

    private var accounts: [String: SyncAccountState] = [:]
    private var transportStatus = SyncTransportStatus.paused(.unavailable, accountID: nil)
    private var isEnabled: Bool
    private var carriesDrawings: Bool
    private var isStarted = false
    private var isStopped = false
    /// Fingerprints of entries without a link, for the record they may get.
    private var ownPDFs: [UUID: SyncPDF] = [:]
    private var held: [LinkRef: HoldReason] = [:]
    /// In the order they were marked, so a run can be repeated.
    private var dirtyLinks: [LinkRef] = []
    private var dirtyEntries: [UUID] = []

    /// The queue: one reconcile at a time, in the order the triggers came.
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let triggers: AsyncStream<Trigger>
    private let triggerContinuation: AsyncStream<Trigger>.Continuation
    private var consumer: Task<Void, Never>?

    public nonisolated let statusUpdates: AsyncStream<SyncStatus>
    private let statusContinuation: AsyncStream<SyncStatus>.Continuation
    private var publishedStatus: SyncStatus?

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
            joiningNotes: joiningNotes, fingerprints: fingerprints, now: now, linking: .none, checkpoint: nil
        )
    }

    init(
        companions: CompanionStore, state: SyncStateStore, transport: any SyncTransport, isEnabled: Bool, carriesDrawings: Bool,
        joiningNotes: @escaping JoinNotes, fingerprints: @escaping FingerprintSource, now: @escaping @Sendable () -> Date,
        linking: Linking, checkpoint: (@Sendable (Checkpoint) async -> Bool)?
    ) {
        self.companions = companions
        stateStore = state
        self.transport = transport
        self.isEnabled = isEnabled
        self.carriesDrawings = carriesDrawings
        join = joiningNotes
        self.fingerprints = fingerprints
        self.now = now
        self.linking = linking
        self.checkpoint = checkpoint
        (triggers, triggerContinuation) = AsyncStream.makeStream()
        (statusUpdates, statusContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    // MARK: - Calls of the app

    /// Loads the state, finishes an apply that a crash interrupted, and starts listening to the
    /// companion store and the transport. Call once, before documents open.
    public func start() async {
        await perform { try await self.load() }
        guard !isStopped else { return }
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
        statusContinuation.finish()
        await companions.removeObserver(owner: ObjectIdentifier(self))
        await transport.stop(delegate: self)
    }

    /// The user's switch. Turning it on also ends the pause after the user removed the app's data
    /// from iCloud (`SyncPauseReason.removedFromICloud`): the entries then upload as new records.
    public func setEnabled(_ isEnabled: Bool) async {
        await perform {
            let removed = self.accounts.values.filter(\.isRemovedFromICloud)
            guard self.isEnabled != isEnabled || (isEnabled && !removed.isEmpty) else { return }
            if isEnabled {
                for var account in removed {
                    account.isRemovedFromICloud = false
                    self.accounts[account.accountID]?.isRemovedFromICloud = false
                    await self.stateStore.saveAccount(account)
                }
            }
            self.isEnabled = isEnabled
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
        await perform {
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
    /// when the document closes or the app leaves the foreground.
    public func pdfDidOpen(entry id: UUID, pdf: SyncPDF) async {
        await perform {
            if let ref = self.ref(ofEntry: id), var link = self.link(ref) {
                guard link.ownPDF != pdf else { return }
                link.ownPDF = pdf
                await self.save(link, ref)
                self.mark(ref)
            } else {
                self.ownPDFs[id] = pdf
                self.mark(entry: id)
            }
            try await self.drain()
        }
    }

    public func documentDidClose(entry id: UUID) async {
        await perform {
            guard let ref = self.ref(ofEntry: id) else { return }
            await self.makeFingerprintDue(ref)
            try await self.drain()
        }
    }

    public func appDidEnterBackground() async {
        await perform {
            for ref in self.refs(inAccount: self.currentAccountID) {
                await self.makeFingerprintDue(ref)
            }
            try await self.drain()
        }
    }

    public var status: SyncStatus { currentStatus() }

    /// Returns once every change the companion store reported so far is handled.
    public func waitUntilIdle() async {
        guard !isStopped else { return }
        let id = UUID()
        await withCheckedContinuation { continuation in
            barriers[id] = continuation
            triggerContinuation.yield(.barrier(id))
        }
    }

    // MARK: - Calls of the transport

    public func transport(didReport event: SyncTransportEvent) async throws {
        guard await perform({ try await self.handle(event) }) else { throw SyncEngineStopped() }
    }

    /// Rule 4 of ADR 0025, Deleting, checked again when the deletion goes out: the record as
    /// fetched now must still be expired. Otherwise, or for a mark, an unreadable or a missing
    /// record, nothing is deleted.
    public func transport(shouldDeleteRecord name: String, accountID: String) async throws -> Bool {
        var shouldDelete = false
        let isHandled = await perform {
            guard accountID == self.currentAccountID, self.isActive else { return }
            let ref = LinkRef(account: accountID, name: name)
            guard var link = self.link(ref), link.needsDeletion else { return }
            let decoded = link.fetched.map { SyncRecord.decode($0.payload) }
            if case .record(let record) = decoded, Self.isExpired(record, at: self.now()) {
                shouldDelete = true
                return
            }
            if case .deletionMark = decoded {
                await self.remove(ref)
                return
            }
            link.needsDeletion = false
            await self.save(link, ref)
        }
        guard isHandled else { throw SyncEngineStopped() }
        return shouldDelete
    }

    public func transport(payloadForRecord name: String, accountID: String) async throws -> SyncOutgoingRecord? {
        var outgoing: SyncOutgoingRecord?
        let isHandled = await perform {
            guard accountID == self.currentAccountID, self.isActive else { return }
            let ref = LinkRef(account: accountID, name: name)
            if self.link(ref)?.needsDeletionMark == true {
                outgoing = await self.deletionPayload(ref)
                return
            }
            // Built by the same step from the current state, never from a stored snapshot, and
            // only after its content was applied to the entry.
            guard let record = try await self.reconcile(ref, forPayload: true), var link = self.link(ref) else { return }
            let lineage = SyncLineage.replacing(link.fetched.flatMap { SyncRecord.lineage(of: $0.payload) })
            guard let payload = try? record.encoded(lineage: lineage) else { return }
            link.sentOwnPDF = link.ownPDF
            // What the entry held: a device without drawings passes the record's strokes through
            // in the payload, but they never become its base through this send.
            let sent = SyncSentRecord(record: self.carriesDrawings ? record : record.withoutDrawings(), lineage: lineage)
            link.unconfirmed = Array((link.unconfirmed + [sent]).suffix(Self.unconfirmedLimit))
            await self.save(link, ref)
            outgoing = SyncOutgoingRecord(name: name, payload: payload, changeTag: link.fetched?.changeTag)
        }
        guard isHandled else { throw SyncEngineStopped() }
        return outgoing
    }

    // MARK: - The queue

    /// Runs `body` alone on the queue. A stop (a test's crash) leaves the state as it is.
    /// Returns `false` if the engine stopped before or during `body`.
    @discardableResult
    private func perform(_ body: () async throws -> Void) async -> Bool {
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
        do {
            try await body()
        } catch {
            await halt()
            return false
        }
        publishStatus()
        return true
    }

    private func pass(_ point: Checkpoint) async throws {
        if let checkpoint, await checkpoint(point) {
            throw Stopped()
        }
    }

    private func handle(_ trigger: Trigger) async {
        switch trigger {
        case .store(let change):
            await perform { try await self.handle(change) }
        case .barrier(let id):
            await perform {}
            barriers.removeValue(forKey: id)?.resume()
        }
    }

    private func mark(_ ref: LinkRef) {
        if !dirtyLinks.contains(ref) { dirtyLinks.append(ref) }
    }

    private func mark(entry id: UUID) {
        if let ref = self.ref(ofEntry: id) {
            mark(ref)
        } else if !dirtyEntries.contains(id) {
            dirtyEntries.append(id)
        }
    }

    private func markEverything() async {
        for account in accounts.keys.sorted() {
            for ref in refs(inAccount: account) { mark(ref) }
        }
        for entry in await companions.entries().sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            mark(entry: entry.id)
        }
    }

    /// Reconciles every marked link and entry, including those marked meanwhile.
    private func drain() async throws {
        while true {
            if !dirtyLinks.isEmpty {
                _ = try await reconcile(dirtyLinks.removeFirst(), forPayload: false)
            } else if !dirtyEntries.isEmpty {
                try await considerUnlinked(dirtyEntries.removeFirst())
            } else {
                return
            }
        }
    }

    // MARK: - Launch

    private func load() async throws {
        guard !isStarted else { return }
        isStarted = true
        for account in await stateStore.loadAccounts() {
            accounts[account.accountID] = account
        }
        if !carriesDrawings {
            await removeDrawingsFromState()
        }
        let continuation = triggerContinuation
        await companions.setObserver({ change in continuation.yield(.store(change)) }, owner: ObjectIdentifier(self))
        let triggers = triggers
        consumer = Task { [weak self] in
            for await trigger in triggers {
                guard let self else { return }
                await self.handle(trigger)
            }
        }
        let entryIDs = Set(await companions.entries().map(\.id))
        for account in accounts.keys.sorted() {
            for ref in refs(inAccount: account) {
                guard var link = self.link(ref) else { continue }
                if link.apply != nil {
                    await recoverApply(&link)
                    await save(link, ref)
                }
                // Missing without a deletion notice: never a deletion, the record only loses its link.
                if let id = link.entryID, !entryIDs.contains(id) {
                    link.unlink()
                    await save(link, ref)
                }
                // A mark that was applied before a crash: nothing left to do with it.
                if link.entryID == nil, !link.needsDeletionMark, let fetched = link.fetched,
                   case .deletionMark = SyncRecord.decode(fetched.payload) {
                    await remove(ref)
                }
            }
        }
        await markEverything()
        try await drain()
    }

    /// After a crash between noting an apply and committing it: a unit that the apply changes
    /// tells whether the entry was written.
    private func recoverApply(_ link: inout SyncLink) async {
        guard let apply = link.apply else { return }
        link.apply = nil
        guard let id = link.entryID, let target = await companions.syncTarget(id),
              let content = SyncedDeck(target.entry, includingDrawings: apply.local.content.drawings != nil)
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

    private func removeDrawingsFromState() async {
        for (accountID, account) in accounts where !account.isFromLaterVersion {
            for (name, link) in account.links {
                var stripped = link
                stripped.removeDrawings()
                guard stripped != link else { continue }
                await save(stripped, LinkRef(account: accountID, name: name))
            }
        }
    }

    // MARK: - Triggers

    private func handle(_ change: CompanionChange) async throws {
        switch change {
        case .written(let id), .released(let id):
            mark(entry: id)
        case .deleted(let id, let cause):
            try await entryDeleted(id, cause: cause)
        }
        try await drain()
    }

    private func handle(_ event: SyncTransportEvent) async throws {
        switch event {
        case .status(let status):
            transportStatus = status
            if let id = status.accountID, accounts[id] == nil {
                let account = SyncAccountState(accountID: id)
                accounts[id] = account
                await stateStore.saveAccount(account)
            }
            await markEverything()
            await scheduleAllPending()

        case .fetched(let changed, let deleted, let accountID):
            guard accountID == currentAccountID, let isRemoved = accounts[accountID]?.isRemovedFromICloud else { return }
            // While paused after a removal from iCloud, records that other devices upload again are
            // only kept, with no entry, so they can be linked once sync is on again (the transport
            // does not fetch them a second time).
            var unlinkedEntries: [CompanionEntry]?
            for record in changed {
                let ref = LinkRef(account: accountID, name: record.name)
                let isMark = if case .deletionMark = SyncRecord.decode(record.payload) { true } else { false }
                if isRemoved {
                    if isMark { await remove(ref) } else { await save(SyncLink(name: record.name, fetched: record), ref) }
                    continue
                }
                if var link = self.link(ref) {
                    if isMark, link.entryID == nil {
                        // Nothing on this device to delete; the mark stays in iCloud.
                        await remove(ref)
                        continue
                    }
                    link.fetched = record
                    adoptSentAncestor(&link)
                    // A pending expiry deletion of a record that got content or was opened stops
                    // here already, not only when the transport asks (rule 4).
                    if link.needsDeletion, case .record(let fetched) = SyncRecord.decode(record.payload),
                       !Self.isExpired(fetched, at: now()) {
                        link.needsDeletion = false
                    }
                    await save(link, ref)
                    mark(ref)
                    continue
                }
                // A mark of a record this device never linked deletes nothing here.
                guard !isMark else { continue }
                var link = SyncLink(name: record.name, fetched: record)
                if case .record(let decoded) = SyncRecord.decode(record.payload) {
                    if unlinkedEntries == nil { unlinkedEntries = await entriesWithoutLink() }
                    if let id = linking.entryForRecord(decoded, unlinkedEntries ?? []), unlinkedEntries?.contains(where: { $0.id == id }) == true {
                        link.entryID = id
                        link.ownPDF = ownPDFs.removeValue(forKey: id)
                        unlinkedEntries?.removeAll { $0.id == id }
                    }
                }
                await save(link, ref)
                if link.entryID != nil { mark(ref) }
            }
            for name in deleted {
                if isRemoved {
                    await remove(LinkRef(account: accountID, name: name))
                } else {
                    await recordDisappeared(LinkRef(account: accountID, name: name))
                }
            }

        case .fetchFinished(let accountID):
            guard accountID == currentAccountID, var account = accounts[accountID], !account.isRemovedFromICloud else { return }
            if !account.hasFetched {
                account.hasFetched = true
                accounts[accountID] = account
                await stateStore.saveAccount(account)
            }
            await checkExpiredRecords(in: accountID)
            await markEverything()

        case .saved(let records, let accountID):
            for record in records {
                let ref = LinkRef(account: accountID, name: record.name)
                guard var link = self.link(ref) else { continue }
                if link.needsDeletionMark {
                    let decoded = SyncRecord.decode(record.payload)
                    if case .deletionMark = decoded {
                        // The mark is in iCloud: this device is done with the record.
                        await remove(ref)
                        continue
                    }
                    guard case .record(let confirmed) = decoded, confirmed == link.local else {
                        // A send from before the deletion: this device knows it, so it is the base
                        // of what the deletion removes; the mark is still to go.
                        if case .record(let sent) = decoded {
                            link.base = confirmedBase(sent, payload: record.payload, of: link)
                        }
                        link.fetched = record
                        link.unconfirmed = []
                        await save(link, ref)
                        mark(ref)
                        continue
                    }
                    // What iCloud held beyond what this device deleted stays, without an entry here.
                    link.needsDeletionMark = false
                    link.base = nil
                    link.local = nil
                }
                link.fetched = record
                // What the server confirmed is what this device has in common with it now; sends
                // made after it stay unconfirmed.
                if case .record(let confirmed) = SyncRecord.decode(record.payload), link.entryID != nil {
                    link.base = confirmedBase(confirmed, payload: record.payload, of: link)
                    link.syncedOwnPDF = link.sentOwnPDF ?? link.syncedOwnPDF
                    link.isFingerprintDue = false
                }
                link.sentOwnPDF = nil
                if let revision = SyncRecord.lineage(of: record.payload)?.revision,
                   let index = link.unconfirmed.lastIndex(where: { $0.lineage.revision == revision }) {
                    link.unconfirmed.removeFirst(index + 1)
                } else {
                    link.unconfirmed = []
                }
                link.needsSend = false
                await save(link, ref)
                mark(ref)
            }

        case .saveConflicts(let records, let accountID):
            for record in records {
                let ref = LinkRef(account: accountID, name: record.name)
                guard var link = self.link(ref) else { continue }
                link.fetched = record
                link.sentOwnPDF = nil
                adoptSentAncestor(&link)
                await save(link, ref)
                mark(ref)
            }

        case .savedRecordsMissing(let names, let accountID):
            for name in names {
                await recordDisappeared(LinkRef(account: accountID, name: name))
            }

        case .removedFromICloud(let accountID):
            // Nothing on the device changes; the entries upload again once the app turns sync on.
            guard var account = accounts[accountID], !account.isFromLaterVersion else { return }
            for ref in refs(inAccount: accountID) { await remove(ref) }
            account = accounts[accountID] ?? account
            account.isRemovedFromICloud = true
            // Entries wait for the first full fetch again, so records another device uploads
            // first can be linked instead of uploaded twice.
            account.hasFetched = false
            accounts[accountID] = account
            await stateStore.saveAccount(account)

        case .encryptedDataReset(let accountID):
            guard var account = accounts[accountID], !account.isFromLaterVersion else { return }
            for ref in refs(inAccount: accountID) { await remove(ref) }
            account = accounts[accountID] ?? account
            account.hasFetched = false
            accounts[accountID] = account
            await stateStore.saveAccount(account)
            await markEverything()

        case .deleted(let names, let accountID):
            for name in names {
                let ref = LinkRef(account: accountID, name: name)
                guard let link = self.link(ref), link.needsDeletion else { continue }
                await remove(ref)
            }
        }
        try await drain()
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
    private func entryDeleted(_ id: UUID, cause: CompanionDeletionCause) async throws {
        ownPDFs[id] = nil
        guard cause != .sync, let ref = self.ref(ofEntry: id), var link = self.link(ref) else { return }
        held[ref] = nil
        switch cause {
        case .user where isEnabled:
            guard link.fetched != nil || !link.unconfirmed.isEmpty else {
                // Never sent: iCloud holds nothing of it.
                await remove(ref)
                return
            }
            // A deletion mark goes up; only another device's deletion mark deletes there (SET-07).
            link.unlinkForDeletionMark()
            await save(link, ref)
            await scheduleSave(ref)
        case .expired:
            // The record is deleted only if it expired too after the next fetch (SET-03).
            link.unlink()
            link.needsExpiryCheck = true
            await save(link, ref)
        case .user, .replaced, .sync:
            // With the switch off, after a take-over or for any other reason the entry is gone:
            // the record stays in iCloud and only loses its link.
            link.unlink()
            await save(link, ref)
        }
    }

    /// After a fetch: an expired entry's record is deleted plainly if it expired as well. Never a
    /// mark, so no other device deletes anything because of it.
    private func checkExpiredRecords(in accountID: String) async {
        let date = now()
        var deletions: [SyncPendingChange] = []
        for ref in refs(inAccount: accountID) {
            guard var link = self.link(ref), link.needsExpiryCheck else { continue }
            link.needsExpiryCheck = false
            if let fetched = link.fetched, case .record(let record) = SyncRecord.decode(fetched.payload),
               Self.isExpired(record, at: date) {
                link.needsDeletion = true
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
        guard link.entryID != nil, !link.needsDeletionMark, !link.needsDeletion else {
            await remove(ref)
            return
        }
        link.fetched = nil
        link.base = nil
        link.unconfirmed = []
        link.apply = nil
        await save(link, ref)
        mark(ref)
    }

    /// The empty side of a deletion: no content and no change dates, so it never wins over a
    /// change it did not know. Without drawings on a device that does not carry them, so such a
    /// device never deletes drawings.
    private func deletedSide(like record: SyncRecord) -> SyncRecord {
        SyncRecord(
            fingerprint: record.fingerprint, pdfModified: record.pdfModified,
            content: SyncedDeck(drawings: carriesDrawings ? [:] : nil, lastOpened: record.content.lastOpened), dates: SyncChangeDates()
        )
    }

    /// What goes up for an entry the user deleted: the mark, or what iCloud holds that this device
    /// never saw (`merge(base, empty, fetched)`), which then stays without an entry here. `nil` if
    /// nothing needs to go up.
    private func deletionPayload(_ ref: LinkRef) async -> SyncOutgoingRecord? {
        guard var link = self.link(ref) else { return nil }
        let markPayload = try? SyncRecord.deletionMark(
            deletedAt: SyncTimestamp(now()),
            lineage: SyncLineage.replacing(link.fetched.flatMap { SyncRecord.lineage(of: $0.payload) })
        )
        let remote: SyncRecord
        switch link.fetched.map({ SyncRecord.decode($0.payload) }) {
        case nil:
            // Sent but never confirmed: the mark; if the server holds a version, it refuses the
            // save and the deletion is computed again with that one.
            return markPayload.map { SyncOutgoingRecord(name: ref.name, payload: $0, changeTag: nil) }
        case .deletionMark:
            await remove(ref)
            return nil
        case .laterVersion, .damaged:
            // Never overwritten; waits for a readable version.
            held[ref] = .unreadableRecord
            return nil
        case .record(let record):
            remote = record
        }
        held[ref] = nil
        let changeTag = link.fetched?.changeTag
        if remote == link.local {
            // What this device sent for the deletion is in iCloud (its confirmation was lost).
            link.needsDeletionMark = false
            link.base = nil
            link.local = nil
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
                link.needsDeletionMark = false
                link.local = nil
                await save(link, ref)
            } else {
                held[ref] = .cannotMerge
            }
            return nil
        }
        if result.record == remote {
            // iCloud holds only what this device never saw (also: what it sent for this deletion).
            link.needsDeletionMark = false
            link.base = nil
            link.local = nil
            link.unconfirmed = []
            await save(link, ref)
            return nil
        }
        if !result.record.content.hasContent {
            return markPayload.map { SyncOutgoingRecord(name: ref.name, payload: $0, changeTag: changeTag) }
        }
        let lineage = SyncLineage.replacing(link.fetched.flatMap { SyncRecord.lineage(of: $0.payload) })
        guard let payload = try? result.record.encoded(lineage: lineage) else { return nil }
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
    ) async throws {
        let empty = deletedSide(like: local)
        let result: SyncRecord
        do {
            result = try SyncMerge.merge(base: link.base, local: local, remote: empty, joiningNotes: join).local
        } catch {
            held[ref] = .cannotMerge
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
            ownPDFs[id] = nil
            await remove(ref)
            return
        }
        if result.content != current {
            guard await write(result.content, toEntry: id, expected: current, owner: target.owner) else { return }
        }
        try await pass(.entryWritten)
        await remove(ref)
        mark(entry: id)
    }

    // MARK: - Entries without a link

    private func considerUnlinked(_ id: UUID) async throws {
        guard ref(ofEntry: id) == nil, let accountID = currentAccountID, isActive, accounts[accountID]?.hasFetched == true,
              let target = await companions.syncTarget(id), !target.isReadOnly,
              let deck = SyncedDeck(target.entry, includingDrawings: carriesDrawings)
        else { return }
        let candidates = refs(inAccount: accountID).compactMap { ref -> (name: String, record: SyncRecord)? in
            guard let link = self.link(ref), link.entryID == nil, !link.needsDeletion, !link.needsExpiryCheck, !link.needsDeletionMark,
                  let fetched = link.fetched, case .record(let record) = SyncRecord.decode(fetched.payload)
            else { return nil }
            return (ref.name, record)
        }
        if let name = linking.recordForEntry(target.entry, candidates), candidates.contains(where: { $0.name == name }) {
            let ref = LinkRef(account: accountID, name: name)
            guard var link = self.link(ref) else { return }
            link.entryID = id
            link.ownPDF = ownPDFs.removeValue(forKey: id)
            await save(link, ref)
            mark(ref)
            return
        }
        // A new record only for synced content; an empty entry may still get one later.
        guard deck.hasSyncedContent else { return }
        let pdf: SyncPDF
        if let own = ownPDFs[id] {
            pdf = own
        } else {
            pdf = await fingerprints(target.entry)
        }
        guard ref(ofEntry: id) == nil else { return }
        let ref = LinkRef(account: accountID, name: UUID().uuidString)
        var link = SyncLink(name: ref.name, entryID: id)
        link.ownPDF = pdf
        ownPDFs[id] = nil
        await save(link, ref)
        mark(ref)
    }

    private func entriesWithoutLink() async -> [CompanionEntry] {
        await companions.entries().filter { ref(ofEntry: $0.id) == nil }.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    // MARK: - The reconcile step

    /// Reconciles one link. Returns the record to send if it has to be sent.
    private func reconcile(_ ref: LinkRef, forPayload: Bool) async throws -> SyncRecord? {
        if link(ref)?.needsDeletionMark == true {
            if !forPayload { await scheduleSave(ref) }
            return nil
        }
        guard var link = self.link(ref), let id = link.entryID, link.apply == nil, !link.needsDeletion
        else { return nil }

        // 2. Read the entry from its owner: what the open document saved last, or the stored one.
        guard let target = await companions.syncTarget(id) else {
            if let cause = await companions.deletionCause(of: id) {
                // The notice is still on its way; handle it now so it is not lost.
                try await entryDeleted(id, cause: cause)
            } else {
                link.unlink()
                await save(link, ref)
            }
            return nil
        }
        guard !target.isReadOnly, let current = SyncedDeck(target.entry, includingDrawings: carriesDrawings) else {
            held[ref] = .cannotSync
            return nil
        }

        // 1. A record this version cannot read is kept and never overwritten.
        var remote: SyncRecord?
        var (isUnreadable, isDeletionMark) = (false, false)
        if let fetched = link.fetched {
            switch SyncRecord.decode(fetched.payload) {
            case .record(let record): remote = record
            case .deletionMark: isDeletionMark = true
            case .laterVersion, .damaged: isUnreadable = true
            }
        }

        // 3. Date the changes, in every state.
        let dates = link.local.map { $0.dates.stamped(from: $0.content, to: current, at: now()) } ?? SyncChangeDates()
        // 4. The local side, with the fingerprint of the base unless this device's PDF changed.
        let pdf = localPDF(of: &link, entry: target.entry, reference: link.base ?? remote)
        let local = SyncRecord(fingerprint: pdf.fingerprint, pdfModified: pdf.modified, content: current, dates: dates)
        let previous = self.link(ref)
        if link.local != local { link.local = local }

        guard !isUnreadable, ref.account == currentAccountID, accounts[ref.account]?.isFromLaterVersion == false else {
            held[ref] = isUnreadable ? .unreadableRecord : nil
            if link != previous { await save(link, ref) }
            return nil
        }
        if isDeletionMark {
            try await applyDeletionMark(ref, link: link, entryID: id, target: target, current: current, local: local)
            return nil
        }

        // 5. Without a record on the server yet, the local side is the record.
        guard let remote else {
            held[ref] = nil
            link.needsSend = true
            if link != previous { await save(link, ref) }
            if !forPayload { await scheduleSave(ref) }
            return local
        }
        let result: SyncMerge.Result
        do {
            result = try SyncMerge.merge(base: link.base, local: local, remote: remote, joiningNotes: join)
        } catch {
            held[ref] = .cannotMerge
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
            guard await write(result.local.content, toEntry: id, expected: current, owner: target.owner) else {
                // Changed meanwhile: its write or release marks the link again.
                link.apply = nil
                await save(link, ref)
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
        link.needsSend = needsSend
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
    private func confirmedBase(_ confirmed: SyncRecord, payload: Data, of link: SyncLink) -> SyncRecord {
        let revision = SyncRecord.lineage(of: payload)?.revision
        if let sent = link.unconfirmed.last(where: { $0.lineage.revision == revision }) {
            return carriesDrawings ? sent.record : sent.record.withoutDrawings()
        }
        return confirmed.withoutDrawings()
    }

    /// A fetched, conflicting or confirmed version whose lineage holds one of this device's
    /// unconfirmed sends descends from it: the newest such send is what both sides have in common,
    /// so it becomes the base, and it and every older send are done. A send that no fetched version
    /// descends from stays unconfirmed and changes nothing (it may still be on its way, or refused).
    private func adoptSentAncestor(_ link: inout SyncLink) {
        guard link.entryID != nil || link.needsDeletionMark, let fetched = link.fetched,
              let lineage = SyncRecord.lineage(of: fetched.payload),
              let index = link.unconfirmed.lastIndex(where: { lineage.descends(from: $0.lineage.revision) })
        else { return }
        let sent = link.unconfirmed[index].record
        link.base = carriesDrawings ? sent : sent.withoutDrawings()
        link.unconfirmed.removeFirst(index + 1)
    }

    /// Writes `deck` through the entry's owner, by compare-and-swap against `expected`.
    private func write(_ deck: SyncedDeck, toEntry id: UUID, expected: SyncedDeck, owner: (any CompanionEntryOwner)?) async -> Bool {
        if let owner {
            return await owner.applySynced(deck, toEntry: id, expected: expected, includingDrawings: carriesDrawings)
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
        let rest = SyncRecord(fingerprint: remote.fingerprint, pdfModified: remote.pdfModified, content: content, dates: record.dates)
        guard rest == remote else { return false }
        let isFingerprintChanged = record.fingerprint != remote.fingerprint || record.pdfModified != remote.pdfModified
        return !(isFingerprintChanged && isFingerprintDue)
    }

    // MARK: - Transport

    private var currentAccountID: String? { transportStatus.accountID }

    private var isActive: Bool {
        guard isEnabled, case .available(let id) = transportStatus else { return false }
        return accounts[id]?.isFromLaterVersion == false && accounts[id]?.isRemovedFromICloud == false
    }

    private func scheduleSave(_ ref: LinkRef) async {
        guard isActive, ref.account == currentAccountID else { return }
        await transport.schedule([.save(ref.name)], accountID: ref.account)
    }

    private func scheduleAllPending() async {
        guard isActive, let accountID = currentAccountID else { return }
        let changes = refs(inAccount: accountID).compactMap { ref -> SyncPendingChange? in
            guard let link = self.link(ref) else { return nil }
            if link.needsDeletion { return .delete(ref.name) }
            if link.needsDeletionMark { return .save(ref.name) }
            return link.needsSend ? .save(ref.name) : nil
        }
        if !changes.isEmpty {
            await transport.schedule(changes, accountID: accountID)
        }
    }

    // MARK: - State access

    private func link(_ ref: LinkRef) -> SyncLink? { accounts[ref.account]?.links[ref.name] }

    private func refs(inAccount accountID: String?) -> [LinkRef] {
        guard let accountID, let account = accounts[accountID], !account.isFromLaterVersion else { return [] }
        return account.links.keys.sorted().map { LinkRef(account: accountID, name: $0) }
    }

    /// The link of an entry, in whichever account it is.
    private func ref(ofEntry id: UUID) -> LinkRef? {
        for (accountID, account) in accounts where !account.isFromLaterVersion {
            if let link = account.links.values.first(where: { $0.entryID == id }) {
                return LinkRef(account: accountID, name: link.name)
            }
        }
        return nil
    }

    private func save(_ link: SyncLink, _ ref: LinkRef) async {
        accounts[ref.account]?.links[ref.name] = link
        await stateStore.save(link, accountID: ref.account)
    }

    private func remove(_ ref: LinkRef) async {
        accounts[ref.account]?.links[ref.name] = nil
        held[ref] = nil
        await stateStore.remove(ref.name, accountID: ref.account)
    }

    // MARK: - Status

    private func currentStatus() -> SyncStatus {
        let state: SyncStatus.State
        if !isEnabled {
            state = .paused(.switchedOff)
        } else {
            switch transportStatus {
            case .paused(let reason, _):
                state = .paused(reason)
            case .available(let id):
                if accounts[id]?.isFromLaterVersion != false {
                    state = .paused(.needsNewerVersion)
                } else if accounts[id]?.isRemovedFromICloud == true {
                    state = .paused(.removedFromICloud)
                } else if accounts[id]?.hasFetched != true
                    || accounts[id]?.links.contains(where: { name, link in
                        (link.needsSend || link.needsDeletion || link.needsDeletionMark) && held[LinkRef(account: id, name: name)] == nil
                    }) == true {
                    state = .syncing
                } else {
                    state = .upToDate
                }
            }
        }
        var otherAccountEntries = 0
        if let current = currentAccountID {
            for (id, account) in accounts where id != current {
                otherAccountEntries += account.links.values.count(where: { $0.entryID != nil })
            }
        }
        return SyncStatus(state: state, otherAccountEntryCount: otherAccountEntries, heldEntryCount: held.count)
    }

    private func publishStatus() {
        let status = currentStatus()
        guard status != publishedStatus else { return }
        publishedStatus = status
        statusContinuation.yield(status)
    }
}

extension SyncedDeck {
    /// Whether anything is left after a deletion: a deck setting, a note with text or the
    /// separate flag, or a stroke or background on a page.
    var hasContent: Bool {
        notesMode != nil || notesPosition != nil || groupsBuildSteps != nil
            || notes.values.contains { !$0.text.isEmpty || $0.isSeparate }
            || drawings?.values.contains { !$0.isEmpty } == true
    }

    /// Whether there is anything to sync: a deck setting, a note or a drawing. `lastOpened` alone
    /// gives an entry no record.
    var hasSyncedContent: Bool {
        notesMode != nil || notesPosition != nil || groupsBuildSteps != nil || !notes.isEmpty || drawings?.isEmpty == false
    }

    func with(lastOpened: SyncTimestamp) -> SyncedDeck {
        SyncedDeck(
            notesMode: notesMode, notesPosition: notesPosition, groupsBuildSteps: groupsBuildSteps, notes: notes, drawings: drawings,
            lastOpened: lastOpened
        )
    }
}

/// Tells after a crash whether an apply reached the entry, by the units it changes.
enum SyncApplyCheck {
    enum State: Equatable {
        case applied
        case notApplied
        /// Some units have neither value: the entry changed after the apply.
        case unknown
    }

    static func state(of content: SyncedDeck, expected: SyncedDeck, applied: SyncedDeck) -> State {
        let units = changedUnits(expected, applied)
        if units.allSatisfy({ !$0.differs(content, applied) }) { return .applied }
        if units.allSatisfy({ !$0.differs(content, expected) }) { return .notApplied }
        return .unknown
    }

    private enum Unit {
        case notesMode, notesPosition, groupsBuildSteps, lastOpened
        case notes(Int)
        case drawing(Int)

        func differs(_ first: SyncedDeck, _ second: SyncedDeck) -> Bool {
            switch self {
            case .notesMode: first.notesMode != second.notesMode
            case .notesPosition: first.notesPosition != second.notesPosition
            case .groupsBuildSteps: first.groupsBuildSteps != second.groupsBuildSteps
            case .lastOpened: first.lastOpened != second.lastOpened
            case .notes(let page): first.notes[page] != second.notes[page]
            case .drawing(let page): first.drawings?[page] != second.drawings?[page]
            }
        }
    }

    private static func changedUnits(_ expected: SyncedDeck, _ applied: SyncedDeck) -> [Unit] {
        var units: [Unit] = [.notesMode, .notesPosition, .groupsBuildSteps, .lastOpened]
        units += Set(expected.notes.keys).union(applied.notes.keys).sorted().map(Unit.notes)
        if let new = applied.drawings, let old = expected.drawings {
            units += Set(old.keys).union(new.keys).sorted().map(Unit.drawing)
        }
        return units.filter { $0.differs(expected, applied) }
    }
}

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
        case barrier(CheckedContinuation<Void, Never>)
    }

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
        statusContinuation.finish()
        await companions.removeObserver(owner: ObjectIdentifier(self))
        await transport.stop(delegate: self)
    }

    /// The user's switch.
    public func setEnabled(_ isEnabled: Bool) async {
        await perform {
            guard self.isEnabled != isEnabled else { return }
            self.isEnabled = isEnabled
            await self.transport.setActive(isEnabled)
            await self.markEverything()
            await self.scheduleAllPending()
            try await self.drain()
        }
    }

    /// Save drawings (DRAW-06). When it is off, every base loses its drawings before anything
    /// else merges, so the drawings this device deleted never count as removed in iCloud.
    public func setCarriesDrawings(_ carriesDrawings: Bool) async {
        await perform {
            guard self.carriesDrawings != carriesDrawings else { return }
            self.carriesDrawings = carriesDrawings
            if !carriesDrawings {
                await self.removeDrawingsFromState()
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
        await withCheckedContinuation { continuation in
            triggerContinuation.yield(.barrier(continuation))
        }
    }

    // MARK: - Calls of the transport

    public func transport(didReport event: SyncTransportEvent) async throws {
        guard await perform({ try await self.handle(event) }) else { throw SyncEngineStopped() }
    }

    public func transport(payloadForRecord name: String, accountID: String) async throws -> SyncOutgoingRecord? {
        var outgoing: SyncOutgoingRecord?
        let isHandled = await perform {
            guard accountID == self.currentAccountID, self.isActive else { return }
            let ref = LinkRef(account: accountID, name: name)
            // Built by the same step from the current state, never from a stored snapshot, and
            // only after its content was applied to the entry.
            guard let record = try await self.reconcile(ref, forPayload: true), var link = self.link(ref),
                  let payload = try? record.encoded()
            else { return }
            link.sentOwnPDF = link.ownPDF
            link.unconfirmed = Array((link.unconfirmed + [record]).suffix(Self.unconfirmedLimit))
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
        case .barrier(let continuation):
            await perform {}
            continuation.resume()
        }
    }

    private func mark(_ ref: LinkRef) {
        if !dirtyLinks.contains(ref) { dirtyLinks.append(ref) }
    }

    private func mark(entry id: UUID) {
        if let ref = ref(ofEntry: id) {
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
                guard var link = link(ref) else { continue }
                if link.isDeletedInCloud {
                    try await deleteInCloudDeletion(ref)
                    continue
                }
                if link.apply != nil {
                    await recoverApply(&link)
                    await save(link, ref)
                }
                // Missing without a deletion notice: never a deletion, the record only loses its link.
                if let id = link.entryID, !entryIDs.contains(id) {
                    link.unlink()
                    await save(link, ref)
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
            if let ref = ref(ofEntry: id), link(ref)?.isDeletedInCloud == true {
                // A document held the entry when iCloud deleted it; now it can go.
                try await deleteInCloudDeletion(ref)
            } else {
                mark(entry: id)
            }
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
            guard accountID == currentAccountID else { return }
            var unlinkedEntries: [CompanionEntry]?
            for record in changed {
                let ref = LinkRef(account: accountID, name: record.name)
                if var link = link(ref) {
                    link.fetched = record
                    confirmIfSent(&link)
                    await save(link, ref)
                    mark(ref)
                    continue
                }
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
                try await deletedInCloud(LinkRef(account: accountID, name: name))
            }

        case .fetchFinished(let accountID):
            guard accountID == currentAccountID, var account = accounts[accountID] else { return }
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
                guard var link = link(ref) else { continue }
                link.fetched = record
                // What the server confirmed is what this device has in common with it now.
                if case .record(let confirmed) = SyncRecord.decode(record.payload), link.entryID != nil {
                    link.base = carriesDrawings ? confirmed : confirmed.withoutDrawings()
                    link.syncedOwnPDF = link.sentOwnPDF ?? link.syncedOwnPDF
                    link.isFingerprintDue = false
                }
                link.sentOwnPDF = nil
                link.unconfirmed = []
                link.needsSend = false
                await save(link, ref)
                mark(ref)
            }

        case .saveConflicts(let records, let accountID):
            for record in records {
                let ref = LinkRef(account: accountID, name: record.name)
                guard var link = link(ref) else { continue }
                link.fetched = record
                link.sentOwnPDF = nil
                confirmIfSent(&link)
                await save(link, ref)
                mark(ref)
            }

        case .savedRecordsMissing(let names, let accountID):
            for name in names {
                try await deletedInCloud(LinkRef(account: accountID, name: name))
            }

        case .deleted(let names, let accountID):
            for name in names {
                let ref = LinkRef(account: accountID, name: name)
                guard let link = link(ref), link.needsDeletion else { continue }
                await remove(ref)
            }
        }
        try await drain()
    }

    private func makeFingerprintDue(_ ref: LinkRef) async {
        guard var link = link(ref), link.ownPDF != nil, !link.isFingerprintDue else { return }
        link.isFingerprintDue = true
        await save(link, ref)
        mark(ref)
    }

    // MARK: - Deletions

    private func entryDeleted(_ id: UUID, cause: CompanionDeletionCause) async throws {
        ownPDFs[id] = nil
        guard cause != .sync, let ref = ref(ofEntry: id), var link = link(ref) else { return }
        held[ref] = nil
        link.unlink()
        switch cause {
        case .user where isEnabled:
            // Deleted everywhere, also over edits of other devices and after a pause (SET-07).
            link.needsDeletion = true
        case .expired:
            // Deleted only if the record is expired too after the next fetch (SET-03).
            link.needsExpiryCheck = true
        case .user, .replaced, .sync:
            // With the switch off a deletion stays on this device; the record stays in iCloud.
            break
        }
        await save(link, ref)
        if link.needsDeletion, isActive, ref.account == currentAccountID {
            await transport.schedule([.delete(ref.name)], accountID: ref.account)
        }
    }

    private func checkExpiredRecords(in accountID: String) async {
        let date = now()
        var deletions: [SyncPendingChange] = []
        for ref in refs(inAccount: accountID) {
            guard var link = link(ref), link.needsExpiryCheck else { continue }
            link.needsExpiryCheck = false
            if let fetched = link.fetched {
                if case .record(let record) = SyncRecord.decode(fetched.payload), Self.isExpired(record, at: date) {
                    link.needsDeletion = true
                }
            } else {
                // Never confirmed by the server: whatever it may hold is this device's own.
                link.needsDeletion = true
            }
            await save(link, ref)
            if link.needsDeletion { deletions.append(.delete(ref.name)) }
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

    /// iCloud deleted the record: its entry is deleted too, for an open document through it. Never
    /// a pending deletion of its own.
    private func deletedInCloud(_ ref: LinkRef) async throws {
        guard var link = link(ref) else { return }
        guard link.entryID != nil else {
            await remove(ref)
            return
        }
        link.isDeletedInCloud = true
        await save(link, ref)
        try await deleteInCloudDeletion(ref)
    }

    /// Deletes the entry of a record that iCloud deleted. While a document still holds the entry
    /// and cannot clear it (it is closing), the link stays marked and the entry's next write or
    /// release tries again, so the entry never stays behind without a link and goes up again.
    private func deleteInCloudDeletion(_ ref: LinkRef) async throws {
        if let id = link(ref)?.entryID {
            var isGone = false
            // Twice at most: a document that closes meanwhile hands the entry back to the store.
            for _ in 0..<2 {
                let outcome = await companions.deleteSynced(id)
                guard outcome == .held else {
                    isGone = true
                    break
                }
                if let owner = await companions.syncTarget(id)?.owner, await owner.deleteSynced(entry: id) {
                    isGone = true
                    break
                }
            }
            guard isGone else { return }
            ownPDFs[id] = nil
        }
        await remove(ref)
    }

    // MARK: - Entries without a link

    private func considerUnlinked(_ id: UUID) async throws {
        guard ref(ofEntry: id) == nil, let accountID = currentAccountID, isActive, accounts[accountID]?.hasFetched == true,
              let target = await companions.syncTarget(id), !target.isReadOnly,
              let deck = SyncedDeck(target.entry, includingDrawings: carriesDrawings)
        else { return }
        let candidates = refs(inAccount: accountID).compactMap { ref -> (name: String, record: SyncRecord)? in
            guard let link = link(ref), link.entryID == nil, !link.needsDeletion, !link.needsExpiryCheck, !link.isDeletedInCloud,
                  let fetched = link.fetched, case .record(let record) = SyncRecord.decode(fetched.payload)
            else { return nil }
            return (ref.name, record)
        }
        if let name = linking.recordForEntry(target.entry, candidates), candidates.contains(where: { $0.name == name }) {
            let ref = LinkRef(account: accountID, name: name)
            guard var link = link(ref) else { return }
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
        guard var link = link(ref), let id = link.entryID, link.apply == nil, !link.needsDeletion, !link.isDeletedInCloud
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
        var isUnreadable = false
        if let fetched = link.fetched {
            switch SyncRecord.decode(fetched.payload) {
            case .record(let record): remote = record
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
            result = try SyncMerge.merge(base: Self.base(of: link, remote: remote), local: local, remote: remote, joiningNotes: join)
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

    /// A fetched record that is exactly one this device sent confirms that send, also when its
    /// confirmation was lost.
    private func confirmIfSent(_ link: inout SyncLink) {
        guard let fetched = link.fetched, case .record(let record) = SyncRecord.decode(fetched.payload),
              link.unconfirmed.contains(record), link.entryID != nil
        else { return }
        link.base = carriesDrawings ? record : record.withoutDrawings()
        link.unconfirmed = []
    }

    /// The base to merge `remote` with. While sends are unconfirmed, a stroke that this device sent
    /// and that `remote` holds counts as known to both sides: the server got it, so a removal on
    /// this device since then is a change. Without this, the stored base (from before the send)
    /// would make it look added in iCloud and bring it back. Strokes have no dates; every other
    /// unit is decided by its change date.
    static func base(of link: SyncLink, remote: SyncRecord) -> SyncRecord? {
        guard let base = link.base, let baseDrawings = base.content.drawings, let remoteDrawings = remote.content.drawings,
              !link.unconfirmed.isEmpty
        else { return link.base }
        var drawings = baseDrawings
        for page in Set(remoteDrawings.keys) {
            let remotePage = remoteDrawings[page]
            func known(_ canvas: KeyPath<SyncedPageDrawing, [SyncedStroke]>) -> [SyncedStroke] {
                let stored = baseDrawings[page]?[keyPath: canvas] ?? []
                let storedIDs = Set(stored.map(\.identity))
                let remoteIDs = Set((remotePage?[keyPath: canvas] ?? []).map(\.identity))
                var added: [SyncedStroke] = []
                for sent in link.unconfirmed {
                    for stroke in sent.content.drawings?[page]?[keyPath: canvas] ?? []
                    where remoteIDs.contains(stroke.identity) && !storedIDs.contains(stroke.identity) {
                        added.append(stroke)
                    }
                }
                return stored + added
            }
            let (slide, white) = (known(\.slideStrokes), known(\.whiteStrokes))
            guard slide.count != baseDrawings[page]?.slideStrokes.count || white.count != baseDrawings[page]?.whiteStrokes.count
            else { continue }
            drawings[page] = SyncedPageDrawing(
                background: baseDrawings.background(onPage: page), slideStrokes: slide, whiteStrokes: white
            )
        }
        let content = SyncedDeck(
            notesMode: base.content.notesMode, notesPosition: base.content.notesPosition, groupsBuildSteps: base.content.groupsBuildSteps,
            notes: base.content.notes, drawings: drawings, lastOpened: base.content.lastOpened
        )
        return SyncRecord(fingerprint: base.fingerprint, pdfModified: base.pdfModified, content: content, dates: base.dates)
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
        return accounts[id]?.isFromLaterVersion == false
    }

    private func scheduleSave(_ ref: LinkRef) async {
        guard isActive, ref.account == currentAccountID else { return }
        await transport.schedule([.save(ref.name)], accountID: ref.account)
    }

    private func scheduleAllPending() async {
        guard isActive, let accountID = currentAccountID else { return }
        let changes = refs(inAccount: accountID).compactMap { ref -> SyncPendingChange? in
            guard let link = link(ref) else { return nil }
            if link.needsDeletion { return .delete(ref.name) }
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
                } else if accounts[id]?.hasFetched != true
                    || accounts[id]?.links.values.contains(where: { $0.needsSend || $0.needsDeletion }) == true {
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

import Foundation

/// The launch: loads the state and brings it in line with the entries as the last run left them.
extension SyncEngine {
    func load() async throws(Stopped) {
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
            memory.accounts[account.accountID] = account
        }
        needsFullFetch = loaded.incomplete
        if !memory.carriesDrawings {
            await removeDrawingsFromState()
        }
        memory.unlinkedPDFs = await stateStore.loadUnlinkedPDFs()
        if let stamps = await stateStore.loadReleasedAccounts() {
            memory.released = stamps
            stampedDamagedFiles = await stateStore.loadStampedDamagedFiles()
        } else {
            memory.isUnlinkedStateOfLaterVersion = true
        }
        await useLinks(of: memory.accounts.keys.sorted(), entries: entries)
        let (keptBefore, releasedBefore, stampedBefore) = (memory.unlinkedPDFs, memory.released, stampedDamagedFiles)
        // Linked in an account whose file cannot be read: they belong to that account, which is
        // not known until it signs in again; until then they count as another account's.
        if !memory.isUnlinkedStateOfLaterVersion {
            for id in loaded.entriesOfUnknownAccounts.sorted()
            where entryIDs.contains(id) && memory.account(of: id) == .noAccount {
                memory.released[id] = SyncMemory.unknownAccount
            }
            stampDamagedFiles(loaded.damagedFiles, entries: entryIDs)
        }
        memory.unlinkedPDFs = memory.unlinkedPDFs.filter { entryIDs.contains($0.key) && memory.ref(ofEntry: $0.key) == nil }
        // A stamp stays while the old link does: the link wins until the release (`reconcile`).
        memory.released = memory.released.filter { entryIDs.contains($0.key) }
        if memory.unlinkedPDFs != keptBefore || memory.released != releasedBefore || stampedDamagedFiles != stampedBefore { await saveUnlinked() }
        // A no whose entry was never stored (a crash between the two writes) answers nothing.
        await updateEveryAccount { $0.declined = $0.declined.filter { entryIDs.contains($0.entryID) } }
        await markEverything()
        try await drain()
    }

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
        let stamp = new.allSatisfy({ $0.accountID == first.accountID }) ? first.accountID ?? SyncMemory.unknownAccount : SyncMemory.unknownAccount
        for id in entryIDs where memory.account(of: id) == .noAccount {
            memory.released[id] = stamp
        }
        stampedDamagedFiles.formUnion(new.map(\.id))
    }

    /// Takes links loaded from disk into use: at launch, and for an account whose file could not
    /// be read then once it signs in again (`recovered`, `SyncStateStore.recoverAccount`).
    func useLinks(of accountIDs: [String], entries: [UUID: CompanionEntry], recovered: Bool = false) async {
        for ref in accountIDs.flatMap(memory.refs(inAccount:)) {
            guard var link = memory.link(ref) else { continue }
            // At launch `entries` is what was on disk. For an account recovered later in the run
            // an entry may not be there yet: `reconcile` does it then.
            var isOnDisk = true
            if recovered, let id = link.entryID { isOnDisk = await companions.isWritten(id) }
            if link.apply != nil, isOnDisk {
                link.recoverApply(entry: link.entryID.flatMap { entries[$0] })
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
        let order = memory.accounts.keys.sorted().filter { !recovered || !accountIDs.contains($0) } + (recovered ? accountIDs : [])
        for ref in order.flatMap(memory.refs(inAccount:)) {
            guard let link = memory.link(ref), let id = link.entryID, !linked.insert(id).inserted else { continue }
            await endLink(ref, link: link, entry: id, stamp: .none, record: .kept)
        }
        // Linked entries stamped for an unknown account (its file could not be read) are its own again.
        for ref in accountIDs.flatMap(memory.refs(inAccount:)) {
            guard let entry = memory.link(ref)?.entryID, memory.released[entry] == SyncMemory.unknownAccount else { continue }
            await endStamp(of: entry, linkedAt: ref)
        }
    }

    func storedEntries() async -> [UUID: CompanionEntry] {
        Dictionary(await companions.entries().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func removeDrawingsFromState() async {
        for (accountID, account) in memory.accounts where !account.isFromLaterVersion {
            for (name, link) in account.links.byName {
                var stripped = link
                stripped.removeDrawings()
                guard stripped != link else { continue }
                await save(stripped, SyncLinkRef(account: accountID, name: name))
            }
        }
    }
}

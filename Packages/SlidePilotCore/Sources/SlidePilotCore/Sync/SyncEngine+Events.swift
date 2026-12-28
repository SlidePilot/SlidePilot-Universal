import Foundation

/// The way to and from the transport: what its events mean for the links, and what waits for it.
extension SyncEngine {
    func handle(_ event: SyncTransportEvent) async throws(Stopped) {
        switch event {
        case .status(let status):
            // Available again, or another account: entries without a link wait for the next fetch.
            if status != memory.transportStatus { memory.fetches = [:] }
            memory.transportStatus = status
            if let id = status.accountID, memory.accounts[id] == nil {
                if let recovered = await stateStore.recoverAccount(id) {
                    // Its account file could not be read at launch: the links are loaded now,
                    // before a fresh account file is written beside them, and every record is
                    // fetched again for what that file held.
                    memory.accounts[id] = recovered
                    if !recovered.isFromLaterVersion { needsFullFetch.insert(id) }
                    await stateStore.saveAccount(recovered)
                    await useLinks(of: [id], entries: await storedEntries(), recovered: true)
                } else {
                    let account = SyncAccountState(accountID: id)
                    memory.accounts[id] = account
                    await stateStore.saveAccount(account)
                }
            }
            await markEverything()
            await scheduleAllPending()

        case .fetched(let changed, let deleted, let accountID):
            guard accountID == memory.currentAccountID, let account = memory.accounts[accountID] else { return }
            let isRemoved = account.isRemovedFromICloud
            memory.fetches[accountID, default: (false, false)].isRunning = true
            // While paused after a removal from iCloud, records that other devices upload again are
            // only kept, with no entry, so they can be linked once sync is on again (the transport
            // does not fetch them a second time).
            for record in changed.lazy.map(SyncServerRecord.init) {
                let ref = SyncLinkRef(account: accountID, name: record.name)
                let isMark = if case .deletionMark = record.decoding { true } else { false }
                if isMark { memory.markedNames.insert(ref) }
                if isRemoved {
                    // A link that still has its entry: its end waited for the stamp of that
                    // entry (`deferredEndLinks`). Replaced now, the entry would have neither on
                    // disk; it stays until sync is on again.
                    guard memory.link(ref)?.entryID == nil else { continue }
                    if isMark { await remove(ref) } else { await save(SyncLink(name: record.name, fetched: record), ref) }
                    continue
                }
                if let known = memory.link(ref) {
                    if isMark, known.entryID == nil {
                        // Nothing on this device to delete; the mark stays in iCloud.
                        await remove(ref)
                        continue
                    }
                    guard var link = await take(record, into: known, at: ref) else { continue }
                    // A pending expiry deletion of a record that got content or was opened stops
                    // here already, not only when the transport asks (rule 4).
                    if link.due == .deletion, case .record(let fetched) = record.decoding,
                       !fetched.content.isExpired(at: now()) {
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
                    guard memory.link(SyncLinkRef(account: accountID, name: name))?.entryID == nil else { continue }
                    await remove(SyncLinkRef(account: accountID, name: name))
                } else {
                    await recordDisappeared(SyncLinkRef(account: accountID, name: name))
                }
            }

        case .fullRefetchFinished(let accountID):
            guard accountID == memory.currentAccountID, var account = memory.accounts[accountID], !account.damagedFiles.isEmpty else { return }
            // Every record they may have held came back: the next launch is complete.
            await stateStore.removeDamagedLinkFiles(account.damagedFiles, accountID: accountID)
            account.damagedFiles = []
            memory.accounts[accountID] = account

        case .fetchFinished(let accountID):
            guard accountID == memory.currentAccountID, let account = memory.accounts[accountID] else { return }
            memory.fetches[accountID, default: (false, false)].isRunning = false
            guard !account.isRemovedFromICloud else { return }
            memory.fetches[accountID]?.hasFinished = true
            await checkExpiredRecords(in: accountID)
            await markEverything()

        case .saved(let records, let accountID):
            for record in records.lazy.map(SyncServerRecord.init) {
                let ref = SyncLinkRef(account: accountID, name: record.name)
                guard var link = memory.link(ref) else { continue }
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
                            link.base = link.confirmedBase(sent, lineage: record.lineage, carriesDrawings: memory.carriesDrawings)
                        }
                        link.fetched = record
                        link.unconfirmed = []
                        await save(link, ref)
                        mark(ref)
                        continue
                    }
                    // What iCloud held beyond what this device deleted stays, without an entry here.
                    link.endDeletionMark()
                }
                link.fetched = record
                link.isNew = false
                // What the server confirmed is what this device has in common with it now; sends
                // made after it stay unconfirmed.
                if case .record(let confirmed) = record.decoding, link.entryID != nil {
                    link.base = link.confirmedBase(confirmed, lineage: record.lineage, carriesDrawings: memory.carriesDrawings)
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
                let ref = SyncLinkRef(account: accountID, name: record.name)
                guard let known = memory.link(ref) else { continue }
                if case .deletionMark = record.decoding { memory.markedNames.insert(ref) }
                guard var link = await take(record, into: known, at: ref) else { continue }
                link.sentOwnPDF = nil
                await save(link, ref)
                mark(ref)
            }
            await askForPayloads(of: records, in: accountID)

        case .savedRecordsMissing(let names, let accountID):
            for name in names {
                await recordDisappeared(SyncLinkRef(account: accountID, name: name))
            }

        case .removedFromICloud(let accountID):
            // Nothing on the device changes; the entries upload again once the app turns sync on.
            await recordsWentAway(in: accountID, isRemovedByUser: true)

        case .health(let health):
            memory.transportHealth = health

        case .recordsFailing(let names, let accountID):
            memory.failingRecords[accountID] = names.isEmpty ? nil : names

        case .encryptedDataReset(let accountID):
            await recordsWentAway(in: accountID, isRemovedByUser: false)

        case .deleted(let names, let accountID):
            for name in names {
                let ref = SyncLinkRef(account: accountID, name: name)
                guard let link = memory.link(ref), link.due == .deletion else { continue }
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
        guard let account = memory.accounts[accountID], !account.isFromLaterVersion else { return }
        for ref in memory.refs(inAccount: accountID) {
            guard let link = memory.link(ref) else { continue }
            if let id = link.entryID {
                await endLink(ref, link: link, entry: id, stamp: .ownUnlessStamped(accountID), record: .dropped)
            } else {
                await remove(ref)
            }
        }
        if isRemovedByUser { await updateAccount(accountID) { $0.isRemovedFromICloud = true } }
        // Entries wait for the next full fetch, so records another device uploads first are
        // linked instead of uploaded twice.
        memory.fetches[accountID]?.hasFinished = false
        await markEverything()
    }

    func makeFingerprintDue(_ ref: SyncLinkRef) async {
        guard var link = memory.link(ref), link.ownPDF != nil, !link.isFingerprintDue else { return }
        link.isFingerprintDue = true
        await save(link, ref)
        mark(ref)
    }

    // MARK: - Records that expired or went away

    /// After a fetch: an expired entry's record is deleted plainly if it expired as well. Never a
    /// mark, so no other device deletes anything because of it.
    private func checkExpiredRecords(in accountID: String) async {
        let date = now()
        var deletions: [SyncPendingChange] = []
        for ref in memory.refs(inAccount: accountID) {
            guard var link = memory.link(ref), link.due == .expiryCheck else { continue }
            link.due = nil
            if case .record(let record)? = link.fetched?.decoding, record.content.isExpired(at: date) {
                link.due = .deletion
                deletions.append(.delete(ref.name))
            }
            await save(link, ref)
        }
        if !deletions.isEmpty, memory.isActive {
            await transport.schedule(deletions, accountID: accountID)
        }
    }

    /// The record is gone from iCloud without a mark: never a deletion on this device. A linked
    /// entry keeps all its data and gets a record again.
    ///
    /// It keeps the record's name and goes up as a new record of that name, so other devices that
    /// do the same meet in one record (a refused save, merged without a base, which keeps
    /// everything) instead of splitting the deck into several.
    private func recordDisappeared(_ ref: SyncLinkRef) async {
        guard var link = memory.link(ref) else { return }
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

    // MARK: - Versions of the server

    /// A version of the server, fetched or in a refused save, becomes the link's fetched record.
    /// `nil` if it is another device's first record under the name of this device's new one and
    /// the entry gave the name up (`matchFirstConflict`).
    private func take(_ record: SyncServerRecord, into link: SyncLink, at ref: SyncLinkRef) async -> SyncLink? {
        var link = link
        // A delivery again after `SyncEventNotStored` counts too: one refetch less is fine.
        link.missingPayloadFetches = record.isNotDownloaded ? link.missingPayloadFetches + 1 : 0
        if link.isNew, link.entryID != nil, !link.hasSend(in: record) {
            // Not matched without the server's version: it stays new until its payload arrives.
            guard !record.isNotDownloaded else {
                link.fetched = record
                return link
            }
            guard await matchFirstConflict(ref, link: link, server: record) else { return nil }
        }
        link.isNew = false
        link.fetched = record
        link.adoptSentAncestor(carriesDrawings: memory.carriesDrawings)
        return link
    }

    /// Records that arrived without their payload, fetched or with a conflict, are fetched again:
    /// asked for once per arrival, within the limit (`isNotDownloaded`).
    private func askForPayloads(of records: [SyncFetchedRecord], in accountID: String) async {
        let names = Set(records.map(\.name).filter { memory.link(SyncLinkRef(account: accountID, name: $0)).map(\.isNotDownloaded) == true })
        guard !names.isEmpty, memory.isActive else { return }
        await transport.refetch(names, accountID: accountID)
    }

    /// A version of the server under the name of a new record that this device did not send:
    /// another device created a record of the same name (the same file) first. Decided with the
    /// table of `SyncMatching` as if it had just arrived as a record without an entry. Returns
    /// whether the entry keeps the name and merges as usual; otherwise the entry gives the name up,
    /// the record stays without an entry here, and the entry is decided again. The name is taken
    /// then, so this cannot repeat. A version this app cannot read keeps the name and the link.
    private func matchFirstConflict(_ ref: SyncLinkRef, link: SyncLink, server record: SyncServerRecord) async -> Bool {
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
           !(memory.accounts[ref.account]?.declined.contains(SyncDeclinedPair(entryID: id, recordName: ref.name)) ?? false) {
            let target = await companions.syncTarget(id)
            let content = target.flatMap { SyncedDeck($0.entry, includingDrawings: memory.carriesDrawings) } ?? link.local?.content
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
            memory.markedNames.insert(ref)
            await endLink(ref, link: link, entry: id, stamp: .ownUnlessStamped(ref.account), record: .dropped)
        } else {
            await endLink(ref, link: link, entry: id, stamp: .ownUnlessStamped(ref.account), record: .replaced(by: record))
        }
        return false
    }

    // MARK: - Asking the transport

    func scheduleSave(_ ref: SyncLinkRef) async {
        guard memory.isActive, ref.account == memory.currentAccountID else { return }
        await transport.schedule([.save(ref.name)], accountID: ref.account)
    }

    func scheduleAllPending() async {
        guard memory.isActive, let accountID = memory.currentAccountID else { return }
        let changes = memory.refs(inAccount: accountID).compactMap { ref -> SyncPendingChange? in
            guard let link = memory.link(ref) else { return nil }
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
        let notDownloaded = memory.refs(inAccount: accountID).filter { memory.link($0)?.fetched?.isNotDownloaded == true }
        if !notDownloaded.isEmpty {
            await transport.refetch(Set(notDownloaded.map(\.name)), accountID: accountID)
        }
    }
}

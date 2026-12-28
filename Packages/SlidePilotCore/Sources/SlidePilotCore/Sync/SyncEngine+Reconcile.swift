import Foundation

/// The reconcile step: brings one entry and its record together.
extension SyncEngine {
    /// Reconciles one link. Returns the record to send if it has to be sent.
    func reconcile(_ ref: SyncLinkRef, forPayload: Bool) async throws(Stopped) -> SyncRecord? {
        if memory.link(ref)?.due == .deletionMark {
            if !forPayload { await scheduleSave(ref) }
            return nil
        }
        guard var link = memory.link(ref), let id = link.entryID, link.due != .deletion else { return nil }
        // 1. Read the entry from its owner: what the open document saved last, or the stored one.
        // What is not on disk yet does not exist for sync: nothing of it is dated, committed or
        // sent. The store reports the entry once it is written, which marks the link again.
        let found = await companions.syncTarget(id)
        if let found, !found.isWritten { return nil }
        if link.apply != nil, let found {
            finishApply(&link, ref, entry: found.entry)
            await save(link, ref)
        }
        if let stamp = memory.released[id], let deciding = memory.decidingAccount() {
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
        let entryDeck = memory.deck(of: target)
        memory.noteTakeable(id, entryDeck)
        let current: SyncedDeck
        switch entryDeck {
        case .deck(let deck): current = deck
        case .blocked(let block):
            memory.held[ref] = .cannotSync(block)
            return nil
        }

        // 2. A record this version cannot read is kept and never overwritten.
        let fetched = link.serverVersion
        let remote: SyncRecord? = if case .record(let record) = fetched { record } else { nil }
        let unreadable: SyncHoldReason? = if case .unreadable(let reason) = fetched { reason } else { nil }

        // 3. Date the changes, in every state.
        let dates = link.local.map { $0.dates.stamped(from: $0.content, to: current, at: now()) } ?? SyncChangeDates()
        // 4. The local side, with the fingerprint of the base unless this device's PDF changed.
        let pdf = link.localPDF(entry: target.entry, reference: link.base ?? remote)
        let local = SyncRecord(fingerprint: pdf.fingerprint, pdfModified: pdf.modified, content: current, dates: dates)
        let previous = memory.link(ref)
        if link.local != local { link.local = local }

        // Nothing fetched is applied, and nothing sent, unless sync is on in this account.
        guard unreadable == nil, memory.isEnabled, ref.account == memory.currentAccountID, memory.accounts[ref.account]?.isFromLaterVersion == false else {
            memory.held[ref] = unreadable
            if link != previous { await save(link, ref) }
            return nil
        }
        if case .deletionMark = fetched {
            try await applyDeletionMark(ref, link: link, entryID: id, target: target, current: current, local: local)
            return nil
        }

        // 5. Without a record on the server yet, the local side is the record.
        guard let remote else {
            memory.held[ref] = nil
            link.due = .send
            if link != previous { await save(link, ref) }
            if !forPayload { await scheduleSave(ref) }
            return local
        }
        let result: SyncMerge.Result
        do {
            result = try SyncMerge.merge(base: link.base, local: local, remote: remote, joiningNotes: join)
        } catch {
            memory.held[ref] = .notMerged(error)
            if link != previous { await save(link, ref) }
            return nil
        }
        memory.held[ref] = nil

        // 6. Apply and commit in this order. The new base is the fetched record, not the result:
        // the result becomes the base only when the server confirms it.
        let base = memory.carriesDrawings ? remote : remote.withoutDrawings()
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
        let needsSend = result.needsSend && !result.record.isDeferrable(comparedTo: remote, isFingerprintDue: link.isFingerprintDue)
        link.due = needsSend ? .send : nil
        if link != previous { await save(link, ref) }
        if result.needsApply { try await pass(.committed) }
        if needsSend, !forPayload { await scheduleSave(ref) }
        return needsSend ? result.record : nil
    }

    /// At most this many sent records wait for a confirmation; older ones are forgotten.
    static let unconfirmedLimit = 8

    /// Writes `deck` through the entry's owner, by compare-and-swap against `expected`.
    func write(
        _ deck: SyncedDeck, toEntry id: UUID, expected: SyncedDeck, owner: (any CompanionEntryOwner)?, change: DocumentCompanion.SyncedChange
    ) async -> Bool {
        if let owner {
            return await owner.applySynced(deck, toEntry: id, expected: expected, includingDrawings: memory.carriesDrawings, change: change)
        }
        // `held`: a document opened meanwhile; its open marks the link again.
        return await companions.applySynced(deck, to: id, expected: expected, includingDrawings: memory.carriesDrawings) == .applied
    }

    /// An apply that was noted and not committed, because its entry was not on disk (`isWritten`)
    /// or is deleted meanwhile. Whether the entry took it is known in this run, else recovered.
    func finishApply(_ link: inout SyncLink, _ ref: SyncLinkRef, entry: CompanionEntry?) {
        guard let apply = link.apply else { return }
        guard takenApplies.remove(ref) != nil else {
            link.recoverApply(entry: entry)
            return
        }
        link.base = apply.base
        link.local = apply.local
        link.apply = nil
    }
}

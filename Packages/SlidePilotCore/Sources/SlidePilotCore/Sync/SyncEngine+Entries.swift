import Foundation

/// Entries that have no link, lose theirs or are deleted: matching, the stamps of a takeover and
/// the fingerprints kept for them.
extension SyncEngine {
    /// A candidate of matching: a record without an entry, or an entry whose PDF is not found.
    private enum CandidateID: Sendable, Hashable {
        case record(String)
        case entry(UUID)
    }

    // MARK: - The end of a link

    /// Releases an entry from its link in another account for `accountID` (SYNC-08).
    func release(_ ref: SyncLinkRef, link: SyncLink, entry id: UUID, for accountID: String) async {
        await endLink(ref, link: link, entry: id, stamp: .account(accountID), record: .keptIfSent)
    }

    /// What becomes of the record when an entry loses its link (`endLink`).
    enum RecordAfterLink {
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
    enum StampAfterLink {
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
    func endLink(
        _ ref: SyncLinkRef, link: SyncLink, entry id: UUID, stamp: StampAfterLink, record: RecordAfterLink, isEntryGone: Bool = false
    ) async {
        let stampBefore = memory.released[id]
        var isChanged = false
        switch stamp {
        case .none:
            break
        case .account(let accountID):
            isChanged = memory.released[id] != accountID
            memory.released[id] = accountID
        case .ownUnlessStamped(let accountID):
            if memory.released[id] == nil {
                memory.released[id] = accountID
                isChanged = true
            }
        }
        let isLinkedElsewhere = memory.accounts.contains { accountID, account in
            !account.isFromLaterVersion && account.links.names(ofEntry: id).contains { SyncLinkRef(account: accountID, name: $0) != ref }
        }
        if !isEntryGone, let own = link.ownPDF, !isLinkedElsewhere {
            if noteUnlinked(own, for: id) { isChanged = true }
        }
        let isOnDisk = isChanged ? await saveUnlinked() : !memory.isUnlinkedStateOfLaterVersion
        if memory.released[id] != nil, !isOnDisk {
            // The link goes on disk only after the stamp that keeps its entry in its account:
            // until the stamp can be written, the link stays and this is tried again (`perform`).
            memory.released[id] = stampBefore
            deferredEndLinks[ref] = (id, stamp, record, isEntryGone)
            return
        }
        deferredEndLinks[ref] = nil
        memory.held[ref] = nil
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

    // MARK: - Deletions

    /// Carries out what `SyncMemory.record(ofDeleted:at:cause:)` says.
    func entryDeleted(_ id: UUID, cause: CompanionDeletionCause) async throws(Stopped) {
        if case .replaced(let successor) = cause {
            await passDeclined(from: id, to: successor)
            await passPDF(from: id, to: successor)
        }
        await forgetUnlinked(id)
        guard cause != .sync, let ref = memory.ref(ofEntry: id), var link = memory.link(ref) else { return }
        memory.held[ref] = nil
        switch memory.record(ofDeleted: link, at: ref, cause: cause) {
        case .releases:
            await endLink(ref, link: link, entry: id, stamp: .none, record: .keptIfSent, isEntryGone: true)
        case .forgets:
            await remove(ref)
        case .marks:
            // What the entry took last was seen and is deleted too, also if never on disk.
            if takenApplies.contains(ref) { finishApply(&link, ref, entry: nil) }
            link.unlinkForDeletionMark()
            await save(link, ref)
            await scheduleSave(ref)
        case .checksExpiry:
            link.unlink()
            link.due = .expiryCheck
            await save(link, ref)
        case .keeps:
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
    func entryNotFound(_ id: UUID) async throws(Stopped) {
        switch await companions.goneReport(of: id) {
        case .deleted(let cause)?:
            try await entryDeleted(id, cause: cause)
        case .released?:
            if let ref = memory.ref(ofEntry: id), let link = memory.link(ref) {
                await endLink(ref, link: link, entry: id, stamp: .none, record: .kept)
            } else {
                await forgetUnlinked(id)
            }
        case nil:
            memory.waiting[id] = nil
            memory.noteTakeable(id, nil)
        }
    }

    /// Carries out what `SyncDeletionPayload` says; `nil` if nothing needs to go up.
    func deletionPayload(_ ref: SyncLinkRef) async -> SyncOutgoingRecord? {
        guard let link = memory.link(ref) else { return nil }
        switch SyncDeletionPayload(for: link, carriesDrawings: memory.carriesDrawings, at: now(), joiningNotes: join) {
        case .send(let outgoing, let changed):
            memory.held[ref] = nil
            if let changed { await save(changed, ref) }
            return outgoing
        case .ends(let link):
            memory.held[ref] = nil
            await save(link, ref)
        case .isMarked:
            await remove(ref)
        case .held(let reason):
            memory.held[ref] = reason
        }
        return nil
    }

    /// Another device deleted the deck's data: what this device has synced goes, what it changed
    /// and had not synced yet stays (`merge(base, local, empty)`). An entry left empty is deleted,
    /// through its owner; otherwise it keeps that rest, loses its link and gets a record again.
    /// Never a pending deletion of this device's own.
    func applyDeletionMark(
        _ ref: SyncLinkRef, link: SyncLink, entryID id: UUID, target: SyncTarget, current: SyncedDeck, local: SyncRecord
    ) async throws(Stopped) {
        let empty = local.emptied(carriesDrawings: memory.carriesDrawings)
        let result: SyncRecord
        do {
            result = try SyncMerge.merge(base: link.base, local: local, remote: empty, joiningNotes: join).local
        } catch {
            memory.held[ref] = .notMerged(error)
            return
        }
        memory.held[ref] = nil
        // With Save drawings off the drawings of the entry are not in `current`; they stay.
        let keepsDrawings = !memory.carriesDrawings && target.entry.drawings?.isEmpty == false
        if !result.content.hasContent, !keepsDrawings {
            let isDeleted: Bool
            if let owner = target.owner {
                isDeleted = await owner.deleteSynced(entry: id, expected: current, includingDrawings: memory.carriesDrawings)
            } else {
                // `held`: a document opened meanwhile; its open marks the link again.
                isDeleted = await companions.deleteSynced(id, expected: current, includingDrawings: memory.carriesDrawings) == .applied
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
    /// out"): carries out what `SyncMemory.decision` says.
    func considerUnlinked(_ id: UUID) async throws(Stopped) {
        if case .linked = memory.account(of: id) { return }
        guard let target = await companions.syncTarget(id) else {
            try await entryNotFound(id)
            return
        }
        let entryDeck = memory.deck(of: target)
        memory.noteTakeable(id, entryDeck)
        guard memory.mayDecide(id, in: memory.currentAccountID) else {
            // Released for another account: decided only there.
            memory.waiting[id] = nil
            return
        }
        guard let accountID = memory.decidingAccount(), case .deck(let deck) = entryDeck else { return }
        if lostMatches.contains(id) {
            // NOTES-12 decides while the document is open and the entry holds nothing.
            if target.owner != nil, !target.entry.hasStoredData { return }
            lostMatches.remove(id)
        }
        let decision = memory.decision(forUnlinked: id, holding: deck, isOpen: target.owner != nil, inAccount: accountID)
        guard decision != .needsFingerprint else {
            // Decided again once it is read.
            readPDF(of: id)
            return
        }
        memory.waiting[id] = nil
        switch decision {
        case .nothing, .needsFingerprint:
            break
        case .attach(let ref):
            await attach(entry: id, toRecord: ref)
        case .ask(let waits):
            memory.waiting[id] = waits
        case .create(let ref):
            var link = SyncLink(name: ref.name, entryID: id)
            link.ownPDF = removeUnlinked(id)
            link.isNew = true
            await save(link, ref)
            mark(ref)
        }
    }

    /// Links the entry and the record; the reconcile step then does the first merge.
    func attach(entry id: UUID, toRecord ref: SyncLinkRef) async {
        guard var link = memory.link(ref), link.entryID == nil else { return }
        link.entryID = id
        link.ownPDF = removeUnlinked(id)
        await save(link, ref)
        mark(ref)
        recordTaken(ref)
    }

    /// Entries that waited for an answer about this record are decided again: it got an entry or
    /// went away.
    func recordTaken(_ ref: SyncLinkRef) {
        guard ref.account == memory.currentAccountID else { return }
        for (id, waits) in memory.waiting.sorted(by: { $0.key < $1.key }) where waits.recordName == ref.name {
            mark(entry: id)
        }
    }

    // MARK: - Lost bookmarks (NOTES-12)

    /// For an open PDF whose own entry holds no data: whether its match is an entry of this device
    /// whose PDF is not found. First among those entries alone, whether or not records may be
    /// decided: a single strong match is this device's own entry of the PDF and is taken over.
    /// Otherwise, when records may be decided, lost entries and records without an entry are
    /// candidates of one decision. `nil` when a record wins, nothing is lost or nothing can be
    /// decided yet, so the record path or NOTES-12 by name decides.
    func matchLostEntries(for id: UUID, pdf: SyncPDF) async -> SyncOpenOutcome? {
        guard let target = await companions.syncTarget(id), !target.entry.hasStoredData,
              let deck = SyncedDeck(target.entry, includingDrawings: memory.carriesDrawings)
        else { return nil }
        var candidates: [SyncMatching.Candidate<CandidateID>] = []
        var lostIDs: [(id: UUID, fingerprint: DeckFingerprint)] = []
        for lost in await companions.entriesWithLostPDF(except: id) where !target.entry.declinedOrphans.contains(lost.id) {
            guard let fingerprint = memory.lostFingerprint(of: lost.id) else { continue }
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
        guard let accountID = memory.decidingAccount() else { return nil }
        candidates += memory.freeRecords(for: id, inAccount: accountID).map {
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
    func mayGetOrphanOffer(_ id: UUID) async -> Bool {
        guard let target = await companions.syncTarget(id), target.owner != nil, !target.entry.hasStoredData else { return false }
        return !(await companions.entriesWithLostPDF(except: id)).isEmpty
    }

    // MARK: - Fingerprints of entries without a link

    /// Asks the `FingerprintSource` for the PDF of the entry, after those asked for before.
    private func readPDF(of id: UUID) {
        memory.unreadPDFs.insert(id)
        if pdfReader == nil { pdfReader = Task { await readPDFs() } }
    }

    /// Reads the PDFs in `unreadPDFs`. The source runs outside the queue, so an open or a write
    /// never waits for it; each answer is one step of the queue, which decides the entry anew. By
    /// then the entry may have gone, have a link or a fingerprint of its open document: the
    /// answer counts only if none of that happened. While nothing may be decided (sync off or
    /// paused, a fetch under way) none is read: the next finished fetch marks every entry again.
    private func readPDFs() async {
        while let id = memory.unreadPDFs.first {
            var pdf: SyncPDF?
            if memory.decidingAccount() != nil, memory.unlinkedPDFs[id] == nil, memory.ref(ofEntry: id) == nil, let entry = await companions.syncTarget(id)?.entry {
                pdf = await fingerprints(entry)
            }
            let isRunning = await perform { () throws(Stopped) in
                _ = self.memory.unreadPDFs.popFirst()
                if let pdf, self.memory.unlinkedPDFs[id] == nil, self.memory.ref(ofEntry: id) == nil, await self.companions.syncTarget(id) != nil {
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
    func endReadingPDFs() {
        pdfReader?.cancel()
        pdfReader = nil
        memory.unreadPDFs = SyncMarks()
        let waiters = pdfWaiters
        pdfWaiters = []
        for continuation in waiters { continuation.resume() }
    }

    /// Notes the fingerprint of an entry without a link, unless it is of names only and a full
    /// one is known. Returns whether there is one to write: at the end of the step, unless the
    /// caller needs it on disk before something else.
    @discardableResult
    func noteUnlinked(_ pdf: SyncPDF, for id: UUID) -> Bool {
        guard memory.unlinkedPDFs[id] != pdf, pdf.fingerprint.isContentRead || memory.unlinkedPDFs[id]?.fingerprint.isContentRead != true
        else { return false }
        memory.unlinkedPDFs[id] = pdf
        if pdf.fingerprint.isContentRead { hasUnsavedPDFs = true }
        return pdf.fingerprint.isContentRead
    }

    /// Removes a kept fingerprint, on disk at the end of the step.
    private func removeUnlinked(_ id: UUID) -> SyncPDF? {
        let pdf = memory.unlinkedPDFs.removeValue(forKey: id)
        if pdf?.fingerprint.isContentRead == true { hasUnsavedPDFs = true }
        return pdf
    }

    /// At the end of each step, but once for all PDFs that are read one after another: the file
    /// holds the fingerprints of every entry, so a write per PDF would take longer with each one.
    func saveReadPDFs() async {
        if hasUnsavedPDFs, memory.unreadPDFs.isEmpty { await saveUnlinked() }
    }

    /// Whether the stamps and fingerprints are on disk now.
    @discardableResult
    func saveUnlinked() async -> Bool {
        // A later version's file keeps its stamps: overwriting it would free its entries.
        guard !memory.isUnlinkedStateOfLaterVersion else { return false }
        hasUnsavedPDFs = false
        return await stateStore.saveUnlinkedPDFs(memory.unlinkedPDFs, releasedFor: memory.released, stampedFor: stampedDamagedFiles)
    }

    /// Ends the links whose stamp could not be written before, once nothing waits for a write.
    func endDeferredLinks() async {
        guard !deferredEndLinks.isEmpty, !(await stateStore.hasFailedWrites) else { return }
        for (ref, deferred) in deferredEndLinks.sorted(by: { $0.key.name < $1.key.name }) {
            deferredEndLinks[ref] = nil
            // The entry was deleted meanwhile, or the link went and another entry has it now.
            guard let link = memory.link(ref), link.entryID == deferred.entry else { continue }
            await endLink(ref, link: link, entry: deferred.entry, stamp: deferred.stamp, record: deferred.record, isEntryGone: deferred.isEntryGone)
        }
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
        guard let pdf = memory.ref(ofEntry: id).flatMap({ memory.link($0)?.ownPDF }) ?? memory.unlinkedPDFs[id] else { return }
        func keeps(_ own: SyncPDF?) -> Bool {
            guard let own else { return false }
            return own.fingerprint.location == pdf.fingerprint.location && !pdf.modified.isLater(than: own.modified)
        }
        if let ref = memory.ref(ofEntry: successor), var link = memory.link(ref) {
            guard !keeps(link.ownPDF) else { return }
            link.ownPDF = pdf
            await save(link, ref)
            mark(ref)
        } else if !keeps(memory.unlinkedPDFs[successor]), noteUnlinked(pdf, for: successor) {
            await saveUnlinked()
        }
    }

    /// The entry is gone, as the store reported (`entryDeleted`, `entryNotFound`): everything
    /// kept for it goes too.
    private func forgetUnlinked(_ id: UUID) async {
        memory.waiting[id] = nil
        lostMatches.remove(id)
        memory.notTakeable.remove(id)
        _ = removeUnlinked(id)
        if memory.released.removeValue(forKey: id) != nil { await saveUnlinked() }
        await updateEveryAccount { $0.declined = $0.declined.filter { $0.entryID != id } }
    }

    /// `isTakeable`, read from the entry as it is now.
    func refreshTakeable(_ id: UUID) async -> Bool {
        memory.noteTakeable(id, await companions.syncTarget(id).map(memory.deck(of:)))
        return memory.isTakeable(id)
    }
}

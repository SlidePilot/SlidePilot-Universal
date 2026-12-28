import Foundation

/// The decisions about entries that need no transport and no files: which record an entry without
/// a link gets, and what becomes of the record of a deleted entry (ADR 0025).
extension SyncMemory {
    /// What follows for an entry without a link that may be decided now.
    enum UnlinkedDecision: Equatable {
        /// Nothing to match and nothing to send.
        case nothing
        /// Decided again once its PDF is read.
        case needsFingerprint
        case attach(SyncLinkRef)
        /// No link and no record until the answer; asked only while a document holds the entry.
        case ask(Waiting)
        /// A new record of this name.
        case create(SyncLinkRef)
    }

    /// Decides which record an entry without a link belongs to: one decision of `SyncMatching`
    /// among the records without an entry.
    /// - Parameter isOpen: An open document holds the entry.
    func decision(forUnlinked id: UUID, holding deck: SyncedDeck, isOpen: Bool, inAccount accountID: String) -> UnlinkedDecision {
        let candidates = freeRecords(for: id, inAccount: accountID)
        guard !candidates.isEmpty || deck.hasContent else { return .nothing }
        guard let pdf = unlinkedPDFs[id] else { return .needsFingerprint }
        switch SyncMatching.decide(fingerprint: pdf.fingerprint, hasNotesOrDrawings: deck.hasNotesOrDrawings, candidates: candidates) {
        case (let candidate, .attach)?:
            return .attach(SyncLinkRef(account: accountID, name: candidate.id))
        case (let candidate, .ask(let joinsData))?:
            return .ask(Waiting(
                recordName: candidate.id, fileName: candidate.fingerprint.location.fileName, joinsData: joinsData,
                isOpen: isOpen, hasContent: deck.hasContent
            ))
        case nil:
            // A new record only for synced content; an empty entry may still get one later.
            guard deck.hasContent else { return .nothing }
            if let derived = SyncRecordName.derived(from: pdf.fingerprint) {
                // The record of this file, which this version cannot read (yet): the entry joins
                // it and waits instead of starting a second record beside it.
                let ref = SyncLinkRef(account: accountID, name: derived)
                if isUnreadableFreeRecord(ref) { return .attach(ref) }
            }
            return .create(SyncLinkRef(account: accountID, name: newRecordName(for: pdf, inAccount: accountID)))
        }
    }

    /// What becomes of the record of an entry that was deleted.
    enum DeletedEntryRecord: Equatable {
        /// An entry of another account (SET-07): deleted on this device only, released as a
        /// takeover would. A mark would wait until that account signs in here, maybe months
        /// later, and then delete on its devices by surprise.
        case releases
        /// Never sent: iCloud holds nothing of it.
        case forgets
        /// A deletion mark goes up; only another device's deletion mark deletes there (SET-07).
        case marks
        /// The record is deleted only if it expired too after the next fetch (SET-03).
        case checksExpiry
        /// With the switch off, after a take-over or for any other reason the entry is gone: the
        /// record stays in iCloud and only loses its link.
        case keeps
    }

    /// The rules of ADR 0025, "Deleting": content leaves a device only through a user action on a
    /// device that had seen it. When in doubt, keep.
    func record(ofDeleted link: SyncLink, at ref: SyncLinkRef, cause: CompanionDeletionCause) -> DeletedEntryRecord {
        switch cause {
        case .user where isEnabled && currentAccountID != nil && ref.account != currentAccountID: .releases
        case .user where isEnabled: link.mayBeInICloud ? .marks : .forgets
        case .expired: .checksExpiry
        case .user, .replaced, .sync: .keeps
        }
    }

    /// Records in the sync state without an entry on this device that can be matched: readable,
    /// not waiting for a deletion, an expiry check or a deletion mark, and not declined for `id`.
    /// In no order: the decision does not depend on it, and this runs for every such entry.
    func freeRecords(for id: UUID, inAccount accountID: String) -> [SyncMatching.Candidate<String>] {
        guard let account = accounts[accountID], !account.isFromLaterVersion else { return [] }
        return account.links.values.compactMap { link in
            guard let record = link.freeRecord, !account.declined.contains(SyncDeclinedPair(entryID: id, recordName: link.name))
            else { return nil }
            return SyncMatching.Candidate(id: link.name, fingerprint: record.fingerprint, hasNotesOrDrawings: record.content.hasNotesOrDrawings)
        }
    }

    /// A fetched record without an entry, not waiting for a deletion, whose payload this version
    /// cannot read yet: written by a later version, or not downloaded. It cannot be matched by its
    /// fingerprint, only by its name. A damaged record is not joined: the entry would only wait
    /// for Sync as New Copy, which a new record under another name does without asking.
    func isUnreadableFreeRecord(_ ref: SyncLinkRef) -> Bool {
        guard let link = self.link(ref), link.isFree, case .unreadable(let reason) = link.serverVersion else { return false }
        return reason != .unreadableRecord(isLaterVersion: false)
    }

    /// The name of a new record: derived from the PDF's file hash, so another device that creates
    /// a record for the same file uses the same name, and its save is refused and merged instead
    /// of a second record. Random for names only, or when the derived name is taken here or known
    /// to hold a deletion mark.
    func newRecordName(for pdf: SyncPDF, inAccount accountID: String) -> String {
        if let derived = SyncRecordName.derived(from: pdf.fingerprint), let account = accounts[accountID],
           account.links[derived].map(\.holdsNothing) ?? true, !markedNames.contains(SyncLinkRef(account: accountID, name: derived)),
           !account.laterVersionFiles.contains(SyncStateStore.fileName(of: derived)) {
            return derived
        }
        return UUID().uuidString
    }

    /// The fingerprint of an entry whose PDF is not found: of its link's own PDF, else of its
    /// record, else a full one kept for it. `nil` if there is none: NOTES-12 then works by name
    /// and pages.
    func lostFingerprint(of id: UUID) -> DeckFingerprint? {
        if let ref = ref(ofEntry: id), let link = link(ref) {
            if let own = link.ownPDF { return own.fingerprint }
            if let base = link.base { return base.fingerprint }
            if case .record(let record)? = link.fetched?.decoding { return record.fingerprint }
        }
        return unlinkedPDFs[id].map(\.fingerprint).flatMap { $0.isContentRead ? $0 : nil }
    }
}

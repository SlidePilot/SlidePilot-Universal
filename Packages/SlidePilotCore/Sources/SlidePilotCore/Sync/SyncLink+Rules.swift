import Foundation

/// The rules that need only one link: what its record tells this version, and what a fetched,
/// sent or interrupted version means for its base.
extension SyncLink {
    /// The fetched record as this version reads it.
    enum ServerVersion {
        case nothing
        case record(SyncRecord)
        case deletionMark
        /// Kept and never overwritten.
        case unreadable(SyncHoldReason)
    }

    var serverVersion: ServerVersion {
        guard let fetched else { return .nothing }
        return switch fetched.decoding {
        case .record(let record): .record(record)
        case .deletionMark: .deletionMark
        case .laterVersion: .unreadable(.unreadableRecord(isLaterVersion: true))
        case .damaged: .unreadable(isNotDownloaded ? .notDownloaded : .unreadableRecord(isLaterVersion: false))
        }
    }

    /// How many refetches of a record without its payload are asked for before it counts as
    /// damaged (the note and Sync as New Copy), so it never shows Syncing for good.
    static let notDownloadedRefetchLimit = 3

    /// The link's record is not downloaded yet and is fetched again: within the limit.
    var isNotDownloaded: Bool {
        fetched?.isNotDownloaded == true && missingPayloadFetches <= Self.notDownloadedRefetchLimit
    }

    /// The account may hold something of it: a version was fetched, or a send may have arrived.
    /// Otherwise it was never sent.
    var mayBeInICloud: Bool { fetched != nil || !unconfirmed.isEmpty }

    /// Without an entry and nothing due: its record may be matched (`freeRecord`,
    /// `isUnreadableFreeRecord`), or it holds nothing (`holdsNothing`).
    var isFree: Bool { entryID == nil && due == nil }

    /// The record, if it has no entry and can be matched.
    var freeRecord: SyncRecord? {
        guard isFree, case .record(let record) = serverVersion else { return nil }
        return record
    }

    /// A link that keeps nothing: no entry, no fetched record, no send that may have arrived, and
    /// nothing to send or delete. Left by a takeover of a first send that never arrived; it does
    /// not keep the name from a new record. Should that send have arrived after all, the save
    /// of the new record is refused and merged as a first conflict (`matchFirstConflict`).
    var holdsNothing: Bool {
        isFree && !mayBeInICloud
    }

    /// A deletion mark that is not needed any more: nothing this device saw is left in iCloud,
    /// or it cannot tell what it saw. The link keeps the record without a base or local side.
    mutating func endDeletionMark() {
        due = nil
        base = nil
        local = nil
    }

    /// Whether a version of the server holds one of this device's unconfirmed sends.
    func hasSend(in record: SyncServerRecord) -> Bool {
        guard let lineage = record.lineage else { return false }
        return unconfirmed.contains { lineage.descends(from: $0.lineage.revision) }
    }

    /// The base after the server confirmed `confirmed`: the send as this device keeps it, which
    /// lost its drawings if Save drawings was turned off since. Without that send its drawings
    /// are left out, so they merge as a first merge and are never taken as removed here.
    func confirmedBase(_ confirmed: SyncRecord, lineage: SyncLineage?, carriesDrawings: Bool) -> SyncRecord {
        if let sent = unconfirmed.last(where: { $0.lineage.revision == lineage?.revision })?.record {
            return carriesDrawings ? sent : sent.withoutDrawings()
        }
        return confirmed.withoutDrawings()
    }

    /// A fetched, conflicting or confirmed version whose lineage holds one of this device's
    /// unconfirmed sends descends from it: the newest such send is what both sides have in common,
    /// so it becomes the base, and it and every older send are done. A send that no fetched version
    /// descends from stays unconfirmed and changes nothing (it may still be on its way, or refused).
    mutating func adoptSentAncestor(carriesDrawings: Bool) {
        guard entryID != nil || due == .deletionMark, let lineage = fetched?.lineage,
              let index = unconfirmed.lastIndex(where: { lineage.descends(from: $0.lineage.revision) })
        else { return }
        let sent = unconfirmed[index].record
        base = carriesDrawings ? sent : sent.withoutDrawings()
        unconfirmed.removeFirst(index + 1)
    }

    /// The fingerprint of the local side (contract at `SyncMerge.merge`): that of `reference` (the
    /// base, or the record before the first merge) unless this device's own PDF changed since its
    /// last sync. Never compared with the record's fingerprint for this.
    mutating func localPDF(entry: CompanionEntry, reference: SyncRecord?) -> SyncPDF {
        guard let reference else {
            return ownPDF ?? SyncPDF(
                fingerprint: DeckFingerprint(unreadAt: DeckLocation(fileName: entry.pdf.fileName), pageCount: entry.pdf.pageCount),
                modified: nil as SyncTimestamp?
            )
        }
        let referencePDF = SyncPDF(fingerprint: reference.fingerprint, modified: reference.pdfModified)
        guard let own = ownPDF else { return referencePDF }
        if let synced = syncedOwnPDF {
            return own.isChanged(from: synced) ? own : referencePDF
        }
        // The first own fingerprint since the link is where changes count from, unless it read
        // a PDF that the record knows by its names only.
        if own.fingerprint.isContentRead, !reference.fingerprint.isContentRead { return own }
        syncedOwnPDF = own
        return referencePDF
    }

    /// After a crash between noting an apply and committing it: a unit that the apply changes
    /// tells whether the entry was written. `entry` is the one the crash left: a document that
    /// opened since has changed it, which says nothing about the apply.
    mutating func recoverApply(entry: CompanionEntry?) {
        guard let apply else { return }
        self.apply = nil
        guard let entry, let content = SyncedDeck(entry, includingDrawings: apply.local.content.drawings != nil)
        else {
            base = nil
            return
        }
        switch SyncApplyCheck.state(of: content, expected: apply.expected, applied: apply.local.content) {
        case .applied:
            base = apply.base
            local = apply.local
        case .notApplied:
            break
        case .unknown:
            // A merge without a base drops nothing.
            base = nil
        }
    }
}

extension SyncRecord {
    /// The empty side of a deletion: no content and no change dates, so it never wins over a
    /// change it did not know. Without drawings on a device that does not carry them, so such a
    /// device never deletes drawings.
    func emptied(carriesDrawings: Bool) -> SyncRecord {
        SyncRecord(
            fingerprint: fingerprint, pdfModified: pdfModified,
            content: SyncedDeck(settings: [:], drawings: carriesDrawings ? [:] : nil, lastOpened: content.lastOpened), dates: SyncChangeDates()
        )
    }

    /// Whether it differs from `remote` only in things that wait for the next real send: a
    /// `lastOpened` less than a day apart, or a fingerprint that is not due yet.
    func isDeferrable(comparedTo remote: SyncRecord, isFingerprintDue: Bool) -> Bool {
        let gap = abs(content.lastOpened.milliseconds - remote.content.lastOpened.milliseconds)
        let compared = gap < 24 * 60 * 60 * 1000 ? content.with(lastOpened: remote.content.lastOpened) : content
        let rest = SyncRecord(
            fingerprint: remote.fingerprint, pdfModified: remote.pdfModified, content: compared, dates: dates,
            passThrough: passThrough
        )
        guard rest == remote else { return false }
        let isFingerprintChanged = fingerprint != remote.fingerprint || pdfModified != remote.pdfModified
        return !(isFingerprintChanged && isFingerprintDue)
    }
}

extension SyncedDeck {
    func with(lastOpened: SyncTimestamp) -> SyncedDeck {
        SyncedDeck(settings: settings, notes: notes, drawings: drawings, lastOpened: lastOpened)
    }
}

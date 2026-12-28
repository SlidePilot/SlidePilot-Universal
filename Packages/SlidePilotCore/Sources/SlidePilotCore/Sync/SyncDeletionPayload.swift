import Foundation

/// What goes up for an entry the user deleted: the mark, or what iCloud holds that this device
/// never saw (`merge(base, empty, fetched)`), which then stays without an entry here.
enum SyncDeletionPayload {
    /// `link` as it is to be stored first; `nil` if it did not change.
    case send(SyncOutgoingRecord, link: SyncLink?)
    /// Nothing needs to go up: the link stays without its deletion mark.
    case ends(SyncLink)
    /// iCloud holds a deletion mark already: the link goes.
    case isMarked
    /// Never overwritten; waits until the reason is gone.
    case held(SyncHoldReason)

    init(for link: SyncLink, carriesDrawings: Bool, at date: Date, joiningNotes join: SyncEngine.JoinNotes) {
        self = Self.payload(for: link, carriesDrawings: carriesDrawings, at: date, joiningNotes: join)
    }

    private static func payload(
        for link: SyncLink, carriesDrawings: Bool, at date: Date, joiningNotes join: SyncEngine.JoinNotes
    ) -> SyncDeletionPayload {
        var link = link
        let lineage = SyncLineage.replacing(link.fetched?.lineage)
        func mark(changeTag: String?) -> SyncDeletionPayload {
            guard let payload = try? SyncRecord.deletionMark(deletedAt: SyncTimestamp(date), lineage: lineage) else { return .held(.notEncodable) }
            return .send(SyncOutgoingRecord(name: link.name, payload: payload, changeTag: changeTag), link: nil)
        }
        let remote: SyncRecord
        switch link.serverVersion {
        case .nothing:
            // Sent but never confirmed: the mark; if the server holds a version, it refuses the
            // save and the deletion is computed again with that one.
            return mark(changeTag: nil)
        case .deletionMark:
            return .isMarked
        case .unreadable(let reason):
            return .held(reason)
        case .record(let record):
            remote = record
        }
        let changeTag = link.fetched?.record.changeTag
        if remote.withoutPassThrough() == link.local {
            // What this device sent for the deletion is in iCloud (its confirmation was lost).
            link.endDeletionMark()
            return .ends(link)
        }
        guard let base = link.base else {
            // Without a base this device cannot tell what it saw: nothing is removed.
            link.endDeletionMark()
            return .ends(link)
        }
        let result: SyncMerge.Result
        do {
            result = try SyncMerge.merge(base: base, local: base.emptied(carriesDrawings: carriesDrawings), remote: remote, joiningNotes: join)
        } catch {
            return .held(.notMerged(error))
        }
        if result.record == remote {
            // iCloud holds only what this device never saw (also: what it sent for this deletion).
            link.endDeletionMark()
            link.unconfirmed = []
            return .ends(link)
        }
        if !result.record.content.hasContent { return mark(changeTag: changeTag) }
        guard let payload = try? result.record.encoded(lineage: lineage) else { return .held(.notEncodable) }
        // Kept apart from `unconfirmed`, which may make a record the base: this one never is.
        link.local = result.record
        return .send(SyncOutgoingRecord(name: link.name, payload: payload, changeTag: changeTag), link: link)
    }
}

import Foundation

public enum SyncMergeError: Error, Equatable, Sendable {
    /// Both sides have notes on this page that could not be joined. Keep the two decks apart.
    case notesNotJoined(page: Int)
}

/// Merges the data of a deck on this device with its iCloud record (SYNC-02). The table of rules is
/// in ADR 0025, "Merging".
///
/// Per unit, a side that did not change never overrides a side that did. When both changed, strokes
/// are combined, both texts of a page's notes are kept, and settings and backgrounds take the later
/// change. Without a base nothing is dropped.
///
/// Every device comes to the same result: another device that merges its own side with
/// `Result.record` gets the same record and has nothing to send.
public enum SyncMerge {
    public struct Result: Sendable, Equatable {
        /// What iCloud should hold.
        public let record: SyncRecord
        /// What this device should hold: the same, without drawings if it does not carry them, and
        /// without what this version cannot hold (`SyncRecord.passThrough`).
        public let local: SyncRecord
        /// Whether `local` has other content than this device now.
        public let needsApply: Bool
        /// Whether `record` differs from the one in iCloud, also if only in a date.
        public let needsSend: Bool
    }

    /// Joins two different, non-empty RTF notes, `first` on top; `nil` if it cannot. It joins by
    /// paragraphs (runs of lines between empty lines), because joined notes meet each other again
    /// (three devices, a refused save): if `first` holds every paragraph of `second`, it returns
    /// `first` unchanged, the same bytes; otherwise if `second` holds every paragraph of `first`,
    /// `second`; otherwise `first`, an empty line and the paragraphs of `second` that `first` does
    /// not hold. Otherwise a repeated merge would write text twice.
    public typealias JoinNotes = (_ first: Data, _ second: Data) -> Data?

    /// `base` is what this device last had in common with iCloud, without drawings if it did not
    /// carry them then; `nil` before the first merge.
    ///
    /// The `fingerprint` and `pdfModified` of `local` must be those of the base unless this device's
    /// own PDF changed since its last sync, in its content or its place in iCloud. Never pass the
    /// device's own ones only because its file name or place differs from the record's: two devices
    /// with different names or places would rewrite the record in turns, each as "local changed".
    public static func merge(
        base: SyncRecord?, local: SyncRecord, remote: SyncRecord, joiningNotes join: JoinNotes
    ) throws(SyncMergeError) -> Result {
        let isLocalOpenedLast = local.content.lastOpened > remote.content.lastOpened
        var dates = SyncChangeDates()

        // Each setting this version syncs is one unit. A remote value that this version cannot read
        // takes part like any other value, with its own date; only a winning one goes to the result's
        // pass-through part instead of the deck. Base and local never hold such values. Settings
        // this version does not sync are carried from the remote untouched.
        var settings: [String: JSONValue] = [:]
        var passThrough = remote.passThrough
        passThrough.values = passThrough.values.filter { !DocumentSettings.syncedKeys.contains($0.key) }
        passThrough.dates = passThrough.dates.filter { !DocumentSettings.syncedKeys.contains($0.key) }
        let settingKeys = [local, remote].flatMap { Array($0.content.settings.keys) + Array($0.dates.settings.keys) }
            + remote.passThrough.values.keys + remote.passThrough.dates.keys
        for key in Set(settingKeys).filter(DocumentSettings.syncedKeys.contains).sorted() {
            let localUnit = Dated(value: local.content.settings[key], date: local.dates.settings[key])
            let remoteUnit = Dated(
                value: remote.content.settings[key] ?? remote.passThrough.values[key],
                date: remote.dates.settings[key] ?? remote.passThrough.dates[key]
            )
            let merged = if let base {
                Dated.merged(base: base.content.settings[key], local: localUnit, remote: remoteUnit)
            } else {
                Dated.united(localUnit, remoteUnit, prefersLocal: prefersLocal(
                    localUnit, hasValue: localUnit.value != nil, over: remoteUnit, hasValue: remoteUnit.value != nil,
                    isLocalOpenedLast: isLocalOpenedLast
                ))
            }
            if let value = merged.value, !DocumentSettings.holds(value, forKey: key) {
                passThrough.values[key] = value
                passThrough.dates[key] = merged.date
            } else {
                settings[key] = merged.value
                dates.settings[key] = merged.date
            }
        }

        var notes: [Int: SyncedPageNotes] = [:]
        let notePages = [local, remote].flatMap { Array($0.content.notes.keys) + Array($0.dates.notes.keys) }
        for page in Set(notePages).sorted() {
            let localUnit = Dated(value: local.content.notes[page] ?? SyncedPageNotes(), date: local.dates.notes[page])
            let remoteUnit = Dated(value: remote.content.notes[page] ?? SyncedPageNotes(), date: remote.dates.notes[page])
            let merged: Dated<SyncedPageNotes>
            if let base {
                guard let notes = mergedNotes(
                    base: base.content.notes[page] ?? SyncedPageNotes(), local: localUnit, remote: remoteUnit, join: join
                ) else { throw .notesNotJoined(page: page) }
                merged = notes
            } else if let united = unitedNotes(
                localUnit, remoteUnit,
                isLocalFirst: prefersLocal(localUnit, hasValue: true, over: remoteUnit, hasValue: true, isLocalOpenedLast: isLocalOpenedLast),
                join: join
            ) {
                merged = united
            } else {
                throw .notesNotJoined(page: page)
            }
            notes[page] = merged.value
            dates.notes[page] = merged.date
        }

        let drawings = mergedDrawings(
            base: base, local: local, remote: remote, isLocalOpenedLast: isLocalOpenedLast, dates: &dates.backgrounds
        )
        let pdf = mergedFingerprint(base: base, local: local, remote: remote)
        let record = SyncRecord(
            fingerprint: pdf.value, pdfModified: pdf.date,
            content: SyncedDeck(
                settings: settings, notes: notes, drawings: drawings, lastOpened: max(local.content.lastOpened, remote.content.lastOpened)
            ),
            dates: dates, passThrough: passThrough
        )
        let newLocal = (local.content.drawings == nil ? record.withoutDrawings() : record).withoutPassThrough()
        return Result(
            record: record, local: newLocal, needsApply: newLocal.content != local.content, needsSend: record != remote
        )
    }

    /// Without a base, whether the local side of a unit comes first (ADR 0025, "Merging", last
    /// column): a side without a value never wins over one with; between two values the later
    /// change date, and the side opened last where a date is missing or both are equal.
    private static func prefersLocal<Value>(
        _ local: Dated<Value>, hasValue localHasValue: Bool, over remote: Dated<Value>, hasValue remoteHasValue: Bool,
        isLocalOpenedLast: Bool
    ) -> Bool {
        guard remoteHasValue else { return true }
        guard localHasValue else { return false }
        if let localDate = local.date, let remoteDate = remote.date, localDate != remoteDate {
            return localDate > remoteDate
        }
        return isLocalOpenedLast
    }

    /// The notes of a page with a base. If both sides changed them, the text and the separate flag
    /// merge on their own and both texts are kept: emptying a page never wins over a change of the
    /// other device, and two texts are joined, the one with the later change first (with equal
    /// dates the remote one). `nil` if they cannot be joined.
    ///
    /// When the join gives back the text of the base (each side removed another paragraph), the
    /// device that merges next sees the record unchanged and keeps its own text. The devices agree
    /// one round later; a paragraph is then gone only because a device that had it removed it.
    private static func mergedNotes(
        base: SyncedPageNotes, local: Dated<SyncedPageNotes>, remote: Dated<SyncedPageNotes>, join: JoinNotes
    ) -> Dated<SyncedPageNotes>? {
        if local.value == remote.value { return .equal(local, remote) }
        if remote.value == base { return local }
        if local.value == base { return remote }
        let (localText, remoteText) = (local.value.text, remote.value.text)
        let text: Data
        if localText == remoteText || remoteText == base.text {
            text = localText
        } else if localText == base.text {
            text = remoteText
        } else if localText.isEmpty || remoteText.isEmpty {
            // Both changed it: emptying a page never wins over a change of the other device.
            text = localText.isEmpty ? remoteText : localText
        } else {
            let isLocalFirst = local.date.isLater(than: remote.date)
            guard let joined = isLocalFirst ? join(localText, remoteText) : join(remoteText, localText), !joined.isEmpty
            else { return nil }
            text = joined
        }
        // A side can only have changed the flag away from the base.
        let isSeparate = remote.value.isSeparate == base.isSeparate ? local.value.isSeparate : remote.value.isSeparate
        let notes = SyncedPageNotes(text: text, isSeparate: isSeparate)
        // The date of the side whose value it is, so that the other device gets the same one.
        if notes == remote.value { return remote }
        if notes == local.value { return local }
        return Dated(value: notes, date: local.date.later(remote.date))
    }

    /// The notes of a page without a base: both texts are kept. `nil` if they cannot be joined.
    private static func unitedNotes(
        _ local: Dated<SyncedPageNotes>, _ remote: Dated<SyncedPageNotes>, isLocalFirst: Bool, join: JoinNotes
    ) -> Dated<SyncedPageNotes>? {
        if local.value == remote.value { return .equal(local, remote) }
        let (localText, remoteText) = (local.value.text, remote.value.text)
        let text: Data
        if localText == remoteText || remoteText.isEmpty {
            text = localText
        } else if localText.isEmpty {
            text = remoteText
        } else {
            guard let joined = isLocalFirst ? join(localText, remoteText) : join(remoteText, localText), !joined.isEmpty
            else { return nil }
            text = joined
        }
        let united = SyncedPageNotes(text: text, isSeparate: local.value.isSeparate || remote.value.isSeparate)
        // The date of the side whose value it is, so that the other device gets the same one.
        if united == remote.value { return remote }
        if united == local.value { return local }
        return Dated(value: united, date: local.date.later(remote.date))
    }

    /// Fills `dates` with those of the backgrounds.
    private static func mergedDrawings(
        base: SyncRecord?, local: SyncRecord, remote: SyncRecord, isLocalOpenedLast: Bool, dates: inout [Int: SyncTimestamp]
    ) -> [Int: SyncedPageDrawing]? {
        // A side without drawings says nothing about them, so those of the other side stay.
        guard let localDrawings = local.content.drawings else {
            dates = remote.dates.backgrounds
            return remote.content.drawings
        }
        guard let remoteDrawings = remote.content.drawings else {
            dates = local.dates.backgrounds
            return localDrawings
        }
        // Without drawings in the base this is their first merge, also if the rest has a base.
        let baseDrawings = base?.content.drawings
        let dated = Set(local.dates.backgrounds.keys).union(remote.dates.backgrounds.keys)
        var pages: [Int: SyncedPageDrawing] = [:]
        for page in dated.union(localDrawings.keys).union(remoteDrawings.keys) {
            let localUnit = Dated(value: localDrawings.background(onPage: page), date: local.dates.backgrounds[page])
            let remoteUnit = Dated(value: remoteDrawings.background(onPage: page), date: remote.dates.backgrounds[page])
            let background = if let baseDrawings {
                Dated.merged(base: baseDrawings.background(onPage: page), local: localUnit, remote: remoteUnit)
            } else {
                Dated.united(
                    localUnit, remoteUnit,
                    prefersLocal: prefersLocal(
                        localUnit, hasValue: localDrawings[page] != nil, over: remoteUnit, hasValue: remoteDrawings[page] != nil,
                        isLocalOpenedLast: isLocalOpenedLast
                    )
                )
            }
            dates[page] = background.date
            func strokes(_ canvas: KeyPath<SyncedPageDrawing, [SyncedStroke]>) -> [SyncedStroke] {
                mergedStrokes(
                    base: baseDrawings?[page]?[keyPath: canvas] ?? [],
                    local: localDrawings[page]?[keyPath: canvas] ?? [], remote: remoteDrawings[page]?[keyPath: canvas] ?? []
                )
            }
            pages[page] = SyncedPageDrawing(
                background: background.value, slideStrokes: strokes(\.slideStrokes), whiteStrokes: strokes(\.whiteStrokes)
            )
        }
        return pages
    }

    /// The remote strokes that stay, then those only this device has. With an empty base, as in a
    /// first merge, no stroke counts as removed.
    private static func mergedStrokes(base: [SyncedStroke], local: [SyncedStroke], remote: [SyncedStroke]) -> [SyncedStroke] {
        if local == remote || remote == base { return local }
        if local == base { return remote }
        let baseIDs = Set(base.map(\.identity))
        let localIDs = Set(local.map(\.identity))
        let remoteIDs = Set(remote.map(\.identity))
        return remote.filter { !baseIDs.contains($0.identity) || localIDs.contains($0.identity) }
            + local.filter { !baseIDs.contains($0.identity) && !remoteIDs.contains($0.identity) }
    }

    /// Its date is the PDF's modification date. Unlike a change date, a missing one is unknown and
    /// not old, so then the remote fingerprint stays.
    private static func mergedFingerprint(base: SyncRecord?, local: SyncRecord, remote: SyncRecord) -> Dated<DeckFingerprint> {
        let localUnit = Dated(value: local.fingerprint, date: local.pdfModified)
        let remoteUnit = Dated(value: remote.fingerprint, date: remote.pdfModified)
        if local.fingerprint == remote.fingerprint { return .equal(localUnit, remoteUnit) }
        if remote.fingerprint == base?.fingerprint { return localUnit }
        if local.fingerprint == base?.fingerprint { return remoteUnit }
        guard let localDate = local.pdfModified, let remoteDate = remote.pdfModified else { return remoteUnit }
        return localDate > remoteDate ? localUnit : remoteUnit
    }
}

/// The value of a unit on one side and when it changed.
private struct Dated<Value: Equatable> {
    var value: Value
    var date: SyncTimestamp?

    /// Both sides have the same value.
    static func equal(_ local: Dated, _ remote: Dated) -> Dated {
        Dated(value: remote.value, date: local.date.later(remote.date))
    }

    static func merged(base: Value, local: Dated, remote: Dated) -> Dated {
        if local.value == remote.value { return equal(local, remote) }
        if remote.value == base { return local }
        if local.value == base { return remote }
        return local.date.isLater(than: remote.date) ? local : remote
    }

    /// Without a base.
    static func united(_ local: Dated, _ remote: Dated, prefersLocal: Bool) -> Dated {
        if local.value == remote.value { return equal(local, remote) }
        return prefersLocal ? local : remote
    }
}

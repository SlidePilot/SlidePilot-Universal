import Foundation

/// What iCloud stores for one deck (SYNC-02, ADR 0025). The local side and the base of a merge
/// have the same form: what this device would store, and what it last had in common with iCloud.
///
/// Every new field, and every new value of an existing one, needs a new `formatVersion`. An older
/// app ignores a field it does not know and would drop it when it writes the record; a record of a
/// later version it never writes. Settings are the exception: a setting or a value that a later
/// version added passes through this version unchanged (`passThrough`).
///
/// Holds the user's notes and file names: never log it.
public struct SyncRecord: Sendable, Equatable {
    public static let formatVersion = 1

    public let fingerprint: DeckFingerprint
    /// The modification date of the PDF that `fingerprint` was computed from, if known.
    public let pdfModified: SyncTimestamp?
    public private(set) var content: SyncedDeck
    public private(set) var dates: SyncChangeDates
    /// The settings of the payload that this version cannot hold, with their dates. Only records
    /// from and for the server have them; the copies on the device (base, local side) never do, so
    /// that after an update that learns a setting the base does not claim this device held it.
    public private(set) var passThrough: SyncPassThroughSettings

    public init(
        fingerprint: DeckFingerprint, pdfModified: SyncTimestamp?, content: SyncedDeck, dates: SyncChangeDates,
        passThrough: SyncPassThroughSettings = SyncPassThroughSettings()
    ) {
        self.fingerprint = fingerprint
        self.pdfModified = pdfModified
        self.content = content
        self.dates = dates
        self.passThrough = passThrough
    }

    /// The same as the device keeps it (see `passThrough`).
    public func withoutPassThrough() -> SyncRecord {
        var record = self
        record.passThrough = SyncPassThroughSettings()
        return record
    }

    /// The same without drawings and their dates. The base has to become this as soon as Save
    /// drawings is turned off (DRAW-06), also if nothing syncs before it is turned on again:
    /// otherwise the deleted drawings would count as removed by the user and leave iCloud too.
    public func withoutDrawings() -> SyncRecord {
        var record = self
        record.content = content.withoutDrawings()
        record.dates.backgrounds = [:]
        return record
    }
}

/// Settings of a payload that this app version cannot hold: a setting it does not sync, or a value
/// that does not decode and encode again to itself (`DocumentSettings.holds(_:forKey:)`), as a later
/// version may write. They go back to the server unchanged, and no comparison of decks sees them. A
/// setting that this version syncs counts as not saved on this device while its value is here.
public struct SyncPassThroughSettings: Sendable, Equatable {
    public internal(set) var values: [String: JSONValue] = [:]
    /// Also of settings without a value.
    public internal(set) var dates: [String: SyncTimestamp] = [:]

    public init() {}

    public var isEmpty: Bool { values.isEmpty && dates.isEmpty }
}

/// Where a version of a record comes from (ADR 0025, The engine). Not content: a record's
/// equality, the merge and the decision to send never see it. It lives in the payload beside the
/// record, so a device can tell that a version on the server descends from one of its own sends
/// whose confirmation it never got.
public struct SyncLineage: Sendable, Equatable {
    /// At most this many ancestors are kept, newest first.
    public static let ancestorLimit = 64

    /// A random ID, made when the payload was built. Random rather than counted per device: a
    /// sync state copied to another Mac (a migration) would repeat a device's IDs, and a wrong
    /// "descends from my send" would replace text that was never sent.
    public let revision: String
    /// The revisions of the versions this one replaced on the server, newest first.
    public let ancestors: [String]

    public init(revision: String, ancestors: [String]) {
        self.revision = revision
        self.ancestors = Array(ancestors.prefix(Self.ancestorLimit))
    }

    /// The lineage of a new version that replaces `replaced` on the server (`nil`: a record with
    /// no version there yet).
    public static func replacing(_ replaced: SyncLineage?) -> SyncLineage {
        SyncLineage(
            revision: UUID().uuidString,
            ancestors: replaced.map { [$0.revision] + $0.ancestors } ?? []
        )
    }

    /// Whether this version is `revision` or descends from it.
    public func descends(from revision: String) -> Bool {
        self.revision == revision || ancestors.contains(revision)
    }
}

/// What the bytes of a record turned out to be.
public enum SyncRecordDecoding: Sendable, Equatable {
    case record(SyncRecord)
    /// The user deleted the deck's data on a device that had seen it (SET-07). Only the date and the
    /// lineage stay: no names, fingerprint or content. Marks stay in iCloud for good.
    case deletionMark(deleted: SyncTimestamp)
    /// Written by a later app version. Keep `data` as it is; never apply or overwrite the record.
    case laterVersion(Int, data: Data)
    /// Skip it.
    case damaged
}

extension SyncRecord {
    /// The payload. Every payload that goes to the server carries a `lineage`; stored copies on
    /// the device (a base, the local side) have none.
    public func encoded(lineage: SyncLineage? = nil) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var payload = Payload(self)
        payload.revision = lineage?.revision
        payload.ancestors = lineage?.ancestors
        return try encoder.encode(payload)
    }

    public static func decode(_ data: Data) -> SyncRecordDecoding { read(data).decoding }

    /// The lineage of a record's or a mark's payload; `nil` for a payload without one or of a later
    /// format version.
    public static func lineage(of data: Data) -> SyncLineage? { read(data).lineage }

    /// What a payload says and where it comes from. A record is parsed once: with drawings that
    /// takes most of the time of a launch or a fetch. Anything else is small or rare.
    static func read(_ data: Data) -> (decoding: SyncRecordDecoding, lineage: SyncLineage?) {
        if let payload = try? JSONDecoder().decode(Payload.self, from: data),
           payload.formatVersion >= 1, payload.formatVersion <= formatVersion, let record = try? payload.record() {
            return (.record(record), payload.revision.map { SyncLineage(revision: $0, ancestors: payload.ancestors ?? []) })
        }
        return (decodingWithoutRecord(data), lineageAlone(data))
    }

    private static func lineageAlone(_ data: Data) -> SyncLineage? {
        guard let fields = try? JSONDecoder().decode(LineageOnly.self, from: data),
              fields.formatVersion >= 1, fields.formatVersion <= formatVersion, let revision = fields.revision
        else { return nil }
        return SyncLineage(revision: revision, ancestors: fields.ancestors ?? [])
    }

    private struct LineageOnly: Decodable {
        var formatVersion: Int
        var revision: String?
        var ancestors: [String]?
    }

    /// The payload of a deletion mark (`SyncRecordDecoding.deletionMark`).
    /// `lineage` is built as for a record: it replaces the version the mark overwrites.
    public static func deletionMark(deletedAt date: SyncTimestamp, lineage: SyncLineage) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(DeletionMark(
            formatVersion: formatVersion, deleted: date.milliseconds, revision: lineage.revision, ancestors: lineage.ancestors
        ))
    }

    /// For data that is no record of this version.
    private static func decodingWithoutRecord(_ data: Data) -> SyncRecordDecoding {
        let decoder = JSONDecoder()
        guard let version = try? decoder.decode(VersionOnly.self, from: data).formatVersion, version >= 1 else { return .damaged }
        guard version <= formatVersion else { return .laterVersion(version, data: data) }
        if let mark = try? decoder.decode(DeletionMark.self, from: data), let date = SyncTimestamp(milliseconds: mark.deleted) {
            return .deletionMark(deleted: date)
        }
        return .damaged
    }

    /// Exactly these keys (the lineage may be missing); anything else is no mark.
    private struct DeletionMark: Codable {
        var formatVersion: Int
        var deleted: Int
        var revision: String?
        var ancestors: [String]?

        enum CodingKeys: String, CodingKey { case formatVersion, deleted, revision, ancestors }

        init(formatVersion: Int, deleted: Int, revision: String?, ancestors: [String]?) {
            self.formatVersion = formatVersion
            self.deleted = deleted
            self.revision = revision
            self.ancestors = ancestors
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: AnyKey.self)
            let keys = Set(container.allKeys.map(\.stringValue))
            guard keys.isSuperset(of: ["formatVersion", "deleted"]),
                  keys.isSubset(of: ["formatVersion", "deleted", "revision", "ancestors"])
            else { throw InvalidPayload() }
            let keyed = try decoder.container(keyedBy: CodingKeys.self)
            formatVersion = try keyed.decode(Int.self, forKey: .formatVersion)
            deleted = try keyed.decode(Int.self, forKey: .deleted)
            revision = try keyed.decodeIfPresent(String.self, forKey: .revision)
            ancestors = try keyed.decodeIfPresent([String].self, forKey: .ancestors)
        }
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private struct VersionOnly: Decodable {
        var formatVersion: Int
    }

    private struct InvalidPayload: Error {}

    /// The JSON shape. Part of the iCloud record, so keys and value types must not change after the
    /// first release. Times are milliseconds since 1970.
    private struct Payload: Codable {
        struct Notes: Codable {
            var page: Int
            /// RTF in base 64.
            var text: Data
            var isSeparate: Bool

            enum CodingKeys: String, CodingKey { case page, text, isSeparate }
        }

        struct PageDate: Codable {
            var page: Int
            var time: Int

            enum CodingKeys: String, CodingKey { case page, time }
        }

        struct Dates: Codable {
            /// By setting name.
            var settings: [String: Int]
            var notes: [PageDate]
            var backgrounds: [PageDate]

            enum CodingKeys: String, CodingKey { case settings, notes, backgrounds }
        }

        var formatVersion: Int
        var fingerprint: DeckFingerprint
        var pdfModified: Int?
        var lastOpened: Int
        /// By setting name, in the canonical form of `DocumentSettings.canonicalValues()`, also those
        /// that this version cannot hold.
        var settings: [String: JSONValue]
        var notes: [Notes]
        /// As in a companion file. Missing if no device that carries drawings wrote the record.
        var drawings: CompanionDrawings?
        var changeDates: Dates
        /// `SyncLineage`; missing in stored copies.
        var revision: String?
        var ancestors: [String]?

        enum CodingKeys: String, CodingKey {
            case formatVersion, fingerprint, pdfModified, lastOpened, settings, notes, drawings, changeDates, revision, ancestors
        }

        init(_ record: SyncRecord) {
            let content = record.content
            let dates = record.dates
            func pageDates(_ dates: [Int: SyncTimestamp]) -> [PageDate] {
                dates.sorted { $0.key < $1.key }.map { PageDate(page: $0.key, time: $0.value.milliseconds) }
            }
            formatVersion = SyncRecord.formatVersion
            fingerprint = record.fingerprint
            pdfModified = record.pdfModified?.milliseconds
            lastOpened = content.lastOpened.milliseconds
            // Disjoint: the merge drops from `passThrough` what the deck holds.
            settings = record.passThrough.values.merging(content.settings) { _, held in held }
            notes = content.notes.sorted { $0.key < $1.key }.map {
                Notes(page: $0.key, text: $0.value.text, isSeparate: $0.value.isSeparate)
            }
            drawings = content.drawings.map { CompanionDrawings(pages: $0.mapValues(\.pageDrawing)) }
            changeDates = Dates(
                settings: record.passThrough.dates.merging(dates.settings) { _, held in held }.mapValues(\.milliseconds),
                notes: pageDates(dates.notes), backgrounds: pageDates(dates.backgrounds)
            )
        }

        /// Strict: a record with an impossible value is damaged as a whole. Reading that value as
        /// "not there" would look like a removal and spread to the other devices.
        func record() throws -> SyncRecord {
            func time(_ milliseconds: Int) throws -> SyncTimestamp {
                guard let time = SyncTimestamp(milliseconds: milliseconds) else { throw InvalidPayload() }
                return time
            }
            func byPage<Value>(_ pairs: [(Int, Value)]) throws -> [Int: Value] {
                try Dictionary(pairs) { _, _ in throw InvalidPayload() }
            }
            var pages: [Int: SyncedPageDrawing]?
            if let drawings {
                guard let synced = SyncedDeck.pages(of: drawings) else { throw InvalidPayload() }
                pages = synced
            }
            // Each setting is held or passes through, with its date. A date without a value belongs to
            // the deck if this version syncs the setting: it was removed.
            var held: [String: JSONValue] = [:]
            var passThrough = SyncPassThroughSettings()
            for (key, value) in settings {
                if DocumentSettings.holds(value, forKey: key) {
                    held[key] = value
                } else {
                    passThrough.values[key] = value
                }
            }
            var settingDates: [String: SyncTimestamp] = [:]
            for (key, milliseconds) in changeDates.settings {
                let date = try time(milliseconds)
                if DocumentSettings.syncedKeys.contains(key) && passThrough.values[key] == nil {
                    settingDates[key] = date
                } else {
                    passThrough.dates[key] = date
                }
            }
            let content = SyncedDeck(
                settings: held,
                notes: try byPage(notes.map { ($0.page, SyncedPageNotes(text: $0.text, isSeparate: $0.isSeparate)) }),
                drawings: pages, lastOpened: try time(lastOpened)
            )
            var dates = SyncChangeDates()
            dates.settings = settingDates
            dates.notes = try byPage(changeDates.notes.map { ($0.page, try time($0.time)) })
            dates.backgrounds = try byPage(changeDates.backgrounds.map { ($0.page, try time($0.time)) })
            guard content.hasValidPages, dates.hasValidPages else { throw InvalidPayload() }
            return SyncRecord(
                fingerprint: fingerprint, pdfModified: try pdfModified.map(time), content: content, dates: dates, passThrough: passThrough
            )
        }
    }
}

import Foundation

/// What iCloud stores for one deck (SYNC-02, ADR 0025). The local side and the base of a merge
/// have the same form: what this device would store, and what it last had in common with iCloud.
///
/// Every new field, and every new value of an existing one, needs a new `formatVersion`. An older
/// app ignores a field it does not know and would drop it when it writes the record; a record of a
/// later version it never writes.
///
/// Holds the user's notes and file names: never log it.
public struct SyncRecord: Sendable, Equatable {
    public static let formatVersion = 1

    public let fingerprint: DeckFingerprint
    /// The modification date of the PDF that `fingerprint` was computed from, if known.
    public let pdfModified: SyncTimestamp?
    public private(set) var content: SyncedDeck
    public private(set) var dates: SyncChangeDates

    public init(fingerprint: DeckFingerprint, pdfModified: SyncTimestamp?, content: SyncedDeck, dates: SyncChangeDates) {
        self.fingerprint = fingerprint
        self.pdfModified = pdfModified
        self.content = content
        self.dates = dates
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

/// What the bytes of a record turned out to be.
public enum SyncRecordDecoding: Sendable, Equatable {
    case record(SyncRecord)
    /// The user deleted the deck's data on a device that had seen it (SET-07). Only the date stays:
    /// no names, fingerprint or content. Marks stay in iCloud for good.
    case deletionMark(deleted: SyncTimestamp)
    /// Written by a later app version. Keep `data` as it is; never apply or overwrite the record.
    case laterVersion(Int, data: Data)
    /// Skip it.
    case damaged
}

extension SyncRecord {
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Payload(self))
    }

    /// The payload of a deletion mark (`SyncRecordDecoding.deletionMark`).
    public static func deletionMark(deletedAt date: SyncTimestamp) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(DeletionMark(formatVersion: formatVersion, deleted: date.milliseconds))
    }

    public static func decode(_ data: Data) -> SyncRecordDecoding {
        let decoder = JSONDecoder()
        guard let version = try? decoder.decode(VersionOnly.self, from: data).formatVersion, version >= 1 else { return .damaged }
        guard version <= formatVersion else { return .laterVersion(version, data: data) }
        if let record = try? decoder.decode(Payload.self, from: data).record() {
            return .record(record)
        }
        if let mark = try? decoder.decode(DeletionMark.self, from: data), let date = SyncTimestamp(milliseconds: mark.deleted) {
            return .deletionMark(deleted: date)
        }
        return .damaged
    }

    /// Exactly these two keys; anything else is no mark.
    private struct DeletionMark: Codable {
        var formatVersion: Int
        var deleted: Int

        enum CodingKeys: String, CodingKey { case formatVersion, deleted }

        init(formatVersion: Int, deleted: Int) {
            self.formatVersion = formatVersion
            self.deleted = deleted
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: AnyKey.self)
            guard Set(container.allKeys.map(\.stringValue)) == ["formatVersion", "deleted"] else { throw InvalidPayload() }
            let keyed = try decoder.container(keyedBy: CodingKeys.self)
            formatVersion = try keyed.decode(Int.self, forKey: .formatVersion)
            deleted = try keyed.decode(Int.self, forKey: .deleted)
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
        struct Settings: Codable {
            var notesMode: NotesMode?
            var notesPosition: NotesPosition?
            var groupsBuildSteps: Bool?

            enum CodingKeys: String, CodingKey { case notesMode, notesPosition, groupsBuildSteps }
        }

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
            var notesMode: Int?
            var notesPosition: Int?
            var groupsBuildSteps: Int?
            var notes: [PageDate]
            var backgrounds: [PageDate]

            enum CodingKeys: String, CodingKey { case notesMode, notesPosition, groupsBuildSteps, notes, backgrounds }
        }

        var formatVersion: Int
        var fingerprint: DeckFingerprint
        var pdfModified: Int?
        var lastOpened: Int
        var settings: Settings
        var notes: [Notes]
        /// As in a companion file. Missing if no device that carries drawings wrote the record.
        var drawings: CompanionDrawings?
        var changeDates: Dates

        enum CodingKeys: String, CodingKey {
            case formatVersion, fingerprint, pdfModified, lastOpened, settings, notes, drawings, changeDates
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
            settings = Settings(
                notesMode: content.notesMode, notesPosition: content.notesPosition, groupsBuildSteps: content.groupsBuildSteps
            )
            notes = content.notes.sorted { $0.key < $1.key }.map {
                Notes(page: $0.key, text: $0.value.text, isSeparate: $0.value.isSeparate)
            }
            drawings = content.drawings.map { CompanionDrawings(pages: $0.mapValues(\.pageDrawing)) }
            changeDates = Dates(
                notesMode: dates.notesMode?.milliseconds, notesPosition: dates.notesPosition?.milliseconds,
                groupsBuildSteps: dates.groupsBuildSteps?.milliseconds,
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
            let content = SyncedDeck(
                notesMode: settings.notesMode, notesPosition: settings.notesPosition, groupsBuildSteps: settings.groupsBuildSteps,
                notes: try byPage(notes.map { ($0.page, SyncedPageNotes(text: $0.text, isSeparate: $0.isSeparate)) }),
                drawings: pages, lastOpened: try time(lastOpened)
            )
            var dates = SyncChangeDates()
            dates.notesMode = try changeDates.notesMode.map(time)
            dates.notesPosition = try changeDates.notesPosition.map(time)
            dates.groupsBuildSteps = try changeDates.groupsBuildSteps.map(time)
            dates.notes = try byPage(changeDates.notes.map { ($0.page, try time($0.time)) })
            dates.backgrounds = try byPage(changeDates.backgrounds.map { ($0.page, try time($0.time)) })
            guard content.hasValidPages, dates.hasValidPages else { throw InvalidPayload() }
            return SyncRecord(fingerprint: fingerprint, pdfModified: try pdfModified.map(time), content: content, dates: dates)
        }
    }
}

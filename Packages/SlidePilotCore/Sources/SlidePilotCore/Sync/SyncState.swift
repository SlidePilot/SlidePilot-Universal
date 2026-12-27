import CryptoKit
import Foundation
import os

/// Problems of the sync state; they never reach the user. Never log records, notes or names.
let syncLog = Logger(subsystem: "SlidePilot", category: "Sync")

/// A PDF's fingerprint with the modification date of the file it was computed from.
public struct SyncPDF: Sendable, Equatable {
    public let fingerprint: DeckFingerprint
    public let modified: SyncTimestamp?

    public init(fingerprint: DeckFingerprint, modified: Date?) {
        self.fingerprint = fingerprint
        self.modified = modified.map { SyncTimestamp($0) }
    }

    init(fingerprint: DeckFingerprint, modified: SyncTimestamp?) {
        self.fingerprint = fingerprint
        self.modified = modified
    }

    /// Whether this is another version of the PDF than `other`, by its content or its place in
    /// iCloud (ADR 0025). Names of local files differ between devices and do not count.
    func isChanged(from other: SyncPDF) -> Bool {
        let (new, old) = (fingerprint, other.fingerprint)
        if new.algorithm != old.algorithm || new.isContentRead != old.isContentRead || new.pageCount != old.pageCount
            || new.fileHash != old.fileHash || new.textHash != old.textHash || new.pageHashes != old.pageHashes {
            return true
        }
        let isInCloud = new.location.storage != nil || old.location.storage != nil
        return isInCloud && new.location != old.location
    }
}

/// A record as the server holds it, with what its payload says: decoded once, when it arrives or
/// is loaded, and never again. Holds notes and names: never log it.
struct SyncServerRecord: Sendable, Equatable {
    let record: SyncFetchedRecord
    let decoding: SyncRecordDecoding
    let lineage: SyncLineage?

    init(_ record: SyncFetchedRecord) {
        self.record = record
        decoding = SyncRecord.decode(record.payload)
        lineage = SyncRecord.lineage(of: record.payload)
    }

    var name: String { record.name }

    /// Its payload did not arrive (its asset was missing): not damaged, only not downloaded;
    /// fetched again (`SyncEngine.scheduleAllPending`).
    var isNotDownloaded: Bool { record.payload.isEmpty }

    /// The rest follows from the record.
    static func == (first: SyncServerRecord, second: SyncServerRecord) -> Bool { first.record == second.record }
}

/// One record in the sync state of an account, and the companion entry it is linked to (SYNC-02).
/// Holds notes and names: never log it.
struct SyncLink: Sendable, Equatable {
    /// An apply that was noted but not committed yet (crash safety, ADR 0025).
    struct Apply: Sendable, Equatable {
        /// The base and local content after the apply, without `SyncRecord.passThrough`.
        let base: SyncRecord?
        let local: SyncRecord
        /// The entry's content that the apply replaces.
        let expected: SyncedDeck

        init(base: SyncRecord?, local: SyncRecord, expected: SyncedDeck) {
            self.base = base?.withoutPassThrough()
            self.local = local.withoutPassThrough()
            self.expected = expected
        }
    }

    let name: String
    /// `nil` for a record whose PDF this device has not opened: it lives in the sync state only.
    var entryID: UUID?
    /// The record as last fetched or confirmed, also when this version cannot read it.
    var fetched: SyncServerRecord?
    /// What this device last had in common with iCloud, without drawings if it does not carry them.
    /// Like `local`, never with `SyncRecord.passThrough`: after an update that learns a setting, the
    /// base must not claim that this device held it, or the setting would read as removed here.
    var base: SyncRecord? {
        didSet { if base?.passThrough.isEmpty == false { base = base?.withoutPassThrough() } }
    }
    /// The last known content of the entry with its change dates. For a pending deletion mark:
    /// what this device sent for it instead of the mark, if anything.
    var local: SyncRecord? {
        didSet { if local?.passThrough.isEmpty == false { local = local?.withoutPassThrough() } }
    }
    /// This device's own PDF now, and as of its last sync.
    var ownPDF: SyncPDF?
    var syncedOwnPDF: SyncPDF?
    /// The own PDF of the payload that is on its way, which becomes `syncedOwnPDF` when confirmed.
    var sentOwnPDF: SyncPDF?
    /// Records this device sent since the server last confirmed one, oldest first. Without a
    /// confirmation (the app ended right after a send) the server may hold any of them; a fetched
    /// version whose lineage holds one tells (`SyncEngine.adoptSentAncestor`).
    var unconfirmed: [SyncSentRecord] = []
    /// What iCloud still has to get or lose for this link. One at a time: a send only for a
    /// linked entry, the others only for a link whose entry is gone.
    enum Due: Sendable, Equatable {
        case send
        /// The user deleted the entry (SET-07): a deletion mark goes up, or, if iCloud holds
        /// changes this device never saw, those alone. The link keeps its base and the fetched
        /// record for it.
        case deletionMark
        /// The entry and the record expired (SET-03): the record is deleted plainly.
        case deletion
        /// The entry expired; the record is deleted only if it is expired too after a fetch.
        case expiryCheck
    }
    var due: Due?
    /// A changed fingerprint alone may be sent (the document closed or the app left the foreground).
    var isFingerprintDue = false
    /// Created by this device as a new record and not confirmed by the server yet. A version of the
    /// server under its name that does not descend from this device's sends is another device's
    /// record of the same name: it is matched before anything merges (ADR 0025, the refused first
    /// save). A link that uploads again after its record disappeared is not new.
    var isNew = false
    var apply: Apply?
    /// Fetches in a row that brought the record without its payload (`SyncEngine.isNotDownloaded`).
    var missingPayloadFetches = 0

    init(name: String, entryID: UUID? = nil, fetched: SyncServerRecord? = nil) {
        self.name = name
        self.entryID = entryID
        self.fetched = fetched
    }

    /// Removes the link to the entry; the record stays.
    mutating func unlink() {
        entryID = nil
        base = nil
        local = nil
        ownPDF = nil
        syncedOwnPDF = nil
        sentOwnPDF = nil
        unconfirmed = []
        if due == .send { due = nil }
        isFingerprintDue = false
        isNew = false
        apply = nil
    }

    /// The user deleted the entry: what the deletion removes is computed from the base and the
    /// fetched record when the mark is sent, so both stay.
    mutating func unlinkForDeletionMark() {
        let (base, fetched, unconfirmed) = (base, fetched, unconfirmed)
        unlink()
        self.base = base
        self.fetched = fetched
        self.unconfirmed = unconfirmed
        due = .deletionMark
    }

    /// The same as a device that does not carry drawings has it (DRAW-06).
    mutating func removeDrawings() {
        base = base?.withoutDrawings()
        local = local?.withoutDrawings()
        // A send may still become the base (its confirmation or a version descending from it).
        unconfirmed = unconfirmed.compactMap { sent in
            sent.record.flatMap { try? SyncSentRecord(record: $0.withoutDrawings(), lineage: sent.lineage) }
        }
        if let apply {
            self.apply = Apply(base: apply.base?.withoutDrawings(), local: apply.local.withoutDrawings(), expected: apply.expected.withoutDrawings())
        }
    }
}

/// The links of an account by record name, with an index of the links of each entry that every
/// change keeps in step.
struct SyncLinks: Sendable, Equatable {
    private(set) var byName: [String: SyncLink] = [:]
    /// One name per entry, or several in state just loaded, until `SyncEngine.useLinks` ends all
    /// but one.
    private var namesByEntry: [UUID: Set<String>] = [:]

    subscript(name: String) -> SyncLink? {
        get { byName[name] }
        set {
            let (old, new) = (byName[name]?.entryID, newValue?.entryID)
            byName[name] = newValue
            guard old != new else { return }
            if let old {
                namesByEntry[old]?.remove(name)
                if namesByEntry[old]?.isEmpty == true { namesByEntry[old] = nil }
            }
            if let new { namesByEntry[new, default: []].insert(name) }
        }
    }

    var values: Dictionary<String, SyncLink>.Values { byName.values }

    /// The names of the records linked to the entry.
    func names(ofEntry id: UUID) -> Set<String> { namesByEntry[id] ?? [] }
}

/// The sync state of one iCloud account.
struct SyncAccountState: Sendable, Equatable {
    let accountID: String
    /// Written by a later app version: left untouched, and this account does not sync.
    var isFromLaterVersion = false
    /// The user removed the app's data from iCloud in the system settings: sync waits until the
    /// app turns it on again.
    var isRemovedFromICloud = false
    var links = SyncLinks()
    /// Record files of a later app version: left untouched, their names are not used.
    var laterVersionFiles: Set<String> = []
    /// Record files that could not be read at launch; removed after the full fetch they cause.
    var damagedFiles: Set<String> = []
    /// Pairs the user kept apart (SYNC-04): the entry is never matched with the record again.
    var declined: Set<SyncDeclinedPair> = []
    /// The user answered Not Now when asked whether entries of another iCloud account should sync
    /// with this one (SYNC-08): this account never asks again.
    var declinesOtherAccountEntries = false
}

/// A link file that could not be read at launch (`SyncStateStore.loadState()`).
struct SyncDamagedFile: Sendable, Hashable {
    /// The account whose folder holds it; `nil` if that folder's account file cannot be read.
    let accountID: String?
    /// Tells this damage from any other, also of the same file later: the folder, the file name
    /// and a hash of the bytes. Stored once the entries it hides are stamped (`SyncEngine.load`).
    let id: String
}

/// An entry of this device and a record the user did not want to join (SYNC-04).
struct SyncDeclinedPair: Sendable, Hashable, Codable {
    var entryID: UUID
    var recordName: String
}

/// The sync state on disk (SYNC-02, ADR 0025): a folder per iCloud account next to the companion
/// files, with one file per record, so a keystroke rewrites only the file of its record.
///
/// State that cannot be read is never fatal: its records simply have no links.
public actor SyncStateStore {
    static let formatVersion = 1

    private let directory: URL
    /// Tests make writes fail here, by the file's URL.
    private let writeFails: @Sendable (URL) -> Bool

    /// What a write or removal that failed is to do when it is tried again.
    private enum Pending {
        case write(Data)
        case remove
    }

    /// Files whose last write or removal failed, by their URL, with the latest content due:
    /// tried again by `retryFailedWrites()`. In memory only.
    private var failedWrites: [URL: Pending] = [:]

    public init(directory: URL) {
        self.init(directory: directory, writeFails: { _ in false })
    }

    init(directory: URL, writeFails: @escaping @Sendable (URL) -> Bool) {
        self.directory = directory
        self.writeFails = writeFails
    }

    /// The app's sync state in Application Support, next to the companion files.
    public static func appContainer() throws -> SyncStateStore {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return SyncStateStore(directory: support.appending(path: "Sync", directoryHint: .isDirectory))
    }

    // MARK: - Reading

    /// Every account whose account file can be read; those of them in which a record file could
    /// not be read, whose state is incomplete (`SyncEngine` fetches all their records again); and
    /// the entries linked in a folder whose account file cannot be read, so its account is not
    /// known until it signs in again (`recoverAccount`); and every link file that could not be
    /// read, also in such a folder.
    func loadState() -> (
        accounts: [SyncAccountState], incomplete: Set<String>, entriesOfUnknownAccounts: Set<UUID>, damagedFiles: [SyncDamagedFile]
    ) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var accounts: [SyncAccountState] = []
        var incomplete: Set<String> = []
        var unknown: Set<UUID> = []
        var damaged: [SyncDamagedFile] = []
        for folder in folders {
            guard let (account, damage) = loadAccount(in: folder) else {
                var orphan = SyncAccountState(accountID: folder.lastPathComponent)
                let damage = loadLinks(into: &orphan, from: folder)
                unknown.formUnion(orphan.links.values.compactMap(\.entryID))
                damaged += damage.map { SyncDamagedFile(accountID: nil, id: $0) }
                continue
            }
            accounts.append(account)
            if !damage.isEmpty { incomplete.insert(account.accountID) }
            damaged += damage.map { SyncDamagedFile(accountID: account.accountID, id: $0) }
        }
        return (accounts, incomplete, unknown, damaged.sorted { $0.id < $1.id })
    }

    /// The state of an account that `loadState()` could not read, though its folder exists: its
    /// account file cannot be read, so it was not found by its ID. Its record files are read as
    /// usual, so no fresh account file is ever written beside links that were not loaded. `nil`
    /// if the account has no folder. Always incomplete: what the account file held is lost.
    func recoverAccount(_ accountID: String) -> SyncAccountState? {
        let folder = folder(of: accountID)
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { return nil }
        if let (account, _) = loadAccount(in: folder) { return account }
        if let data = try? Data(contentsOf: folder.appending(path: Self.accountFileName)),
           let version = try? JSONDecoder().decode(VersionOnly.self, from: data).formatVersion, version > Self.formatVersion {
            // A later version's file without a readable ID: still a later version, left alone.
            return SyncAccountState(accountID: accountID, isFromLaterVersion: true)
        }
        var account = SyncAccountState(accountID: accountID)
        _ = loadLinks(into: &account, from: folder)
        return account
    }

    /// The account and the record files of it that could not be read (`loadLinks`).
    private func loadAccount(in folder: URL) -> (SyncAccountState, [String])? {
        guard let data = try? Data(contentsOf: folder.appending(path: Self.accountFileName)),
              let version = try? JSONDecoder().decode(VersionOnly.self, from: data).formatVersion
        else { return nil }
        if version > Self.formatVersion {
            // Only the ID is needed; a later version keeps it, or the folder is not found again.
            guard let id = try? JSONDecoder().decode(AccountIDOnly.self, from: data).accountID else { return nil }
            return (SyncAccountState(accountID: id, isFromLaterVersion: true), [])
        }
        guard let file = try? JSONDecoder().decode(AccountFile.self, from: data),
              folder.lastPathComponent == Self.folderName(of: file.accountID)
        else { return nil }
        var account = SyncAccountState(
            accountID: file.accountID, isRemovedFromICloud: file.isRemovedFromICloud ?? false, declined: Set(file.declined ?? []),
            declinesOtherAccountEntries: file.declinesOtherAccountEntries ?? false
        )
        let damage = loadLinks(into: &account, from: folder)
        return (account, damage)
    }

    /// Reads the record files of an account folder. Returns the `SyncDamagedFile.id` of each one
    /// that could not be read; empty if the state is complete.
    private func loadLinks(into account: inout SyncAccountState, from folder: URL) -> [String] {
        var damage: [String] = []
        let records = folder.appending(path: Self.recordsFolderName, directoryHint: .isDirectory)
        for url in (try? FileManager.default.contentsOfDirectory(at: records, includingPropertiesForKeys: nil)) ?? []
        where url.pathExtension == "json" {
            let name = url.deletingPathExtension().lastPathComponent
            let data = try? Data(contentsOf: url)
            func noteDamage() {
                account.damagedFiles.insert(name)
                damage.append("\(folder.lastPathComponent)/\(name)/\(data.map { Self.hash($0) } ?? "unreadable")")
            }
            guard let data, let version = try? JSONDecoder().decode(VersionOnly.self, from: data).formatVersion else {
                noteDamage()
                continue
            }
            if version > Self.formatVersion {
                account.laterVersionFiles.insert(name)
                continue
            }
            guard let link = try? JSONDecoder().decode(LinkFile.self, from: data).link(), name == Self.fileName(of: link.name) else {
                syncLog.error("A record of the sync state cannot be read; it is skipped")
                noteDamage()
                continue
            }
            account.links[link.name] = link
        }
        return damage
    }

    // MARK: - Writing

    /// Removes the record files `names` of the account that still cannot be read, once the full
    /// fetch brought back every record they may have held: damaged ones, and links stored under
    /// another file name than their record's, which launches read as damaged too. Never a later
    /// version's file, nor one that was written again meanwhile or waits for a write that failed
    /// (its link would then live in memory only).
    func removeDamagedLinkFiles(_ names: Set<String>, accountID: String) {
        let records = folder(of: accountID).appending(path: Self.recordsFolderName, directoryHint: .isDirectory)
        for name in names.sorted() {
            let url = records.appending(path: name + ".json")
            guard failedWrites[url] == nil, let data = try? Data(contentsOf: url) else { continue }
            if let version = try? JSONDecoder().decode(VersionOnly.self, from: data).formatVersion {
                guard version <= Self.formatVersion else { continue }
                if let link = try? JSONDecoder().decode(LinkFile.self, from: data).link(), Self.fileName(of: link.name) == name {
                    continue
                }
            }
            _ = perform(.remove, at: url)
        }
    }

    /// Creates the account's folder or updates its flags. Never touches a later version.
    @discardableResult
    func saveAccount(_ account: SyncAccountState) -> Bool {
        guard !account.isFromLaterVersion else { return true }
        let file = AccountFile(
            formatVersion: Self.formatVersion, accountID: account.accountID, isRemovedFromICloud: account.isRemovedFromICloud,
            declined: account.declined.sorted { ($0.entryID.uuidString, $0.recordName) < ($1.entryID.uuidString, $1.recordName) },
            declinesOtherAccountEntries: account.declinesOtherAccountEntries ? true : nil
        )
        return write(to: folder(of: account.accountID).appending(path: Self.accountFileName)) { try Self.encode(file) }
    }

    @discardableResult
    func save(_ link: SyncLink, accountID: String) -> Bool {
        write(to: fileURL(of: link.name, accountID: accountID)) { try Self.encode(try LinkFile(link)) }
    }

    @discardableResult
    func remove(_ name: String, accountID: String) -> Bool {
        perform(.remove, at: fileURL(of: name, accountID: accountID))
    }

    /// Whether the link file of `name` is on disk with no write of it waiting.
    func isStored(_ name: String, accountID: String) -> Bool {
        let url = fileURL(of: name, accountID: accountID)
        return failedWrites[url] == nil && FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    // MARK: - Failed writes

    /// Whether a write or removal failed and was not done since: what this device holds in
    /// memory is not all on disk yet.
    var hasFailedWrites: Bool { !failedWrites.isEmpty }

    /// Tries every failed write and removal again, with the latest content due; `true` once none
    /// is left.
    @discardableResult
    func retryFailedWrites() -> Bool {
        for (url, pending) in failedWrites.sorted(by: { $0.key.path < $1.key.path }) {
            perform(pending, at: url)
        }
        return failedWrites.isEmpty
    }

    // MARK: - Fingerprints of entries without a link

    /// Full fingerprints of entries without a link, for this device and every account. Read as
    /// tolerantly as the rest: what cannot be read is computed again.
    func loadUnlinkedPDFs() -> [UUID: SyncPDF] {
        guard let file = loadUnlinkedFile() else { return [:] }
        var pdfs: [UUID: SyncPDF] = [:]
        for (key, stored) in file.pdfs {
            guard let id = UUID(uuidString: key), let pdf = try? stored.pdf(), pdf.fingerprint.isContentRead else { continue }
            pdfs[id] = pdf
        }
        return pdfs
    }

    /// The account each entry without a link was released for by a takeover (SYNC-08): it is
    /// decided only in that account. `nil` if the file is of a later version: this version cannot
    /// know which entries it stamps, so the engine pauses sync and never writes the file.
    func loadReleasedAccounts() -> [UUID: String]? {
        if isUnlinkedFileOfLaterVersion { return nil }
        guard let file = loadUnlinkedFile() else { return [:] }
        var released: [UUID: String] = [:]
        for (key, accountID) in file.releasedFor ?? [:] {
            guard let id = UUID(uuidString: key) else { continue }
            released[id] = accountID
        }
        return released
    }

    /// The damaged link files (`SyncDamagedFile.id`) whose hidden entries were stamped already.
    func loadStampedDamagedFiles() -> Set<String> {
        Set(loadUnlinkedFile()?.stampedForDamagedFiles ?? [])
    }

    /// Names-only fingerprints are never kept: the PDF may be found or downloaded later. One
    /// write for all, so a takeover stores the stamp together with the fingerprint, and a damaged
    /// link file counts as stamped for exactly when the stamps it caused are written.
    @discardableResult
    func saveUnlinkedPDFs(_ pdfs: [UUID: SyncPDF], releasedFor released: [UUID: String], stampedFor damaged: Set<String> = []) -> Bool {
        let kept = pdfs.filter(\.value.fingerprint.isContentRead)
        guard !kept.isEmpty || !released.isEmpty || !damaged.isEmpty else {
            return perform(.remove, at: unlinkedPDFsURL)
        }
        let file = UnlinkedPDFsFile(
            formatVersion: Self.formatVersion,
            pdfs: Dictionary(uniqueKeysWithValues: kept.map { ($0.key.uuidString, PDFFile($0.value)) }),
            releasedFor: released.isEmpty ? nil : Dictionary(uniqueKeysWithValues: released.map { ($0.key.uuidString, $0.value) }),
            stampedForDamagedFiles: damaged.isEmpty ? nil : damaged.sorted()
        )
        return write(to: unlinkedPDFsURL) { try Self.encode(file) }
    }

    private var isUnlinkedFileOfLaterVersion: Bool {
        guard let data = try? Data(contentsOf: unlinkedPDFsURL),
              let version = try? JSONDecoder().decode(VersionOnly.self, from: data).formatVersion
        else { return false }
        return version > Self.formatVersion
    }

    private func loadUnlinkedFile() -> UnlinkedPDFsFile? {
        guard let data = try? Data(contentsOf: unlinkedPDFsURL),
              let version = try? JSONDecoder().decode(VersionOnly.self, from: data).formatVersion,
              version <= Self.formatVersion
        else { return nil }
        return try? JSONDecoder().decode(UnlinkedPDFsFile.self, from: data)
    }

    /// A file, not a folder, so `loadState()` passes over it.
    private var unlinkedPDFsURL: URL { directory.appending(path: "unlinked-pdfs.json", directoryHint: .notDirectory) }

    private static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    /// Content that cannot be encoded is no failed write: kept for a retry it would never be
    /// written, and every event would count as not stored for good. The file keeps its last
    /// version; the engine holds content that cannot be encoded on its own (`notEncodable`).
    private func write(to url: URL, _ encode: () throws -> Data) -> Bool {
        let data: Data
        do {
            data = try encode()
        } catch {
            syncLog.error("Encoding the sync state failed: \(error.localizedDescription, privacy: .private)")
            return false
        }
        return perform(.write(data), at: url)
    }

    /// Writes or removes the file; on failure it is kept in `failedWrites` and tried again, so
    /// the state stays in memory until it is on disk. A later write or removal of the same file
    /// replaces what was due.
    @discardableResult
    private func perform(_ pending: Pending, at url: URL) -> Bool {
        do {
            if writeFails(url) { throw CocoaError(.fileWriteUnknown) }
            switch pending {
            case .write(let data):
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            case .remove:
                if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                    try FileManager.default.removeItem(at: url)
                }
            }
            failedWrites[url] = nil
            return true
        } catch {
            failedWrites[url] = pending
            // The error's text can name the file, which is a hash of an account or a record name.
            syncLog.error("Writing the sync state failed: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }

    // MARK: - Paths

    private static let accountFileName = "account.json"
    private static let recordsFolderName = "records"

    /// Account IDs and record names come from outside, so the paths use their hashes.
    static func folderName(of accountID: String) -> String { hash(accountID) }
    static func fileName(of recordName: String) -> String { hash(recordName) }

    private static func hash(_ string: String) -> String {
        hash(Data(string.utf8))
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func folder(of accountID: String) -> URL {
        directory.appending(path: Self.folderName(of: accountID), directoryHint: .isDirectory)
    }

    private func fileURL(of name: String, accountID: String) -> URL {
        folder(of: accountID).appending(path: Self.recordsFolderName, directoryHint: .isDirectory)
            .appending(path: "\(Self.fileName(of: name)).json", directoryHint: .notDirectory)
    }

    // MARK: - File shapes

    private struct VersionOnly: Decodable {
        var formatVersion: Int
    }

    private struct AccountIDOnly: Decodable {
        var accountID: String
    }

    private struct AccountFile: Codable {
        var formatVersion: Int
        var accountID: String
        // `hasFetched` and `isFetching` of earlier versions are read past: the fetch state is
        // held in memory only (`SyncEngine.fetches`).
        var isRemovedFromICloud: Bool?
        var declined: [SyncDeclinedPair]?
        var declinesOtherAccountEntries: Bool?
    }

    private struct UnlinkedPDFsFile: Codable {
        var formatVersion: Int
        var pdfs: [String: PDFFile]
        /// Entry ID to the account it was released for; missing in files written before stamps.
        var releasedFor: [String: String]?
        /// The damaged link files whose hidden entries were stamped (`SyncDamagedFile.id`).
        var stampedForDamagedFiles: [String]?
    }

    private struct PDFFile: Codable {
        var fingerprint: DeckFingerprint
        var modified: Int?

        init(_ pdf: SyncPDF) {
            fingerprint = pdf.fingerprint
            modified = pdf.modified?.milliseconds
        }

        func pdf() throws -> SyncPDF {
            guard let modified else { return SyncPDF(fingerprint: fingerprint, modified: nil as SyncTimestamp?) }
            guard let time = SyncTimestamp(milliseconds: modified) else { throw InvalidFile() }
            return SyncPDF(fingerprint: fingerprint, modified: time)
        }
    }

    private struct ApplyFile: Codable {
        var base: Data?
        var local: Data
        /// As a record with the fingerprint of `local`, so the record codec can store it.
        var expected: Data
    }

    private struct InvalidFile: Error {}

    /// Records inside are `SyncRecord.encoded()`, so they share the checks of the record codec.
    private struct LinkFile: Codable {
        var formatVersion: Int
        var name: String
        var entryID: UUID?
        var fetchedPayload: Data?
        var fetchedChangeTag: String?
        var base: Data?
        var local: Data?
        var ownPDF: PDFFile?
        var syncedOwnPDF: PDFFile?
        var sentOwnPDF: PDFFile?
        var unconfirmed: [Data]?
        var needsSend: Bool
        var needsDeletionMark: Bool
        var needsDeletion: Bool
        var needsExpiryCheck: Bool
        var isFingerprintDue: Bool
        var isNew: Bool?
        var apply: ApplyFile?
        var missingPayloadFetches: Int?

        /// Throws if a record of the link cannot be encoded: a file without it would claim
        /// another state (a missing base, say), so the link stays in memory instead.
        init(_ link: SyncLink) throws {
            formatVersion = SyncStateStore.formatVersion
            name = link.name
            entryID = link.entryID
            fetchedPayload = link.fetched?.record.payload
            fetchedChangeTag = link.fetched?.record.changeTag
            base = try link.base.map { try $0.encoded() }
            local = try link.local.map { try $0.encoded() }
            ownPDF = link.ownPDF.map(PDFFile.init)
            syncedOwnPDF = link.syncedOwnPDF.map(PDFFile.init)
            sentOwnPDF = link.sentOwnPDF.map(PDFFile.init)
            unconfirmed = link.unconfirmed.map(\.encoded)
            needsSend = link.due == .send
            needsDeletionMark = link.due == .deletionMark
            needsDeletion = link.due == .deletion
            needsExpiryCheck = link.due == .expiryCheck
            isFingerprintDue = link.isFingerprintDue
            isNew = link.isNew ? true : nil
            missingPayloadFetches = link.missingPayloadFetches == 0 ? nil : link.missingPayloadFetches
            apply = try link.apply.map { apply in
                let expected = SyncRecord(
                    fingerprint: apply.local.fingerprint, pdfModified: nil, content: apply.expected, dates: SyncChangeDates()
                )
                return ApplyFile(base: try apply.base.map { try $0.encoded() }, local: try apply.local.encoded(), expected: try expected.encoded())
            }
        }

        func link() throws -> SyncLink {
            func record(_ data: Data) throws -> SyncRecord {
                guard case .record(let record) = SyncRecord.decode(data) else { throw InvalidFile() }
                return record
            }
            var link = SyncLink(name: name, entryID: entryID)
            if let fetchedPayload, let fetchedChangeTag {
                link.fetched = SyncServerRecord(SyncFetchedRecord(name: name, payload: fetchedPayload, changeTag: fetchedChangeTag))
            }
            link.base = try base.map(record)
            link.local = try local.map(record)
            link.ownPDF = try ownPDF?.pdf()
            link.syncedOwnPDF = try syncedOwnPDF?.pdf()
            link.sentOwnPDF = try sentOwnPDF?.pdf()
            link.unconfirmed = try (unconfirmed ?? []).compactMap { data in
                // As any other record of the link: one that cannot be read makes the file damaged.
                _ = try record(data)
                return SyncSentRecord(stored: data)
            }
            // The keys of the four flags of earlier versions; never more than one is set.
            link.due = needsDeletion ? .deletion : needsDeletionMark ? .deletionMark : needsExpiryCheck ? .expiryCheck : needsSend ? .send : nil
            link.isFingerprintDue = isFingerprintDue
            link.isNew = isNew ?? false
            link.missingPayloadFetches = missingPayloadFetches ?? 0
            if let apply {
                link.apply = SyncLink.Apply(
                    base: try apply.base.map(record), local: try record(apply.local), expected: try record(apply.expected).content
                )
            }
            return link
        }
    }
}

/// A record this device sent, with the lineage of that payload. It never holds more than the
/// entry held when it was built: without drawings if the device did not carry them then, even
/// though the payload passed the record's strokes through, and without the settings it passed
/// through (`SyncRecord.passThrough`). It may become the base.
///
/// Kept encoded, as the link's file holds it: it never changes after the send, is read only when
/// the server's version turns out to descend from it, and would otherwise be encoded again with
/// every save of its link.
struct SyncSentRecord: Sendable, Equatable {
    /// `SyncRecord.encoded(lineage:)`.
    let encoded: Data
    let lineage: SyncLineage

    init(record: SyncRecord, lineage: SyncLineage) throws {
        encoded = try record.withoutPassThrough().encoded(lineage: lineage)
        self.lineage = lineage
    }

    /// From a link's file. `nil` for a send without its lineage (written before it had one): it
    /// can tell nothing.
    init?(stored: Data) {
        guard let lineage = SyncRecord.lineage(of: stored) else { return nil }
        encoded = stored
        self.lineage = lineage
    }

    /// Decoded at every call. Never `nil` in practice; such a send is forgotten or ignored, so the
    /// next merge treats it as unknown, which only keeps more.
    var record: SyncRecord? {
        if case .record(let record) = SyncRecord.decode(encoded) { record } else { nil }
    }
}

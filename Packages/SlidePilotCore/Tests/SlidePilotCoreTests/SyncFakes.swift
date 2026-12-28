import Foundation
import Synchronization
@testable import SlidePilotCore

/// An iCloud in memory that several devices share: one zone per account, change tags, and a change
/// log that each device fetches from its own position.
actor FakeCloud {
    enum SaveResult {
        case saved(tag: String)
        case conflict(SyncFetchedRecord)
        case missing
    }

    private struct Zone {
        var records: [String: SyncFetchedRecord] = [:]
        /// The record names in the order they changed; a deletion is a name without a record.
        var log: [String] = []
    }

    private var zones: [String: Zone] = [:]
    private var nextTag = 1
    /// Successful saves, to tell whether devices still send after they settled.
    private(set) var saveCount = 0

    func save(_ record: SyncOutgoingRecord, account: String) -> SaveResult {
        var zone = zones[account] ?? Zone()
        defer { zones[account] = zone }
        if let current = zone.records[record.name] {
            guard record.changeTag == current.changeTag else { return .conflict(current) }
        } else if record.changeTag != nil {
            return .missing
        }
        let tag = "tag-\(nextTag)"
        nextTag += 1
        saveCount += 1
        zone.records[record.name] = SyncFetchedRecord(name: record.name, payload: record.payload, changeTag: tag)
        zone.log.append(record.name)
        return .saved(tag: tag)
    }

    func delete(_ name: String, account: String) {
        guard zones[account]?.records.removeValue(forKey: name) != nil else { return }
        zones[account]?.log.append(name)
    }

    /// As another app version or device writes it.
    func put(_ name: String, payload: Data, account: String) -> SyncFetchedRecord {
        let tag = "tag-\(nextTag)"
        nextTag += 1
        let record = SyncFetchedRecord(name: name, payload: payload, changeTag: tag)
        zones[account, default: Zone()].records[name] = record
        zones[account, default: Zone()].log.append(name)
        return record
    }

    /// Changes the bytes of a record without a change: a fetch since then does not bring it, only
    /// a fetch of that record by name. As a record whose payload a fetch did not download.
    func replacePayloadQuietly(_ name: String, payload: Data, account: String = "A") {
        guard let record = zones[account]?.records[name] else { return }
        zones[account]?.records[name] = SyncFetchedRecord(name: name, payload: payload, changeTag: record.changeTag)
    }

    /// The user removed the app's data from iCloud: every record goes, without a log entry, as a
    /// purged zone; each device's transport reports it (`FakeTransport.deliver`).
    func removeAll(account: String) {
        zones[account]?.records = [:]
    }

    func changes(account: String, since position: Int) -> (changed: [SyncFetchedRecord], deleted: [String], position: Int) {
        let zone = zones[account] ?? Zone()
        var changed: [SyncFetchedRecord] = []
        var deleted: [String] = []
        var seen: Set<String> = []
        for name in zone.log[min(position, zone.log.count)...] where seen.insert(name).inserted {
            if let record = zone.records[name] { changed.append(record) } else { deleted.append(name) }
        }
        return (changed, deleted, zone.log.count)
    }

    func records(account: String = "A") -> [String: SyncFetchedRecord] {
        zones[account]?.records ?? [:]
    }

    /// Names of the records that are deletion marks.
    func marks(account: String = "A") -> Set<String> {
        Set(records(account: account).values.compactMap {
            if case .deletionMark = SyncRecord.decode($0.payload) { return $0.name }
            return nil
        })
    }

    func decodedRecords(account: String = "A") -> [SyncRecord] {
        records(account: account).values.sorted { $0.name < $1.name }.compactMap {
            if case .record(let record) = SyncRecord.decode($0.payload) { return record }
            return nil
        }
    }
}

/// The transport of one device. The test drives every delivery; nothing happens on its own.
actor FakeTransport: SyncTransport {
    let cloud: FakeCloud
    private weak var delegate: (any SyncTransportDelegate)?
    private(set) var status: SyncTransportStatus
    /// Inactive until the engine passes the user's switch, as the contract asks.
    private(set) var isActive = false
    private(set) var pending: [SyncPendingChange] = []
    private var positions: [String: Int] = [:]
    /// Sends fail and stay pending, as with a server error.
    var failsSends = false
    /// Fetches fail: nothing is delivered, as with a network or server error.
    var failsFetches = false

    init(cloud: FakeCloud, status: SyncTransportStatus = .available(accountID: "A")) {
        self.cloud = cloud
        self.status = status
    }

    /// Off: a started engine hears no status until `reportStatus()`, as at launch before the
    /// account is known.
    private var reportsStatusOnStart = true

    func start(delegate: any SyncTransportDelegate) async {
        self.delegate = delegate
        guard reportsStatusOnStart else { return }
        try? await delegate.transport(didReport: .status(status))
    }

    func setReportsStatusOnStart(_ reports: Bool) {
        reportsStatusOnStart = reports
    }

    func reportStatus() async {
        try? await delegate?.transport(didReport: .status(status))
    }

    func stop(delegate stopped: any SyncTransportDelegate) async {
        guard delegate === stopped else { return }
        delegate = nil
    }

    func setActive(_ isActive: Bool) async {
        self.isActive = isActive
    }

    func schedule(_ changes: [SyncPendingChange], accountID: String) async {
        guard accountID == status.accountID else { return }
        schedule(changes)
    }

    private func schedule(_ changes: [SyncPendingChange]) {
        for change in changes where !pending.contains(change) {
            pending.append(change)
        }
    }

    /// Records the engine asked to fetch again, by account; the next `fetch()` delivers them.
    private(set) var refetchRequests: [String: Set<String>] = [:]
    /// Every name asked for, counted each time.
    private(set) var refetchCount = 0
    /// Accounts whose records the engine asked to fetch all again.
    private(set) var refetchAllRequests: [String] = []
    /// Accounts whose next fetch is the full one `refetchAll` asked for.
    private var fullRefetches: Set<String> = []
    private(set) var sendNowCount = 0
    /// Fetches the engine reported as not stored: delivered again by the next fetch.
    private(set) var notStoredCount = 0

    func refetch(_ names: Set<String>, accountID: String) async {
        refetchRequests[accountID, default: []].formUnion(names)
        refetchCount += names.count
    }

    func refetchAll(accountID: String) async {
        refetchAllRequests.append(accountID)
        positions[accountID] = 0
        fullRefetches.insert(accountID)
    }

    func sendNow() async {
        sendNowCount += 1
        await send()
    }

    // MARK: - Driven by the test

    func setFailsSends(_ fails: Bool) {
        failsSends = fails
    }

    func setFailsFetches(_ fails: Bool) {
        failsFetches = fails
    }

    /// Reports an event as `CKSyncEngine` would, such as a purged zone.
    func deliver(_ event: SyncTransportEvent) async {
        if case .removedFromICloud = event { pending = [] }
        if case .encryptedDataReset = event { pending = [] }
        try? await delegate?.transport(didReport: event)
    }

    func setStatus(_ status: SyncTransportStatus) async {
        if status.accountID != self.status.accountID {
            // A transport for another account starts without the pending changes of the old one.
            pending = []
        }
        let becameAvailable = status != self.status && { if case .available = status { true } else { false } }()
        self.status = status
        try? await delegate?.transport(didReport: .status(status))
        // As the contract asks: a transport that became available fetches again.
        if becameAvailable { await fetch() }
    }

    /// After sync was turned on, as the contract asks; the test drives it.
    func fetchAfterActivation() async {
        guard isActive else { return }
        await fetch()
    }

    private var account: String? {
        guard isActive, case .available(let account) = status else { return nil }
        return account
    }

    /// Delivers what changed in the cloud since the last fetch, then that the fetch finished.
    func fetch() async {
        guard let account, let delegate, !failsFetches else { return }
        var changes = await cloud.changes(account: account, since: positions[account] ?? 0)
        // Records asked for again come as the server holds them now.
        let records = await cloud.records(account: account)
        for name in (refetchRequests.removeValue(forKey: account) ?? []).sorted()
        where !changes.changed.contains(where: { $0.name == name }) && !changes.deleted.contains(name) {
            if let record = records[name] { changes.changed.append(record) } else { changes.deleted.append(name) }
        }
        do {
            if !changes.changed.isEmpty || !changes.deleted.isEmpty {
                try await delegate.transport(didReport: .fetched(changed: changes.changed, deleted: changes.deleted, accountID: account))
            }
            // Only what the engine stored counts as fetched; the rest comes again.
            positions[account] = changes.position
            try await delegate.transport(didReport: .fetchFinished(accountID: account))
            if fullRefetches.remove(account) != nil {
                try await delegate.transport(didReport: .fullRefetchFinished(accountID: account))
            }
        } catch is SyncEventNotStored {
            notStoredCount += 1
        } catch {}
    }

    /// Sends every pending change. With `dropsConfirmations` the cloud takes the saves, but the
    /// device never hears of it, as if the app ended right after the send.
    func send(dropsConfirmations: Bool = false) async {
        guard let account, let delegate else { return }
        var work = pending
        pending = []
        // A stopped engine handled nothing: what is left stays pending, as in CKSyncEngine.
        defer { schedule(work) }
        while !work.isEmpty {
            let change = work.removeFirst()
            do {
                try await send(change, account: account, delegate: delegate, dropsConfirmations: dropsConfirmations)
            } catch {
                // The payload or the result never reached a running engine: send the change again.
                work.insert(change, at: 0)
                return
            }
        }
    }

    private func send(_ change: SyncPendingChange, account: String, delegate: any SyncTransportDelegate, dropsConfirmations: Bool) async throws {
        switch change {
        case .delete(let name):
            guard try await delegate.transport(shouldDeleteRecord: name, accountID: account) else { return }
            guard !failsSends else {
                schedule([change])
                return
            }
            await cloud.delete(name, account: account)
            if !dropsConfirmations {
                try await delegate.transport(didReport: .deleted([name], accountID: account))
            }
        case .save(let name):
            guard let outgoing = try await delegate.transport(payloadForRecord: name, accountID: account) else { return }
            guard !failsSends else {
                schedule([change])
                return
            }
            switch await cloud.save(outgoing, account: account) {
            case .saved(let tag):
                guard !dropsConfirmations else { return }
                let saved = SyncFetchedRecord(name: name, payload: outgoing.payload, changeTag: tag)
                try await delegate.transport(didReport: .saved([saved], accountID: account))
            case .conflict(let current):
                try await delegate.transport(didReport: .saveConflicts([current], accountID: account))
            case .missing:
                try await delegate.transport(didReport: .savedRecordsMissing([name], accountID: account))
            }
        }
    }

    /// Payloads the engine would send now, without sending them.
    func payloads() async -> [SyncOutgoingRecord] {
        guard let account, let delegate else { return [] }
        var result: [SyncOutgoingRecord] = []
        for case .save(let name) in pending {
            if let outgoing = try? await delegate.transport(payloadForRecord: name, accountID: account) { result.append(outgoing) }
        }
        return result
    }
}

/// A clock that moves one second at every reading, so every change has a date of its own.
final class SyncTestClock: Sendable {
    private let seconds = Mutex(1_800_000_000.0)

    func now() -> Date {
        seconds.withLock {
            $0 += 1
            return Date(timeIntervalSince1970: $0)
        }
    }

    func advance(by interval: TimeInterval) {
        seconds.withLock { $0 += interval }
    }
}

/// Counts the tests read from the status's sets (the app reads the sets alone).
extension SyncStatus {
    var otherAccountEntryCount: Int { otherAccountEntryIDs.count }
    /// Entries of the current account held back, with a note.
    var heldEntryCount: Int {
        exceptions.values.count {
            switch $0 {
            case .waitingForAnswer, .otherAccount, .otherAccountCannotSync: false
            default: true
            }
        }
    }
    var waitingEntryCount: Int { exceptions.values.count { $0 == .waitingForAnswer } }
}

/// Makes the writes of the sync state, or of the companion entries, fail while on.
final class SyncWriteFailures: Sendable {
    private let state = Mutex<(isOn: Bool, file: String?)>((false, nil))
    private let counts = Mutex<[String: Int]>([:])
    private let errorCode = Mutex(CocoaError.Code.fileWriteOutOfSpace)

    /// Writes and removals of the file with this name so far.
    func writes(of file: String) -> Int { counts.withLock { $0[file] ?? 0 } }
    /// Of any file.
    var writes: Int { counts.withLock { $0.values.reduce(0, +) } }

    /// Every write fails, or with `file` set only the writes of the file with that name.
    var isOn: Bool {
        get { state.withLock { $0.isOn } }
        set { state.withLock { $0.isOn = newValue } }
    }

    var file: String? {
        get { state.withLock { $0.file } }
        set { state.withLock { $0.file = newValue } }
    }

    /// What a failing write throws, for the companion store.
    var code: CocoaError.Code {
        get { errorCode.withLock { $0 } }
        set { errorCode.withLock { $0 = newValue } }
    }

    func error(_ url: URL) -> (any Error)? { fails(url) ? CocoaError(code) : nil }

    /// `file` "records" stands for every link file.
    func fails(_ url: URL) -> Bool {
        counts.withLock { $0[url.lastPathComponent, default: 0] += 1 }
        return state.withLock { state in
            guard state.isOn else { return false }
            switch state.file {
            case nil: return true
            case "records": return url.deletingLastPathComponent().lastPathComponent == "records"
            case let file?: return file == url.lastPathComponent
            }
        }
    }
}

/// Where a test stops an engine, as if the app crashed there. One shot; `pauses` holds the
/// engine there until `resume()` instead.
final class SyncCrashSwitch: Sendable {
    private struct State {
        var crashAt: SyncEngine.Checkpoint?
        var pauseAt: SyncEngine.Checkpoint?
        var paused: CheckedContinuation<Void, Never>?
        var reached: CheckedContinuation<Void, Never>?
        var crashed = false
    }

    private let state = Mutex(State())

    func crash(at point: SyncEngine.Checkpoint) {
        state.withLock {
            $0.crashAt = point
            $0.crashed = false
        }
    }

    /// A crash that was armed but not reached does not happen later.
    func disarm() {
        state.withLock { $0.crashAt = nil }
    }

    var didCrash: Bool { state.withLock { $0.crashed } }

    /// Holds the engine at `point`; returns once it got there.
    func pause(at point: SyncEngine.Checkpoint) {
        state.withLock { $0.pauseAt = point }
    }

    func waitUntilPaused() async {
        let isThere = state.withLock { $0.paused != nil }
        if isThere { return }
        await withCheckedContinuation { continuation in
            let isThereNow = state.withLock { state in
                if state.paused != nil { return true }
                state.reached = continuation
                return false
            }
            if isThereNow { continuation.resume() }
        }
    }

    func resume() {
        let paused = state.withLock { state in
            defer { state.paused = nil }
            return state.paused
        }
        paused?.resume()
    }

    func check(_ point: SyncEngine.Checkpoint) async -> Bool {
        let shouldCrash = state.withLock { state in
            guard state.crashAt == point else { return false }
            state.crashAt = nil
            state.crashed = true
            return true
        }
        if shouldCrash { return true }
        let shouldPause = state.withLock { state in
            guard state.pauseAt == point else { return false }
            state.pauseAt = nil
            return true
        }
        if shouldPause {
            await withCheckedContinuation { continuation in
                let reached = state.withLock { state in
                    state.paused = continuation
                    defer { state.reached = nil }
                    return state.reached
                }
                reached?.resume()
            }
        }
        return false
    }
}

/// One device: its companion store, sync state, engine and transport, in folders of its own.
///
/// `@unchecked Sendable`: one test drives it, one call after another, also from the main actor
/// when it opens documents; its mutable properties are never touched concurrently.
final class SyncDevice: @unchecked Sendable {
    static let pdfName = "Talk.pdf"

    let root = FileManager.default.temporaryDirectory.appending(path: "SyncDevice-\(UUID().uuidString)")
    let locator = FakeLocator()
    let transport: FakeTransport
    let clock: SyncTestClock
    let crashes = SyncCrashSwitch()
    /// While on, every write and removal of the sync state fails, as on a full disk.
    let writeFailures = SyncWriteFailures()
    /// The same for the files of the companion entries.
    let entryWriteFailures = SyncWriteFailures()
    private(set) var companions: CompanionStore
    private(set) var engine: SyncEngine!
    var isEnabled = true
    var carriesDrawings = true
    let pdfURL: URL
    private let join: SyncEngine.JoinNotes
    /// The fingerprint of each PDF by its file name, as the app would read it; a name without one
    /// gets `SyncSample.fingerprint(name)`, which differs for every name.
    let pdfs = PDFFingerprints()

    init(
        cloud: FakeCloud, clock: SyncTestClock, account: String? = "A",
        join: @escaping SyncEngine.JoinNotes = SyncSample.join
    ) async {
        self.clock = clock
        self.join = join
        transport = FakeTransport(cloud: cloud, status: account.map { .available(accountID: $0) } ?? .paused(.signedOut, accountID: nil))
        pdfURL = locator.add(Self.pdfName)
        companions = Self.store(in: root, locator: locator, clock: clock, failures: entryWriteFailures)
        await start()
    }

    /// Tries failed writes again only when the test asks (`retryFailedWrites`).
    private static func store(in root: URL, locator: FakeLocator, clock: SyncTestClock, failures: SyncWriteFailures) -> CompanionStore {
        CompanionStore(
            directory: root.appending(path: "Documents"), locator: locator, now: { clock.now() },
            retryDelay: .seconds(3600), writeError: { failures.error($0) }
        )
    }

    private func start() async {
        let crashes = crashes
        let pdfs = pdfs
        engine = SyncEngine(
            companions: companions,
            state: SyncStateStore(directory: root.appending(path: "Sync"), writeFails: { [writeFailures] in writeFailures.fails($0) }),
            transport: transport,
            isEnabled: isEnabled, carriesDrawings: carriesDrawings, joiningNotes: join,
            fingerprints: { SyncPDF(fingerprint: await pdfs.read($0.pdf.fileName), modified: nil as Date?) },
            now: { [clock] in clock.now() }, checkpoint: { await crashes.check($0) }
        )
        await engine.start()
        await settle()
    }

    /// Ends the app (the engine and the store's memory) and starts it again from disk.
    func restart() async {
        await engine.stop()
        companions = Self.store(in: root, locator: locator, clock: clock, failures: entryWriteFailures)
        await start()
    }

    /// Waits until the engine handled every change of the store.
    func settle() async {
        await engine.waitUntilIdle()
    }

    // MARK: - The entry of the PDF

    /// Opens the PDF in the store (as a document does) and stores its entry.
    @discardableResult
    func createEntry(named name: String = pdfName, _ change: @Sendable (inout CompanionEntry) -> Void = { _ in }) async -> CompanionEntry {
        let url = name == Self.pdfName ? pdfURL : (locator.files[name]?.url ?? locator.add(name))
        let opening = await companions.open(pdfAt: url, pageCount: 3)!
        var entry = opening.entry
        change(&entry)
        await companions.save(entry)
        await settle()
        return entry
    }

    /// The entry of the PDF named `name`.
    func entry(named name: String = pdfName) async -> CompanionEntry? {
        await companions.entries().first { $0.pdf.fileName == name }
    }

    /// A device with a synced entry that has a note "one", and a second device linked to it.
    static func pair(cloud: FakeCloud, clock: SyncTestClock) async -> (SyncDevice, SyncDevice) {
        let first = await SyncDevice(cloud: cloud, clock: clock)
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let second = await SyncDevice(cloud: cloud, clock: clock)
        await second.createEntry()
        await second.sync()
        return (first, second)
    }

    func deck(includingDrawings: Bool = true) async -> SyncedDeck? {
        guard let entry = await entry() else { return nil }
        return SyncedDeck(entry, includingDrawings: includingDrawings)
    }

    func edit(_ change: @Sendable (inout CompanionEntry) -> Void) async {
        await edit(named: Self.pdfName, change)
    }

    func edit(named name: String, _ change: @Sendable (inout CompanionEntry) -> Void) async {
        guard var entry = await entry(named: name) else { return }
        change(&entry)
        await companions.save(entry)
        await settle()
    }

    func setNote(_ text: String, page: Int = 0) async {
        await edit { $0.setNote(text, page: page) }
    }

    func editDrawing(page: Int = 0, adding added: [Int] = [], removing removed: [Int] = []) async {
        await edit { $0.editDrawing(page: page, adding: added, removing: removed) }
    }

    // MARK: - Sync

    func send(dropsConfirmations: Bool = false) async {
        await transport.send(dropsConfirmations: dropsConfirmations)
        await settle()
    }

    func fetch() async {
        await transport.fetch()
        await settle()
    }

    func sync() async {
        await fetch()
        await send()
        await fetch()
    }

    func setStatus(_ status: SyncTransportStatus) async {
        await transport.setStatus(status)
        await settle()
    }

    func setEnabled(_ isEnabled: Bool) async {
        self.isEnabled = isEnabled
        await engine.setEnabled(isEnabled)
        await settle()
        if isEnabled {
            await transport.fetchAfterActivation()
            await settle()
        }
    }

    /// Save drawings, as the app turns it off: one engine call strips the bases and the store.
    func setCarriesDrawings(_ carriesDrawings: Bool) async {
        self.carriesDrawings = carriesDrawings
        await engine.setCarriesDrawings(carriesDrawings)
        await settle()
    }
}

extension CompanionEntry {
    mutating func setNote(_ text: String, page: Int = 0) {
        var pages = notes?.pages ?? []
        while pages.count <= page { pages.append(Data()) }
        pages[page] = Data(text.utf8)
        notes = CompanionNotes(format: .rtf, pages: pages, separatePages: notes?.separatePages ?? [])
    }

    func note(page: Int = 0) -> String {
        guard let pages = notes?.pages, pages.indices.contains(page) else { return "" }
        return String(decoding: pages[page], as: UTF8.self)
    }

    /// Adds and removes strokes `SyncSample.stroke(number)` on the slide canvas of `page`.
    mutating func editDrawing(page: Int, adding added: [Int], removing removed: [Int]) {
        let deck = SyncedDeck(self, includingDrawings: true)!
        var drawings = deck.drawings ?? [:]
        let drawing = drawings[page] ?? SyncedPageDrawing()
        let removedIDs = Set(removed.map { SyncSample.stroke($0).identity })
        drawings[page] = SyncedPageDrawing(
            background: drawing.background,
            slideStrokes: drawing.slideStrokes.filter { !removedIDs.contains($0.identity) } + SyncSample.strokes(added),
            whiteStrokes: drawing.whiteStrokes
        )
        let edited = SyncedDeck(settings: deck.settings, notes: deck.notes, drawings: drawings, lastOpened: deck.lastOpened)
        self = edited.applied(to: self)
    }

    /// The numbers of the strokes on the slide canvas of `page`.
    func strokeNumbers(page: Int = 0) -> Set<Int> {
        let strokes = SyncedDeck(self, includingDrawings: true)?.drawings?[page]?.slideStrokes ?? []
        let identities = Set(strokes.map(\.identity))
        return Set((0..<300).filter { identities.contains(SyncSample.stroke($0).identity) })
    }
}

/// The fingerprints a device's `FingerprintSource` returns, by file name. Counts what the engine
/// asks for, and holds an answer back while the test wants it to.
final class PDFFingerprints: Sendable {
    private struct State {
        var fingerprints: [String: DeckFingerprint] = [:]
        var reads: [String: Int] = [:]
        var held: Set<String> = []
        var readers: [String: CheckedContinuation<Void, Never>] = [:]
        /// Test waiting until the PDF of that name is being read.
        var waiters: [String: CheckedContinuation<Void, Never>] = [:]
    }

    private let state = Mutex(State())

    subscript(name: String) -> DeckFingerprint {
        get { state.withLock { $0.fingerprints[name] } ?? SyncSample.fingerprint(name) }
        set { state.withLock { $0.fingerprints[name] = newValue } }
    }

    /// How often the engine asked, by file name.
    var reads: [String: Int] { state.withLock { $0.reads } }

    /// Holds the next answer for `name` back until `release(_:)`.
    func hold(_ name: String) { state.withLock { _ = $0.held.insert(name) } }

    /// Returns once the engine waits for the held answer for `name`.
    func waitUntilHeld(_ name: String) async {
        await withCheckedContinuation { continuation in
            let isThere = state.withLock { state in
                if state.readers[name] != nil { return true }
                state.waiters[name] = continuation
                return false
            }
            if isThere { continuation.resume() }
        }
    }

    func release(_ name: String) {
        state.withLock { state in
            state.held.remove(name)
            return state.readers.removeValue(forKey: name)
        }?.resume()
    }

    /// The answer of the source.
    func read(_ name: String) async -> DeckFingerprint {
        let isHeld = state.withLock { state in
            state.reads[name, default: 0] += 1
            return state.held.contains(name)
        }
        if isHeld {
            await withCheckedContinuation { continuation in
                state.withLock { state in
                    state.readers[name] = continuation
                    return state.waiters.removeValue(forKey: name)
                }?.resume()
            }
        }
        return self[name]
    }
}

/// An owner that refuses every apply, as a window that is closing or holds unsaved changes.
final class RefusingOwner: CompanionEntryOwner {
    func applySynced(
        _ deck: SyncedDeck, toEntry id: UUID, expected: SyncedDeck, includingDrawings: Bool, change: DocumentCompanion.SyncedChange
    ) async -> Bool { false }
    func deleteSynced(entry id: UUID, expected: SyncedDeck, includingDrawings: Bool) async -> Bool { false }
    func storeEntry(_ id: UUID) async -> Bool { false }
}

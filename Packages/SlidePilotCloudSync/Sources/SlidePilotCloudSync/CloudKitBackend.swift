import CloudKit
import Foundation
import Network
import Synchronization
import SlidePilotCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The only code that touches `CKContainer`. Kept thin: everything it learns goes to
/// `CloudSyncTransport` as plain values.
public final class CloudKitBackend: CloudSyncBackend {
    private let container: CKContainer
    /// Process-wide: a second backend must not remove the payload files of the first one's sessions.
    private static let isFirstSession = Mutex(true)

    /// Creates the container; call only in a build that carries the iCloud entitlement.
    public init(containerIdentifier: String) {
        container = CKContainer(identifier: containerIdentifier)
    }

    public func accountStatus() async -> CloudAccountStatus {
        do {
            switch try await container.accountStatus() {
            case .available:
                let user = try await container.userRecordID()
                return .available(accountID: CloudAccountID.make(userRecordName: user.recordName))
            case .noAccount: return .noAccount
            case .restricted: return .restricted
            case .temporarilyUnavailable: return .temporarilyUnavailable
            case .couldNotDetermine: return .couldNotDetermine
            @unknown default: return .couldNotDetermine
            }
        } catch {
            if let error = error as? CKError {
                syncLog.notice("Account check failed, CloudKit error code \(error.code.rawValue, privacy: .public)")
            } else {
                syncLog.notice("Account check failed")
            }
            return .checkFailed(isNetwork: Self.isNetworkError(error))
        }
    }

    private static func isNetworkError(_ error: any Error) -> Bool {
        guard let error = error as? CKError else { return false }
        return error.code == .networkUnavailable || error.code == .networkFailure
    }

    public func makeSession(id: UUID, accountID: String, state: Data?, handler: any CloudSessionHandler) -> any CloudSession {
        // Payload files left by a run that crashed hold the user's notes: removed before the
        // first session of this run writes its own.
        let isFirst = Self.isFirstSession.withLock { isFirst in
            defer { isFirst = false }
            return isFirst
        }
        if isFirst {
            try? FileManager.default.removeItem(at: CloudKitSession.assetRoot)
        }
        return CloudKitSession(id: id, database: container.privateCloudDatabase, state: state, handler: handler)
    }

    public func signals() -> AsyncStream<CloudSignal> {
        AsyncStream { continuation in
            // Platform glue: system notifications as an async sequence, and a path monitor.
            let account = Task {
                for await _ in NotificationCenter.default.notifications(named: .CKAccountChanged) {
                    continuation.yield(.accountChanged)
                }
            }
            let active = Task {
                for await _ in NotificationCenter.default.notifications(named: Self.didBecomeActive) {
                    continuation.yield(.appBecameActive)
                }
            }
            let resigned = Self.didResign.map { name in
                Task {
                    for await _ in NotificationCenter.default.notifications(named: name) {
                        continuation.yield(.appResignedActive)
                    }
                }
            }
            let network = Task {
                var wasAvailable: Bool?
                for await path in NWPathMonitor() {
                    let isAvailable = path.status == .satisfied
                    guard isAvailable != wasAvailable else { continue }
                    wasAvailable = isAvailable
                    continuation.yield(.network(isAvailable: isAvailable))
                }
            }
            continuation.onTermination = { _ in
                account.cancel()
                active.cancel()
                resigned.forEach { $0.cancel() }
                network.cancel()
            }
        }
    }

    #if os(macOS)
    private static let didBecomeActive = NSApplication.didBecomeActiveNotification
    private static let didResign = [NSApplication.willResignActiveNotification]
    #else
    private static let didBecomeActive = UIApplication.didBecomeActiveNotification
    private static let didResign = [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification]
    #endif
}

/// One `CKSyncEngine` for one account: maps its events and batch requests to
/// `CloudSessionHandler` calls and back. Nothing here decides; the transport does.
final class CloudKitSession: CloudSession, CKSyncEngineDelegate {
    private struct State {
        var engine: CKSyncEngine?
        weak var handler: (any CloudSessionHandler)?
        /// Payload files of saves on their way, by record name.
        var assets: [String: URL] = [:]
    }

    static var assetRoot: URL { FileManager.default.temporaryDirectory.appending(path: "SlidePilotCloudSync") }

    private let id: UUID
    private let database: CKDatabase
    private let state: Mutex<State>
    private let assetFolder: URL

    init(id: UUID, database: CKDatabase, state serialized: Data?, handler: any CloudSessionHandler) {
        self.id = id
        self.database = database
        state = Mutex(State(handler: handler))
        assetFolder = Self.assetRoot.appending(path: id.uuidString)
        // A state that cannot be read starts fresh: everything is fetched again, nothing is lost.
        let restored = serialized.flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        let engine = CKSyncEngine(CKSyncEngine.Configuration(database: database, stateSerialization: restored, delegate: self))
        state.withLock { $0.engine = engine }
    }

    // MARK: - CloudSession

    func add(_ changes: [SyncPendingChange]) {
        engine?.state.add(pendingRecordZoneChanges: changes.map(Self.pendingChange))
    }

    func remove(_ changes: [SyncPendingChange]) {
        engine?.state.remove(pendingRecordZoneChanges: changes.map(Self.pendingChange))
    }

    func removeAllPending() {
        guard let engine else { return }
        engine.state.remove(pendingRecordZoneChanges: engine.state.pendingRecordZoneChanges)
    }

    func saveZone() {
        engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: DeckRecordMapping.zoneID))])
    }

    func fetch() async throws {
        guard let engine else { throw CancellationError() }
        do {
            try await engine.fetchChanges()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CloudOperationError(DeckRecordMapping.failure(error))
        }
    }

    func sendPending() async throws {
        guard let engine else { throw CancellationError() }
        do {
            try await engine.sendChanges()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as CKError where error.code == .partialFailure {
            // The records that failed arrive as events, each with its own cause.
            return
        } catch {
            throw CloudOperationError(DeckRecordMapping.failure(error))
        }
    }

    var hasPendingChanges: Bool {
        guard let engine else { return false }
        return !engine.state.pendingRecordZoneChanges.isEmpty || !engine.state.pendingDatabaseChanges.isEmpty
    }

    func fetchRecords(named names: Set<String>) async throws -> CloudFetchedRecords {
        guard engine != nil else { throw CancellationError() }
        guard !names.isEmpty else { return CloudFetchedRecords() }
        do {
            return DeckRecordMapping.fetchedRecords(try await database.records(for: names.sorted().map(DeckRecordMapping.recordID)))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CloudOperationError(DeckRecordMapping.failure(error))
        }
    }

    func end() {
        let ended = state.withLock { state in
            defer {
                state.engine = nil
                state.handler = nil
                state.assets = [:]
            }
            return state.engine
        }
        let folder = assetFolder
        // Never waited for: cancelling can wait for an event that waits for the handler.
        Task.detached {
            await ended?.cancelOperations()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private var engine: CKSyncEngine? { state.withLock { $0.engine } }

    /// The handler, only for events of the running engine.
    private func handler(for engine: CKSyncEngine) -> (any CloudSessionHandler)? {
        // Also before init stored the engine: a fresh engine can report at once. `end()` clears
        // the handler, so an ended session drops its events.
        state.withLock { $0.engine == nil || $0.engine === engine ? $0.handler : nil }
    }

    private static func pendingChange(_ change: SyncPendingChange) -> CKSyncEngine.PendingRecordZoneChange {
        switch change {
        case .save(let name): .saveRecord(DeckRecordMapping.recordID(name))
        case .delete(let name): .deleteRecord(DeckRecordMapping.recordID(name))
        }
    }

    // MARK: - CKSyncEngineDelegate

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard handler(for: syncEngine) != nil, let mapped = await map(event) else { return }
        // Read again: fetching a conflict's server record can outlast the session.
        guard let handler = handler(for: syncEngine) else { return }
        await handler.session(id, didReport: mapped)
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard let handler = handler(for: syncEngine) else { return nil }
        let zoneID = DeckRecordMapping.zoneID
        let pending: [SyncPendingChange] = syncEngine.state.pendingRecordZoneChanges.compactMap { change in
            guard context.options.scope.contains(change) else { return nil }
            switch change {
            case .saveRecord(let id) where id.zoneID == zoneID: return .save(id.recordName)
            case .deleteRecord(let id) where id.zoneID == zoneID: return .delete(id.recordName)
            default: return nil
            }
        }
        guard !pending.isEmpty, let batch = await handler.session(id, batchFor: pending) else { return nil }
        try? FileManager.default.createDirectory(at: assetFolder, withIntermediateDirectories: true)
        var records: [CKRecord] = []
        var unwritten: [CloudSentChanges.Failed] = []
        for outgoing in batch.saves {
            let url = assetFolder.appending(path: UUID().uuidString)
            guard let record = try? DeckRecordMapping.record(for: outgoing, assetURL: url) else {
                // Stays pending; reported as a failed save, so the transport retries it and, if it
                // keeps failing, names it (SYNC-03) instead of waiting silently.
                unwritten.append(.init(name: outgoing.name, failure: .other))
                continue
            }
            let replaced = state.withLock { $0.assets.updateValue(url, forKey: outgoing.name) }
            if let replaced { try? FileManager.default.removeItem(at: replaced) }
            records.append(record)
        }
        if !unwritten.isEmpty {
            // The transport's batch request has returned, so this call cannot wait for it.
            await handler.session(id, didReport: .sent(CloudSentChanges(failedSaves: unwritten)))
        }
        guard !records.isEmpty || !batch.deletions.isEmpty else { return nil }
        return CKSyncEngine.RecordZoneChangeBatch(recordsToSave: records, recordIDsToDelete: batch.deletions.map(DeckRecordMapping.recordID))
    }

    private func map(_ event: CKSyncEngine.Event) async -> CloudSessionEvent? {
        let zoneID = DeckRecordMapping.zoneID
        switch event {
        case .stateUpdate(let update):
            return (try? JSONEncoder().encode(update.stateSerialization)).map { .stateUpdate($0) }
        case .accountChange(let change):
            switch change.changeType {
            case .signIn(let current), .switchAccounts(_, let current):
                return .accountChange(currentAccountID: CloudAccountID.make(userRecordName: current.recordName))
            case .signOut:
                return .accountChange(currentAccountID: nil)
            @unknown default:
                return .accountChange(currentAccountID: nil)
            }
        case .fetchedDatabaseChanges(let changes):
            guard let deletion = changes.deletions.last(where: { $0.zoneID == zoneID }) else { return nil }
            return .zoneDeleted(DeckRecordMapping.zoneDeletion(deletion.reason))
        case .fetchedRecordZoneChanges(let changes):
            let records = changes.modifications.map(\.record)
                .filter { $0.recordID.zoneID == zoneID && $0.recordType == DeckRecordMapping.recordType }
            let changed = await withPayloads(records)
            let deleted = changes.deletions
                .filter { $0.recordID.zoneID == zoneID && $0.recordType == DeckRecordMapping.recordType }
                .map(\.recordID.recordName)
            return .fetched(changed: changed, deleted: deleted)
        case .sentDatabaseChanges(let sent):
            guard let failed = sent.failedZoneSaves.first(where: { $0.zone.zoneID == zoneID }) else { return nil }
            return .zoneSaveFailed(DeckRecordMapping.failure(failed.error))
        case .sentRecordZoneChanges(let sent):
            let saved = sent.savedRecords.filter { $0.recordID.zoneID == zoneID }
            let failedSaves = sent.failedRecordSaves.filter { $0.record.recordID.zoneID == zoneID }
            removeAssets(saved.map(\.recordID.recordName) + failedSaves.map(\.record.recordID.recordName))
            let failures = await saveFailures(failedSaves.map(\.error))
            return .sent(CloudSentChanges(
                saved: saved.map { .init(name: $0.recordID.recordName, changeTag: DeckRecordMapping.changeTag(of: $0)) },
                failedSaves: zip(failedSaves, failures).map { .init(name: $0.record.recordID.recordName, failure: $1) },
                deleted: sent.deletedRecordIDs.filter { $0.zoneID == zoneID }.map(\.recordName),
                failedDeletes: sent.failedRecordDeletes.filter { $0.key.zoneID == zoneID }
                    .map { .init(name: $0.key.recordName, failure: DeckRecordMapping.failure($0.value)) }
                    .sorted { $0.name < $1.name }
            ))
        case .willFetchChanges:
            return .willFetch
        case .didFetchRecordZoneChanges(let ended):
            guard ended.zoneID == zoneID else { return nil }
            return .zoneFetchEnded(ended.error.map(DeckRecordMapping.failure))
        case .didFetchChanges:
            return .didFetch
        case .willSendChanges:
            return .willSend
        case .didSendChanges:
            return .didSend
        case .willFetchRecordZoneChanges:
            return nil
        @unknown default:
            return nil
        }
    }

    /// The failures of refused saves; conflicts whose server record came without its asset are
    /// completed by fetching those records with their assets, in one request.
    private func saveFailures(_ errors: [any Error]) async -> [CloudFailure] {
        let mapped = errors.map(DeckRecordMapping.saveFailure)
        let missing = mapped.compactMap { if case .conflictWithoutPayload(let id) = $0 { id } else { nil } }
        var fetched: [CKRecord.ID: Result<CKRecord, any Error>] = [:]
        if !missing.isEmpty {
            do {
                fetched = try await database.records(for: missing)
            } catch {
                for id in missing { fetched[id] = .failure(error) }
            }
        }
        return mapped.map { failure in
            switch failure {
            case .failure(let failure): failure
            case .conflictWithoutPayload(let id): DeckRecordMapping.conflict(afterFetching: fetched[id])
            }
        }
    }

    /// A fetched record can arrive without its asset (observed; Apple does not document when):
    /// those are fetched once more by ID, in one request, as for conflicts (`saveFailures`).
    private func withPayloads(_ records: [CKRecord]) async -> [SyncFetchedRecord] {
        let missing = DeckRecordMapping.recordsNeedingPayload(records)
        var fetched: [CKRecord.ID: Result<CKRecord, any Error>] = [:]
        if !missing.isEmpty {
            fetched = (try? await database.records(for: missing)) ?? [:]
        }
        return DeckRecordMapping.completing(records, with: fetched)
    }

    private func removeAssets(_ names: [String]) {
        let urls = state.withLock { state in names.compactMap { state.assets.removeValue(forKey: $0) } }
        for url in urls { try? FileManager.default.removeItem(at: url) }
    }
}

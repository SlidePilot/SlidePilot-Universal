#if DEBUG
import Foundation
import SlidePilotCore

/// A transport for testing iCloud sync without CloudKit (debug builds only): a folder is the
/// server. Several app instances that use the same folder sync like devices on one account.
///
/// - One subfolder per record, one file per version (`1.record`, `2.record`, …, a deletion is
///   `N.deleted`). A version is created exclusively, so a save against a version that is not
///   the newest one any more is refused and returns the server's version, as CloudKit does.
/// - About every `pollInterval` it sends what is pending and fetches what changed, and ends each
///   fetch that reported something, and the first one after it became active, with
///   `.fetchFinished`.
/// - One account per transport: the fixed `accountID` unless another is given, to test an
///   account change (use another folder for it, as another account has its own records).
///
/// Every `SyncTransport` method only records intent; the delegate is called from the poll task.
public actor FolderSyncTransport: SyncTransport {
    /// The account of every instance on a folder unless another is given.
    public static let accountID = "folder-sync-debug-account"

    private let accountID: String

    private enum Version: Equatable {
        case record(Int)
        case deleted(Int)

        var number: Int {
            switch self {
            case .record(let number), .deleted(let number): number
            }
        }
    }

    private let folder: URL
    private let pollInterval: Duration
    private weak var delegate: (any SyncTransportDelegate)?
    private var isActive = false
    private var poll: Task<Void, Never>?
    /// The status this transport reported last to its delegate.
    private var reportedActive: Bool?
    /// The next fetch reports `.fetchFinished` also when nothing changed.
    private var needsFullFetch = true
    /// Counts starts and activations: a fetch that began before one does not end the full fetch
    /// it asks for, also when that activation came while the fetch waited for the delegate.
    private var activations = 0
    /// The newest version of each record that the delegate stored.
    private var known: [String: Version] = [:]
    /// In the order they were scheduled.
    private var pending: [SyncPendingChange] = []
    /// While `send` works on the first pending change.
    private var isSending = false

    /// - Parameter folder: The server; created if missing.
    public init(folder: URL, accountID: String = FolderSyncTransport.accountID, pollInterval: Duration = .milliseconds(500)) {
        self.folder = folder
        self.accountID = accountID
        self.pollInterval = pollInterval
    }

    deinit {
        poll?.cancel()
    }

    // MARK: - SyncTransport

    public func start(delegate: any SyncTransportDelegate) async {
        self.delegate = delegate
        reportedActive = nil
        needsFullFetch = true
        activations += 1
        startPolling()
    }

    public func stop(delegate: any SyncTransportDelegate) async {
        guard self.delegate === delegate else { return }
        self.delegate = nil
        poll?.cancel()
        poll = nil
    }

    public func setActive(_ isActive: Bool) async {
        guard self.isActive != isActive else { return }
        self.isActive = isActive
        if isActive {
            needsFullFetch = true
            activations += 1
        }
        startPolling()
    }

    public func schedule(_ changes: [SyncPendingChange], accountID: String) async {
        guard isActive, accountID == self.accountID else { return }
        // The first change may be in flight: a request made meanwhile is sent after it, so an
        // edit during a send is not lost.
        for change in changes where !pending.dropFirst(isSending ? 1 : 0).contains(change) {
            pending.append(change)
        }
    }

    public func refetch(_ names: Set<String>, accountID: String) async {
        guard accountID == self.accountID else { return }
        for name in names { known[name] = nil }
    }

    public func refetchAll(accountID: String) async {
        guard accountID == self.accountID else { return }
        known = [:]
        needsFullFetch = true
        activations += 1
    }

    public func sendNow() async {
        guard isActive, reportedActive == true, let delegate else { return }
        try? await send(to: delegate)
    }

    // MARK: - Polling

    private func startPolling() {
        guard poll == nil, delegate != nil else { return }
        let interval = pollInterval
        poll = Task { [weak self] in
            while !Task.isCancelled {
                await self?.round()
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// One round: the status if it changed, then sends, then a fetch. A delegate call that
    /// throws (the engine stopped) ends the round; what it was about stays pending.
    private func round() async {
        guard let delegate else { return }
        do {
            let reporting = isActive
            if reportedActive != reporting {
                let status: SyncTransportStatus = reporting
                    ? .available(accountID: accountID) : .paused(.switchedOff, accountID: accountID)
                try await delegate.transport(didReport: .status(status))
                // What was reported; a change meanwhile is reported in the next round.
                reportedActive = reporting
            }
            guard isActive else { return }
            try await send(to: delegate)
            try await fetch(for: delegate)
        } catch {
            return
        }
    }

    /// The one send: a call while a send runs waits for it, since it sends everything pending,
    /// also what was added meanwhile. Two loops would both send the first change and then
    /// remove two.
    private func send(to delegate: any SyncTransportDelegate) async throws {
        if let sending { return try await sending.value }
        let task = Task { try await self.sendPending(to: delegate) }
        sending = task
        defer { sending = nil }
        try await task.value
    }

    private var sending: Task<Void, any Error>?

    private func sendPending(to delegate: any SyncTransportDelegate) async throws {
        isSending = true
        defer { isSending = false }
        while let change = pending.first {
            switch change {
            case .save(let name):
                if let outgoing = try await delegate.transport(payloadForRecord: name, accountID: accountID) {
                    try await save(outgoing, delegate: delegate)
                }
            case .delete(let name):
                if try await delegate.transport(shouldDeleteRecord: name, accountID: accountID) {
                    try await delete(name, delegate: delegate)
                }
            }
            pending.removeFirst()
        }
    }

    private func save(_ outgoing: SyncOutgoingRecord, delegate: any SyncTransportDelegate) async throws {
        let newest = versions(of: outgoing.name).last
        let expected = outgoing.changeTag.flatMap(Int.init)
        var deletedAt: Int?
        if case .deleted(let number)? = newest { deletedAt = number }
        if deletedAt != nil, expected != nil {
            try await delegate.transport(didReport: .savedRecordsMissing([outgoing.name], accountID: accountID))
            return
        }
        // A new record (no tag) starts after a deletion, if there was one.
        let base = expected ?? deletedAt ?? 0
        let number = base + 1
        let isNewest = (newest?.number ?? 0) == base
        if isNewest, create(.record(number), of: outgoing.name, contents: outgoing.payload) {
            let saved = SyncFetchedRecord(name: outgoing.name, payload: outgoing.payload, changeTag: String(number))
            try await delegate.transport(didReport: .saved([saved], accountID: accountID))
            known[outgoing.name] = .record(number)
            return
        }
        // Refused: another instance saved first.
        switch versions(of: outgoing.name).last {
        case .record(let current):
            guard let server = record(outgoing.name, version: current) else { return }
            try await delegate.transport(didReport: .saveConflicts([server], accountID: accountID))
            known[outgoing.name] = .record(current)
        case .deleted, nil:
            try await delegate.transport(didReport: .savedRecordsMissing([outgoing.name], accountID: accountID))
        }
    }

    private func delete(_ name: String, delegate: any SyncTransportDelegate) async throws {
        let newest = versions(of: name).last
        if case .record(let number) = newest {
            guard create(.deleted(number + 1), of: name, contents: Data()) else { return }
            known[name] = .deleted(number + 1)
        }
        try await delegate.transport(didReport: .deleted([name], accountID: accountID))
    }

    private func fetch(for delegate: any SyncTransportDelegate) async throws {
        let activation = activations
        var changed: [SyncFetchedRecord] = []
        var deleted: [String] = []
        var newest: [String: Version] = [:]
        for name in recordNames() {
            guard let version = versions(of: name).last, known[name] != version else { continue }
            switch version {
            case .record(let number):
                guard let record = record(name, version: number) else { continue }
                changed.append(record)
            case .deleted:
                deleted.append(name)
            }
            newest[name] = version
        }
        if !changed.isEmpty || !deleted.isEmpty {
            try await delegate.transport(didReport: .fetched(changed: changed, deleted: deleted, accountID: accountID))
            known.merge(newest) { _, new in new }
        } else if !needsFullFetch {
            return
        }
        try await delegate.transport(didReport: .fetchFinished(accountID: accountID))
        if activations == activation { needsFullFetch = false }
    }

    // MARK: - Files

    private func recordFolder(_ name: String) -> URL {
        folder.appending(path: name, directoryHint: .isDirectory)
    }

    private func recordNames() -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return items.filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Oldest first.
    private func versions(of name: String) -> [Version] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: recordFolder(name).path(percentEncoded: false))) ?? []
        return files.compactMap { file -> Version? in
            let parts = file.split(separator: ".")
            guard parts.count == 2, let number = Int(parts[0]) else { return nil }
            switch parts[1] {
            case "record": return .record(number)
            case "deleted": return .deleted(number)
            default: return nil
            }
        }
        .sorted { $0.number < $1.number }
    }

    private func record(_ name: String, version: Int) -> SyncFetchedRecord? {
        guard let data = try? Data(contentsOf: recordFolder(name).appending(path: "\(version).record")) else { return nil }
        return SyncFetchedRecord(name: name, payload: data, changeTag: String(version))
    }

    /// Writes the version under a temporary name and links it into place, which fails if the
    /// version exists: no reader ever sees half a file, and no version is written twice.
    private func create(_ version: Version, of name: String, contents: Data) -> Bool {
        let manager = FileManager.default
        let target = recordFolder(name)
        let file: String
        switch version {
        case .record(let number): file = "\(number).record"
        case .deleted(let number): file = "\(number).deleted"
        }
        let temporary = folder.appending(path: ".\(UUID().uuidString)")
        do {
            try manager.createDirectory(at: target, withIntermediateDirectories: true)
            try contents.write(to: temporary)
            defer { try? manager.removeItem(at: temporary) }
            try manager.linkItem(at: temporary, to: target.appending(path: file))
            return true
        } catch {
            return false
        }
    }
}
#endif

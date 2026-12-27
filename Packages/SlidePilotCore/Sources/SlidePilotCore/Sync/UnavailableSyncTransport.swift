import Foundation

/// The transport of a build that cannot sync (no iCloud entitlement, a test run, the Mac test
/// host build): reports `.paused(.unavailable, accountID: nil)` and does nothing else (ADR 0025).
public final class UnavailableSyncTransport: SyncTransport {
    public init() {}

    public func start(delegate: any SyncTransportDelegate) async {
        // The engine calls start outside its queue, so reporting here cannot wait for itself;
        // a task keeps to the protocol's rule anyway.
        Task { try? await delegate.transport(didReport: .status(.paused(.unavailable, accountID: nil))) }
    }

    public func stop(delegate: any SyncTransportDelegate) async {}

    public func setActive(_ isActive: Bool) async {}

    public func schedule(_ changes: [SyncPendingChange], accountID: String) async {}

    public func refetch(_ names: Set<String>, accountID: String) async {}

    public func refetchAll(accountID: String) async {}

    public func sendNow() async {}
}

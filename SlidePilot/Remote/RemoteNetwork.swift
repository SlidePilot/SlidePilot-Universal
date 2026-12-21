import Foundation
import Network
import SlidePilotRemoteProtocol

/// Network framework glue for the remote (ADR 0017): Bonjour advertising and browsing and
/// TCP connections. The protocol itself runs in `RemoteSession`; this file only moves bytes.
nonisolated enum RemoteNetwork {
    /// Gives up on a peer that does not answer, instead of waiting forever.
    private static let connectionTimeoutSeconds: UInt32 = 10

    /// TCP with keepalive, so a peer that left the network without closing (sleep, Wi-Fi
    /// off) ends its session within about half a minute instead of never.
    private static func tcp() -> TCP {
        TCP().keepalive(idleTimeInSeconds: 15, count: 3, intervalInSeconds: 5)
    }

    /// Advertises this instance as a host and hands every incoming connection to `handler`.
    /// Runs until the calling task is cancelled, the listener fails or the system keeps the
    /// app off the local network, which also closes the open connections: they are of no use
    /// then. A connection is closed when its handler returns.
    static func listen(
        as identity: LocalIdentity,
        onAccess: @escaping @MainActor @Sendable (LocalNetworkAccess) -> Void,
        handler: @escaping @Sendable (NetworkConnection<TCP>) async -> Void
    ) async throws {
        let txtRecord = NWTXTRecord(RemoteDiscovery.txtRecord(for: identity.instanceID))
        let (accessReports, reports) = AsyncStream.makeStream(of: LocalNetworkAccess.self)
        let listener = try NetworkListener(
            for: .bonjour(name: identity.deviceName, type: RemoteDiscovery.bonjourServiceType, txtRecord: txtRecord)
        ) {
            tcp()
        }
        // Not a main actor closure: the compiler of Xcode 26.6 crashes on one here.
        .onStateUpdate { _, state in
            switch state {
            case .ready: reports.yield(.working)
            case .waiting(let error), .failed(let error):
                if isLocalNetworkDenied(error) { reports.yield(.denied) }
            default: break
            }
        }
        try await run(reporting: accessReports, to: onAccess) {
            try await listener.run { connection in
                await handler(connection)
            }
        }
    }

    /// Reports the other SlidePilot instances nearby whenever the list changes, until the
    /// calling task is cancelled, browsing fails or the system keeps the app off the local
    /// network. Never lists this instance itself.
    static func browse(
        excluding localInstanceID: InstanceID,
        onAccess: @escaping @MainActor @Sendable (LocalNetworkAccess) -> Void,
        onChange: @escaping @Sendable ([NearbyHost]) async -> Void
    ) async throws {
        let (accessReports, reports) = AsyncStream.makeStream(of: LocalNetworkAccess.self)
        let browser = NetworkBrowser(for: .bonjour(RemoteDiscovery.bonjourServiceType, includeTxtRecord: true))
            // Not a main actor closure: the compiler of Xcode 26.6 crashes on one here.
            .onStateUpdate { _, state in
                switch state {
                case .ready: reports.yield(.working)
                case .waiting(let error), .failed(let error):
                    if isLocalNetworkDenied(error) { reports.yield(.denied) }
                default: break
                }
            }
        try await run(reporting: accessReports, to: onAccess) {
            try await browser.run { endpoints in
                let hosts = endpoints.compactMap { NearbyHost(endpoint: $0, localInstanceID: localInstanceID) }
                await onChange(hosts)
            }
        }
    }

    private static func isLocalNetworkDenied(_ error: NWError) -> Bool {
        guard case .dns(let code) = error else { return false }
        return RemoteDiscovery.isLocalNetworkDenied(dnsErrorCode: code)
    }

    /// Runs `operation` until it ends or `reports` says that local network access is off,
    /// and passes the reports on. A denied browser or listener is given up, because the
    /// caller's next attempt is what notices that the user turned the access on.
    private static func run(
        reporting reports: AsyncStream<LocalNetworkAccess>,
        to onAccess: @escaping @MainActor @Sendable (LocalNetworkAccess) -> Void,
        _ operation: @escaping @Sendable () async throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await operation() }
            group.addTask {
                // Ends without an error when the task is cancelled.
                for await access in reports {
                    await onAccess(access)
                    if access == .denied { throw LocalNetworkDeniedError() }
                }
            }
            try await group.next()
        }
    }

    /// A new connection to a host; it starts when the session first sends.
    static func connection(to host: NearbyHost) -> NetworkConnection<TCP> {
        NetworkConnection(to: host.endpoint) {
            tcp().connectionTimeout(connectionTimeoutSeconds)
        }
    }
}

nonisolated struct LocalNetworkDeniedError: Error {}

/// Another SlidePilot instance found by Bonjour.
nonisolated struct NearbyHost: Sendable, Equatable {
    let instanceID: InstanceID
    /// The Bonjour service name, which is the device name the host advertises.
    let name: String
    let endpoint: Bonjour.Endpoint

    init?(endpoint: Bonjour.Endpoint, localInstanceID: InstanceID) {
        let txtRecord = endpoint.txtRecord.dictionary
        guard RemoteDiscovery.shouldList(txtRecord: txtRecord, localInstanceID: localInstanceID),
              let value = txtRecord[RemoteDiscovery.TXTKey.instanceID],
              let instanceID = InstanceID(string: value) else { return nil }
        self.instanceID = instanceID
        name = endpoint.name
        self.endpoint = endpoint
    }
}

/// A TCP connection as the byte stream of a `RemoteSession`.
nonisolated struct NetworkTransport: RemoteTransport {
    /// Large enough for a slide image arriving in few reads, small enough to stay cheap.
    private static let maximumReadLength = 256 * 1024

    let connection: NetworkConnection<TCP>

    func send(_ bytes: Data) async throws {
        try await connection.send(bytes)
    }

    func receive() async throws -> Data? {
        let (content, metadata) = try await connection.receive(atLeast: 1, atMost: Self.maximumReadLength)
        if content.isEmpty, metadata.endOfStream { return nil }
        return content
    }
}

import Foundation
import Synchronization
import Testing
@testable import SlidePilotCore

/// A build that cannot sync reports so and does nothing else (ADR 0025).
struct UnavailableSyncTransportTests {
    final class Delegate: SyncTransportDelegate {
        let events = Mutex<[SyncTransportEvent]>([])

        func transport(didReport event: SyncTransportEvent) async throws {
            events.withLock { $0.append(event) }
        }

        func transport(payloadForRecord name: String, accountID: String) async throws -> SyncOutgoingRecord? {
            Issue.record("Asked for a payload")
            return nil
        }

        func transport(shouldDeleteRecord name: String, accountID: String) async throws -> Bool {
            Issue.record("Asked for a deletion")
            return false
        }
    }

    @Test func reportsUnavailableAndNothingElse() async {
        let transport = UnavailableSyncTransport()
        let delegate = Delegate()
        await transport.start(delegate: delegate)
        await transport.setActive(true)
        await transport.schedule([.save("r"), .delete("d")], accountID: "A")
        for _ in 0..<200 where delegate.events.withLock({ $0.isEmpty }) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        await transport.stop(delegate: delegate)
        #expect(delegate.events.withLock { $0 } == [.status(.paused(.unavailable, accountID: nil))])
    }
}

import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotCloudSync

/// What the app becoming active tries (ADR 0025): at most once per `activationFetchInterval`,
/// also for retries, never during a pause the transport knows of.
@Suite struct CloudSyncTransportActivationTests {
    let folder = temporaryFolder()
    let keeper = Keeper()
    let timer = ManualTimer()
    let clock = FakeClock()

    func started(
        _ backend: FakeBackend = FakeBackend(), options: CloudSyncTransport.Options? = nil
    ) async -> (CloudSyncTransport, RecordingDelegate) {
        let options = options ?? CloudSyncTransportTests.options(timer: timer, clock: clock)
        let transport = CloudSyncTransport(backend: backend, folder: folder, options: options)
        keeper.keep(transport)
        await transport.setActive(true)
        let delegate = RecordingDelegate()
        await transport.start(delegate: delegate)
        return (transport, delegate)
    }

    @Test func anActivationWhileFailingWaitsForTheIntervalAndKeepsTheBackoff() async throws {
        var options = CloudSyncTransportTests.options(timer: timer, clock: clock)
        options.retryDelays = [.seconds(1), .seconds(2), .seconds(3)]
        let backend = FakeBackend()
        let (_, delegate) = await started(backend, options: options)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setFetchFailure(.other)
        clock.advance(by: .seconds(30))
        backend.signal(.appBecameActive)
        await eventually("The activation fetch failed") { timer.isWaiting(for: .seconds(1)) }
        let fetches = session.fetches

        // Within 30 s of that attempt: no retry, and the backoff timer still waits.
        clock.advance(by: .seconds(29))
        backend.signal(.appBecameActive)
        await settle()
        #expect(session.fetches == fetches)
        #expect(timer.isWaiting(for: .seconds(1)))

        clock.advance(by: .seconds(1))
        backend.signal(.appBecameActive)
        await eventually { session.fetches == fetches + 1 }
        await eventually("The backoff goes on, not from the start") { timer.isWaiting(for: .seconds(2)) }
    }

    /// An activation too early for the retry is not dropped: the retry runs when the interval
    /// ends, before the backoff's own wait.
    @Test func anActivationTooEarlyForTheRetryRetriesWhenTheIntervalEnds() async throws {
        var options = CloudSyncTransportTests.options(timer: timer, clock: clock)
        options.retryDelays = [.seconds(100)]
        let backend = FakeBackend()
        let (_, delegate) = await started(backend, options: options)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        session.setFetchFailure(.other)
        clock.advance(by: .seconds(30))
        backend.signal(.appBecameActive)
        await eventually("The activation fetch failed") { timer.isWaiting(for: .seconds(100)) }
        let fetches = session.fetches

        clock.advance(by: .seconds(10))
        backend.signal(.appBecameActive)
        await eventually("Waits for the rest of the interval") { timer.isWaiting(for: .seconds(20)) }
        #expect(session.fetches == fetches)
        clock.advance(by: .seconds(20))
        timer.fire(.seconds(20))
        await eventually { session.fetches == fetches + 1 }
    }

    /// A save CloudKit keeps retrying: the activation retries it and still fetches, after the
    /// account check, so other devices' changes do not wait for a push.
    @Test func anActivationWithAThrottledSaveStillFetches() async throws {
        let backend = FakeBackend()
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: .retriedByCloudKit)])))
        await settle()
        let checks = backend.accountReads
        clock.advance(by: .seconds(30))
        backend.signal(.appBecameActive)
        await eventually { await delegate.fetchFinishedCount == 2 }
        #expect(backend.accountReads > checks)

        // One attempt per 30 s: an activation right after fetches nothing more.
        await eventually { await delegate.fetchFinishedCount == 2 }
        backend.signal(.appBecameActive)
        await settle()
        #expect(session.fetches == 2)
    }

    @Test func anActivationWhilePausedByTheNetworkPathFetchesNothing() async throws {
        let backend = FakeBackend()
        let (_, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        clock.advance(by: .seconds(30))
        backend.signal(.appBecameActive)
        await settle()
        #expect(session.fetches == 1)
    }

    @Test func anActivationWithoutASessionOrSwitchedOffFetchesNothing() async throws {
        let signedOut = FakeBackend(account: .noAccount)
        let (_, other) = await started(signedOut)
        await eventually { await other.statuses == [.paused(.signedOut, accountID: nil)] }
        clock.advance(by: .seconds(30))
        signedOut.signal(.appBecameActive)
        await settle()
        #expect(signedOut.sessions.isEmpty)

        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        await transport.setActive(false)
        await eventually { await delegate.statuses.last == .paused(.switchedOff, accountID: "A") }
        clock.advance(by: .seconds(30))
        backend.signal(.appBecameActive)
        await settle()
        #expect(backend.sessions.count == 1)
        #expect(backend.session?.fetches == 1)
    }

    /// The purge itself fetches nothing, which waits for the user. An activation still fetches,
    /// as after a relaunch: the engine keeps what it cannot use yet.
    @Test func aRemovalFromICloudFetchesOnlyOnActivation() async throws {
        let backend = FakeBackend()
        let (transport, delegate) = await started(backend)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)
        await session.report(.zoneDeleted(.purged))
        await settle()
        #expect(session.fetches == 1)
        clock.advance(by: .seconds(30))
        backend.signal(.appBecameActive)
        await eventually { await delegate.fetchFinishedCount == 2 }

        // Turned on again by the engine: the fetch it asks for.
        await transport.setActive(true)
        await eventually { await delegate.fetchFinishedCount == 3 }
    }
}

/// Without pushes, the app fetches every 5 minutes while it is active (ADR 0025).
@Suite struct CloudSyncTransportPushFallbackTests {
    let folder = temporaryFolder()
    let keeper = Keeper()
    let timer = ManualTimer()
    let clock = FakeClock()
    let interval = Duration.seconds(300)

    @Test func aFailedPushRegistrationFetchesEveryFiveMinutesWhileActive() async throws {
        let backend = FakeBackend()
        let transport = CloudSyncTransport(
            backend: backend, folder: folder, options: CloudSyncTransportTests.options(timer: timer, clock: clock)
        )
        keeper.keep(transport)
        await transport.setActive(true)
        let delegate = RecordingDelegate()
        await transport.start(delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        let session = try #require(backend.session)

        await transport.pushRegistration(succeeded: false)
        await eventually { timer.isWaiting(for: interval) }
        clock.advance(by: interval)
        timer.fire(interval)
        await eventually { await delegate.fetchFinishedCount == 2 }
        await eventually("And again") { timer.isWaiting(for: interval) }

        // Not while the app is in the background.
        backend.signal(.appResignedActive)
        await eventually { !timer.isWaiting(for: interval) }
        clock.advance(by: interval)
        await settle()
        #expect(session.fetches == 2)

        // Back: the activation fetches, and the fallback starts again.
        backend.signal(.appBecameActive)
        await eventually { await delegate.fetchFinishedCount == 3 }
        await eventually { timer.isWaiting(for: interval) }

        // Pushes work now: no fallback.
        await transport.pushRegistration(succeeded: true)
        await eventually { !timer.isWaiting(for: interval) }
        clock.advance(by: interval)
        backend.signal(.appResignedActive)
        backend.signal(.appBecameActive)
        await eventually { await delegate.fetchFinishedCount == 4 }
        await settle()
        #expect(!timer.isWaiting(for: interval))
    }

    @Test func theFallbackWaitsOnlyWhileItCouldFetch() async throws {
        let backend = FakeBackend()
        let transport = CloudSyncTransport(
            backend: backend, folder: folder, options: CloudSyncTransportTests.options(timer: timer, clock: clock)
        )
        keeper.keep(transport)
        await transport.setActive(true)
        let delegate = RecordingDelegate()
        await transport.start(delegate: delegate)
        await eventually { await delegate.fetchFinishedCount == 1 }
        await transport.pushRegistration(succeeded: false)
        await eventually { timer.isWaiting(for: interval) }

        // Paused (no network): no timer.
        backend.signal(.network(isAvailable: false))
        await eventually { await delegate.statuses.last == .paused(.noNetwork, accountID: "A") }
        #expect(!timer.isWaiting(for: interval))
        backend.signal(.network(isAvailable: true))
        await eventually { timer.isWaiting(for: interval) }

        // Switched off: none either.
        await transport.setActive(false)
        await eventually { !timer.isWaiting(for: interval) }
        await transport.setActive(true)
        await eventually { timer.isWaiting(for: interval) }
    }
}

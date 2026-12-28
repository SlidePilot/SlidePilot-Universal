import Testing
@testable import SlidePilotCore

@MainActor
struct DelayedActionTests {
    private final class Log {
        var entries: [String] = []
    }

    private let log = Log()

    /// Returns once `delayed` has nothing pending; its action ran or was cancelled then.
    private func waitUntilDone(_ delayed: DelayedAction) async throws {
        while delayed.deadline != nil { try await Task.sleep(for: .milliseconds(1)) }
    }

    @Test func runsOnceAfterTheWait() async throws {
        let delayed = DelayedAction()
        let start = ContinuousClock.now
        delayed.schedule(after: .milliseconds(20)) { [log] in log.entries.append("ran") }
        #expect(delayed.deadline != nil)
        #expect(log.entries.isEmpty)
        try await waitUntilDone(delayed)
        #expect(ContinuousClock.now - start >= .milliseconds(20))
        #expect(log.entries == ["ran"])
    }

    @Test func aDeadlineInThePastRunsSoonButNotAtOnce() async throws {
        let delayed = DelayedAction()
        delayed.schedule(at: .now - .seconds(1)) { [log] in log.entries.append("ran") }
        #expect(log.entries.isEmpty)
        try await waitUntilDone(delayed)
        #expect(log.entries == ["ran"])
    }

    @Test func aNewActionReplacesThePendingOne() async throws {
        let delayed = DelayedAction()
        delayed.schedule(after: .milliseconds(1)) { [log] in log.entries.append("first") }
        delayed.schedule(after: .milliseconds(20)) { [log] in log.entries.append("second") }
        try await waitUntilDone(delayed)
        #expect(log.entries == ["second"])
    }

    /// The wait has ended, but the main actor was busy, so the action did not run yet.
    @Test func cancellingAfterTheWaitEndedStillStopsTheAction() async throws {
        let delayed = DelayedAction()
        delayed.schedule(after: .milliseconds(1)) { [log] in log.entries.append("cancelled") }
        // One job behind the start of the wait, so the action cannot get in between.
        await Task {
            let busyUntil = ContinuousClock.now + .milliseconds(50)
            while ContinuousClock.now < busyUntil {}
            delayed.cancel()
        }.value
        #expect(delayed.deadline == nil)
        try await Task.sleep(for: .milliseconds(20))
        #expect(log.entries.isEmpty)
    }

    @Test func theActionCanScheduleTheNextOne() async throws {
        let delayed = DelayedAction()
        delayed.schedule(after: .milliseconds(1)) { [log] in
            // Nothing is pending while it runs, so a new wait does not look like the old one.
            #expect(delayed.deadline == nil)
            log.entries.append("first")
            delayed.schedule(after: .milliseconds(1)) { log.entries.append("second") }
        }
        try await waitUntilDone(delayed)
        #expect(log.entries == ["first", "second"])
    }

    @Test func releasingItCancelsTheAction() async throws {
        var delayed: DelayedAction? = DelayedAction()
        delayed?.schedule(after: .milliseconds(5)) { [log] in log.entries.append("ran") }
        delayed = nil
        try await Task.sleep(for: .milliseconds(40))
        #expect(log.entries.isEmpty)
    }
}

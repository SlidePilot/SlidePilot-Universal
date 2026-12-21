import SlidePilotRemoteProtocol
import Testing

struct LocalNetworkAccessTrackerTests {
    @Test func denialCountsAtOnce() {
        var tracker = LocalNetworkAccessTracker()
        #expect(!tracker.isDenied)
        #expect(tracker.report(.denied) == nil)
        #expect(tracker.isDenied)
    }

    @Test func workingNeedsNoConfirmationWithoutDenial() {
        var tracker = LocalNetworkAccessTracker()
        #expect(tracker.report(.working) == nil)
        #expect(!tracker.isDenied)
    }

    @Test func workingEndsDenialOnlyOnceConfirmed() throws {
        var tracker = LocalNetworkAccessTracker()
        _ = tracker.report(.denied)
        let recoveryReport = tracker.report(.working)
        let recovery = try #require(recoveryReport)
        #expect(tracker.isDenied)
        tracker.confirm(recovery)
        #expect(!tracker.isDenied)
    }

    @Test func denialRightAfterWorkingKeepsTheHint() throws {
        var tracker = LocalNetworkAccessTracker()
        _ = tracker.report(.denied)
        // Every new attempt: ready first, denied a moment later.
        let recoveryReport = tracker.report(.working)
        let recovery = try #require(recoveryReport)
        _ = tracker.report(.denied)
        tracker.confirm(recovery)
        #expect(tracker.isDenied)
    }

    @Test func onlyTheLatestWorkingReportConfirms() throws {
        var tracker = LocalNetworkAccessTracker()
        _ = tracker.report(.denied)
        let firstReport = tracker.report(.working)
        let first = try #require(firstReport)
        let secondReport = tracker.report(.working)
        let second = try #require(secondReport)
        tracker.confirm(first)
        #expect(tracker.isDenied)
        tracker.confirm(second)
        #expect(!tracker.isDenied)
    }

    @Test func resetForgetsDenialAndPendingRecoveries() throws {
        var tracker = LocalNetworkAccessTracker(isDenied: true)
        let recoveryReport = tracker.report(.working)
        let recovery = try #require(recoveryReport)
        tracker.reset()
        #expect(!tracker.isDenied)
        _ = tracker.report(.denied)
        tracker.confirm(recovery)
        #expect(tracker.isDenied)
    }
}

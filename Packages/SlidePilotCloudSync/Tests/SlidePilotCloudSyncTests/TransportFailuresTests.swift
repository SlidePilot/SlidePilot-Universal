import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotCloudSync

/// What failed, as one value: what it shows and how long it waits follow from it alone.
@Suite struct TransportFailuresTests {
    let start = ContinuousClock.now
    let delays: [Duration] = [.seconds(1), .seconds(2), .seconds(4)]

    @Test func aShownFailureIsRetryingUntilTheHintDelayThenNotResponding() {
        var failures = TransportFailures()
        #expect(failures.health(at: start, hintDelay: .seconds(60), deletionsFailing: false) == (.fine, nil))

        failures.show(.fetch)
        failures.since = start
        #expect(failures.health(at: start + .seconds(20), hintDelay: .seconds(60), deletionsFailing: false) == (.retrying, .seconds(40)))
        #expect(failures.health(at: start + .seconds(60), hintDelay: .seconds(60), deletionsFailing: false) == (.notResponding, nil))
    }

    @Test func aFailureThatIsNotShownOnlyKeepsTheBackoff() {
        var failures = TransportFailures()
        failures.failed(.send)
        #expect(failures.failedKinds == [.send])
        #expect(failures.health(at: start, hintDelay: .seconds(60), deletionsFailing: false).0 == .fine)
        // Deletions refused count for the account as a whole.
        #expect(failures.health(at: start, hintDelay: .seconds(60), deletionsFailing: true).0 == .retrying)

        failures.show(.send)
        failures.stopShowing(.send)
        #expect(failures.failedKinds == [.send], "Still failed until it worked")
        #expect(!failures.isShown(.send))
    }

    @Test func theBackoffStartsOverOnlyOnceEveryFailedKindWorked() {
        var failures = TransportFailures()
        failures.show(.fetch)
        failures.failed(.send)
        failures.attempt = 2
        #expect(failures.wait(retryDelays: delays, storageRetryDelay: .seconds(300), deletionsFailing: false) == (.seconds(4), true))

        failures.worked(.fetch)
        #expect(failures.attempt == 2, "Sends still fail")
        failures.worked(.send)
        #expect(failures.attempt == 0)
        #expect(failures.failedKinds.isEmpty)
    }

    @Test func theLastDelayRepeats() {
        var failures = TransportFailures()
        failures.attempt = 10
        #expect(failures.wait(retryDelays: delays, storageRetryDelay: .seconds(300), deletionsFailing: false).0 == .seconds(4))
    }

    @Test func fullStorageAloneWaitsItsOwnDelay() {
        var failures = TransportFailures()
        failures.storageFull = true
        #expect(failures.wait(retryDelays: delays, storageRetryDelay: .seconds(300), deletionsFailing: false) == (.seconds(300), false))
        failures.network = true
        #expect(failures.wait(retryDelays: delays, storageRetryDelay: .seconds(300), deletionsFailing: false) == (.seconds(1), true))
        failures.network = false
        failures.show(.account)
        #expect(failures.wait(retryDelays: delays, storageRetryDelay: .seconds(300), deletionsFailing: false).1)
    }

    @Test func leavingTheAccountEndsWhatItsFetchesAndSendsShowed() {
        var failures = TransportFailures()
        failures.show(.fetch)
        failures.show(.send)
        failures.show(.account)
        failures.network = true
        failures.accountDisagrees = true
        failures.fetchTimeouts = 2
        failures.accountLeft()
        #expect(!failures.network)
        #expect(!failures.isShown(.fetch))
        #expect(!failures.isShown(.send))
        #expect(failures.isShown(.account))
        #expect(!failures.accountDisagrees)
        #expect(failures.fetchTimeouts == 0)
        #expect(failures.failedKinds == [.account, .fetch, .send], "The backoff goes on")
    }
}

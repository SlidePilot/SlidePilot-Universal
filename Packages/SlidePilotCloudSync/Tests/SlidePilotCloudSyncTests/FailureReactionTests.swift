import Foundation
import SlidePilotCore
import Testing
@testable import SlidePilotCloudSync

/// What follows from every failure CloudKit can report, at every stage it can come from (#464):
/// observed from outside, at the session, the timers and the engine.
@Suite struct FailureReactionTests {
    enum Stage: CaseIterable {
        /// `fetch()` of the transport threw: the failure came before the zone.
        case fetch
        /// The zone stage of the transport's own fetch failed.
        case zoneOfOwnFetch
        /// The zone stage of a fetch `CKSyncEngine` started failed.
        case zoneOfOtherFetch
        case zoneSave
        /// `sendPending()` threw: the send failed as a whole.
        case send
        case save
        case deletion
    }

    /// What follows without waiting, except `namesRecord`: that after the hint delay.
    enum AtOnce: Hashable {
        case pausesForNetwork
        case pausesForStorage
        /// Health `.retrying`.
        case showsFailure
        case namesRecord
        case checksAccount
        case fetches
        /// The zone and the change go into the session again.
        case savesZoneAndChange
        case waitsForBackoff
        case waitsForStorage
        case tells(String)
    }

    /// What the retry does once its wait ends. Every retry fetches.
    enum Retry: Hashable {
        case savesZone
        case sendsBesideFetch
        case sendsAfterFetch
        case addsChangeBesideFetch
        case addsChangeAfterFetch
    }

    struct Row: CustomTestStringConvertible, Sendable {
        var failure: CloudFailure
        var stages: [Stage]
        var atOnce: Set<AtOnce>
        var retry: Set<Retry> = []

        var testDescription: String { "\(failure) at \(stages)" }
    }

    static let server = SyncFetchedRecord(name: "a", payload: Data("server".utf8), changeTag: "t")
    static let failures: [CloudFailure] = [
        .conflict(server), .recordMissing, .zoneMissing, .zonePurged, .quotaExceeded, .network, .retriedByCloudKit, .account, .refused, .other,
    ]
    static let fetches: [Stage] = [.fetch, .zoneOfOwnFetch, .zoneOfOtherFetch]
    static let failing: Set<AtOnce> = [.showsFailure, .waitsForBackoff]

    static let rows: [Row] = [
        // No network: a pause at every stage; CKSyncEngine keeps the change.
        Row(failure: .network, stages: Stage.allCases, atOnce: [.pausesForNetwork, .checksAccount, .waitsForBackoff], retry: [.sendsBesideFetch]),

        // Full storage: a pause where something is stored.
        Row(failure: .quotaExceeded, stages: fetches, atOnce: failing, retry: [.sendsBesideFetch]),
        Row(failure: .quotaExceeded, stages: [.zoneSave, .send], atOnce: [.pausesForStorage, .checksAccount, .waitsForStorage], retry: [.sendsBesideFetch]),
        Row(failure: .quotaExceeded, stages: [.save], atOnce: [.pausesForStorage, .checksAccount, .waitsForStorage], retry: [.sendsBesideFetch, .addsChangeBesideFetch]),
        Row(failure: .quotaExceeded, stages: [.deletion], atOnce: failing, retry: [.sendsBesideFetch, .addsChangeAfterFetch]),

        // CloudKit tries again itself, except a fetch.
        Row(failure: .retriedByCloudKit, stages: fetches, atOnce: failing, retry: [.sendsBesideFetch]),
        Row(failure: .retriedByCloudKit, stages: [.zoneSave, .send, .deletion], atOnce: [.showsFailure]),
        Row(failure: .retriedByCloudKit, stages: [.save], atOnce: [.namesRecord]),

        // The account: checked at once, except after a fetch that threw.
        Row(failure: .account, stages: [.fetch], atOnce: failing, retry: [.sendsBesideFetch]),
        Row(failure: .account, stages: [.zoneOfOwnFetch, .zoneOfOtherFetch, .zoneSave, .send], atOnce: failing.union([.checksAccount]), retry: [.sendsBesideFetch]),
        Row(failure: .account, stages: [.save], atOnce: [.namesRecord, .checksAccount, .waitsForBackoff], retry: [.sendsBesideFetch, .addsChangeBesideFetch]),
        Row(failure: .account, stages: [.deletion], atOnce: failing.union([.checksAccount]), retry: [.sendsBesideFetch, .addsChangeAfterFetch]),

        // The zone does not exist: nothing to fetch or delete; a save creates it.
        Row(failure: .zoneMissing, stages: [.fetch, .zoneOfOwnFetch, .zoneOfOtherFetch], atOnce: [.tells("fetchFinished")]),
        Row(failure: .zoneMissing, stages: [.zoneSave], atOnce: failing, retry: [.sendsBesideFetch]),
        Row(failure: .zoneMissing, stages: [.send], atOnce: failing, retry: [.savesZone, .sendsBesideFetch]),
        Row(failure: .zoneMissing, stages: [.save], atOnce: [.savesZoneAndChange]),
        Row(failure: .zoneMissing, stages: [.deletion], atOnce: [.tells("deleted")]),

        // The user removed the data from iCloud: the fetch that finds it tells the engine.
        Row(failure: .zonePurged, stages: [.fetch, .zoneSave], atOnce: failing, retry: [.sendsBesideFetch]),
        Row(failure: .zonePurged, stages: [.zoneOfOwnFetch], atOnce: [.tells("removedFromICloud"), .tells("fetchFinished")]),
        Row(failure: .zonePurged, stages: [.zoneOfOtherFetch], atOnce: [.tells("removedFromICloud")]),
        Row(failure: .zonePurged, stages: [.send], atOnce: failing, retry: [.sendsAfterFetch]),
        Row(failure: .zonePurged, stages: [.save], atOnce: [.namesRecord, .fetches, .tells("fetchFinished"), .waitsForBackoff],
            retry: [.sendsBesideFetch, .addsChangeBesideFetch]),
        Row(failure: .zonePurged, stages: [.deletion], atOnce: [.tells("deleted")]),

        // The server's record decides: the engine gets it, or it is fetched before the next send.
        Row(failure: .conflict(server), stages: fetches + [.zoneSave], atOnce: failing, retry: [.sendsBesideFetch]),
        Row(failure: .conflict(server), stages: [.send], atOnce: failing, retry: [.sendsAfterFetch]),
        Row(failure: .conflict(server), stages: [.save], atOnce: [.tells("saveConflicts")]),
        Row(failure: .conflict(server), stages: [.deletion], atOnce: failing, retry: [.sendsBesideFetch, .addsChangeAfterFetch]),
        Row(failure: .recordMissing, stages: fetches + [.zoneSave], atOnce: failing, retry: [.sendsBesideFetch]),
        Row(failure: .recordMissing, stages: [.send], atOnce: failing, retry: [.sendsAfterFetch]),
        Row(failure: .recordMissing, stages: [.save], atOnce: [.tells("savedRecordsMissing")]),
        Row(failure: .recordMissing, stages: [.deletion], atOnce: [.tells("deleted")]),

        // Refused, or anything else.
        Row(failure: .refused, stages: fetches + [.zoneSave, .send], atOnce: failing, retry: [.sendsBesideFetch]),
        Row(failure: .refused, stages: [.save], atOnce: [.namesRecord, .waitsForBackoff], retry: [.sendsAfterFetch, .addsChangeAfterFetch]),
        Row(failure: .refused, stages: [.deletion], atOnce: failing, retry: [.sendsBesideFetch, .addsChangeAfterFetch]),
        Row(failure: .other, stages: fetches + [.zoneSave, .send], atOnce: failing, retry: [.sendsBesideFetch]),
        Row(failure: .other, stages: [.save], atOnce: [.namesRecord, .waitsForBackoff], retry: [.sendsAfterFetch, .addsChangeAfterFetch]),
        Row(failure: .other, stages: [.deletion], atOnce: failing, retry: [.sendsBesideFetch, .addsChangeAfterFetch]),
    ]

    @Test func everyFailureHasOneRowPerStage() {
        for failure in Self.failures {
            let stages = Self.rows.filter { $0.failure == failure }.flatMap(\.stages)
            #expect(stages.count == Stage.allCases.count, "\(failure)")
            #expect(Set(stages) == Set(Stage.allCases), "\(failure)")
        }
    }

    @Test(arguments: rows)
    func reaction(_ row: Row) async throws {
        for stage in row.stages {
            let run = try await Run(stage: stage, failure: row.failure)
            await run.fail()
            await run.expectAtOnce(row.atOnce)
            await run.expectRetry(row.retry)
        }
    }
}

// MARK: - One failure

/// A transport whose first fetch ended, then one failure.
private struct Run {
    static let backoff = Duration.seconds(1)
    static let storage = Duration.seconds(7)
    static let hint = Duration.seconds(60)

    let stage: FailureReactionTests.Stage
    let failure: CloudFailure
    let timer = ManualTimer(retry: backoff)
    let clock = FakeClock()
    let backend = FakeBackend()
    let delegate = RecordingDelegate()
    let transport: CloudSyncTransport
    let session: FakeSession
    /// The change that fails, or that waits during a failed send.
    let change: SyncPendingChange?
    let accountReads: Int
    let fetches: Int
    let zoneSaves: Int

    init(stage: FailureReactionTests.Stage, failure: CloudFailure) async throws {
        self.stage = stage
        self.failure = failure
        var options = CloudSyncTransportTests.options(timer: timer, clock: clock)
        options.storageRetryDelay = Self.storage
        transport = CloudSyncTransport(backend: backend, folder: temporaryFolder(), options: options)
        await transport.setActive(true)
        await transport.start(delegate: delegate)
        await delegate.firstFetchEnded()
        session = try await backend.firstSession()
        switch stage {
        case .send, .save:
            change = .save("a")
            await delegate.setPayload(Data("a".utf8), for: "a")
        case .deletion:
            change = .delete("a")
            await delegate.setDeletes("a", true)
        case .fetch, .zoneOfOwnFetch, .zoneOfOtherFetch, .zoneSave:
            change = nil
        }
        if let change {
            let session = session
            await transport.schedule([change], accountID: "A")
            await eventually("The change is pending") { session.pending == [change] }
            if stage != .send { _ = await session.nextBatch() }
        }
        await settle()
        await delegate.clear()
        accountReads = backend.accountReads
        zoneSaves = session.zoneSaves
        // The fetch that is to fail is no reaction.
        fetches = session.fetches + (stage == .fetch || stage == .zoneOfOwnFetch ? 1 : 0)
    }

    func fail() async {
        switch stage {
        case .fetch:
            session.setFetchFailure(failure)
            // An open deletion asks for a fetch.
            await transport.schedule([.delete("other")], accountID: "A")
        case .zoneOfOwnFetch:
            session.setHoldsFetches(true)
            await transport.schedule([.delete("other")], accountID: "A")
            await eventually("The fetch runs") { session.isFetchHeld }
            await session.report(.zoneFetchEnded(failure))
            session.setHoldsFetches(false)
            await session.releaseFetch()
        case .zoneOfOtherFetch:
            await session.report(.willFetch)
            await session.report(.zoneFetchEnded(failure))
            await session.report(.didFetch)
        case .zoneSave:
            await session.report(.zoneSaveFailed(failure))
        case .send:
            session.setSendFailure(failure)
            await transport.sendNow()
        case .save:
            await session.report(.sent(CloudSentChanges(failedSaves: [.init(name: "a", failure: failure)])))
        case .deletion:
            await session.report(.sent(CloudSentChanges(failedDeletes: [.init(name: "a", failure: failure)])))
        }
    }

    private func atOnce() async -> Set<FailureReactionTests.AtOnce> {
        var seen: Set<FailureReactionTests.AtOnce> = []
        for event in await delegate.events {
            switch event {
            case .status(.paused(.noNetwork, _)): seen.insert(.pausesForNetwork)
            case .status(.paused(.storageFull, _)): seen.insert(.pausesForStorage)
            case .health(.retrying): seen.insert(.showsFailure)
            case .status, .health, .recordsFailing: break
            default: seen.insert(.tells(event.kind))
            }
        }
        if backend.accountReads > accountReads { seen.insert(.checksAccount) }
        if session.fetches > fetches { seen.insert(.fetches) }
        if session.zoneSaves > zoneSaves, let change, session.pending.contains(change) { seen.insert(.savesZoneAndChange) }
        if timer.isWaiting(for: Self.backoff) { seen.insert(.waitsForBackoff) }
        if timer.isWaiting(for: Self.storage) { seen.insert(.waitsForStorage) }
        return seen
    }

    func expectAtOnce(_ expected: Set<FailureReactionTests.AtOnce>) async {
        let now = expected.subtracting([.namesRecord])
        await settles("At once at \(stage)", now) { await atOnce() }
        // A record is named once its failure lasted.
        if timer.isWaiting(for: Self.hint) {
            clock.advance(by: Self.hint)
            timer.fire(Self.hint)
        }
        await settles("Names the record at \(stage)", expected.contains(.namesRecord)) {
            await delegate.events.contains(.recordsFailing(["a"], accountID: "A"))
        }
    }

    /// Lets the retry's fetch wait, so what goes beside it and what goes after it can be told apart.
    func expectRetry(_ expected: Set<FailureReactionTests.Retry>) async {
        guard let wait = [Self.backoff, Self.storage].first(where: { timer.isWaiting(for: $0) }) else {
            #expect(expected.isEmpty, "No retry at \(stage)")
            return
        }
        let zoneSaves = session.zoneSaves
        let sends = session.sendRequests
        let fetches = session.fetches
        let isPending = change.map { session.pending.contains($0) } ?? true
        session.setFetchFailure(nil)
        session.setSendFailure(nil)
        session.setHoldsFetches(true)
        timer.fire(wait)
        await eventually("The retry fetches at \(stage)") { session.isFetchHeld && session.fetches > fetches }

        let beside: Set<FailureReactionTests.Retry> = expected.subtracting([.sendsAfterFetch, .addsChangeAfterFetch])
        await settles("Beside the fetch at \(stage)", beside) {
            var seen: Set<FailureReactionTests.Retry> = []
            if session.zoneSaves > zoneSaves { seen.insert(.savesZone) }
            if session.sendRequests > sends { seen.insert(.sendsBesideFetch) }
            if !isPending, let change, session.pending.contains(change) { seen.insert(.addsChangeBesideFetch) }
            return seen
        }
        session.setHoldsFetches(false)
        await session.releaseFetch()
        await settles("After the fetch at \(stage)", expected) {
            var seen = beside
            if !beside.contains(.sendsBesideFetch), session.sendRequests > sends { seen.insert(.sendsAfterFetch) }
            if !isPending, !beside.contains(.addsChangeBesideFetch), let change, session.pending.contains(change) {
                seen.insert(.addsChangeAfterFetch)
            }
            return seen
        }
    }

    /// Waits until `value` is as expected, then checks that it stays so.
    private func settles<Value: Equatable & Sendable>(_ comment: Comment, _ expected: Value, _ value: @Sendable () async -> Value) async {
        for _ in 0..<400 {
            if await value() == expected { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        await settle()
        let last = await value()
        #expect(last == expected, comment)
    }
}

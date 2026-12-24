import Foundation
import Testing
@testable import SlidePilotCore

/// The status is true in every state (ADR 0025, "Status", #445): "Up to date" only when the last
/// fetch succeeded, nothing waits to be sent and the transport's attempts work; a failure that
/// lasts reads as Retrying…, a record that keeps failing as a note of its document.
@Suite
struct SyncEngineStatusTests {
    let cloud = FakeCloud()
    let clock = SyncTestClock()

    private func syncedDevice() async -> SyncDevice {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        await device.createEntry { $0.setNote("one") }
        await device.sync()
        return device
    }

    private func linkName(of device: SyncDevice) async throws -> String {
        let id = try #require(await device.entry()?.id)
        return try #require(await device.engine.links().first { $0.value == id }?.key)
    }

    // MARK: - Launch

    @Test func launchShowsSyncingUntilTheFirstStatus() async {
        let device = await syncedDevice()
        await device.transport.setReportsStatusOnStart(false)
        await device.restart()
        #expect(await device.engine.status.state == .syncing, "Never a pause before the account is known")
        #expect(SyncSettingsStatus(await device.engine.status).message == .syncing)

        await device.transport.reportStatus()
        await device.fetch()
        #expect(await device.engine.status.state == .upToDate)
    }

    @Test func launchWithoutAnAnswerBecomesRetrying() async {
        let device = await syncedDevice()
        await device.transport.setReportsStatusOnStart(false)
        await device.restart()
        await device.transport.deliver(.health(.notResponding))
        #expect(await device.engine.status.state == .notResponding)
        #expect(SyncSettingsStatus(await device.engine.status).message == .retrying)
    }

    // MARK: - Health

    @Test func aRetryingTransportIsNeverUpToDate() async {
        let device = await syncedDevice()
        #expect(await device.engine.status.state == .upToDate)
        await device.transport.deliver(.health(.retrying))
        #expect(await device.engine.status.state == .syncing)
        await device.transport.deliver(.health(.notResponding))
        #expect(await device.engine.status.state == .notResponding)
        await device.transport.deliver(.health(.fine))
        #expect(await device.engine.status.state == .upToDate)
    }

    @Test func notRespondingKeepsSending() async throws {
        let device = await syncedDevice()
        await device.transport.deliver(.health(.notResponding))
        let before = await cloud.records().values.first?.payload
        await device.setNote("two")
        await device.send()
        #expect(await device.transport.pending.isEmpty)
        #expect(await cloud.records().values.first?.payload != before, "Retrying… is no pause: the change goes out")
    }

    @Test(arguments: [SyncPauseReason.signedOut, .accountNeedsConfirmation, .restricted])
    func checksThatFailAfterAnAccountPauseReadAsRetrying(_ reason: SyncPauseReason) async {
        let device = await syncedDevice()
        await device.setStatus(.paused(reason, accountID: nil))
        #expect(await device.engine.status.state == .paused(reason))
        await device.transport.deliver(.health(.notResponding))
        #expect(await device.engine.status.state == .notResponding)
    }

    @Test(arguments: [SyncPauseReason.noNetwork, .storageFull])
    func aMoreSpecificPauseWinsOverRetrying(_ reason: SyncPauseReason) async {
        let device = await syncedDevice()
        await device.transport.deliver(.health(.notResponding))
        await device.setStatus(.paused(reason, accountID: "A"))
        #expect(await device.engine.status.state == .paused(reason))
    }

    // MARK: - Records that keep failing

    @Test func aRecordThatKeepsFailingIsANoteNotSyncingForever() async throws {
        let device = await syncedDevice()
        await device.setNote("two")
        #expect(await device.engine.status.state == .syncing)
        let name = try await linkName(of: device)
        let id = try #require(await device.entry()?.id)

        await device.transport.deliver(.recordsFailing([name], accountID: "A"))
        let status = await device.engine.status
        #expect(status.state == .upToDate, "One document alone does not make the account read Syncing…")
        #expect(status.exceptions[id] == .notUploadedYet)
        #expect(SyncSettingsStatus(status).notSynced == .documents(1))
        #expect(SyncEntryNote(.notUploadedYet, isPDFFound: true) == .notUploadedYet)

        await device.send()
        await device.transport.deliver(.recordsFailing([], accountID: "A"))
        #expect(await device.engine.status.exceptions[id] == nil)
        #expect(await device.engine.status.state == .upToDate)
    }

    @Test func failingRecordsOfAnotherAccountDoNotCount() async throws {
        let device = await syncedDevice()
        await device.setNote("two")
        let name = try await linkName(of: device)
        await device.transport.deliver(.recordsFailing([name], accountID: "B"))
        #expect(await device.engine.status.state == .syncing)
        #expect(await device.engine.status.exceptions.isEmpty)
    }

    @Test func aDeletionThatKeepsFailingCountsForTheAccount() async throws {
        let device = await syncedDevice()
        let name = try await linkName(of: device)
        let id = try #require(await device.entry()?.id)
        await device.companions.delete(id)
        await device.settle()
        await device.transport.deliver(.recordsFailing([name], accountID: "A"))
        #expect(await device.engine.status.state == .notResponding)
    }

    // MARK: - Held deletions

    @Test func aDeletionHeldByALaterVersionHasALineWithItsRemedy() async throws {
        let device = await syncedDevice()
        let name = try await linkName(of: device)
        let later = Data(#"{"formatVersion": 99, "future": true}"#.utf8)
        _ = await cloud.put(name, payload: later, account: "A")
        await device.fetch()
        let id = try #require(await device.entry()?.id)
        await device.companions.delete(id)
        await device.settle()
        await device.send()

        let status = await device.engine.status
        #expect(status.heldDeletions == [.recordOfLaterVersion: 1])
        #expect(status.heldEntryCount == 0, "A deletion is no document")
        let settings = SyncSettingsStatus(status)
        #expect(settings.heldDeletions == [.init(hold: .recordOfLaterVersion, count: 1)])
        #expect(settings.notSynced == nil)
        #expect(await cloud.records()[name]?.payload == later, "Never overwritten")
    }
}

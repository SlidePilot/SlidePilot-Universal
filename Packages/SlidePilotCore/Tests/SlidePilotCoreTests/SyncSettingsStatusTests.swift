import Testing
@testable import SlidePilotCore

/// The iCloud section in Settings (SYNC-03): every engine state maps to one text.
@Suite
struct SyncSettingsStatusTests {
    private func status(
        _ state: SyncStatus.State, otherAccount: Int = 0, held: Int = 0, waiting: Int = 0
    ) -> SyncStatus {
        SyncStatus(state: state, otherAccountEntryCount: otherAccount, heldEntryCount: held, waitingEntryCount: waiting)
    }

    @Test(arguments: [
        (SyncStatus.State.upToDate, SyncSettingsStatus.Message.upToDate),
        (.syncing, .syncing),
        (.paused(.switchedOff), .syncing),
        (.paused(.signedOut), .paused(.signedOut)),
        (.paused(.iCloudOff), .paused(.iCloudOff)),
        (.paused(.noNetwork), .paused(.noNetwork)),
        (.paused(.storageFull), .paused(.storageFull)),
        (.paused(.removedFromICloud), .paused(.removedFromICloud)),
        (.paused(.needsNewerVersion), .paused(.needsNewerVersion)),
        (.paused(.unavailable), .paused(.other)),
    ])
    func everyStateHasOneMessage(state: SyncStatus.State, message: SyncSettingsStatus.Message) {
        #expect(SyncSettingsStatus(status(state)).message == message)
    }

    @Test func noStatusYetReadsAsSyncing() {
        let shown = SyncSettingsStatus(nil)
        #expect(shown.message == .syncing)
        #expect(shown.notSynced == nil)
        #expect(!shown.offersTurnOnAgain)
    }

    @Test func onlyRemovedFromICloudOffersTurnOnAgain() {
        #expect(SyncSettingsStatus(status(.paused(.removedFromICloud))).offersTurnOnAgain)
        for state in [SyncStatus.State.upToDate, .syncing, .paused(.signedOut), .paused(.noNetwork), .paused(.unavailable)] {
            #expect(!SyncSettingsStatus(status(state)).offersTurnOnAgain)
        }
    }

    @Test func notSyncedLineOnlyAboveZero() {
        #expect(SyncSettingsStatus(status(.upToDate)).notSynced == nil)
        #expect(SyncSettingsStatus(status(.upToDate, otherAccount: 3)).notSynced == .otherAccount(3))
        #expect(SyncSettingsStatus(status(.upToDate, waiting: 1)).notSynced == .documents(1))
        #expect(SyncSettingsStatus(status(.upToDate, held: 2)).notSynced == .documents(2))
        #expect(SyncSettingsStatus(status(.syncing, otherAccount: 1, held: 1, waiting: 1)).notSynced == .documents(3))
    }

    @Test func availability() {
        #expect(SyncSettingsAvailability(hasEngine: true, transportSyncs: true, isFreeDownload: false) == .available)
        #expect(SyncSettingsAvailability(hasEngine: true, transportSyncs: true, isFreeDownload: true) == .available)
        #expect(SyncSettingsAvailability(hasEngine: true, transportSyncs: false, isFreeDownload: true) == .notInFreeDownload)
        #expect(SyncSettingsAvailability(hasEngine: false, transportSyncs: false, isFreeDownload: true) == .notInFreeDownload)
        #expect(SyncSettingsAvailability(hasEngine: true, transportSyncs: false, isFreeDownload: false) == .notInThisBuild)
        #expect(SyncSettingsAvailability(hasEngine: false, transportSyncs: true, isFreeDownload: false) == .notInThisBuild)
    }
}

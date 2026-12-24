import Foundation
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
        (.notResponding, .retrying),
        (.paused(.switchedOff), .syncing),
        (.paused(.signedOut), .paused(.signedOut)),
        (.paused(.restricted), .paused(.restricted)),
        (.paused(.accountNeedsConfirmation), .paused(.accountNeedsConfirmation)),
        (.paused(.noNetwork), .paused(.noNetwork)),
        (.paused(.storageFull), .paused(.storageFull)),
        (.paused(.removedFromICloud), .paused(.removedFromICloud)),
        (.paused(.needsNewerVersion), .paused(.needsNewerVersion)),
        (.paused(.unavailable), .paused(.unavailable)),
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

    private func status(_ state: SyncStatus.State, exceptions: [SyncEntryException], canTakeOver: Bool = true) -> SyncStatus {
        var engine = status(state)
        engine.exceptions = Dictionary(uniqueKeysWithValues: exceptions.map { (UUID(), $0) })
        engine.canTakeOver = canTakeOver
        return engine
    }

    @Test func notSyncedLineOnlyAboveZero() {
        #expect(SyncSettingsStatus(status(.upToDate)).notSynced == nil)
        #expect(SyncSettingsStatus(status(.upToDate, exceptions: [.waitingForAnswer])).notSynced == .documents(1))
        #expect(SyncSettingsStatus(status(.upToDate, exceptions: [.damagedRecord, .notesNotJoined(page: 2)])).notSynced == .documents(2))
        let otherAccount = [SyncEntryException.otherAccountCannotSync(.laterAppVersion), .otherAccountCannotSync(.unsupportedData)]
        #expect(SyncSettingsStatus(status(.upToDate, exceptions: otherAccount)).notSynced == .otherAccount(2))
        #expect(SyncSettingsStatus(status(.syncing, exceptions: otherAccount + [.recordOfLaterVersion])).notSynced == .documents(3))
    }

    /// The line with Sync with This Account counts what the once-question counts (SYNC-08); a
    /// document of another account that cannot be taken is among the documents not synced.
    @Test func documentsThatCanBeTakenOverHaveTheirOwnLine() {
        let takeable = SyncStatus(state: .upToDate, otherAccountEntryCount: 2, heldEntryCount: 0, waitingEntryCount: 0)
        var engine = takeable
        engine.exceptions = [UUID(): .otherAccount, UUID(): .otherAccount]
        engine.canTakeOver = true
        #expect(SyncSettingsStatus(engine).takeOver == .init(count: 2))
        #expect(SyncSettingsStatus(engine).notSynced == nil)

        engine.exceptions[UUID()] = .otherAccountCannotSync(.laterAppVersion)
        engine.exceptions[UUID()] = .waitingForAnswer
        #expect(SyncSettingsStatus(engine).takeOver == .init(count: 2))
        #expect(SyncSettingsStatus(engine).notSynced == .documents(2))

        // Before this account can take them: no line, no action, no note; the others still count.
        engine.canTakeOver = false
        #expect(SyncSettingsStatus(engine).takeOver == nil)
        #expect(SyncSettingsStatus(engine).notSynced == .documents(2))
        #expect(engine.shownExceptions.count == 2)
    }

    /// Every reason the engine can report (SYNC-08). A new case fails to compile in
    /// `SyncEntryNote` and must be added here.
    static let everyException: [SyncEntryException] = [
        .otherAccount, .waitingForAnswer, .recordOfLaterVersion, .damagedRecord,
        .notesNotJoined(page: 0), .notesNotJoined(page: nil), .notEncodable, .notUploadedYet,
    ] + SyncEntryBlock.allCases.flatMap { [SyncEntryException.otherAccountCannotSync($0), .cannotSync($0)] }

    /// The guard of the rule: every entry the iCloud section counts has a note in Stored Document
    /// Data, wherever its PDF is, and the section counts each exactly once.
    @Test func everyCountedEntryHasANote() {
        for exception in Self.everyException {
            for isPDFFound in [true, false] {
                let note = SyncEntryNote(exception, isPDFFound: isPDFFound)
                #expect(note.line == exception.line)
                // The takeover's action belongs to its line; Sync as New Copy to the damaged record.
                #expect((note.remedy == .takeOver) == (note.line == .takeOver))
                #expect((note.remedy == .syncAsNewCopy) == (note == .damagedRecord))
                // The two that heal by themselves (#445) offer no action: their text says what happens.
                if note == .notEncodable || note == .notUploadedYet { #expect(note.remedy == nil) }
            }
        }
        let shown = SyncSettingsStatus(status(.upToDate, exceptions: Self.everyException))
        let notSynced = switch shown.notSynced {
        case .otherAccount(let count)?, .documents(let count)?: count
        case nil: 0
        }
        #expect((shown.takeOver?.count ?? 0) + notSynced == Self.everyException.count)
    }

    /// Where an update or the PDF helps, the note says so; the two waiting notes differ only by
    /// the PDF.
    @Test func notesNameWhatHelps() {
        #expect(SyncEntryNote(.recordOfLaterVersion, isPDFFound: true) == .needsUpdate)
        #expect(SyncEntryNote(.cannotSync(.laterAppVersion), isPDFFound: true) == .needsUpdate)
        #expect(SyncEntryNote(.otherAccountCannotSync(.laterAppVersion), isPDFFound: true) == .otherAccountNeedsUpdate)
        #expect(SyncEntryNote(.waitingForAnswer, isPDFFound: true) == .waitingForAnswer)
        #expect(SyncEntryNote(.waitingForAnswer, isPDFFound: false) == .waitingForAnswerPDFNotFound)
        #expect(SyncEntryNote(.otherAccount, isPDFFound: false) == .otherAccount)
    }

    /// While paused, no entry reports a reason, so no count line shows: the status row says why.
    @Test func pausedShowsNoCountLine() {
        var engine = status(.paused(.noNetwork))
        engine.otherAccountEntryCount = 2
        engine.heldEntryCount = 1
        #expect(SyncSettingsStatus(engine).notSynced == nil)
        #expect(SyncSettingsStatus(engine).takeOver == nil)
    }

    @Test func availability() {
        #expect(SyncSettingsAvailability(hasEngine: true, transportSyncs: true, isFreeDownload: false) == .available)
        #expect(SyncSettingsAvailability(hasEngine: true, transportSyncs: true, isFreeDownload: true) == .available)
        #expect(SyncSettingsAvailability(hasEngine: true, transportSyncs: false, isFreeDownload: true) == .notInFreeDownload)
        #expect(SyncSettingsAvailability(hasEngine: false, transportSyncs: false, isFreeDownload: true) == .notInFreeDownload)
        #expect(SyncSettingsAvailability(hasEngine: true, transportSyncs: false, isFreeDownload: false) == .notInThisBuild)
        #expect(SyncSettingsAvailability(hasEngine: false, transportSyncs: true, isFreeDownload: false) == .couldNotStart)
    }

    /// Every state of the engine reaches the status row, and Retrying… is no pause (#445).
    @Test func everyEngineStateHasAMessage() {
        let reasons: [SyncPauseReason] = [
            .switchedOff, .signedOut, .accountNeedsConfirmation, .restricted, .noNetwork, .storageFull, .unavailable,
            .needsNewerVersion, .removedFromICloud,
        ]
        let states: [SyncStatus.State] = [.upToDate, .syncing, .notResponding] + reasons.map { .paused($0) }
        let messages = states.map { SyncSettingsStatus(status($0)).message }
        #expect(messages.contains(.retrying))
        #expect(!messages.contains(.paused(.unavailable)) || states.contains(.paused(.unavailable)))
        #expect(SyncSettingsStatus(status(.notResponding)).message != .upToDate)
    }

    @Test func heldDeletionsAreOneLineEachApartFromTheDocuments() {
        var engine = status(.upToDate)
        engine.heldDeletions = [.notesNotJoined: 2, .recordOfLaterVersion: 1, .damagedRecord: 0]
        let shown = SyncSettingsStatus(engine)
        #expect(shown.heldDeletions == [.init(hold: .recordOfLaterVersion, count: 1), .init(hold: .notesNotJoined, count: 2)])
        #expect(shown.notSynced == nil)
    }

    @Test func aBuildThatWouldSyncButHasNoEngineCouldNotStart() {
        #expect(SyncSettingsAvailability(hasEngine: false, transportSyncs: true, isFreeDownload: false) == .couldNotStart)
        #expect(SyncSettingsAvailability(hasEngine: false, transportSyncs: false, isFreeDownload: false) == .notInThisBuild)
        #expect(SyncSettingsAvailability(hasEngine: false, transportSyncs: false, isFreeDownload: true) == .notInFreeDownload)
        #expect(SyncSettingsAvailability(hasEngine: true, transportSyncs: true, isFreeDownload: false) == .available)
    }
}

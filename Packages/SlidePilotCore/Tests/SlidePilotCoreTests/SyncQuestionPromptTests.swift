import Foundation
import Testing
@testable import SlidePilotCore

/// The question alert of SYNC-04 and the deletion text of SET-07.
struct SyncQuestionPromptTests {
    private let entry = UUID()
    private let otherEntry = UUID()

    private func question(_ entryID: UUID, record: String = "record-a", joins: Bool = true) -> SyncJoinQuestion {
        SyncJoinQuestion(entryID: entryID, recordName: record, fileName: "Optics.pdf", joinsData: joins)
    }

    @Test func asksOnlyInTheWindowOfTheEntry() {
        let prompt = SyncQuestionPrompt()
        let questions = [question(otherEntry, record: "record-b"), question(entry)]
        #expect(prompt.question(forEntry: entry, in: questions) == question(entry))
        #expect(prompt.question(forEntry: otherEntry, in: questions) == question(otherEntry, record: "record-b"))
        #expect(prompt.question(forEntry: UUID(), in: questions) == nil)
        // A document whose entry is not open yet asks nothing.
        #expect(prompt.question(forEntry: nil, in: questions) == nil)
    }

    @Test func aWithdrawnQuestionIsNotAsked() {
        let prompt = SyncQuestionPrompt()
        #expect(prompt.question(forEntry: entry, in: [question(entry)]) != nil)
        #expect(prompt.question(forEntry: entry, in: []) == nil)
    }

    @Test func anAnsweredQuestionStaysHiddenUntilTheEngineDropsIt() {
        var prompt = SyncQuestionPrompt()
        let asked = question(entry)
        prompt.willAnswer(asked)
        // The engine still publishes it while the answer is on its way.
        #expect(prompt.question(forEntry: entry, in: [asked]) == nil)
        prompt.answerFinished(asked, isStillOpen: false)
        #expect(prompt.question(forEntry: entry, in: [asked]) == nil)
        prompt.questionsChanged([])
        #expect(prompt.answering.isEmpty)
        // A later question about the same entry and record is asked again.
        #expect(prompt.question(forEntry: entry, in: [asked]) == asked)
    }

    @Test func anAnswerThatDidNotApplyAsksAgain() {
        var prompt = SyncQuestionPrompt()
        let asked = question(entry)
        prompt.willAnswer(asked)
        prompt.answerFinished(asked, isStillOpen: true)
        #expect(prompt.question(forEntry: entry, in: [asked]) == asked)
    }

    @Test func anAnswerToAnOutdatedVersionAsksTheCurrentOne() {
        var prompt = SyncQuestionPrompt()
        let asked = question(entry, joins: false)
        // The other side got notes meanwhile; the engine refused the answer to the old version.
        let current = question(entry, joins: true)
        prompt.willAnswer(asked)
        prompt.questionsChanged([current])
        let isStillOpen = SyncQuestionPrompt.isStillOpen(asked, in: [current])
        #expect(isStillOpen)
        prompt.answerFinished(asked, isStillOpen: isStillOpen)
        #expect(prompt.question(forEntry: entry, in: [current]) == current)
        #expect(!SyncQuestionPrompt.isStillOpen(asked, in: [question(entry, record: "record-b")]))
    }

    @Test func anotherRecordForTheSameEntryIsAskedAfterAnAnswer() {
        var prompt = SyncQuestionPrompt()
        let first = question(entry, record: "record-a")
        let second = question(entry, record: "record-b")
        prompt.willAnswer(first)
        prompt.questionsChanged([second])
        #expect(prompt.question(forEntry: entry, in: [second]) == second)
    }

    @Test func dismissingKeepsTheDataSeparate() {
        #expect(SyncQuestionAnswer.dismissal == .keepSeparate)
        #expect(!SyncQuestionAnswer.dismissal.usesSyncedData)
        #expect(SyncQuestionAnswer.useTogether.usesSyncedData)
    }

    @Test(arguments: [
        (false, nil as SyncStatus.State?, StoredDataDeletionReach.thisDevice),
        (false, .upToDate, .thisDevice),
        (true, nil, .allDevices),
        (true, .upToDate, .allDevices),
        (true, .syncing, .allDevices),
        // A paused sync sends the deletion mark once it resumes.
        (true, .paused(.noNetwork), .allDevices),
        (true, .paused(.signedOut), .allDevices),
        // A build that cannot sync never sends one.
        (true, .paused(.unavailable), .thisDevice),
    ])
    func deletionReach(isActive: Bool, state: SyncStatus.State?, expected: StoredDataDeletionReach) {
        let id = UUID()
        let status = state.map {
            var status = SyncStatus(state: $0)
            status.markedOnDeletionEntryIDs = [id]
            return status
        }
        #expect(StoredDataDeletionReach(syncIsActive: isActive, status: status, deleting: [id]) == expected)
    }

    /// Entries of another account are deleted on this device only (SET-07), and the text says so.
    @Test func entriesOfAnotherAccountAreDeletedOnThisDeviceOnly() {
        let (mine, other) = (UUID(), UUID())
        var status = SyncStatus(state: .upToDate)
        status.otherAccountEntryIDs = [other]
        status.markedOnDeletionEntryIDs = [mine]
        #expect(StoredDataDeletionReach(syncIsActive: true, status: status, deleting: [mine]) == .allDevices)
        #expect(StoredDataDeletionReach(syncIsActive: true, status: status, deleting: [other]) == .otherAccount)
        #expect(StoredDataDeletionReach(syncIsActive: true, status: status, deleting: [mine, other]) == .partlyOtherAccount)
        #expect(StoredDataDeletionReach(syncIsActive: false, status: status, deleting: [other]) == .thisDevice)
    }

    /// The reach follows the links (C2): an entry without a record in iCloud is deleted on this
    /// device only, also with sync on.
    @Test func entriesWithoutARecordAreDeletedOnThisDeviceOnly() {
        let (linked, unlinked, other) = (UUID(), UUID(), UUID())
        var status = SyncStatus(state: .upToDate)
        status.markedOnDeletionEntryIDs = [linked]
        status.otherAccountEntryIDs = [other]
        #expect(StoredDataDeletionReach(syncIsActive: true, status: status, deleting: [unlinked]) == .thisDevice)
        #expect(StoredDataDeletionReach(syncIsActive: true, status: status, deleting: [unlinked, linked]) == .allDevices)
        #expect(StoredDataDeletionReach(syncIsActive: true, status: status, deleting: [unlinked, other]) == .otherAccount)
        status.state = .paused(.signedOut)
        #expect(StoredDataDeletionReach(syncIsActive: true, status: status, deleting: [linked]) == .allDevices)
    }
}

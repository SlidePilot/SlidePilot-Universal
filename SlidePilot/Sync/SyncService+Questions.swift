import Foundation
import SlidePilotCore

extension SyncService {
    /// Gives the user's answer to a question (SYNC-04) to the engine. Returns whether the
    /// question is still open afterwards, which happens only when the answer did not apply
    /// (`SyncQuestionPrompt.isStillOpen`).
    /// The result for the document arrives through the usual synced change.
    func answer(_ question: SyncJoinQuestion, with answer: SyncQuestionAnswer) async -> Bool {
        guard let engine else { return false }
        await ready()
        await engine.answer(question, use: answer.usesSyncedData)
        return SyncQuestionPrompt.isStillOpen(question, in: await engine.questions)
    }

    /// Where deleting the stored data of `ids` now takes effect (SET-07, ADR 0025, Deleting).
    func deletionReach(for ids: Set<UUID>) -> StoredDataDeletionReach {
        StoredDataDeletionReach(syncIsActive: reachesOtherDevices, status: status, deleting: ids)
    }
}

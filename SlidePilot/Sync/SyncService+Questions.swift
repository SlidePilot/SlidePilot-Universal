import Foundation
import SlidePilotCore

extension SyncService {
    /// Gives the user's answer to a question (SYNC-04) to the engine. Returns whether the
    /// question is still open afterwards, which happens only when the answer did not apply.
    /// The result for the document arrives through the usual synced change.
    func answer(_ question: SyncJoinQuestion, with answer: SyncQuestionAnswer) async -> Bool {
        guard let engine else { return false }
        await ready()
        await engine.answer(question, use: answer.usesSyncedData)
        return await engine.questions.contains(question)
    }

    /// Where deleting stored data now takes effect (SET-07, ADR 0025, Deleting).
    var deletionReach: StoredDataDeletionReach {
        StoredDataDeletionReach(syncIsActive: isActive, status: status)
    }
}

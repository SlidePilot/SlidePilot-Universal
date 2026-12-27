import Foundation
import Observation
import SlidePilotCore

/// The once-question about documents of another iCloud account (SYNC-08), for the account it
/// was asked in.
struct SyncAccountQuestion: Equatable {
    let count: Int
    let accountID: String
}

/// The windows that can show the once-question (SYNC-08): only one shows it, the one that
/// registered first; when it goes away, the next one takes over. On the Mac that is the next
/// window that opens, on iPad and iPhone the document browser or the open document.
@MainActor
@Observable
final class AccountQuestionHosts {
    private var hosts: [UUID] = []
    /// The question being answered: not shown again while the engine works on the answer.
    var answering: SyncAccountQuestion?

    func register(_ id: UUID) {
        if !hosts.contains(id) { hosts.append(id) }
    }

    func unregister(_ id: UUID) {
        hosts.removeAll { $0 == id }
    }

    func shows(_ id: UUID) -> Bool { hosts.first == id }
}

extension SyncService {
    /// The question to ask now, `nil` when none is due (the engine decides when, SYNC-08).
    var accountQuestion: SyncAccountQuestion? {
        guard let status, let accountID = status.accountID, status.otherAccountQuestionCount > 0 else { return nil }
        let question = SyncAccountQuestion(count: status.otherAccountQuestionCount, accountID: accountID)
        return question == accountQuestionHosts.answering ? nil : question
    }

    /// The question for the window `host` to show: only in the first one that can ask, and never
    /// during the talk of any window (`PresentationSession.mayAskQuestions`).
    func accountQuestion(for host: UUID, sessions: SessionRegistry?) -> SyncAccountQuestion? {
        guard accountQuestionHosts.shows(host), sessions?.sessions.allSatisfy(\.mayAskQuestions) != false else { return nil }
        return accountQuestion
    }

    /// Sync with This Account takes every document the question counted; Not Now is stored for
    /// that account, which never asks again. Both do nothing if another account is current now.
    func answer(_ question: SyncAccountQuestion, takesOver: Bool) {
        guard let engine else { return }
        accountQuestionHosts.answering = question
        Task {
            if takesOver {
                await engine.takeOverOtherAccountEntries(into: question.accountID)
            } else {
                await engine.declineOtherAccountEntries(in: question.accountID)
            }
            // The engine published its new status before it returned.
            accountQuestionHosts.answering = nil
        }
    }

    /// Entries of another account that Sync with This Account can take now (Stored Document
    /// Data, the iCloud section); empty while it cannot.
    var takeableEntryIDs: Set<UUID> { status?.takeableEntryIDs ?? [] }

    /// Whether the action works now (sync on, the account fetched since it could run).
    var canTakeOverEntries: Bool { status?.canTakeOver == true }

    /// Takes the given entries of another account into the current one, or all it can take.
    func takeOverEntries(_ ids: Set<UUID>? = nil) {
        guard let engine, let accountID = status?.accountID else { return }
        Task { await engine.takeOverOtherAccountEntries(ids ?? takeableEntryIDs, into: accountID) }
    }

    /// Entries whose damaged record Sync as New Copy can give up now (SYNC-08); empty while it
    /// cannot.
    var newCopyEntryIDs: Set<UUID> { status?.newCopyEntryIDs ?? [] }

    /// Uploads the given entries as new copies; their damaged records stay as they are.
    func syncAsNewCopy(_ ids: Set<UUID>) {
        guard let engine, let accountID = status?.accountID else { return }
        Task { await engine.syncAsNewCopy(ids, in: accountID) }
    }

    /// The note on the entry's row in Stored Document Data (SYNC-08), if it does not sync like
    /// the rest; `nil` for every entry while sync is off or paused as a whole.
    func note(for item: StoredDataItem) -> SyncEntryNote? {
        status?.shownExceptions[item.id].map { SyncEntryNote($0, isPDFFound: item.isPDFFound) }
    }
}

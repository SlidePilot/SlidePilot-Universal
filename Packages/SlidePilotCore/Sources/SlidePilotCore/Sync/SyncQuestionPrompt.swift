import Foundation

/// Which of the engine's questions (SYNC-04) a document window asks now, kept by that window.
///
/// The engine asks only about entries that an open document holds, at most one question per
/// entry, so the window of the document that holds `entryID` is the one place to ask it. A
/// question the engine no longer publishes (answered on another device, the document closed,
/// sync turned off) is not asked, and an alert showing it closes. After the user answered, the
/// question stays hidden until the engine has taken the answer, so the alert does not come back
/// while the answer is on its way.
public struct SyncQuestionPrompt: Sendable, Equatable {
    /// Questions answered here whose answer the engine has not published yet.
    public private(set) var answering: Set<SyncJoinQuestion.ID> = []

    public init() {}

    /// The question to ask in the window of the document that holds `entryID`, if any.
    public func question(forEntry entryID: UUID?, in questions: [SyncJoinQuestion]) -> SyncJoinQuestion? {
        guard let entryID else { return nil }
        return questions.first { $0.entryID == entryID && !answering.contains($0.id) }
    }

    /// The user chose; the answer goes to the engine.
    public mutating func willAnswer(_ question: SyncJoinQuestion) {
        answering.insert(question.id)
    }

    /// The engine published its open questions: an answered one that is gone is done.
    public mutating func questionsChanged(_ questions: [SyncJoinQuestion]) {
        answering.formIntersection(questions.map(\.id))
    }

    /// Whether `question` is still open among the engine's `questions` after an answer. By its
    /// ID: the engine may have changed the question's file name or `joinsData` meanwhile and
    /// then refused the outdated answer; the current version is to be asked.
    public static func isStillOpen(_ question: SyncJoinQuestion, in questions: [SyncJoinQuestion]) -> Bool {
        questions.contains { $0.id == question.id }
    }

    /// The engine returned from the answer. If the question is still open there (the answer
    /// did not apply, for example because the account changed meanwhile), it is asked again.
    public mutating func answerFinished(_ question: SyncJoinQuestion, isStillOpen: Bool) {
        if isStillOpen {
            answering.remove(question.id)
        }
    }
}

/// The two answers to a question (SYNC-04). The engine knows no "not now": a question stays
/// open until it gets one of these, so dismissing the alert (Escape, the cancel button) is
/// Keep Separate, like the declined offer of NOTES-12.
public enum SyncQuestionAnswer: Sendable, Equatable {
    case useTogether
    case keepSeparate

    /// What closing the alert without choosing means.
    public static let dismissal = SyncQuestionAnswer.keepSeparate

    /// The value for `SyncEngine.answer(_:use:)`.
    public var usesSyncedData: Bool { self == .useTogether }
}

/// Where deleting stored data (SET-07) takes effect, for the text of its confirmation. One rule:
/// the reach follows the entries' links (`SyncStatus.markedOnDeletionEntryIDs`).
public enum StoredDataDeletionReach: Sendable, Equatable {
    /// Only this device: without sync, with the switch off (the record stays in iCloud, ADR 0025,
    /// Deleting, rule 6), in a build that cannot sync, or for entries that have no record in
    /// iCloud (no link in any account).
    case thisDevice
    /// A deletion mark removes what was synced on the user's other devices too; changes another
    /// device had not synced stay there (rules 1 and 3). While sync is paused for another
    /// reason, or no account is signed in, the mark waits for its account and goes up then, so
    /// the text is the same.
    case allDevices
    /// Every deleted entry belongs to another iCloud account: deleted on this device only, and
    /// what that account holds stays as it is (no mark waits for it to sign in here).
    case otherAccount
    /// Some entries belong to the current account (`allDevices`), others to another one
    /// (`otherAccount`).
    case partlyOtherAccount

    /// - Parameters:
    ///   - syncIsActive: the app runs a sync engine, the user's iCloud sync switch is on and the
    ///     build can sync (`SyncService.reachesOtherDevices`); the engine sends a deletion mark
    ///     exactly then.
    ///   - status: the engine's latest status, `nil` before its first (then a mark may go up for
    ///     any of them, so the text says so).
    ///   - ids: the entries to delete; those of another account never get a mark.
    public init(syncIsActive: Bool, status: SyncStatus?, deleting ids: Set<UUID> = []) {
        // A build without iCloud never sends anything.
        guard syncIsActive, let status, status.state != .paused(.unavailable) else {
            self = syncIsActive && status == nil ? .allDevices : .thisDevice
            return
        }
        let others = ids.intersection(status.otherAccountEntryIDs)
        let marked = ids.intersection(status.markedOnDeletionEntryIDs).subtracting(others)
        switch (marked.isEmpty, others.isEmpty) {
        case (true, true): self = .thisDevice
        case (true, false): self = .otherAccount
        case (false, true): self = .allDevices
        case (false, false): self = .partlyOtherAccount
        }
    }
}

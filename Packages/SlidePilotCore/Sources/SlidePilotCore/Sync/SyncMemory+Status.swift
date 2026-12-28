import Foundation

/// What the user sees of sync (SYNC-03, SYNC-04, SYNC-08), from the engine's memory alone.
extension SyncMemory {
    func currentStatus() -> SyncStatus {
        let state: SyncStatus.State
        let isNotResponding = transportHealth == .notResponding
        if !isEnabled {
            state = .paused(.switchedOff)
        } else if let transportStatus {
            switch transportStatus {
            case .paused(let reason, _):
                switch reason {
                // Known before attempts that fail now, so no longer the cause: while there is no
                // network, the transport reports no other failure.
                case .signedOut, .accountNeedsConfirmation, .restricted, .switchedOff, .noNetwork:
                    state = isNotResponding ? .notResponding : .paused(reason)
                case .storageFull, .unavailable, .needsNewerVersion, .removedFromICloud:
                    state = .paused(reason)
                }
            case .available(let id):
                let links = accounts[id]?.links.byName ?? [:]
                // A record held back waits for something else than a send; one not downloaded
                // waits to be fetched again.
                let waitsToSend = links.contains { name, link in
                    let reason = held[SyncLinkRef(account: id, name: name)]
                    return reason == .notDownloaded
                        || (link.due != nil && link.due != .expiryCheck && reason == nil)
                }
                // A record whose save keeps failing is retried; once that has gone on for a while
                // (`recordsFailing`) the account shows that iCloud does not take it, as for any
                // other failure. Never a note on its entry: nothing for the user to do there.
                let recordsFail = !(failingRecords[id] ?? []).isEmpty
                if accounts[id]?.isFromLaterVersion != false || hasLaterVersionState {
                    state = .paused(.needsNewerVersion)
                } else if accounts[id]?.isRemovedFromICloud == true {
                    state = .paused(.removedFromICloud)
                } else if isNotResponding || recordsFail {
                    state = .notResponding
                } else if decidingAccount() == nil || waitsToSend || hasUnstoredState || !unreadPDFs.isEmpty
                    || transportHealth == .retrying {
                    state = .syncing
                } else {
                    state = .upToDate
                }
            }
        } else {
            // The launch: until the first account status, unless the check does not answer.
            state = isNotResponding ? .notResponding : .syncing
        }
        var otherAccountEntries: [UUID] = []
        var takeableEntries: Set<UUID> = []
        if let current = currentAccountID {
            for ref in otherAccountRefs(than: current) {
                guard let id = link(ref)?.entryID else { continue }
                otherAccountEntries.append(id)
                if isTakeable(id) { takeableEntries.insert(id) }
            }
            for id in releasedEntries(otherThan: current) {
                otherAccountEntries.append(id)
                if isTakeable(id) { takeableEntries.insert(id) }
            }
        }
        let waitingEntries = waiting.filter { id, waits in
            waits.hasContent && mayDecide(id, in: currentAccountID)
        }.keys
        // Every entry that does not sync like the rest, with its reason (SYNC-08): the iCloud
        // section counts these, Stored Document Data shows a note for each (`SyncEntryNote`).
        var exceptions: [UUID: SyncEntryException] = [:]
        if isActive, let current = currentAccountID {
            for id in waitingEntries { exceptions[id] = .waitingForAnswer }
            for (ref, reason) in held {
                guard let id = link(ref)?.entryID else { continue }
                exceptions[id] = reason.exception(inCurrentAccount: ref.account == current)
            }
            for id in otherAccountEntries where exceptions[id] == nil { exceptions[id] = .otherAccount }
        }
        // Deletions whose entry is gone and that wait: the user was told they reach the other
        // devices, so the iCloud section says that they have not yet, and why.
        var heldDeletions: [SyncDeletionHold: Int] = [:]
        if isActive, let current = currentAccountID {
            for (ref, reason) in held where ref.account == current {
                guard let link = link(ref), link.entryID == nil, link.due == .deletionMark, let hold = reason.deletionHold else { continue }
                heldDeletions[hold, default: 0] += 1
            }
        }
        // Entries whose deletion sends a deletion mark (SET-07): linked to a record that iCloud
        // may hold, in the current account, or in any while no account is signed in (the mark
        // waits for its account, `entryDeleted`).
        var markedOnDeletion: Set<UUID> = []
        for accountID in currentAccountID.map({ [$0] }) ?? accounts.keys.sorted() {
            for ref in refs(inAccount: accountID) {
                guard let link = link(ref), let id = link.entryID, link.mayBeInICloud else { continue }
                markedOnDeletion.insert(id)
            }
        }
        let deciding = decidingAccount()
        var newCopyEntries: Set<UUID> = []
        if let deciding {
            for ref in held.keys where ref.account == deciding {
                if let id = newCopyEntry(of: ref) { newCopyEntries.insert(id) }
            }
        }
        var questionCount = 0
        if let deciding, accounts[deciding]?.declinesOtherAccountEntries == false {
            questionCount = takeableEntries.count
        }
        return SyncStatus(
            state: state, exceptions: exceptions, otherAccountQuestionCount: questionCount,
            accountID: currentAccountID, takeableEntryIDs: takeableEntries, otherAccountEntryIDs: Set(otherAccountEntries),
            newCopyEntryIDs: newCopyEntries, canTakeOver: deciding != nil, heldDeletions: heldDeletions,
            markedOnDeletionEntryIDs: markedOnDeletion
        )
    }

    /// A question holds while its entry has no link, an open document holds the entry, its
    /// decision is to ask about that record, and the record is still free.
    func currentQuestions() -> [SyncJoinQuestion] {
        guard isActive, let accountID = currentAccountID else { return [] }
        let declined = accounts[accountID]?.declined ?? []
        return waiting.sorted { $0.key < $1.key }.compactMap { id, waits in
            guard waits.isOpen, mayDecide(id, in: accountID), link(SyncLinkRef(account: accountID, name: waits.recordName)).flatMap(\.freeRecord) != nil,
                  !declined.contains(SyncDeclinedPair(entryID: id, recordName: waits.recordName))
            else { return nil }
            return SyncJoinQuestion(entryID: id, recordName: waits.recordName, fileName: waits.fileName, joinsData: waits.joinsData)
        }
    }

    /// What the document of an entry that just opened has to do about NOTES-12.
    func openOutcome(of id: UUID) -> SyncOpenOutcome {
        if let ref = ref(ofEntry: id), case .record(let record)? = link(ref)?.fetched?.decoding, record.content.hasContent {
            return .synced
        }
        return currentQuestions().contains { $0.entryID == id } ? .synced : .none
    }
}

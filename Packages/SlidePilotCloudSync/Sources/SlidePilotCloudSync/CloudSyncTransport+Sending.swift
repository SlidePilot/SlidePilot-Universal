import Foundation
import OSLog
import SlidePilotCore

/// Sending: asks the session to send, builds its batches and books their results.
extension CloudSyncTransport {
    private enum SendOutcome {
        case sent
        case cancelled
        case failed(CloudFailure)
    }

    /// Resumes the `sendNow` calls whose sends ended; the session's end resumes the others.
    private func resumeSendWaiters() {
        guard let ended = running?.endedSends else { return }
        let due = running?.sendWaiters.filter { $0.target <= ended } ?? []
        running?.sendWaiters.removeAll { $0.target <= ended }
        for waiter in due { waiter.continuation.resume() }
    }

    func addSaves(_ saves: [SyncPendingChange]) {
        guard let running, !saves.isEmpty else { return }
        ensureZone()
        running.session.add(saves)
    }

    func ensureZone() {
        guard let current = running, !current.hasZone else { return }
        current.session.saveZone()
        running?.hasZone = true
    }

    /// Fetches and sends now unless a retry waits, which does both: what failed is tried again by
    /// that retry alone. A fetch that works ends the pause of a failed send, which would otherwise
    /// fail again at once, over and over.
    func catchUp(fetches: Bool = false, sends: Bool = false) {
        guard retryTask == nil else { return }
        if fetches { requestFetch() }
        if sends { requestSend() }
    }

    /// Asks the session to send what is pending. A batch request answered with nil (while paused)
    /// means "nothing more to send" to CKSyncEngine, and Apple does not document when it asks
    /// again; changes already pending may wait for the next edit. In a task of its own, never
    /// awaited by a handler; failures arrive as events.
    func requestSend() {
        guard let running else { return }
        guard self.running?.sendTask == nil else {
            // The running send may have met a paused status: send once more after it.
            self.running?.sendAgain = true
            return
        }
        let sessionID = running.id
        let session = running.session
        self.running?.sendRoundFailed = false
        self.running?.sendRefused = false
        self.running?.sendTask = Task { [weak self] in
            let outcome: SendOutcome
            do {
                try await session.sendPending()
                outcome = .sent
            } catch is CancellationError {
                // Ended with its session; proves neither way.
                outcome = .cancelled
            } catch let error as CloudOperationError {
                outcome = .failed(error.failure)
            } catch {
                outcome = .failed(.other)
            }
            await self?.sendEnded(sessionID, outcome: outcome)
        }
        armWatchdog()
    }

    /// Records that failed arrive as events; a send that throws failed as a whole. One that
    /// sent nothing because the status was paused proves nothing.
    private func sendEnded(_ sessionID: UUID, outcome: SendOutcome) async {
        guard running?.id == sessionID else { return }
        running?.sendTask = nil
        // Counted at once: a `sendNow` during the awaits below waits for the send after this one.
        running?.endedSends += 1
        // A send that threw is over, also if CKSyncEngine reported no end for it.
        if case .failed = outcome { running?.sendOperations = 0 }
        armWatchdog()
        switch outcome {
        case .cancelled:
            break
        case .failed(let failure):
            await carryOut(FailureTable.reaction(to: failure, at: .send), of: .send, failure)
        case .sent:
            if let ended = running, !ended.sendRoundFailed, !ended.sendRefused {
                failures.stopShowing(.send)
                worked(.send)
            }
            await updateHints()
        }
        guard running?.id == sessionID else { return }
        if running?.sendAgain == true {
            running?.sendAgain = false
            requestSend()
        }
        // After the next send started, which the waiters for two sends wait for.
        resumeSendWaiters()
    }

    // MARK: - Batches

    public func session(_ id: UUID, batchFor pending: [SyncPendingChange]) async -> CloudBatch? {
        guard let current = running, current.id == id else { return nil }
        let accountID = current.accountID
        let confirmation = await confirmAccount(sessionID: id, accountID: accountID)
        switch confirmation {
        case .confirmed:
            break
        case .sessionEnded:
            return nil
        case .paused, .differs, .unknown:
            await batchRefused(confirmation)
            return nil
        }
        var batch = CloudBatch()
        var bytes = 0
        for change in pending {
            guard batch.saves.count + batch.deletions.count < options.batchLimit, bytes < options.batchBytes else { break }
            guard let delegate else {
                endSession()
                return nil
            }
            switch change {
            case .save(let name):
                guard !batch.saves.contains(where: { $0.name == name }) else { continue }
                let scheduled = work.saveSchedules[name]
                let outgoing: SyncOutgoingRecord?
                do {
                    // Built at this moment from the engine's state, never earlier.
                    outgoing = try await delegate.transport(payloadForRecord: name, accountID: accountID)
                } catch {
                    endSession()
                    return nil
                }
                guard running?.id == id else { return nil }
                if let outgoing, outgoing.name == name {
                    // Keyed by name: assumes CKSyncEngine asks for one batch at a time and reports its
                    // result before the next (observed, not documented by Apple).
                    batch.saves.append(outgoing)
                    running?.inFlight[name] = outgoing.payload
                    bytes += outgoing.payload.count
                } else if work.saveSchedules[name] == scheduled {
                    current.session.remove([change])
                    // Withdrawn by the engine: its failure is no hint any more.
                    if work.failingRecords.removeValue(forKey: name) != nil { commandSink.yield(.checkHints) }
                }
            case .delete(let name):
                guard !batch.deletions.contains(name) else { continue }
                let shouldDelete: Bool
                do {
                    shouldDelete = try await delegate.transport(shouldDeleteRecord: name, accountID: accountID)
                } catch {
                    endSession()
                    return nil
                }
                guard running?.id == id else { return nil }
                if shouldDelete {
                    batch.deletions.append(name)
                } else {
                    current.session.remove([change])
                    if work.failingDeletions.remove(name) != nil { commandSink.yield(.checkHints) }
                }
            }
        }
        guard !batch.saves.isEmpty || !batch.deletions.isEmpty else { return nil }
        // Building the payloads waited for the engine, maybe long: the account may have changed
        // meanwhile, before its signal ended the session. Confirmed once more before it goes out.
        let stillConfirmed = await confirmAccount(sessionID: id, accountID: accountID, reusingRecent: true)
        // Another session's state is not this request's to change.
        guard stillConfirmed != .sessionEnded else { return nil }
        guard stillConfirmed == .confirmed else {
            for save in batch.saves { running?.inFlight[save.name] = nil }
            await batchRefused(stillConfirmed)
            return nil
        }
        // The upload reports nothing until it ends: its limit allows for its size (`inFlight`).
        armWatchdog()
        return batch
    }

    /// The changes stay pending. A pause sends them when it ends. Otherwise the refresh may find
    /// the same status as before and start no send, so the send is retried as a failure (on the
    /// backoff, or on activation).
    private func batchRefused(_ confirmation: AccountConfirmation) async {
        syncLog.notice("Batch refused: \(String(describing: confirmation), privacy: .public)")
        running?.sendRefused = true
        guard confirmation != .paused else { return }
        failures.show(.send)
        await noteFailure(of: .send)
    }

    // MARK: - Results

    /// What the changes of one sent batch ask for together.
    private struct SentRound {
        var conflicts: [SyncFetchedRecord] = []
        var missing: [String] = []
        var deleted: [String]
        /// Saves whose zone is gone.
        var resend: [SyncPendingChange] = []
        var isFull = false
        var lacksNetwork = false
        var needsRetry = false
        var needsFetch = false
        var needsAccountCheck = false
        var isRetriedByCloudKit = false
        var zoneStillMissing = false

        var failed: Bool { needsRetry || lacksNetwork || isFull || zoneStillMissing || isRetriedByCloudKit }
    }

    /// Notes what `FailureTable` says for one change of a batch; `handleSent` carries it out for
    /// the batch as a whole.
    private func book(_ reaction: FailureReaction, for change: SyncPendingChange, in round: inout SentRound) {
        let name: String
        switch change {
        case .save(let saved):
            name = saved
            // CKSyncEngine keeps the change of these two, so its payload is still on its way.
            if reaction != .noNetwork, reaction != .cloudKitRetries { running?.inFlight[name] = nil }
        case .delete(let deleted):
            name = deleted
        }
        switch reaction {
        case .done:
            // Already gone counts as deleted.
            guard case .delete = change else { return assertionFailure("FailureTable: nothing to do for a save") }
            round.deleted.append(name)
        case .dataRemoved:
            // Told by the zone stage of a fetch, never by a change.
            assertionFailure("FailureTable: data removed for a change")
        case .engineDecides(let server):
            work.failingRecords[name] = nil
            if let server { round.conflicts.append(server) } else { round.missing.append(name) }
        case .newZone:
            round.resend.append(change)
        case .noNetwork:
            round.lacksNetwork = true
        case .storageFull:
            round.isFull = true
            work.retryLater.insert(change)
        case .cloudKitRetries:
            round.isRetriedByCloudKit = true
            noteFailing(change)
            failures.failed(.send)
        case .retry(let need):
            round.needsRetry = true
            work.retryLater.insert(change)
            noteFailing(change)
            switch need {
            case .nothing: break
            case .accountCheck: round.needsAccountCheck = true
            case .zone:
                running?.hasZone = false
                work.next.savesZone = true
            case .fetchFirst: work.next.sendWaits = .retry
            case .fetchNow: round.needsFetch = true
            }
        }
    }

    func handleSent(_ sent: CloudSentChanges, sessionID: UUID) async {
        guard let current = running, current.id == sessionID else { return }
        let accountID = current.accountID
        var saved: [SyncFetchedRecord] = []
        var round = SentRound(deleted: sent.deleted)

        for record in sent.saved {
            work.failingRecords[record.name] = nil
            // A payload this session did not send is not reported; a later fetch brings the record.
            if let payload = running?.inFlight.removeValue(forKey: record.name) {
                saved.append(SyncFetchedRecord(name: record.name, payload: payload, changeTag: record.changeTag))
            }
        }
        for failed in sent.failedSaves {
            book(FailureTable.reaction(to: failed.failure, at: .save), for: .save(failed.name), in: &round)
        }
        for failed in sent.failedDeletes {
            book(FailureTable.reaction(to: failed.failure, at: .deletion), for: .delete(failed.name), in: &round)
        }
        for name in round.deleted {
            work.failingRecords[name] = nil
            work.failingDeletions.remove(name)
        }

        if !round.resend.isEmpty {
            // Created again before the saves: now, or by the retry.
            running?.hasZone = false
            if running?.didRecreateZone == true {
                work.retryLater.formUnion(round.resend)
                round.needsRetry = true
                round.zoneStillMissing = true
            } else {
                running?.didRecreateZone = true
                addSaves(round.resend)
            }
        }

        let events: [SyncTransportEvent] = [
            saved.isEmpty ? nil : .saved(saved, accountID: accountID),
            round.conflicts.isEmpty ? nil : .saveConflicts(round.conflicts, accountID: accountID),
            round.missing.isEmpty ? nil : .savedRecordsMissing(round.missing, accountID: accountID),
            round.deleted.isEmpty ? nil : .deleted(round.deleted, accountID: accountID),
        ].compactMap { $0 }
        // Only what CKSyncEngine does not try again itself: explicit retries would ignore the
        // wait the server asked for. Before the pause ends, which leaves what failed to the retry.
        if round.needsRetry || round.lacksNetwork { scheduleRetry(after: .send) }
        if round.isFull { await storageBecameFull() }
        if !saved.isEmpty || !round.deleted.isEmpty {
            await networkWorks(after: .send)
            guard running?.id == sessionID else { return }
        }
        for event in events {
            guard await deliver(event), running?.id == sessionID else { return }
        }
        // A send that also failed in part is no proof that sends work again (the backoff of
        // the failed part goes on), only that the network does.
        if round.failed { running?.sendRoundFailed = true }
        if !saved.isEmpty || !round.deleted.isEmpty {
            if !round.zoneStillMissing { failures.stopShowing(.send) }
            if !round.failed { worked(.send) }
        }
        persistCandidate()

        if round.needsFetch { requestFetch() }
        if round.needsAccountCheck { commandSink.yield(.refresh(force: false)) }
        if round.lacksNetwork { await networkFailedNow(after: .send) }
        if round.zoneStillMissing {
            failures.show(.send)
            await noteFailure(of: .send)
        } else {
            await updateHints()
        }
    }
}

import Foundation
import SlidePilotCore

/// Fetching: the zone, then the records the engine asked for by name.
extension CloudSyncTransport {
    func requestFetch() {
        guard let running else { return }
        guard self.running?.fetchTask == nil else {
            self.running?.fetchAgain = true
            return
        }
        fetchGeneration += 1
        self.running?.ownFetchFailure = nil
        lastAttemptStart = options.now()
        let generation = fetchGeneration
        let sessionID = running.id
        let session = running.session
        let accountID = running.accountID
        self.running?.fetchTask = Task { [weak self] in
            var failure: CloudFailure?
            do {
                try await session.fetch()
            } catch let error as CloudOperationError {
                failure = FailureTable.reaction(to: error.failure, at: .fetch) == .done ? nil : error.failure
            } catch {
                failure = .other
            }
            // After the zone: also the records it brought without their payload. A failed zone
            // fetch is retried with its names.
            if failure == nil {
                guard await self?.fetchByName(from: session, accountID: accountID, sessionID: sessionID) == true else { return }
            }
            await self?.ownFetchEnded(generation: generation, sessionID: sessionID, failure: failure)
        }
        armWatchdog()
    }

    /// Fetches the records asked for by name, after the fetch of the zone; `false` when the
    /// session ended. A fetch by name is a plain database request, not one of `CKSyncEngine`, so
    /// nothing ties it to the session's account: CloudKit must report that account before and
    /// after it, as for a batch. Otherwise the names wait, and the fetch's end retries them.
    private func fetchByName(from session: any CloudSession, accountID: String, sessionID: UUID) async -> Bool {
        guard running?.id == sessionID else { return false }
        if running?.ownFetchFailure == nil {
            // The zone was fetched: names are asked for only while the status is available.
            await networkWorks(after: .fetch)
            guard running?.id == sessionID else { return false }
        }
        let names = work.refetchNames
        work.refetchNames = []
        guard !names.isEmpty else { return true }
        let confirmation = await confirmAccount(sessionID: sessionID, accountID: accountID)
        guard confirmation == .confirmed else {
            keepRefetch(names, accountID: accountID)
            return running?.id == sessionID
        }
        let fetched = try? await session.fetchRecords(named: names)
        return await refetched(fetched, asked: names, accountID: accountID, sessionID: sessionID)
    }

    /// Reports the records fetched by name; `false` when the session ended. What was not answered
    /// is asked for with the next fetch.
    private func refetched(_ fetched: CloudFetchedRecords?, asked names: Set<String>, accountID: String, sessionID: UUID) async -> Bool {
        let answered = Set((fetched?.changed.map(\.name) ?? []) + (fetched?.missing ?? []))
        guard running?.id == sessionID else {
            keepRefetch(names, accountID: accountID)
            return false
        }
        guard let fetched, !fetched.changed.isEmpty || !fetched.missing.isEmpty else {
            keepRefetch(names, accountID: accountID)
            return true
        }
        // The account may have changed while the request ran: its answer could be another one's.
        guard await confirmAccount(sessionID: sessionID, accountID: accountID) == .confirmed else {
            keepRefetch(names, accountID: accountID)
            return running?.id == sessionID
        }
        keepRefetch(names.subtracting(answered), accountID: accountID)
        guard await deliver(.fetched(changed: fetched.changed, deleted: fetched.missing, accountID: accountID)) else {
            keepRefetch(answered, accountID: accountID)
            return false
        }
        guard running?.id == sessionID else { return false }
        armWatchdog()
        return true
    }

    private func keepRefetch(_ names: Set<String>, accountID: String) {
        // Never into another account's intents.
        if self.accountID == accountID { work.refetchNames.formUnion(names) }
    }

    private func ownFetchEnded(generation: Int, sessionID: UUID, failure thrown: CloudFailure?) async {
        guard running?.id == sessionID else { return }
        if thrown == nil, running?.ownFetchFailure == nil {
            // Again, if a send failed while the names were asked for. While this fetch still
            // counts as running: one the engine asks for meanwhile starts after this one is
            // reported as finished.
            await networkWorks(after: .fetch)
            guard running?.id == sessionID else { return }
        }
        running?.fetchTask = nil
        // A fetch that threw is over, also if CKSyncEngine reported no end for it.
        if thrown != nil { running?.fetchOperations = 0 }
        armWatchdog()
        switch thrown ?? running?.ownFetchFailure {
        case nil:
            // Names still open (refused, not answered, or asked for again during their own
            // stage) are fetched again on the backoff, without a hint. The engine's limit ends only
            // records that arrive without their payload; a request that keeps failing waits longer
            // each time, because the fetch has not worked for the backoff while names are open.
            if !work.refetchNames.isEmpty { scheduleRetry(after: .fetch) }
            // Finished only once `fetch()` returned without throwing: a failure before the zone
            // stage reports no zone event.
            guard await deliver(.fetchFinished(accountID: running?.accountID ?? "")) else { return }
            guard let finished = running, finished.id == sessionID else { return }
            if work.isFullRefetch {
                // Every record arrived again: what came before a session ended was delivered
                // before its state was written.
                work.isFullRefetch = false
                guard await deliver(.fullRefetchFinished(accountID: finished.accountID)) else {
                    // Not delivered: the next fetch that finishes reports it.
                    work.isFullRefetch = true
                    return
                }
                guard running?.id == sessionID else { return }
            }
            await fetchWorked()
            guard running?.id == sessionID else { return }
            let due = work.awaitingFetch.filter { $0.value <= generation }.keys.sorted()
            for name in due { work.awaitingFetch[name] = nil }
            if !due.isEmpty { running?.session.add(due.map { .delete($0) }) }
            if case .fetch(let target)? = work.next.sendWaits, generation >= target {
                work.next.sendWaits = nil
                let saves = work.retryLater.filter { if case .save = $0 { true } else { false } }
                work.retryLater.subtract(saves)
                addSaves(saves.sorted { "\($0)" < "\($1)" })
                requestSend()
            }
        case let failure?:
            // The zone stage did what it needs at once, when it failed.
            await carryOut(FailureTable.reaction(to: failure, at: .fetch), of: .fetch, failure)
        }
        if running?.fetchAgain == true, running?.id == sessionID {
            running?.fetchAgain = false
            requestFetch()
        }
    }

    func fetchWorked() async {
        // Every flag first, then one update: an await in between could undo a failure noted meanwhile.
        let wasFailing = failures.accountDisagrees || failures.isShown(.fetch)
        worked(.fetch)
        failures.fetchTimeouts = 0
        if failures.accountDisagrees {
            failures.accountDisagrees = false
            worked(.account)
        }
        if wasFailing { await updateHints() }
    }
}

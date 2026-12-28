import Foundation
import OSLog
import SlidePilotCore

/// The account and its session: checks the account, tells the engine the status, delivers events,
/// and starts and ends the session that belongs to the account.
extension CloudSyncTransport {
    /// What an account check tells, read the same way for a refresh and for a request.
    private enum AccountCheck {
        case account(String)
        case unusable(SyncPauseReason)
        case noNetwork
        /// The check told nothing.
        case unknown

        init(_ status: CloudAccountStatus?) {
            switch status {
            case .available(let id)?: self = .account(id)
            case .noAccount?: self = .unusable(.signedOut)
            case .temporarilyUnavailable?: self = .unusable(.accountNeedsConfirmation)
            case .restricted?: self = .unusable(.restricted)
            case .checkFailed(isNetwork: true)?: self = .noNetwork
            case nil, .couldNotDetermine?, .checkFailed(isNetwork: false)?: self = .unknown
            }
        }
    }

    /// What `confirmAccount` found for a session's account.
    enum AccountConfirmation {
        /// The cached status and CloudKit both report the session's account.
        case confirmed
        case sessionEnded
        /// The cached status is not available for the session's account (a pause), or the check
        /// found no network, which the refresh it queued shows as one.
        case paused
        /// The account check told nothing.
        case unknown
        /// CloudKit reports another account or none; a refresh is queued.
        case differs
    }

    // MARK: - The account and its status

    func refresh(force: Bool) async {
        guard delegate != nil else { return }
        guard isActive else {
            endSession()
            clearFailures()
            await report(.paused(.switchedOff, accountID: accountID ?? store.lastAccountID), force: force)
            await updateHints()
            return
        }
        let changes = accountChanges
        let check = AccountCheck(await checkAccount())
        // A command queued meanwhile handles a change of the switch or the delegate.
        guard isActive, delegate != nil else { return }
        switch check {
        case .account(let id):
            if failures.accountDisagrees, running == nil, !force, accountID == id {
                // The check and the engine disagree: a new session at once would only end again.
                failures.show(.account)
                // The status is still told: an earlier pause (no network, say) is over.
                guard await report(availableStatus(id), force: false) else { return }
                await noteFailure(of: .account)
                return
            }
            if let running, running.accountID != id { endSession() }
            if accountID != id { switchAccount(to: id) }
            // After the switch: another account than before starts with no disagreement.
            if !failures.accountDisagrees {
                failures.stopShowing(.account)
                worked(.account)
            }
            store.setLastAccountID(id)
            guard await reportAccount(id, force: force) else { return }
            await updateHints()
            guard isActive, delegate != nil, accountID == id, accountChanges == changes, running == nil else { return }
            startSession(accountID: id)
            // A session that ended while the status was delivered may have taken changes with it:
            // the engine schedules them again into this one.
            if needsReschedule, case .available = reported {
                await report(availableStatus(id), force: false)
            }
        case .unusable(let reason):
            await accountUnusable(reason, force: force)
        case .noNetwork:
            // A running session keeps its account.
            failures.stopShowing(.account)
            failures.network = true
            scheduleRetry(after: .account)
            await reportLastKnownAccount(lacksNetwork: true, force: force)
            await updateHints()
        case .unknown:
            // Before the failure is noted: its retry would hold back what catches up.
            await reportLastKnownAccount(lacksNetwork: !isNetworkAvailable, force: force)
            guard isActive, delegate != nil else { return }
            if isNetworkAvailable {
                failures.show(.account)
                await noteFailure(of: .account)
            } else {
                failures.stopShowing(.account)
                await updateHints()
            }
        }
    }

    /// The account check did not tell the account, which says nothing about the network and the
    /// storage: the account last known stays, with its status as they are now, and a running
    /// session keeps it. Before a check confirmed an account in this run (or after one found none)
    /// only a lack of network is told: no other status may rest on an account not confirmed.
    private func reportLastKnownAccount(lacksNetwork: Bool, force: Bool) async {
        if let accountID {
            await reportAccount(accountID, force: force)
        } else if lacksNetwork {
            await report(.paused(.noNetwork, accountID: store.lastAccountID), force: force)
        }
    }

    /// Reports the status of the account as it is now; `false` if it was not delivered. Back from
    /// a pause, a running session fetches what changed meanwhile and sends what waited.
    @discardableResult
    private func reportAccount(_ id: String, force: Bool) async -> Bool {
        let wasAvailable = if case .available = reported { true } else { false }
        guard await report(availableStatus(id), force: force) else { return false }
        if !wasAvailable, case .available = reported { catchUp(fetches: true, sends: true) }
        return true
    }

    private func accountUnusable(_ reason: SyncPauseReason, force: Bool) async {
        failures.stopShowing(.account)
        worked(.account)
        leaveAccount()
        await report(.paused(reason, accountID: nil), force: force)
        await updateHints()
    }

    /// The account status, or `nil` when the check did not answer within the limit. An abandoned
    /// check is not awaited, so the commands after it are not blocked.
    private func checkAccount() async -> CloudAccountStatus? {
        let backend = backend
        let sleep = options.sleep
        let limit = options.accountCheckLimit
        let answer = FirstAnswer<CloudAccountStatus?>()
        return await withCheckedContinuation { continuation in
            answer.wait(with: continuation)
            let timer = Task {
                do {
                    try await sleep(limit)
                } catch {
                    return
                }
                answer.give(nil)
            }
            Task {
                answer.give(await backend.accountStatus())
                timer.cancel()
            }
        }
    }

    /// The network path is down, or the last attempt found no network.
    var lacksNetwork: Bool { !isNetworkAvailable || failures.network }

    func availableStatus(_ id: String) -> SyncTransportStatus {
        if lacksNetwork { return .paused(.noNetwork, accountID: id) }
        if failures.storageFull { return .paused(.storageFull, accountID: id) }
        return .available(accountID: id)
    }

    @discardableResult
    func report(_ current: @autoclosure () -> SyncTransportStatus, force: Bool) async -> Bool {
        await takeReportTurn()
        defer { giveReportTurn() }
        // As it is now, not as it was before the wait.
        let status = current()
        let isAvailable = if case .available = status { true } else { false }
        guard force || status != reported || (needsReschedule && isAvailable) else { return true }
        reported = status
        updatePushFallback()
        // The engine schedules everything that waits while it handles an available status.
        // Cleared before, so a session that ends during the delivery sets it again and wins.
        if isAvailable {
            needsReschedule = false
            scheduledDuringReport = []
        }
        let isDelivered = await deliver(.status(status))
        if !isDelivered, isAvailable { needsReschedule = true }
        if isAvailable, let scheduled = scheduledDuringReport {
            scheduledDuringReport = nil
            // The engine scheduled all it still needs: a hint of a name it did not is over
            // (withdrawn, or a record CloudKit was retrying itself). Kept otherwise, with its clock.
            if isDelivered { dropHints(notIn: scheduled) }
        }
        return isDelivered
    }

    func takeReportTurn() async {
        if isReporting { await withCheckedContinuation { reportTurns.append($0) } }
        isReporting = true
    }

    /// Handed over without a gap, so a report that comes now waits behind those waiting.
    func giveReportTurn() {
        if reportTurns.isEmpty { isReporting = false } else { reportTurns.removeFirst().resume() }
    }

    /// Hands an event to the delegate; `false` if it was not delivered, which ends the session.
    func deliver(_ event: SyncTransportEvent) async -> Bool {
        guard let delegate else {
            endSession()
            return false
        }
        do {
            try await delegate.transport(didReport: event)
            return true
        } catch is SyncEventNotStored {
            syncLog.error("Event not stored by the engine: \(event.kind, privacy: .public)")
            // The engine runs, but the event is not on its disk: a new session from the last
            // persisted state brings it again, on the backoff and without a hint.
            endSession()
            scheduleRetry(after: .fetch)
            return false
        } catch {
            endSession()
            return false
        }
    }

    // MARK: - The session

    /// Another account than before: nothing of the old one goes on, also no failure (the
    /// account check after the switch reports how this one is).
    private func switchAccount(to id: String) {
        work = AccountWork()
        failures = TransportFailures()
        accountID = id
    }

    private func leaveAccount() {
        endSession()
        work = AccountWork()
        failures.accountLeft()
        accountID = nil
    }

    private func startSession(accountID id: String) {
        let sessionID = UUID()
        let state = unwrittenStates[id] ?? store.engineState(accountID: id)
        // Until a fetch finished, also in later sessions that resume from a partial state.
        if state == nil { work.isFullRefetch = true }
        syncLog.info("Session started, full refetch: \(state == nil, privacy: .public)")
        let session = backend.makeSession(id: sessionID, accountID: id, state: state, handler: self)
        running = RunningSession(id: sessionID, session: session, accountID: id)
        let saves = work.buffered
        work.buffered = []
        addSaves(saves)
        requestFetch()
    }

    /// Ends the session at once; the persisted state stays as it was before the last event that
    /// was not delivered. Changes added since may be missing from it: the next available status
    /// is reported again, so the engine schedules them anew (`needsReschedule`).
    func endSession() {
        guard let ended = running else { return }
        syncLog.info("Session ended")
        running = nil
        needsReschedule = true
        // A watchdog firing already on its way finds another generation.
        watchdogGeneration += 1
        ended.end()
    }

    func persistCandidate() {
        if let running, let state = self.running?.candidateState {
            self.running?.candidateState = nil
            // Newer than an unwritten one of the account, which it replaces.
            unwrittenStates[running.accountID] = state
        }
        writeUnwrittenStates()
    }

    func writeUnwrittenStates() {
        for (accountID, state) in unwrittenStates where store.saveEngineState(state, accountID: accountID) {
            unwrittenStates[accountID] = nil
        }
        if !unwrittenStates.isEmpty { syncLog.error("Engine states not written: \(self.unwrittenStates.count, privacy: .public)") }
    }

    // MARK: - Account of a request

    /// Whether a request of the session may go out, or its answer be delivered: the cached status
    /// is available for the session's account, and CloudKit reports that same account now, not
    /// the one checked last. The account can change before its signal arrives, and nothing may go
    /// to, or come from, another account's zone. The one rule for batches and fetches by name.
    ///
    /// `userRecordID()` can be a request to iCloud (Apple: slower at first, "generally" faster
    /// after), so the check before a batch goes out may reuse the one before its payloads were
    /// built: the same session and account, within `accountConfirmationReuse`, and no account
    /// change signalled since. Every other check asks CloudKit; an inconclusive one refuses.
    func confirmAccount(sessionID: UUID, accountID: String, reusingRecent: Bool = false) async -> AccountConfirmation {
        guard running?.id == sessionID else { return .sessionEnded }
        guard case .available(let id)? = reported, id == accountID else { return .paused }
        if reusingRecent, let last = lastConfirmation, last.sessionID == sessionID, last.accountID == accountID,
           last.signals == accountSignals, last.at.duration(to: options.now()) < options.accountConfirmationReuse {
            return .confirmed
        }
        let signals = accountSignals
        let now = await checkAccount()
        guard running?.id == sessionID else { return .sessionEnded }
        switch AccountCheck(now) {
        case .account(let nowID) where nowID == accountID:
            // Read again: a status reported during the check may have paused the account.
            guard case .available(let id)? = reported, id == accountID else { return .paused }
            // A signal during the check: its answer may predate the change, so it is not reused.
            lastConfirmation = signals == accountSignals ? (sessionID, accountID, options.now(), signals) : nil
            return .confirmed
        case .unknown:
            return .unknown
        case .noNetwork:
            await networkFailedNow(after: .account)
            return .paused
        case .account, .unusable:
            commandSink.yield(.refresh(force: false))
            return .differs
        }
    }
}

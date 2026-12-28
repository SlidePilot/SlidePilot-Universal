import Foundation
import SlidePilotCore

/// What follows when something fails or stays silent: time limits, the backoff, pauses and hints.
/// What a failure asks for is decided in `FailureTable`.
extension CloudSyncTransport {
    // MARK: - Time limits

    private var isFetching: Bool { running?.isFetching ?? false }
    private var isSending: Bool { running?.isSending ?? false }

    /// Arms the watchdog for the running fetch or send, also one CKSyncEngine started on its own,
    /// or disarms it when none runs. Every event of the session that comes from the operation
    /// arms it again, so only silence counts. A send gets the send limit, also with a fetch
    /// behind it.
    func armWatchdog() {
        running?.watchdog?.cancel()
        running?.watchdog = nil
        guard running != nil, isFetching || isSending else { return }
        watchdogGeneration += 1
        let generation = watchdogGeneration
        let fetchLimit = options.fetchLimit * (1 << min(failures.fetchTimeouts, 3))
        // The payloads on their way: each leaves `inFlight` once its result is reported.
        let sendingBytes = running?.inFlight.values.reduce(0) { $0 + $1.count } ?? 0
        let uploadTime = Duration.seconds(Double(sendingBytes) / Double(options.minimumBytesPerSecond))
        let limit = isSending ? max(options.sendLimit, uploadTime, fetchLimit) : fetchLimit
        let sleep = options.sleep
        running?.watchdog = Task { [weak self] in
            do {
                try await sleep(limit)
            } catch {
                return
            }
            await self?.watchdogFired(generation)
        }
    }

    private func disarmWatchdog() {
        running?.watchdog?.cancel()
        running?.watchdog = nil
        // A firing already on its way finds another generation.
        watchdogGeneration += 1
    }

    /// The fetch or send did not answer in time: its session ends, so nothing it reports later is
    /// applied, and the retry starts a new session from the last persisted state.
    private func watchdogFired(_ generation: Int) async {
        guard generation == watchdogGeneration, running != nil else { return }
        let wasFetching = isFetching
        let wasSending = isSending
        let fetchStarted = (running?.fetchOperations ?? 0) > 0
        guard wasFetching || wasSending else { return }
        endSession()
        if wasFetching {
            failures.show(.fetch)
            // Only a fetch CloudKit had started: one queued behind a hanging send was not slow.
            if fetchStarted || !wasSending { failures.fetchTimeouts += 1 }
            failures.failed(.fetch)
        }
        if wasSending {
            failures.show(.send)
            failures.failed(.send)
        }
        await noteFailure(of: wasSending ? .send : .fetch)
    }

    // MARK: - Retrying

    /// Tries again on the backoff after a failure of `kind`.
    func scheduleRetry(after kind: Kind) {
        failures.failed(kind)
        guard retryTask == nil else { return }
        let (delay, isBackoff) = failures.wait(
            retryDelays: options.retryDelays, storageRetryDelay: options.storageRetryDelay, deletionsFailing: !work.failingDeletions.isEmpty
        )
        if isBackoff { failures.attempt += 1 }
        let sleep = options.sleep
        retryTask = Task { [weak self] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            await self?.retryTimerFired()
        }
    }

    private func retryTimerFired() {
        // A timer cancelled after its sleep ended must not drop a newer one.
        guard !Task.isCancelled else { return }
        retryTask = nil
        commandSink.yield(.retry)
    }

    /// One whole attempt, a fetch and a send: only a fetch beside a send that keeps failing shows
    /// that the network works.
    func retryNow() async {
        retryTask?.cancel()
        retryTask = nil
        lateActivation?.cancel()
        lateActivation = nil
        lastAttemptStart = options.now()
        let wasFull = failures.storageFull
        failures.storageFull = false
        guard isActive, delegate != nil else {
            if wasFull { await refresh(force: true) }
            return
        }
        if running == nil || failures.isShown(.account) || wasFull {
            // Reporting the status again makes the engine schedule its pending saves; a missing
            // session (none yet, or ended by a time limit) starts with a fetch.
            await refresh(force: true)
        }
        guard isActive, running != nil else { return }
        if work.next.savesZone {
            work.next.savesZone = false
            ensureZone()
        }
        // After a failure the server's record explains, saves wait for the fetch: sent before
        // it, they would be refused again with the same change tag.
        // Also when the last such fetch failed: its send still waits.
        let fetchFirst = work.next.sendWaits != nil
        let changes = work.retryLater.sorted { "\($0)" < "\($1)" }
        work.retryLater = fetchFirst ? Set(changes.filter { if case .save = $0 { true } else { false } }) : []
        if !fetchFirst { addSaves(changes.filter { if case .save = $0 { true } else { false } }) }
        for case .delete(let name) in changes { work.awaitingFetch[name] = fetchGeneration + 1 }
        if fetchFirst {
            work.next.sendWaits = .fetch(generation: fetchGeneration + 1)
            requestFetch()
            return
        }
        // A fetch that runs is the retry's; another goes after it only for a deletion that waits
        // for one started later.
        if running?.fetchTask == nil || work.awaitingFetch.values.contains(where: { $0 > fetchGeneration }) { requestFetch() }
        requestSend()
    }

    // MARK: - Failures and hints

    var isFailing: Bool { failures.isFailing(deletionsFailing: !work.failingDeletions.isEmpty) }

    /// Carries out what `FailureTable` says for an operation that failed as a whole; `book` does
    /// it for the changes of a batch.
    func carryOut(_ reaction: FailureReaction, of kind: Kind, _ failure: CloudFailure?) async {
        switch reaction {
        case .done, .engineDecides, .dataRemoved, .newZone:
            // Not reactions to an operation as a whole: its caller handles them.
            assertionFailure("FailureTable: \(reaction) for a whole \(kind)")
        case .noNetwork:
            await networkFailedNow(after: kind)
        case .storageFull:
            await storageBecameFull()
        case .cloudKitRetries:
            failures.show(kind)
            failures.failed(kind)
            await updateHints()
        case .retry(let need):
            switch need {
            case .nothing: break
            case .accountCheck: commandSink.yield(.refresh(force: false))
            case .zone:
                running?.hasZone = false
                work.next.savesZone = true
            case .fetchFirst: work.next.sendWaits = .retry
            case .fetchNow: requestFetch()
            }
            failures.show(kind)
            await noteFailure(of: kind, failure)
        }
    }

    /// After a failure of the account as a whole: tries again, and shows it once it is old enough.
    /// - Parameter failure: What CloudKit reported; `nil` for a time limit, an account check or a
    ///   refused batch, which tell nothing about the network.
    func noteFailure(of kind: Kind, _ failure: CloudFailure? = nil) async {
        if failures.since == nil { failures.since = options.now() }
        scheduleRetry(after: kind)
        // The network is no longer what fails. Its pause ends with the retry already waiting, so
        // nothing is tried before it.
        if failures.network, failure?.isAnswer == true { await endNetworkPause() }
        await updateHints()
    }

    /// Ends the hints of names the engine no longer schedules.
    func dropHints(notIn scheduled: Set<String>) {
        let records = work.failingRecords.filter { scheduled.contains($0.key) || work.retryLater.contains(.save($0.key)) }
        let deletions = work.failingDeletions.filter { scheduled.contains($0) || work.retryLater.contains(.delete($0)) }
        guard records.count != work.failingRecords.count || deletions.count != work.failingDeletions.count else { return }
        work.failingRecords = records
        work.failingDeletions = deletions
        commandSink.yield(.checkHints)
    }

    /// A save is shown at its document, a deletion for the account.
    func noteFailing(_ change: SyncPendingChange) {
        switch change {
        case .save(let name): if work.failingRecords[name] == nil { work.failingRecords[name] = options.now() }
        case .delete(let name): work.failingDeletions.insert(name)
        }
    }

    /// `kind` worked: the backoff starts over once nothing that failed is still failing.
    func worked(_ kind: Kind) {
        // Other records going out prove nothing for one that keeps failing.
        if kind == .send, !work.retryLater.isEmpty || !work.failingRecords.isEmpty || !work.failingDeletions.isEmpty { return }
        // Nor does the zone for names still open; what the fetch showed ends all the same.
        if kind == .fetch, !work.refetchNames.isEmpty {
            failures.stopShowing(.fetch)
            return
        }
        failures.worked(kind)
    }

    /// With the switch off nothing is tried, so nothing stays failed: no timer would end it.
    func clearFailures() {
        failures = TransportFailures()
        work.failingRecords = [:]
        work.failingDeletions = []
    }

    /// Reports `health` and the failing records as they are now, and checks again when the next
    /// failure becomes old enough to show. A call during a delivery makes that one run again, so
    /// the last value delivered is always the current one.
    func updateHints() async {
        guard !isUpdatingHints else {
            hintsNeedUpdate = true
            return
        }
        isUpdatingHints = true
        defer { isUpdatingHints = false }
        repeat {
            hintsNeedUpdate = false
            guard await updateHintsOnce() else { return }
        } while hintsNeedUpdate
    }

    /// One round of `updateHints`; `false` when the delegate stopped taking events.
    private func updateHintsOnce() async -> Bool {
        let now = options.now()
        var next: Duration?
        let deletionsFailing = !work.failingDeletions.isEmpty
        // Without a network that is the cause, told by the status: what else failed starts over
        // once it is back.
        let isFailing = !lacksNetwork && failures.isFailing(deletionsFailing: deletionsFailing)
        failures.since = isFailing ? failures.since ?? now : nil
        let (target, recheck) = isFailing
            ? failures.health(at: now, hintDelay: options.hintDelay, deletionsFailing: deletionsFailing) : (.fine, nil)
        next = recheck
        if target != health {
            health = target
            guard await deliver(.health(target)) else { return false }
        }
        var due: Set<String> = []
        for (name, since) in work.failingRecords {
            let elapsed = since.duration(to: now)
            if elapsed >= options.hintDelay {
                due.insert(name)
            } else {
                next = min(next ?? .seconds(Int64.max), options.hintDelay - elapsed)
            }
        }
        // Reported for the account they belong to; another account starts with none.
        if failingRecordsAccount != accountID, !reportedFailingRecords.isEmpty, let previous = failingRecordsAccount {
            reportedFailingRecords = []
            guard await deliver(.recordsFailing([], accountID: previous)) else { return false }
        }
        if due != reportedFailingRecords, let accountID {
            reportedFailingRecords = due
            failingRecordsAccount = accountID
            guard await deliver(.recordsFailing(due, accountID: accountID)) else { return false }
        }
        if let next { scheduleHintCheck(after: next) }
        return true
    }

    private func scheduleHintCheck(after delay: Duration) {
        let due = options.now() + delay
        if let hintDue, hintDue <= due, hintTask != nil { return }
        hintTask?.cancel()
        hintDue = due
        let sleep = options.sleep
        hintTask = Task { [weak self] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            await self?.hintTimerFired()
        }
    }

    private func hintTimerFired() {
        guard !Task.isCancelled else { return }
        hintTask = nil
        hintDue = nil
        commandSink.yield(.checkHints)
    }

    // MARK: - Network and storage

    /// An operation worked, so the network does. The pause ends before the engine gets the
    /// result: it drops what it knew of fetches when a pause ends, so a fetch reported during the
    /// pause would not count.
    func networkWorks(after kind: Kind) async {
        guard failures.network, let current = running else {
            // Another operation may be ending the pause: no result overtakes that status.
            await takeReportTurn()
            giveReportTurn()
            return
        }
        guard await endNetworkPause() else { return }
        guard running?.id == current.id, case .available = reported else { return }
        // The fetch that ended the pause is the one it needs. After a save one is still to come,
        // at once, unless fetches are what failed: their retry waits. A save is progress, so
        // this does not repeat by itself.
        if kind == .send, !failures.failedKinds.contains(.fetch) { requestFetch() }
        catchUp(sends: true)
    }

    /// The last try reached the server. The status is reported in the same step as the flag is
    /// cleared, without a suspension in between: an operation that finds it cleared waits for its
    /// report turn behind this one. `false` if the status was not delivered.
    @discardableResult
    private func endNetworkPause() async -> Bool {
        failures.network = false
        if let running {
            guard await report(availableStatus(running.accountID), force: false) else { return false }
        }
        // Checks the account, and books it as working again.
        commandSink.yield(.refresh(force: false))
        return true
    }

    /// An attempt failed for lack of network: shown at once, probed on the backoff.
    func networkFailedNow(after kind: Kind) async {
        scheduleRetry(after: kind)
        guard !failures.network else { return }
        failures.network = true
        commandSink.yield(.refresh(force: false))
    }

    func storageBecameFull() async {
        failures.storageFull = true
        // The server said so: the network works.
        failures.network = false
        scheduleRetry(after: .send)
        commandSink.yield(.refresh(force: false))
    }
}

import Foundation
import Testing
@testable import SlidePilotCore

/// The rules of the engine asked directly, without a transport, files or an entry store (#464):
/// `SyncMemory`, `SyncDeletionPayload` and the holds. What the engine makes of them is tested in
/// the `SyncEngine…Tests`.
@Suite
struct SyncMemoryTests {
    static let account = "account"
    static let entry = UUID()
    static let fingerprint = SyncSample.fingerprint("Talk.pdf")
    static let derivedName = SyncRecordName.derived(from: fingerprint)!
    static let empty = SyncedDeck(lastOpened: SyncSample.time(1))

    static func deck(_ note: String) -> SyncedDeck {
        SyncedDeck(notes: [0: SyncSample.note(note)], lastOpened: SyncSample.time(1))
    }

    /// Signed in and fetched: everything may be decided.
    static func memory(_ links: [SyncLink] = [], pdf: DeckFingerprint? = nil) -> SyncMemory {
        var memory = SyncMemory(isEnabled: true, carriesDrawings: true)
        memory.transportStatus = .available(accountID: account)
        memory.fetches[account] = (hasFinished: true, isRunning: false)
        var state = SyncAccountState(accountID: account)
        for link in links { state.links[link.name] = link }
        memory.accounts[account] = state
        if let pdf { memory.unlinkedPDFs[entry] = SyncPDF(fingerprint: pdf, modified: nil as SyncTimestamp?) }
        return memory
    }

    static func server(_ name: String, _ payload: Data) -> SyncServerRecord {
        SyncServerRecord(SyncFetchedRecord(name: name, payload: payload, changeTag: "tag"))
    }

    static func server(_ name: String, _ record: SyncRecord) throws -> SyncServerRecord {
        server(name, try record.encoded(lineage: .replacing(nil)))
    }

    static let laterVersion = Data(#"{"formatVersion": 999}"#.utf8)
    static let damaged = Data("no record".utf8)

    private func decision(_ memory: SyncMemory, _ deck: SyncedDeck, isOpen: Bool = true) -> SyncMemory.UnlinkedDecision {
        memory.decision(forUnlinked: Self.entry, holding: deck, isOpen: isOpen, inAccount: Self.account)
    }

    private func ref(_ name: String) -> SyncLinkRef { SyncLinkRef(account: Self.account, name: name) }

    // MARK: - Entries without a link

    @Test func anEntryWithoutContentAndRecordsNeedsNothing() {
        #expect(decision(Self.memory(), Self.empty) == .nothing)
        #expect(decision(Self.memory(pdf: Self.fingerprint), Self.empty) == .nothing)
    }

    @Test func nothingIsDecidedWithoutTheFingerprint() {
        #expect(decision(Self.memory(), Self.deck("a")) == .needsFingerprint)
    }

    @Test func contentWithoutARecordGetsTheDerivedName() {
        #expect(decision(Self.memory(pdf: Self.fingerprint), Self.deck("a")) == .create(ref(Self.derivedName)))
    }

    @Test func theSameFileAttaches() throws {
        let link = SyncLink(name: "record", fetched: try Self.server("record", SyncSample.record(Self.deck("b"), fingerprint: Self.fingerprint)))
        #expect(decision(Self.memory([link], pdf: Self.fingerprint), Self.deck("a")) == .attach(ref("record")))
    }

    @Test(arguments: [true, false])
    func aWeakMatchAsks(isOpen: Bool) throws {
        let known = MatchingPDF.original
        let link = SyncLink(name: "record", fetched: try Self.server("record", SyncSample.record(Self.deck("b"), fingerprint: known)))
        let expected = SyncMemory.Waiting(recordName: "record", fileName: known.location.fileName, joinsData: true, isOpen: isOpen, hasContent: true)
        #expect(decision(Self.memory([link], pdf: MatchingPDF.handout), Self.deck("a"), isOpen: isOpen) == .ask(expected))
    }

    @Test func aDeclinedRecordIsNoCandidate() throws {
        let link = SyncLink(name: "record", fetched: try Self.server("record", SyncSample.record(Self.deck("b"), fingerprint: Self.fingerprint)))
        var memory = Self.memory([link], pdf: Self.fingerprint)
        memory.accounts[Self.account]?.declined = [SyncDeclinedPair(entryID: Self.entry, recordName: "record")]
        #expect(decision(memory, Self.deck("a")) == .create(ref(Self.derivedName)))
    }

    /// The record of this file that this version cannot read yet is joined; a damaged one is not,
    /// and its name stays taken.
    @Test(arguments: [(laterVersion, true), (Data(), true), (damaged, false)])
    func anUnreadableRecordOfTheSameFile(payload: Data, joins: Bool) {
        let link = SyncLink(name: Self.derivedName, fetched: Self.server(Self.derivedName, payload))
        switch decision(Self.memory([link], pdf: Self.fingerprint), Self.deck("a")) {
        case .attach(let found): #expect(joins && found == ref(Self.derivedName))
        case .create(let new): #expect(!joins && new.name != Self.derivedName)
        case let other: Issue.record("Unexpected: \(other)")
        }
    }

    @Test func aNameKnownToHoldADeletionMarkIsNotUsedAgain() {
        var memory = Self.memory(pdf: Self.fingerprint)
        memory.markedNames = [ref(Self.derivedName)]
        guard case .create(let new) = decision(memory, Self.deck("a")) else {
            Issue.record("No new record")
            return
        }
        #expect(new.name != Self.derivedName)
    }

    // MARK: - Which account decides

    @Test func entriesAreDecidedOnlyAfterAFinishedFetch() {
        var memory = Self.memory()
        #expect(memory.decidingAccount() == Self.account)
        memory.fetches[Self.account]?.isRunning = true
        #expect(memory.decidingAccount() == nil)
        memory.fetches = [:]
        #expect(memory.decidingAccount() == nil)
    }

    @Test func aStampedEntryIsDecidedOnlyInItsAccount() {
        var memory = Self.memory()
        #expect(memory.mayDecide(Self.entry, in: Self.account))
        memory.released[Self.entry] = "other"
        #expect(!memory.mayDecide(Self.entry, in: Self.account))
        #expect(memory.mayDecide(Self.entry, in: "other"))
    }

    @Test func aLinkWinsOverAStamp() {
        var memory = Self.memory([SyncLink(name: "record", entryID: Self.entry)])
        memory.released[Self.entry] = "other"
        #expect(memory.account(of: Self.entry) == .linked(ref("record")))
        #expect(!memory.mayDecide(Self.entry, in: "other"))
    }

    // MARK: - Deletions

    struct DeletedCase: Sendable {
        var cause: CompanionDeletionCause
        var isEnabled = true
        var isOtherAccount = false
        var isInICloud = true
        var expected: SyncMemory.DeletedEntryRecord
    }

    /// Only a deletion by the user, with sync on, of a record of the current account that iCloud
    /// may hold, reaches the other devices.
    @Test(arguments: [
        DeletedCase(cause: .user, expected: .marks),
        DeletedCase(cause: .user, isInICloud: false, expected: .forgets),
        DeletedCase(cause: .user, isOtherAccount: true, expected: .releases),
        DeletedCase(cause: .user, isOtherAccount: true, isInICloud: false, expected: .releases),
        DeletedCase(cause: .user, isEnabled: false, expected: .keeps),
        DeletedCase(cause: .user, isEnabled: false, isOtherAccount: true, expected: .keeps),
        DeletedCase(cause: .expired, expected: .checksExpiry),
        DeletedCase(cause: .expired, isEnabled: false, expected: .checksExpiry),
        DeletedCase(cause: .replaced(by: UUID()), expected: .keeps),
        DeletedCase(cause: .sync, expected: .keeps),
    ])
    func theRecordOfADeletedEntry(_ row: DeletedCase) throws {
        var memory = Self.memory()
        memory.isEnabled = row.isEnabled
        var link = SyncLink(name: "record", entryID: Self.entry)
        if row.isInICloud { link.fetched = try Self.server("record", SyncSample.record(Self.deck("a"))) }
        let ref = SyncLinkRef(account: row.isOtherAccount ? "other" : Self.account, name: "record")
        #expect(memory.record(ofDeleted: link, at: ref, cause: row.cause) == row.expected)
    }

    @Test func withoutASignedInAccountADeletionStillMarks() throws {
        var memory = Self.memory()
        memory.transportStatus = .paused(.signedOut, accountID: nil)
        let link = SyncLink(name: "record", entryID: Self.entry, fetched: try Self.server("record", SyncSample.record(Self.deck("a"))))
        #expect(memory.record(ofDeleted: link, at: ref("record"), cause: .user) == .marks)
    }

    private func payload(for link: SyncLink) -> SyncDeletionPayload {
        SyncDeletionPayload(for: link, carriesDrawings: true, at: SyncSample.time(50).date, joiningNotes: SyncSample.join)
    }

    private func isMark(_ payload: Data) -> Bool {
        if case .deletionMark = SyncRecord.read(payload).decoding { true } else { false }
    }

    private func deletedLink(base: SyncRecord?, fetched: SyncServerRecord?) -> SyncLink {
        var link = SyncLink(name: "record", fetched: fetched)
        link.base = base
        link.due = .deletionMark
        return link
    }

    @Test func whatThisDeviceSawIsReplacedByAMark() throws {
        let record = SyncSample.record(Self.deck("a"))
        guard case .send(let outgoing, link: nil) = payload(for: deletedLink(base: record, fetched: try Self.server("record", record))) else {
            Issue.record("No mark")
            return
        }
        #expect(isMark(outgoing.payload) && outgoing.changeTag == "tag")
    }

    @Test func aSendThatWasNeverConfirmedGetsAMarkWithoutATag() {
        guard case .send(let outgoing, link: nil) = payload(for: deletedLink(base: nil, fetched: nil)) else {
            Issue.record("No mark")
            return
        }
        #expect(isMark(outgoing.payload) && outgoing.changeTag == nil)
    }

    @Test func whatThisDeviceNeverSawStays() throws {
        let base = SyncSample.record(Self.deck("a"))
        let grown = SyncedDeck(notes: [0: SyncSample.note("a"), 1: SyncSample.note("new")], lastOpened: SyncSample.time(1))
        let dates = SyncChangeDates().stamped(from: base.content, to: grown, at: SyncSample.time(40).date)
        let link = deletedLink(base: base, fetched: try Self.server("record", SyncSample.record(grown, dates)))
        guard case .send(let outgoing, link: let changed?) = payload(for: link), case .record(let rest) = SyncRecord.read(outgoing.payload).decoding else {
            Issue.record("No rest")
            return
        }
        #expect(rest.content.notes[1]?.text == SyncSample.text("new"))
        #expect(rest.content.notes[0]?.text != SyncSample.text("a"))
        #expect(changed.local == rest && changed.due == .deletionMark)
    }

    @Test func withoutABaseNothingIsRemoved() throws {
        let fetched = try Self.server("record", SyncSample.record(Self.deck("a")))
        guard case .ends(let link) = payload(for: deletedLink(base: nil, fetched: fetched)) else {
            Issue.record("It does not end")
            return
        }
        #expect(link.due == nil && link.fetched == fetched)
    }

    /// The confirmation of what this device sent for the deletion was lost: iCloud has it already.
    @Test func whatWasSentForTheDeletionEndsIt() throws {
        let rest = SyncSample.record(Self.deck("new"))
        var link = deletedLink(base: SyncSample.record(Self.deck("a")), fetched: try Self.server("record", rest))
        link.local = rest
        guard case .ends(let ended) = payload(for: link) else {
            Issue.record("It does not end")
            return
        }
        #expect(ended.due == nil && ended.base == nil && ended.local == nil)
    }

    @Test func aRecordWithNothingThisDeviceSawStaysAsItIs() throws {
        let base = SyncSample.record(Self.empty)
        let other = Self.deck("new")
        let dates = SyncChangeDates().stamped(from: base.content, to: other, at: SyncSample.time(40).date)
        var link = deletedLink(base: base, fetched: try Self.server("record", SyncSample.record(other, dates)))
        link.unconfirmed = [try SyncSentRecord(record: base, lineage: .replacing(nil))]
        guard case .ends(let ended) = payload(for: link) else {
            Issue.record("It does not end")
            return
        }
        #expect(ended.due == nil && ended.unconfirmed.isEmpty && ended.fetched == link.fetched)
    }

    /// A page the deletion empties and another device changed keeps that change whole, so a
    /// deletion never needs two notes to be joined.
    @Test func aNoteAnotherDeviceChangedStaysWithoutAJoin() throws {
        let base = SyncSample.record(Self.deck("a"))
        let changed = Self.deck("a|b")
        let dates = SyncChangeDates().stamped(from: base.content, to: changed, at: SyncSample.time(40).date)
        let link = deletedLink(base: base, fetched: try Self.server("record", SyncSample.record(changed, dates)))
        let payload = SyncDeletionPayload(for: link, carriesDrawings: true, at: SyncSample.time(50).date, joiningNotes: { _, _ in nil })
        guard case .ends(let ended) = payload else {
            Issue.record("It does not end: \(payload)")
            return
        }
        #expect(ended.fetched == link.fetched)
    }

    @Test(arguments: [(laterVersion, SyncHoldReason.unreadableRecord(isLaterVersion: true)), (damaged, .unreadableRecord(isLaterVersion: false)), (Data(), .notDownloaded)])
    func anUnreadableRecordHoldsTheDeletion(payload data: Data, reason: SyncHoldReason) {
        guard case .held(let found) = payload(for: deletedLink(base: nil, fetched: Self.server("record", data))) else {
            Issue.record("Not held")
            return
        }
        #expect(found == reason)
    }

    @Test func aRecordThatIsMarkedAlreadyNeedsNoSecondMark() throws {
        let mark = try SyncRecord.deletionMark(deletedAt: SyncSample.time(5), lineage: .replacing(nil))
        guard case .isMarked = payload(for: deletedLink(base: nil, fetched: Self.server("record", mark))) else {
            Issue.record("Not marked")
            return
        }
    }

    // MARK: - Status

    @Test func theStatusFollowsFromTheMemory() {
        var memory = Self.memory()
        #expect(memory.currentStatus().state == .upToDate)

        memory.hasUnstoredState = true
        #expect(memory.currentStatus().state == .syncing)
        memory.hasUnstoredState = false

        memory.failingRecords[Self.account] = ["record"]
        #expect(memory.currentStatus().state == .notResponding)
        memory.failingRecords = [:]

        memory.accounts[Self.account]?.isRemovedFromICloud = true
        #expect(memory.currentStatus().state == .paused(.removedFromICloud))
        memory.isUnlinkedStateOfLaterVersion = true
        #expect(memory.currentStatus().state == .paused(.needsNewerVersion))

        memory.transportStatus = nil
        #expect(memory.currentStatus().state == .syncing)
        memory.isEnabled = false
        #expect(memory.currentStatus().state == .paused(.switchedOff))
    }

    @Test func aHeldSendIsANoteAndNotSyncing() {
        var link = SyncLink(name: "record", entryID: Self.entry)
        link.due = .send
        var memory = Self.memory([link])
        #expect(memory.currentStatus().state == .syncing)

        memory.held[ref("record")] = .cannotMerge(page: 3)
        let status = memory.currentStatus()
        #expect(status.state == .upToDate)
        #expect(status.exceptions == [Self.entry: .notesNotJoined(page: 3)])
    }

    @Test func aHeldDeletionIsCounted() {
        var memory = Self.memory([deletedLink(base: nil, fetched: Self.server("record", Self.laterVersion))])
        memory.held[ref("record")] = .unreadableRecord(isLaterVersion: true)
        #expect(memory.currentStatus().heldDeletions == [.recordOfLaterVersion: 1])
        #expect(memory.currentStatus().exceptions.isEmpty)
    }

    @Test func entriesOfAnotherAccountAreOfferedUnlessTheyCannotSync() {
        let blocked = UUID()
        var memory = Self.memory()
        memory.released = [Self.entry: "other", blocked: "other"]
        memory.noteTakeable(blocked, .blocked(.unsupportedData))
        let status = memory.currentStatus()
        #expect(status.otherAccountEntryIDs == [Self.entry, blocked])
        #expect(status.takeableEntryIDs == [Self.entry])
        #expect(status.otherAccountQuestionCount == 1)

        memory.accounts[Self.account]?.declinesOtherAccountEntries = true
        #expect(memory.currentStatus().otherAccountQuestionCount == 0)
    }
}

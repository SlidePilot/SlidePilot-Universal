import Foundation
import Testing
@testable import SlidePilotCore

/// Entries of another iCloud account taken into the current one (SYNC-08, ADR 0025, "Account
/// changes"): the release never touches the entry's data or the other account's record.
@Suite
struct SyncEngineAccountTakeoverTests {
    let cloud = FakeCloud()
    let clock = SyncTestClock()

    /// A device whose deck (the original PDF) synced in account A with a note and a drawing.
    private func deviceSyncedInA() async -> SyncDevice {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        device.pdfs[SyncDevice.pdfName] = MatchingPDF.original
        await device.createEntry {
            $0.setNote("one")
            $0.editDrawing(page: 0, adding: [1, 2], removing: [])
        }
        await device.sync()
        return device
    }

    /// Another device that uploads the deck in `account` with this fingerprint and note.
    private func upload(_ fingerprint: DeckFingerprint, note: String, account: String) async {
        let other = await SyncDevice(cloud: cloud, clock: clock, account: account)
        other.pdfs[SyncDevice.pdfName] = fingerprint
        await other.createEntry { $0.setNote(note) }
        await other.sync()
    }

    private func entryID(_ device: SyncDevice) async throws -> UUID {
        try #require(await device.entry()?.id)
    }

    /// Every file of the companion store, by its path.
    private func companionFiles(_ device: SyncDevice) throws -> [String: Data] {
        let root = device.root.appending(path: "Documents")
        var files: [String: Data] = [:]
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = enumerator?.nextObject() as? URL {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            files[url.path(percentEncoded: false)] = try Data(contentsOf: url)
        }
        return files
    }

    // MARK: - The release

    @Test func takingOverKeepsTheEntryByteIdenticalAndUploadsItAsNew() async throws {
        let device = await deviceSyncedInA()
        await device.setStatus(.available(accountID: "B"))
        let id = try await entryID(device)
        #expect(await device.engine.status.exceptions == [id: .otherAccount])
        let before = try companionFiles(device)

        #expect(await device.engine.takeOverOtherAccountEntries(into: "B"))
        await device.settle()
        await device.sync()
        #expect(try companionFiles(device) == before)
        #expect(await cloud.records(account: "B").count == 1)
        #expect(await device.engine.links().values.compactMap { $0 } == [id])
        #expect(await device.engine.status.exceptions.isEmpty)
        #expect(await device.engine.status.otherAccountEntryCount == 0)
    }

    @Test func theOldRecordIsNeverDeletedOrMarkedAlsoAfterSigningBackIn() async throws {
        let device = await deviceSyncedInA()
        let recordInA = try #require(await cloud.records(account: "A").values.first)
        // An edit that never reached A: it goes to B only.
        await device.setStatus(.paused(.noNetwork, accountID: "A"))
        await device.setNote("one|two")
        await device.setStatus(.available(accountID: "B"))
        #expect(await device.engine.takeOverOtherAccountEntries(into: "B"))
        await device.settle()
        await device.sync()

        await device.setStatus(.available(accountID: "A"))
        await device.sync()
        await device.restart()
        await device.sync()
        #expect(await cloud.records(account: "A") == [recordInA.name: recordInA])
        #expect(await device.transport.pending.isEmpty)
        #expect(await device.engine.links() == [recordInA.name: nil])
        // Back in A the entry belongs to B: another account here, and the question is due.
        let id = try await entryID(device)
        #expect(await device.engine.status.exceptions == [id: .otherAccount])
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
        #expect(await device.entry()?.note() == "one|two")
    }

    @Test func theTakenOverEntryAttachesToTheRecordOfItsFile() async throws {
        let device = await deviceSyncedInA()
        await upload(MatchingPDF.copy, note: "b", account: "B")
        await device.setStatus(.available(accountID: "B"))
        #expect(await device.engine.takeOverOtherAccountEntries(into: "B"))
        await device.settle()
        await device.sync()
        #expect(await cloud.records(account: "B").count == 1)
        #expect(Set((await device.entry()?.note() ?? "").split(separator: "|")) == ["one", "b"])
    }

    @Test func theTakenOverEntryIsAskedAboutAnotherVersion() async throws {
        let device = await deviceSyncedInA()
        await upload(MatchingPDF.recompiled, note: "b", account: "B")
        await device.setStatus(.available(accountID: "B"))
        #expect(await device.engine.takeOverOtherAccountEntries(into: "B"))
        await device.settle()
        await device.sync()
        let id = try await entryID(device)
        #expect(await cloud.records(account: "B").count == 1)
        #expect(await device.engine.status.exceptions == [id: .waitingForAnswer])
        #expect(await device.entry()?.note() == "one")
    }

    @Test func onlyTheNamedEntriesAreTakenOver() async throws {
        let device = await deviceSyncedInA()
        device.pdfs["Budget.pdf"] = MatchingPDF.budget
        let budget = await device.createEntry(named: "Budget.pdf") { $0.setNote("costs") }
        await device.sync()
        await device.setStatus(.available(accountID: "B"))
        #expect(await device.engine.status.otherAccountQuestionCount == 2)

        #expect(await device.engine.takeOverOtherAccountEntries([budget.id], into: "B"))
        await device.settle()
        await device.sync()
        let deck = try await entryID(device)
        #expect(await device.engine.status.exceptions == [deck: .otherAccount])
        #expect(await device.engine.links().values.compactMap { $0 } == [budget.id])
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
    }

    // MARK: - The question

    @Test func notNowIsRememberedPerAccountAcrossARelaunch() async throws {
        let device = await deviceSyncedInA()
        await device.setStatus(.available(accountID: "B"))
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
        await device.engine.declineOtherAccountEntries(in: "B")
        #expect(await device.engine.status.otherAccountQuestionCount == 0)

        await device.restart()
        await device.fetch()
        #expect(await device.engine.status.otherAccountQuestionCount == 0)
        // The entry keeps working on the device and stays out of B.
        await device.setNote("one|local")
        await device.sync()
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await device.entry()?.note() == "one|local")

        await device.setStatus(.available(accountID: "C"))
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
    }

    @Test func noQuestionWhileSyncIsOffOrPaused() async throws {
        let device = await deviceSyncedInA()
        await device.setStatus(.paused(.noNetwork, accountID: "B"))
        #expect(await device.engine.status.otherAccountQuestionCount == 0)
        #expect(await device.engine.status.exceptions.isEmpty)
        #expect(await device.engine.takeOverOtherAccountEntries(into: "B") == false)
        await device.setEnabled(false)
        await device.setStatus(.available(accountID: "B"))
        #expect(await device.engine.status.otherAccountQuestionCount == 0)
        #expect(await device.engine.status.exceptions.isEmpty)
        #expect(await device.engine.status.otherAccountEntryCount == 1)
    }

    /// The fresh-fetch mark of #441 is cleared by the account change: the question and a
    /// takeover wait for the new account's first finished fetch. A takeover asked for before it
    /// is refused visibly (`false`) and changes nothing.
    @Test func afterAnAccountChangeBothWaitForTheFirstFetch() async throws {
        let device = await deviceSyncedInA()
        await upload(MatchingPDF.copy, note: "b", account: "B")
        await device.transport.setFailsFetches(true)
        await device.setStatus(.available(accountID: "B"))
        let id = try await entryID(device)
        #expect(await device.engine.status.exceptions == [id: .otherAccount])
        #expect(await device.engine.status.otherAccountQuestionCount == 0)
        #expect(await device.engine.status.takeableEntryIDs == [id])
        #expect(await device.engine.status.canTakeOver == false)
        #expect(await device.engine.takeOverOtherAccountEntries(into: "B") == false)
        await device.settle()
        #expect(await device.engine.status.otherAccountEntryCount == 1)
        #expect(await device.transport.pending.isEmpty)

        await device.transport.setFailsFetches(false)
        await device.fetch()
        #expect(await device.engine.status.canTakeOver)
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
        #expect(await device.engine.takeOverOtherAccountEntries(into: "B"))
        await device.settle()
        await device.sync()
        // The fetched record of the same file was known in time: one record in B, not two.
        #expect(await cloud.records(account: "B").count == 1)
    }

    /// The answer belongs to the account where it was asked: after a switch, neither a takeover
    /// nor Not Now applies to the account signed in now.
    @Test func anAnswerForAnotherAccountChangesNothing() async throws {
        let device = await deviceSyncedInA()
        await device.setStatus(.available(accountID: "B"))
        #expect(await device.engine.status.accountID == "B")
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
        await device.setStatus(.available(accountID: "C"))

        #expect(await device.engine.takeOverOtherAccountEntries(into: "B") == false)
        await device.engine.declineOtherAccountEntries(in: "B")
        await device.settle()
        await device.sync()
        #expect(await cloud.records(account: "C").isEmpty)
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
        #expect(await device.engine.status.otherAccountEntryCount == 1)
    }

    /// An entry that holds data a record cannot hold stays with its account: released, it would
    /// sync nowhere and drop out of the list of exceptions.
    @Test func anEntryThatCannotSyncIsNotReleased() async throws {
        let device = await deviceSyncedInA()
        await device.setStatus(.available(accountID: "B"))
        await device.edit { $0.notes = CompanionNotes(format: .init(rawValue: "later"), pages: [Data("x".utf8)]) }
        let id = try await entryID(device)
        #expect(await device.engine.status.otherAccountQuestionCount == 0)
        #expect(await device.engine.status.takeableEntryIDs.isEmpty)
        // Counted once, as another account's entry.
        #expect(await device.engine.status.otherAccountEntryCount == 1)
        #expect(await device.engine.status.heldEntryCount == 0)
        // Its note says that an update helps, not that this account can take it.
        #expect(await device.engine.status.exceptions == [id: .otherAccountCannotSync(.laterAppVersion)])

        #expect(await device.engine.takeOverOtherAccountEntries([id], into: "B"))
        await device.settle()
        await device.sync()
        #expect(await device.engine.status.exceptions == [id: .otherAccountCannotSync(.laterAppVersion)])
        #expect(await device.engine.links().isEmpty)
        #expect(await cloud.records(account: "B").isEmpty)
    }

    /// The current account reports why it holds an entry back (SYNC-08): notes of a later format
    /// need an update, data out of range cannot sync.
    @Test func anEntryHeldInTheCurrentAccountReportsWhy() async throws {
        let device = await deviceSyncedInA()
        let id = try await entryID(device)
        await device.edit { $0.notes = CompanionNotes(format: .init(rawValue: "later"), pages: [Data("x".utf8)]) }
        await device.sync()
        #expect(await device.engine.status.exceptions == [id: .cannotSync(.laterAppVersion)])

        await device.edit { $0.notes = CompanionNotes(format: .rtf, pages: [Data("x".utf8)], separatePages: [200_000]) }
        await device.sync()
        #expect(await device.engine.status.exceptions == [id: .cannotSync(.unsupportedData)])

        // Paused as a whole: no entry reports a reason, the status row says why.
        await device.setStatus(.paused(.noNetwork, accountID: "A"))
        #expect(await device.engine.status.exceptions.isEmpty)
    }

    // MARK: - Switching back and later versions

    @Test func takingOverAgainAfterSwitchingBackRejoinsTheOldRecord() async throws {
        let device = await deviceSyncedInA()
        let nameInA = try #require(await cloud.records(account: "A").keys.first)
        await device.setStatus(.available(accountID: "B"))
        await device.engine.takeOverOtherAccountEntries(into: "B")
        await device.settle()
        await device.sync()

        await device.setStatus(.available(accountID: "A"))
        #expect(await device.engine.takeOverOtherAccountEntries(into: "A"))
        await device.settle()
        await device.sync()
        let id = try await entryID(device)
        #expect(await device.engine.links() == [nameInA: id])
        #expect(await cloud.records(account: "A").count == 1)
        #expect(await cloud.records(account: "B").count == 1)
        #expect(await device.engine.status.otherAccountEntryCount == 0)
    }

    @Test func anAccountOfALaterVersionIsLeftAlone() async throws {
        let device = await deviceSyncedInA()
        let syncFolder = device.root.appending(path: "Sync")
        let accountFolder = try #require(try FileManager.default.contentsOfDirectory(at: syncFolder, includingPropertiesForKeys: nil).first)
        let later = Data(#"{"formatVersion": 99, "accountID": "A"}"#.utf8)
        try later.write(to: accountFolder.appending(path: "account.json"))
        let records = try FileManager.default.contentsOfDirectory(at: accountFolder.appending(path: "records"), includingPropertiesForKeys: nil)
        let recordFiles = try Dictionary(uniqueKeysWithValues: records.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
        await device.restart()

        await device.setStatus(.available(accountID: "B"))
        await device.engine.takeOverOtherAccountEntries(into: "B")
        await device.engine.declineOtherAccountEntries(in: "B")
        await device.settle()
        await device.sync()
        #expect(try Data(contentsOf: accountFolder.appending(path: "account.json")) == later)
        let after = try FileManager.default.contentsOfDirectory(at: accountFolder.appending(path: "records"), includingPropertiesForKeys: nil)
        #expect(try Dictionary(uniqueKeysWithValues: after.map { ($0.lastPathComponent, try Data(contentsOf: $0)) }) == recordFiles)
        #expect(await device.engine.status.otherAccountQuestionCount == 0)
        // Sync is paused as a whole: nothing reaches B either.
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await device.engine.status.state == .paused(.needsNewerVersion))
    }
}

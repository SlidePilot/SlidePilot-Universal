import Foundation
import Testing
@testable import SlidePilotCore

/// An entry that loses its link stays with the account it belonged to (SYNC-08, ADR 0025,
/// "Account changes"): nothing of it goes up into another account without a takeover.
@Suite
struct SyncEngineAccountSafetyTests {
    let cloud = FakeCloud()
    let clock = SyncTestClock()

    private func device(account: String? = "A") async -> SyncDevice {
        let device = await SyncDevice(cloud: cloud, clock: clock, account: account)
        device.pdfs[SyncDevice.pdfName] = MatchingPDF.original
        return device
    }

    /// Two devices of account A that share the talk with the note "one".
    private func twoDevicesInA() async -> (SyncDevice, SyncDevice) {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let second = await device()
        await second.createEntry()
        await second.sync()
        return (first, second)
    }

    private func notes(inAccount account: String) async -> [String] {
        await cloud.decodedRecords(account: account).map { String(decoding: $0.content.notes[0]?.text ?? Data(), as: UTF8.self) }
    }

    // MARK: - A1: the data removed from iCloud, the encrypted data reset

    @Test func afterARemovalFromICloudNothingGoesIntoAnotherAccount() async throws {
        let (first, second) = await twoDevicesInA()
        let id = try #require(await first.entry()?.id)
        await cloud.removeAll(account: "A")
        for device in [first, second] {
            await device.transport.deliver(.removedFromICloud(accountID: "A"))
            await device.settle()
        }

        await first.setStatus(.available(accountID: "B"))
        for _ in 0..<2 { await first.sync() }
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await first.engine.status.otherAccountEntryIDs == [id])
        #expect(await first.engine.status.takeableEntryIDs == [id])
        #expect(await first.entry()?.note() == "one")

        // Back in A after the other device turned sync on again: one record, matched.
        await second.setEnabled(true)
        await second.sync()
        #expect(await cloud.records(account: "A").count == 1)
        await first.setStatus(.available(accountID: "A"))
        await first.setEnabled(true)
        for _ in 0..<2 { await first.sync() }
        #expect(await cloud.records(account: "A").count == 1)
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await first.engine.links().values.compactMap { $0 } == [id])
        #expect(await first.engine.status.otherAccountEntryIDs.isEmpty)
        #expect(await notes(inAccount: "A") == ["one"])
    }

    @Test func afterARemovalTheEntryUploadsAgainInItsOwnAccountAlone() async throws {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        let name = try #require(await cloud.records().keys.first)
        await cloud.removeAll(account: "A")
        await first.transport.deliver(.removedFromICloud(accountID: "A"))
        await first.settle()
        await first.restart()
        await first.setEnabled(true)
        for _ in 0..<2 { await first.sync() }
        // The derived name again: the file's hash, kept as the entry's fingerprint.
        #expect(Array(await cloud.records().keys) == [name])
        #expect(await notes(inAccount: "A") == ["one"])
    }

    @Test func afterARemovalATakeoverStillSyncsWithTheOtherAccount() async throws {
        let first = await device()
        let entry = await first.createEntry { $0.setNote("one") }
        await first.sync()
        await cloud.removeAll(account: "A")
        await first.transport.deliver(.removedFromICloud(accountID: "A"))
        await first.settle()
        await first.setStatus(.available(accountID: "B"))
        await first.sync()
        #expect(await first.engine.takeOverOtherAccountEntries(into: "B"))
        await first.settle()
        for _ in 0..<2 { await first.sync() }
        #expect(await notes(inAccount: "B") == ["one"])
        #expect(await first.engine.links().values.compactMap { $0 } == [entry.id])
    }

    @Test func afterAnEncryptedDataResetNothingGoesIntoAnotherAccount() async throws {
        let (first, second) = await twoDevicesInA()
        let id = try #require(await first.entry()?.id)
        await cloud.removeAll(account: "A")
        await first.transport.deliver(.encryptedDataReset(accountID: "A"))
        await first.settle()

        await first.setStatus(.available(accountID: "B"))
        for _ in 0..<2 { await first.sync() }
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await first.engine.status.otherAccountEntryIDs == [id])

        await second.transport.deliver(.encryptedDataReset(accountID: "A"))
        await second.settle()
        await second.sync()
        #expect(await cloud.records(account: "A").count == 1)
        await first.setStatus(.available(accountID: "A"))
        for _ in 0..<2 { await first.sync() }
        #expect(await cloud.records(account: "A").count == 1)
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await first.engine.links().values.compactMap { $0 } == [id])
        #expect(await notes(inAccount: "A") == ["one"])
    }

    @Test func afterAnEncryptedDataResetAndARestartNothingGoesIntoAnotherAccount() async throws {
        let first = await device()
        await first.createEntry { $0.setNote("one") }
        await first.sync()
        await cloud.removeAll(account: "A")
        await first.transport.deliver(.encryptedDataReset(accountID: "A"))
        await first.settle()
        await first.transport.setStatus(.available(accountID: "B"))
        await first.restart()
        for _ in 0..<2 { await first.sync() }
        #expect(await cloud.records(account: "B").isEmpty)
        await first.setStatus(.available(accountID: "A"))
        for _ in 0..<2 { await first.sync() }
        #expect(await notes(inAccount: "A") == ["one"])
    }

    // MARK: - A3: an account file that cannot be read

    private func accountFolder(of device: SyncDevice) throws -> URL {
        let folder = device.root.appending(path: "Sync").appending(path: SyncStateStore.folderName(of: "A"))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "account.json").path(percentEncoded: false)))
        return folder
    }

    /// Its links are not lost: their entries stay out of other accounts, and once the account
    /// signs in again its links are loaded before a new account file is written.
    @Test func anUnreadableAccountFileKeepsItsEntriesOutOfOtherAccounts() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        let name = try #require(await cloud.records().keys.first)
        let folder = try accountFolder(of: device)
        await device.engine.stop()
        try Data("{".utf8).write(to: folder.appending(path: "account.json"))
        await device.transport.setStatus(.available(accountID: "B"))
        await device.restart()
        for _ in 0..<2 { await device.sync() }
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await device.engine.status.otherAccountEntryIDs == [entry.id])

        await device.setStatus(.available(accountID: "A"))
        for _ in 0..<2 { await device.sync() }
        #expect(await device.engine.links() == [name: entry.id])
        #expect(await cloud.records().count == 1)
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await device.engine.status.otherAccountEntryIDs.isEmpty)
        let accounts = await SyncStateStore(directory: device.root.appending(path: "Sync")).loadState().accounts
        #expect(accounts.first { $0.accountID == "A" }?.links[name]?.entryID == entry.id)
    }

    /// An apply cut short by a crash in an account whose file could not be read at the next
    /// launch is finished when the account comes back, as at a launch: its link syncs again in
    /// the same run.
    @Test func aRecoveredAccountFinishesAnApplyCutShortByACrash() async throws {
        let (first, second) = await twoDevicesInA()
        await first.setNote("remote")
        await first.sync()
        second.crashes.crash(at: .entryWritten)
        await second.fetch()
        #expect(second.crashes.didCrash)
        try Data("{".utf8).write(to: try accountFolder(of: second).appending(path: "account.json"))
        await second.transport.setStatus(.available(accountID: "B"))
        await second.restart()
        for _ in 0..<2 { await second.sync() }

        await second.setStatus(.available(accountID: "A"))
        for _ in 0..<2 { await second.sync() }
        await second.setNote("local")
        await second.sync()
        await first.sync()
        #expect(await first.entry()?.note() == "local")
        #expect(await notes(inAccount: "A") == ["local"])
    }

    /// A deletion by the user while the account's file could not be read reaches iCloud once
    /// the account signs in again: its link is not ended as one whose entry is merely missing.
    @Test func aDeletionWhileTheAccountFileCouldNotBeReadSendsItsMark() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        let name = try #require(await cloud.records().keys.first)
        await device.engine.stop()
        try Data("{".utf8).write(to: try accountFolder(of: device).appending(path: "account.json"))
        await device.transport.setStatus(.available(accountID: "B"))
        await device.restart()
        for _ in 0..<2 { await device.sync() }
        await device.companions.delete(entry.id)
        await device.settle()

        await device.setStatus(.available(accountID: "A"))
        for _ in 0..<2 { await device.sync() }
        #expect(await cloud.marks() == [name])
    }

    /// The same account signs in again: its links are loaded, and every record is fetched again.
    @Test func anUnreadableAccountFileIsRebuiltFromItsLinks() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        let name = try #require(await cloud.records().keys.first)
        let folder = try accountFolder(of: device)
        await device.engine.stop()
        try Data("{".utf8).write(to: folder.appending(path: "account.json"))
        await device.restart()
        for _ in 0..<2 { await device.sync() }
        await device.setNote("two")
        await device.sync()
        #expect(await device.engine.links() == [name: entry.id])
        #expect(await cloud.records().count == 1)
        #expect(await notes(inAccount: "A") == ["two"])
        #expect(await device.transport.refetchAllRequests == ["A"])
        await device.restart()
        await device.sync()
        #expect(await device.transport.refetchAllRequests == ["A"], "Rebuilt: no full fetch at the next launch")
    }

    /// Recovered with its links, the account's entries are its own again at once: a removal from
    /// iCloud before the first fetch does not leave them stamped for an unknown account, so they
    /// are not offered for a takeover in their own account (issue 453).
    @Test func aRecoveredAccountTakesBackTheUnknownStampOfItsEntries() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        let folder = try accountFolder(of: device)
        await device.engine.stop()
        try Data("{".utf8).write(to: folder.appending(path: "account.json"))
        await device.restart()
        await device.settle()
        await cloud.removeAll(account: "A")
        await device.transport.deliver(.removedFromICloud(accountID: "A"))
        await device.settle()
        await device.restart()
        await device.setEnabled(true)
        for _ in 0..<2 { await device.sync() }
        #expect(await device.engine.status.otherAccountEntryIDs.isEmpty)
        #expect(await device.engine.links().values.compactMap { $0 } == [entry.id])
        #expect(await notes(inAccount: "A") == ["one"])
    }

    /// Two links of one entry (left by such a file): one stays, the other keeps its record.
    @Test func twoLinksOfOneEntryBecomeOne() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        let name = try #require(await cloud.records().keys.first)
        await device.engine.stop()
        let store = SyncStateStore(directory: device.root.appending(path: "Sync"))
        await store.saveAccount(SyncAccountState(accountID: "B"))
        let fetched = SyncFetchedRecord(name: "other", payload: try #require(await cloud.records()[name]?.payload), changeTag: "x")
        await store.save(SyncLink(name: "other", entryID: entry.id, fetched: SyncServerRecord(fetched)), accountID: "B")
        await device.restart()
        await device.sync()
        let links = await store.loadState().accounts.flatMap { $0.links.values }.filter { $0.entryID == entry.id }
        #expect(links.count == 1)
        #expect(await store.loadState().accounts.first { $0.accountID == "B" }?.links["other"] != nil)
        #expect(await device.engine.links() == [name: entry.id])
        #expect(await cloud.records(account: "B").isEmpty)
    }

    // MARK: - A5: the takeover stamp, one rule for what can be taken

    /// A takeover into B stopped after its stamp, before the release: a save of the old link
    /// while a third account is signed in does not end the takeover.
    @Test func aTakeoverStampSurvivesASaveOfTheOldLinkInAThirdAccount() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        await device.engine.stop()
        let store = SyncStateStore(directory: device.root.appending(path: "Sync"))
        var kept: [UUID: SyncPDF] = [:]
        for state in await store.loadState().accounts {
            for link in state.links.values where link.entryID == entry.id {
                kept[entry.id] = link.ownPDF
            }
        }
        await store.saveUnlinkedPDFs(kept, releasedFor: [entry.id: "B"])
        await device.transport.setStatus(.available(accountID: "C"))
        await device.restart()
        await device.sync()
        // A changed fingerprint saves the old link of A.
        _ = await device.engine.pdfDidOpen(entry: entry.id, pdf: MatchingPDF.pdf(MatchingPDF.copy))
        await device.settle()
        await device.setNote("two")
        await device.sync()
        #expect(await cloud.records(account: "C").isEmpty)

        await device.setStatus(.available(accountID: "B"))
        for _ in 0..<2 { await device.sync() }
        #expect(await notes(inAccount: "B") == ["two"])
        #expect(await notes(inAccount: "A") == ["one"])
        #expect(await cloud.records(account: "C").isEmpty)
    }

    /// A takeover into B while A's account file could not be read: when A signs in again, its
    /// old link of the entry goes, and the takeover stays.
    @Test func aRecoveredAccountDoesNotUndoATakeover() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        let folder = try accountFolder(of: device)
        await device.engine.stop()
        try Data("{".utf8).write(to: folder.appending(path: "account.json"))
        await device.transport.setStatus(.available(accountID: "B"))
        await device.restart()
        await device.sync()
        #expect(await device.engine.takeOverOtherAccountEntries(into: "B"))
        await device.settle()
        for _ in 0..<2 { await device.sync() }
        #expect(await notes(inAccount: "B") == ["one"])

        await device.setStatus(.available(accountID: "A"))
        for _ in 0..<2 { await device.sync() }
        #expect(await device.engine.links().values.compactMap { $0 }.isEmpty)
        await device.setNote("two")
        await device.setStatus(.available(accountID: "B"))
        for _ in 0..<2 { await device.sync() }
        #expect(await device.engine.links().values.compactMap { $0 } == [entry.id])
        #expect(await notes(inAccount: "B") == ["two"])
        #expect(await notes(inAccount: "A") == ["one"])
    }

    /// A link file is never removed while the stamp that protects its entry is not on disk: a
    /// restart before the stamp is written leaves the link, and nothing goes into B. Without the
    /// restart the link ends once the stamp is written.
    @Test(arguments: [false, true])
    func aLinkStaysUntilTheStampOfItsEntryIsWritten(restarts: Bool) async throws {
        let (first, _) = await twoDevicesInA()
        let id = try #require(await first.entry()?.id)
        await cloud.removeAll(account: "A")
        first.writeFailures.file = "unlinked-pdfs.json"
        first.writeFailures.isOn = true
        await first.transport.deliver(.removedFromICloud(accountID: "A"))
        await first.settle()
        let store = SyncStateStore(directory: first.root.appending(path: "Sync"))
        #expect(await store.loadState().accounts.first { $0.accountID == "A" }?.links.values.contains { $0.entryID == id } == true)
        if restarts { await first.restart() }
        first.writeFailures.isOn = false

        await first.setStatus(.available(accountID: "B"))
        for _ in 0..<2 { await first.sync() }
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await first.engine.status.otherAccountEntryIDs == [id])
        #expect(await first.entry()?.note() == "one")
        if !restarts {
            #expect(await store.loadState().accounts.first { $0.accountID == "A" }?.links.values.contains { $0.entryID == id } == false)
        }
    }

    /// Whether the entry has a link or a stamp on disk (ADR 0025, "an entry that ever belonged to
    /// an account always has a link or a stamp on disk").
    private func isKeptOnDisk(_ id: UUID, of device: SyncDevice) async -> Bool {
        let store = SyncStateStore(directory: device.root.appending(path: "Sync"))
        if await store.loadState().accounts.contains(where: { $0.links.values.contains { $0.entryID == id } }) { return true }
        return await store.loadReleasedAccounts()?[id] != nil
    }

    /// A stamp ends only once the link of its entry is on disk: a link write that fails and a
    /// kill before it is retried leave the stamp, and nothing goes into a third account.
    @Test func aStampStaysUntilTheLinkOfItsEntryIsWritten() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        // Released for B and not decided there yet, as a takeover leaves it.
        await device.engine.stop()
        let store = SyncStateStore(directory: device.root.appending(path: "Sync"))
        for state in await store.loadState().accounts {
            for var link in state.links.values where link.entryID == entry.id {
                await store.saveUnlinkedPDFs([entry.id: try #require(link.ownPDF)], releasedFor: [entry.id: "B"])
                link.unlink()
                await store.save(link, accountID: state.accountID)
            }
        }
        await device.transport.setStatus(.available(accountID: "B"))
        device.writeFailures.file = "records"
        device.writeFailures.isOn = true
        await device.restart()
        await device.sync()
        #expect(await isKeptOnDisk(entry.id, of: device))
        // Killed before the link is written.
        await device.engine.stop()
        device.writeFailures.isOn = false
        #expect(await isKeptOnDisk(entry.id, of: device))

        await device.transport.setStatus(.available(accountID: "C"))
        await device.restart()
        for _ in 0..<2 { await device.sync() }
        #expect(await cloud.records(account: "C").isEmpty)
        await device.setStatus(.available(accountID: "B"))
        for _ in 0..<2 { await device.sync() }
        #expect(await notes(inAccount: "B") == ["one"])
        #expect(await device.engine.links().values.compactMap { $0 } == [entry.id])
    }

    /// While sync waits after a removal from iCloud, a record another device uploaded again
    /// never replaces a link whose end waits for the stamp of its entry.
    @Test func aRecordUploadedAgainKeepsALinkWhoseStampIsNotWritten() async throws {
        let (first, second) = await twoDevicesInA()
        let id = try #require(await first.entry()?.id)
        await cloud.removeAll(account: "A")
        first.writeFailures.file = "unlinked-pdfs.json"
        first.writeFailures.isOn = true
        await first.transport.deliver(.removedFromICloud(accountID: "A"))
        await first.settle()
        await second.transport.deliver(.removedFromICloud(accountID: "A"))
        await second.settle()
        await second.setEnabled(true)
        await second.sync()
        #expect(await cloud.records(account: "A").count == 1)
        await first.fetch()
        // Killed before the stamp is written.
        await first.engine.stop()
        first.writeFailures.isOn = false
        #expect(await isKeptOnDisk(id, of: first))

        await first.transport.setStatus(.available(accountID: "B"))
        await first.restart()
        for _ in 0..<2 { await first.sync() }
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await first.entry()?.note() == "one")
    }

    /// A link end that waits for its stamp belongs to its entry: when that entry is deleted and
    /// another entry gets a link under the same record name meanwhile, the late end leaves the
    /// new link alone.
    @Test func aWaitingLinkEndLeavesALaterEntryOfTheSameNameAlone() async throws {
        let device = await device()
        let first = await device.createEntry { $0.setNote("one") }
        await device.sync()
        let name = try #require(await cloud.records().keys.first)
        await cloud.removeAll(account: "A")
        device.writeFailures.file = "unlinked-pdfs.json"
        device.writeFailures.isOn = true
        await device.transport.deliver(.encryptedDataReset(accountID: "A"))
        await device.settle()
        #expect(await device.engine.links() == [name: first.id], "The end waits for the stamp")
        await device.companions.delete(first.id)
        await device.settle()
        await device.send()
        let second = await device.createEntry { $0.setNote("two") }
        await device.sync()
        #expect(await device.engine.links() == [name: second.id])

        device.writeFailures.isOn = false
        await device.settle()
        #expect(await device.engine.links() == [name: second.id])
        let store = SyncStateStore(directory: device.root.appending(path: "Sync"))
        #expect(await store.loadState().accounts.first { $0.accountID == "A" }?.links[name]?.entryID == second.id)
        #expect(await store.loadReleasedAccounts()?[second.id] == nil)
    }

    // MARK: - A damaged link file

    /// Breaks the link file of the device's one record.
    private func damageLinkFile(of device: SyncDevice) async throws {
        let name = try #require(await cloud.records().keys.first)
        await device.engine.stop()
        let file = try accountFolder(of: device).appending(path: "records").appending(path: SyncStateStore.fileName(of: name) + ".json")
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        try Data("{".utf8).write(to: file)
    }

    /// The entry of a damaged link file is not known to belong to A, yet it may: it stays out of
    /// B, where it can be taken over.
    @Test func anEntryOfADamagedLinkFileStaysOutOfAnotherAccount() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        try await damageLinkFile(of: device)
        await device.transport.setStatus(.available(accountID: "B"))
        await device.restart()
        for _ in 0..<2 { await device.sync() }
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await device.engine.status.otherAccountEntryIDs == [entry.id])
        #expect(await device.engine.status.takeableEntryIDs == [entry.id])

        // Back in A after a relaunch: it heals, one record.
        let name = try #require(await cloud.records().keys.first)
        await device.transport.setStatus(.available(accountID: "A"))
        await device.restart()
        for _ in 0..<2 { await device.sync() }
        #expect(await device.engine.links() == [name: entry.id])
        #expect(await cloud.records().count == 1)
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await device.engine.status.otherAccountEntryIDs.isEmpty)
    }

    /// The account file and the link file of A both damaged in one downtime: the entry of the
    /// link is not known, yet it may be A's, so it stays out of B.
    @Test func anEntryOfADamagedLinkFileInAFolderWithoutAccountFileStaysOutOfAnotherAccount() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        let folder = try accountFolder(of: device)
        try await damageLinkFile(of: device)
        try Data("{".utf8).write(to: folder.appending(path: "account.json"))
        await device.transport.setStatus(.available(accountID: "B"))
        await device.restart()
        for _ in 0..<2 { await device.sync() }
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await device.engine.status.otherAccountEntryIDs == [entry.id])
        #expect(await device.engine.status.takeableEntryIDs == [entry.id])
        #expect(await device.entry()?.note() == "one")
    }

    /// A damaged link file stamps the entries without link or stamp once: an entry created
    /// later, while sync is off, was not linked in it and stays free at the next launch.
    @Test(arguments: [false, true])
    func aDamagedLinkFileStampsOnlyOnce(damagesAccountFile: Bool) async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        let folder = try accountFolder(of: device)
        try await damageLinkFile(of: device)
        if damagesAccountFile { try Data("{".utf8).write(to: folder.appending(path: "account.json")) }
        await device.transport.setStatus(.available(accountID: "B"))
        await device.restart()
        await device.setEnabled(false)
        let other = await device.createEntry(named: "Other.pdf") { $0.setNote("two") }
        await device.restart()
        let store = SyncStateStore(directory: device.root.appending(path: "Sync"))
        #expect(await store.loadReleasedAccounts()?[other.id] == nil)
        #expect(await store.loadReleasedAccounts()?[entry.id] != nil)

        await device.setEnabled(true)
        for _ in 0..<2 { await device.sync() }
        #expect(await notes(inAccount: "B") == ["two"])
        #expect(await device.engine.status.otherAccountEntryIDs == [entry.id])
    }

    /// In its own account it heals without a question: the full fetch brings its record back,
    /// the entry is linked to it again, and the next launch is complete.
    @Test func anEntryOfADamagedLinkFileHealsInItsAccount() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        let name = try #require(await cloud.records().keys.first)
        try await damageLinkFile(of: device)
        await device.restart()
        for _ in 0..<2 { await device.sync() }
        #expect(await device.transport.refetchAllRequests == ["A"])
        #expect(await device.engine.links() == [name: entry.id])
        #expect(await cloud.records().count == 1)
        #expect(await device.engine.status.otherAccountEntryIDs.isEmpty)
        await device.restart()
        await device.sync()
        #expect(await device.transport.refetchAllRequests == ["A"], "Healed: no full fetch at the next launch")
    }

    /// A file in the records folder that is no link at all: once the full fetch finished, it is
    /// removed, so the next launch is complete.
    @Test func aDamagedLinkFileGoesAfterTheFullFetch() async throws {
        let device = await device()
        await device.createEntry { $0.setNote("one") }
        await device.sync()
        let records = try accountFolder(of: device).appending(path: "records")
        await device.engine.stop()
        let damaged = records.appending(path: "damaged.json")
        try Data("{".utf8).write(to: damaged)
        await device.restart()
        for _ in 0..<2 { await device.sync() }
        #expect(await device.transport.refetchAllRequests == ["A"])
        #expect(!FileManager.default.fileExists(atPath: damaged.path(percentEncoded: false)))
        await device.restart()
        await device.sync()
        #expect(await device.transport.refetchAllRequests == ["A"])
    }

    /// A valid link stored under another file name than its record's counts as damaged at
    /// launch; once the full fetch finished it goes like a damaged one, so later launches do not
    /// fetch everything again.
    @Test func aLinkUnderAWrongFileNameGoesAfterTheFullFetch() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        let name = try #require(await cloud.records().keys.first)
        let records = try accountFolder(of: device).appending(path: "records")
        await device.engine.stop()
        let copy = records.appending(path: "copy.json")
        try FileManager.default.copyItem(at: records.appending(path: SyncStateStore.fileName(of: name) + ".json"), to: copy)
        await device.restart()
        for _ in 0..<2 { await device.sync() }
        #expect(await device.transport.refetchAllRequests == ["A"])
        #expect(!FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)))
        #expect(await device.engine.links() == [name: entry.id])
        await device.restart()
        await device.sync()
        #expect(await device.transport.refetchAllRequests == ["A"], "No full fetch at the next launch")
    }

    /// A fetch that finishes after the full refetch was asked for but is not that refetch (it
    /// was on its way already) proves nothing: the damaged file stays until the full one ends.
    @Test func anEarlierFetchDoesNotEndTheWaitForTheFullRefetch() async throws {
        let device = await device()
        await device.createEntry { $0.setNote("one") }
        await device.sync()
        let records = try accountFolder(of: device).appending(path: "records")
        await device.engine.stop()
        let damaged = records.appending(path: "damaged.json")
        try Data("{".utf8).write(to: damaged)
        await device.restart()
        await device.settle()
        let requests = await device.transport.refetchAllRequests
        await device.transport.deliver(.fetchFinished(accountID: "A"))
        await device.settle()
        #expect(FileManager.default.fileExists(atPath: damaged.path(percentEncoded: false)))
        #expect(requests == ["A"])
    }

    /// Only files that still cannot be read go: never a later version's, nor one written again.
    @Test func onlyStillDamagedLinkFilesAreRemoved() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = SyncStateStore(directory: directory)
        await store.saveAccount(SyncAccountState(accountID: "A"))
        await store.save(SyncLink(name: "good", entryID: UUID()), accountID: "A")
        let records = directory.appending(path: SyncStateStore.folderName(of: "A")).appending(path: "records")
        try Data("{".utf8).write(to: records.appending(path: "damaged.json"))
        try Data(#"{ "formatVersion": 99 }"#.utf8).write(to: records.appending(path: "later.json"))
        try Data(#"{ "formatVersion": 99, "name": "good" }"#.utf8).write(to: records.appending(path: "laterNamed.json"))
        let good = SyncStateStore.fileName(of: "good")
        try FileManager.default.copyItem(at: records.appending(path: good + ".json"), to: records.appending(path: "misnamed.json"))
        await store.removeDamagedLinkFiles(["damaged", "later", "laterNamed", "misnamed", good], accountID: "A")
        let left = try FileManager.default.contentsOfDirectory(atPath: records.path(percentEncoded: false)).sorted()
        #expect(left == ["\(good).json", "later.json", "laterNamed.json"].sorted())
    }

    /// A damaged file whose link came back but could not be written yet stays: removing it would
    /// drop the pending write, and the link would live in memory only.
    @Test func aDamagedLinkFileWithAPendingWriteStays() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let good = SyncStateStore.fileName(of: "good")
        let failures = SyncWriteFailures()
        failures.file = good + ".json"
        failures.isOn = true
        let store = SyncStateStore(directory: directory, writeFails: { failures.fails($0) })
        await store.saveAccount(SyncAccountState(accountID: "A"))
        let records = directory.appending(path: SyncStateStore.folderName(of: "A")).appending(path: "records")
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
        let file = records.appending(path: good + ".json")
        try Data("{".utf8).write(to: file)
        await store.save(SyncLink(name: "good", entryID: UUID()), accountID: "A")
        #expect(await store.hasFailedWrites)
        // The disk works again, but the write was not retried yet.
        failures.isOn = false
        await store.removeDamagedLinkFiles([good], accountID: "A")
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        #expect(await store.hasFailedWrites, "The link is still written later")
    }

    /// Turning sync on again ends the removal from iCloud of the current account only.
    @Test func turningSyncOnEndsOnlyTheCurrentAccountsRemoval() async throws {
        let device = await device()
        await device.createEntry { $0.setNote("one") }
        await device.sync()
        await cloud.removeAll(account: "A")
        await device.transport.deliver(.removedFromICloud(accountID: "A"))
        await device.settle()
        await device.setStatus(.available(accountID: "B"))
        await device.setEnabled(true)
        let accounts = await SyncStateStore(directory: device.root.appending(path: "Sync")).loadState().accounts
        #expect(accounts.first { $0.accountID == "A" }?.isRemovedFromICloud == true)
        await device.setStatus(.available(accountID: "A"))
        #expect(await device.engine.status.state == .paused(.removedFromICloud))
    }

    /// A deleted entry keeps no fingerprint apart: nothing is written for it.
    @Test func aDeletedEntryKeepsNoFingerprint() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        await device.setEnabled(false)
        let writes = device.writeFailures.writes(of: "unlinked-pdfs.json")
        await device.companions.delete(entry.id)
        await device.settle()
        #expect(device.writeFailures.writes(of: "unlinked-pdfs.json") == writes)
        let store = SyncStateStore(directory: device.root.appending(path: "Sync"))
        #expect(await store.loadUnlinkedPDFs()[entry.id] == nil)
    }

    // MARK: - Links that end during a fetch

    /// A deletion mark keeps what the device had not synced, without a link until the fetch ends.
    /// An account change before that end sends nothing of it to the new account, also after a
    /// relaunch there.
    @Test(arguments: [false, true])
    func anEntryAMarkKeptStaysInItsAccount(relaunches: Bool) async throws {
        let (first, second) = await twoDevicesInA()
        await second.setNote("unsynced", page: 1)
        let id = try #require(await first.entry()?.id)
        await first.companions.delete(id)
        await first.settle()
        await first.sync()

        let records = Array(await cloud.records(account: "A").values)
        await second.transport.deliver(.fetched(changed: records, deleted: [], accountID: "A"))
        await second.settle()
        #expect(await second.entry()?.note(page: 1) == "unsynced")
        await second.setStatus(.available(accountID: "B"))
        if relaunches { await second.restart() }
        for _ in 0..<2 { await second.sync() }
        #expect(await cloud.records(account: "B").isEmpty)
        let kept = try #require(await second.entry()?.id)
        #expect(await second.engine.status.otherAccountEntryIDs == [kept])

        // Back in A: it gets a record of its own there, without a question.
        await second.setStatus(.available(accountID: "A"))
        for _ in 0..<2 { await second.sync() }
        #expect(await second.engine.status.otherAccountEntryIDs.isEmpty)
        #expect(await second.engine.links().values.compactMap { $0 } == [kept])
    }

    /// An entry released for B that later holds data a record cannot hold: the status does not
    /// offer it to a third account, as a takeover would not take it.
    @Test func theStatusOffersOnlyWhatATakeoverTakes() async throws {
        let device = await device()
        let entry = await device.createEntry { $0.setNote("one") }
        await device.sync()
        // Released for B and not decided there yet, as a takeover stopped by a crash leaves it.
        await device.engine.stop()
        let store = SyncStateStore(directory: device.root.appending(path: "Sync"))
        for state in await store.loadState().accounts {
            for var link in state.links.values where link.entryID == entry.id {
                await store.saveUnlinkedPDFs([entry.id: try #require(link.ownPDF)], releasedFor: [entry.id: "B"])
                link.unlink()
                await store.save(link, accountID: state.accountID)
            }
        }
        await device.transport.setStatus(.available(accountID: "C"))
        await device.restart()
        await device.sync()
        #expect(await device.engine.status.takeableEntryIDs == [entry.id])
        await device.edit { $0.notes = CompanionNotes(format: .rtf, pages: [Data("x".utf8)], separatePages: [200_000]) }
        await device.sync()
        let status = await device.engine.status
        #expect(status.otherAccountEntryIDs.contains(entry.id))
        #expect(!status.takeableEntryIDs.contains(entry.id))
        #expect(status.otherAccountQuestionCount == 0)
        #expect(await device.engine.takeOverOtherAccountEntries(into: "C"))
        await device.settle()
        await device.sync()
        #expect(await cloud.records(account: "C").isEmpty)
    }
}

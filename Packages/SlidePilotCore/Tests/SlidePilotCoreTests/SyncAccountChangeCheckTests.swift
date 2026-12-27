import Foundation
import Testing
@testable import SlidePilotCore

/// An independent check of the account change and the takeover of another account's entries
/// (SYNC-08, ADR 0025, "Account changes"). Every test drives the real engine and checks the
/// three rules after its steps: the entries on the device keep their bytes unless a merge the
/// rules allow happened, no record of any account is deleted or marked without the user asking,
/// and nothing goes up into an account the user did not agree to.
@Suite
struct SyncAccountChangeCheckTests {
    let cloud = FakeCloud()
    let clock = SyncTestClock()

    // MARK: - Helpers

    /// A device whose three decks synced in account A: the talk (a note and two strokes), a
    /// budget and one more.
    private func deviceWithThreeDecksInA() async -> SyncDevice {
        let device = await SyncDevice(cloud: cloud, clock: clock)
        device.pdfs[SyncDevice.pdfName] = MatchingPDF.original
        device.pdfs["Budget.pdf"] = MatchingPDF.budget
        await device.createEntry {
            $0.setNote("one")
            $0.editDrawing(page: 0, adding: [1, 2], removing: [])
        }
        await device.createEntry(named: "Budget.pdf") { $0.setNote("costs") }
        await device.createEntry(named: "Other.pdf") { $0.setNote("misc") }
        await device.sync()
        return device
    }

    /// A device whose talk synced in account A with a note and two strokes.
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

    /// Another device of `account` that opens the same talk and syncs.
    private func secondDevice(account: String, fingerprint: DeckFingerprint = MatchingPDF.original) async -> SyncDevice {
        let device = await SyncDevice(cloud: cloud, clock: clock, account: account)
        device.pdfs[SyncDevice.pdfName] = fingerprint
        await device.createEntry()
        await device.sync()
        return device
    }

    /// Another device that uploads a deck of its own into `account`.
    private func upload(_ fingerprint: DeckFingerprint, note: String, account: String) async {
        let other = await SyncDevice(cloud: cloud, clock: clock, account: account)
        other.pdfs[SyncDevice.pdfName] = fingerprint
        await other.createEntry { $0.setNote(note) }
        await other.sync()
    }

    private func take(_ device: SyncDevice, _ ids: Set<UUID>? = nil, into account: String) async -> Bool {
        let isTaken = await device.engine.takeOverOtherAccountEntries(ids, into: account)
        await device.settle()
        await device.sync()
        return isTaken
    }

    private func setNote(_ text: String, named name: String, on device: SyncDevice) async {
        guard var entry = await device.entry(named: name) else { return }
        entry.setNote(text)
        await device.companions.save(entry)
        await device.settle()
    }

    private func append(_ paragraph: String, on device: SyncDevice) async {
        let note = await device.entry()?.note() ?? ""
        await device.setNote(note.isEmpty ? paragraph : note + "|" + paragraph)
    }

    private func paragraphs(_ device: SyncDevice) async -> [String] {
        (await device.entry()?.note() ?? "").split(separator: "|").map(String.init)
    }

    private func id(_ device: SyncDevice, named name: String = SyncDevice.pdfName) async throws -> UUID {
        try #require(await device.entry(named: name)?.id)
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

    private func notes(inAccount account: String) async -> [String] {
        await cloud.decodedRecords(account: account).map { String(decoding: $0.content.notes[0]?.text ?? Data(), as: UTF8.self) }
    }

    private func strokeCounts(inAccount account: String) async -> [Int] {
        await cloud.decodedRecords(account: account).map { $0.content.drawings?[0]?.slideStrokes.count ?? 0 }
    }

    private func hasNoMarks(_ accounts: String...) async -> Bool {
        for account in accounts where !(await cloud.marks(account: account)).isEmpty { return false }
        return true
    }

    /// The state on disk as after a crash in the middle of a takeover into `account`: every link
    /// with an entry is stamped for `account` with its fingerprint kept, as the takeover writes
    /// first, then (if `isReleased`) released and saved, and the entry not decided. Stops the
    /// engine; `restart()` starts the next one from that state.
    private func releaseOnDiskAsACrashWould(_ device: SyncDevice, for account: String = "B", isReleased: Bool = true) async {
        await device.engine.stop()
        let store = SyncStateStore(directory: device.root.appending(path: "Sync"))
        var kept: [UUID: SyncPDF] = [:]
        var stamps: [UUID: String] = [:]
        let accounts = await store.loadState().accounts
        for state in accounts {
            for link in state.links.values {
                guard let id = link.entryID else { continue }
                if let own = link.ownPDF { kept[id] = own }
                stamps[id] = account
            }
        }
        await store.saveUnlinkedPDFs(kept, releasedFor: stamps)
        guard isReleased else { return }
        for state in accounts {
            for var link in state.links.values where link.entryID != nil {
                link.unlink()
                await store.save(link, accountID: state.accountID)
            }
        }
    }

    // MARK: - 1. The account changes and nothing is answered

    @Test func nothingReachesTheNewAccountBeforeAnAnswerAndNotNowHolds() async throws {
        let device = await deviceWithThreeDecksInA()
        let inA = await cloud.records(account: "A")
        #expect(inA.count == 3)

        await device.setStatus(.paused(.signedOut, accountID: nil))
        #expect(await device.engine.status.otherAccountQuestionCount == 0)
        await setNote("costs|signed out", named: "Budget.pdf", on: device)
        await device.sync()

        await device.setStatus(.available(accountID: "B"))
        #expect(await device.engine.status.otherAccountQuestionCount == 3)
        #expect(await device.engine.status.otherAccountEntryCount == 3)
        await device.sync()
        await device.setNote("one|edited under B")
        await device.sync()
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await cloud.records(account: "A") == inA)
        #expect(await device.transport.pending.isEmpty)

        await device.engine.declineOtherAccountEntries(in: "B")
        await device.restart()
        await device.fetch()
        #expect(await device.engine.status.otherAccountQuestionCount == 0)
        #expect(await device.engine.status.otherAccountEntryCount == 3)
        #expect(await device.engine.status.exceptions.count == 3)
        await setNote("misc|after Not Now", named: "Other.pdf", on: device)
        await device.sync()
        await device.restart()
        await device.sync()
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await cloud.records(account: "A") == inA)

        // Back in A the three edits go up there, and only there.
        await device.setStatus(.available(accountID: "A"))
        await device.sync()
        #expect(await cloud.records(account: "A").count == 3)
        #expect(await hasNoMarks("A", "B"))
        #expect(Set(await notes(inAccount: "A")) == ["one|edited under B", "costs|signed out", "misc|after Not Now"])
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await device.engine.status.exceptions.isEmpty)
        #expect(await device.engine.status.state == .upToDate)
        #expect(await device.entry()?.strokeNumbers() == [1, 2])
    }

    // MARK: - 2. Taking over

    @Test func aSubsetGoesIntoAnAccountThatHoldsTheSameFileAndAnUnrelatedOne() async throws {
        let device = await deviceWithThreeDecksInA()
        let inA = await cloud.records(account: "A")
        await upload(MatchingPDF.copy, note: "b", account: "B")
        let unrelated = await SyncDevice(cloud: cloud, clock: clock, account: "B")
        await unrelated.createEntry(named: "Unrelated.pdf") { $0.setNote("unrelated") }
        await unrelated.sync()
        let inBBefore = await cloud.records(account: "B")
        #expect(inBBefore.count == 2)

        await device.setStatus(.available(accountID: "B"))
        let before = try companionFiles(device)
        let talk = try await id(device)
        let budget = try await id(device, named: "Budget.pdf")
        let other = try await id(device, named: "Other.pdf")
        #expect(await take(device, [talk, budget], into: "B"))

        // The talk joined the record of its file, the budget is new, the unrelated one untouched.
        let inB = await cloud.records(account: "B")
        #expect(inB.count == 3)
        #expect(Set(await notes(inAccount: "B")) .isSuperset(of: ["costs", "unrelated"]))
        #expect(Set((await device.entry()?.note() ?? "").split(separator: "|")) == ["one", "b"])
        #expect(await device.entry()?.strokeNumbers() == [1, 2])
        #expect(await cloud.records(account: "A") == inA)
        #expect(await hasNoMarks("A", "B"))
        #expect(await device.engine.status.exceptions == [other: .otherAccount])
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
        // Only the talk's file changed: its merge. The other two keep their bytes.
        let after = try companionFiles(device)
        let changed = after.filter { before[$0.key] != $0.value }
        #expect(changed.count == 1)
        #expect(await device.entry(named: "Budget.pdf")?.note() == "costs")
        #expect(await device.entry(named: "Other.pdf")?.note() == "misc")

        // The one left behind still never reaches B.
        await setNote("misc|later", named: "Other.pdf", on: device)
        await device.sync()
        #expect(await cloud.records(account: "B").count == 3)
    }

    @Test func aRecompiledVersionInTheNewAccountAsksAndUploadsNothing() async throws {
        let device = await deviceSyncedInA()
        let inA = await cloud.records(account: "A")
        await upload(MatchingPDF.recompiled, note: "b", account: "B")
        let inB = await cloud.records(account: "B")
        await device.setStatus(.available(accountID: "B"))
        let before = try companionFiles(device)
        #expect(await take(device, into: "B"))
        let talk = try await id(device)
        #expect(await device.engine.status.exceptions == [talk: .waitingForAnswer])
        #expect(await device.engine.status.waitingEntryCount == 1)
        #expect(await cloud.records(account: "B") == inB)
        #expect(await cloud.records(account: "A") == inA)
        #expect(try companionFiles(device) == before)
        // Waiting survives a relaunch: still an exception, still nothing uploaded.
        await device.restart()
        await device.sync()
        #expect(await device.engine.status.exceptions == [talk: .waitingForAnswer])
        #expect(await cloud.records(account: "B") == inB)
    }

    // MARK: - 3. Back and forth

    @Test func severalRoundsBetweenTwoAccountsNeverDeleteMarkOrGrow() async throws {
        let main = await deviceSyncedInA()
        let secondA = await secondDevice(account: "A")
        #expect(await secondA.entry()?.note() == "one")
        var secondB: SyncDevice?
        var written: Set<String> = ["one"]

        for round in 1...4 {
            await main.setStatus(.available(accountID: "B"))
            #expect(await main.engine.status.otherAccountQuestionCount == 1)
            #expect(await take(main, into: "B"))
            if secondB == nil { secondB = await secondDevice(account: "B") }
            let other = try #require(secondB)
            await append("main-b\(round)", on: main)
            await main.sync()
            await other.sync()
            await append("second-b\(round)", on: other)
            await other.sync()
            await main.sync()
            written.formUnion(["main-b\(round)", "second-b\(round)"])
            #expect(await cloud.records(account: "A").count == 1)
            #expect(await cloud.records(account: "B").count == 1)
            #expect(await hasNoMarks("A", "B"))
            #expect(await main.engine.status.exceptions.isEmpty)
            #expect(await main.engine.status.state == .upToDate)

            await main.setStatus(.available(accountID: "A"))
            #expect(await main.engine.status.otherAccountQuestionCount == 1)
            #expect(await take(main, into: "A"))
            await append("main-a\(round)", on: main)
            await main.sync()
            await secondA.sync()
            await append("second-a\(round)", on: secondA)
            await secondA.sync()
            await main.sync()
            written.formUnion(["main-a\(round)", "second-a\(round)"])
            #expect(await cloud.records(account: "A").count == 1)
            #expect(await cloud.records(account: "B").count == 1)
            #expect(await hasNoMarks("A", "B"))
            #expect(await main.engine.status.exceptions.isEmpty)
            #expect(await main.engine.status.otherAccountEntryCount == 0)
            #expect(await main.engine.status.state == .upToDate)
            #expect(await main.transport.pending.isEmpty)
            #expect(await main.companions.entries().count == 1)
        }
        // Everything anyone wrote is there once; nothing stands twice.
        let final = await paragraphs(main)
        #expect(Set(final) == written)
        #expect(final.count == written.count)
        #expect(await main.entry()?.strokeNumbers() == [1, 2])
        #expect(await paragraphs(secondA).count == Set(await paragraphs(secondA)).count)
    }

    /// A takeover merges without a base, so text replaced while in the other account comes back
    /// next to its replacement when the entry returns. It must not grow with every round.
    @Test func replacedTextComesBackOnceAndDoesNotGrowPerRound() async throws {
        let main = await deviceSyncedInA()
        await main.setStatus(.available(accountID: "B"))
        #expect(await take(main, into: "B"))
        await main.setNote("uno")
        await main.sync()
        var lengths: [Int] = []
        for _ in 1...3 {
            await main.setStatus(.available(accountID: "A"))
            #expect(await take(main, into: "A"))
            await main.setStatus(.available(accountID: "B"))
            #expect(await take(main, into: "B"))
            lengths.append(await paragraphs(main).count)
        }
        #expect(Set(await paragraphs(main)) == ["uno", "one"])
        #expect(lengths == [2, 2, 2])
        #expect(await cloud.records(account: "A").count == 1)
        #expect(await cloud.records(account: "B").count == 1)
        #expect(await hasNoMarks("A", "B"))
    }

    /// The first upload to A was sent and never confirmed, then the entry is taken to B and
    /// back: A must end with the one record, linked again.
    @Test func aNeverConfirmedUploadIsFoundAgainAfterTheRoundTrip() async throws {
        let main = await SyncDevice(cloud: cloud, clock: clock)
        main.pdfs[SyncDevice.pdfName] = MatchingPDF.original
        await main.createEntry { $0.setNote("one") }
        await main.fetch()
        await main.send(dropsConfirmations: true)
        #expect(await cloud.records(account: "A").count == 1)

        await main.setStatus(.available(accountID: "B"))
        #expect(await take(main, into: "B"))
        await main.setStatus(.available(accountID: "A"))
        #expect(await take(main, into: "A"))
        let talk = try await id(main)
        #expect(await cloud.records(account: "A").count == 1)
        #expect(await main.engine.links().values.compactMap { $0 } == [talk])
        #expect(await main.engine.status.state == .upToDate)
        #expect(await hasNoMarks("A", "B"))
    }

    /// The first upload to A never reached the server (the payload was built, the send failed).
    /// After the round trip the entry's record in A should still get the name derived from the
    /// file, so another device of A that creates a record for the same file meets it.
    @Test func anUploadThatNeverLeftKeepsTheDerivedRecordNameAfterTheRoundTrip() async throws {
        let main = await SyncDevice(cloud: cloud, clock: clock)
        main.pdfs[SyncDevice.pdfName] = MatchingPDF.original
        await main.transport.setFailsSends(true)
        await main.createEntry { $0.setNote("one") }
        await main.sync()
        #expect(await cloud.records(account: "A").isEmpty)
        await main.transport.setFailsSends(false)

        await main.setStatus(.available(accountID: "B"))
        #expect(await take(main, into: "B"))
        await main.setStatus(.available(accountID: "A"))
        #expect(await take(main, into: "A"))
        let derived = try #require(SyncRecordName.derived(from: MatchingPDF.original))
        #expect(await cloud.records(account: "B").keys.sorted() == [derived])
        #expect(await cloud.records(account: "A").keys.sorted() == [derived])
        // No link without an entry and without a record is left behind in A's state.
        let talk = try await id(main)
        #expect(await main.engine.links() == [derived: talk])
    }

    // MARK: - 4. Late answers

    @Test func anAnswerAfterSigningOutChangesNothingAndTheQuestionComesAgain() async throws {
        let device = await deviceSyncedInA()
        await device.setStatus(.available(accountID: "B"))
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
        await device.setStatus(.paused(.signedOut, accountID: nil))
        #expect(await device.engine.takeOverOtherAccountEntries(into: "B") == false)
        await device.engine.declineOtherAccountEntries(in: "B")
        await device.settle()
        await device.setStatus(.available(accountID: "B"))
        await device.sync()
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
        #expect(await cloud.records(account: "B").isEmpty)

        // The answer given under B never applies to the old account A either.
        await device.setStatus(.available(accountID: "A"))
        #expect(await device.engine.takeOverOtherAccountEntries(into: "B") == false)
        await device.engine.declineOtherAccountEntries(in: "B")
        await device.setStatus(.available(accountID: "B"))
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
    }

    @Test func aTakeoverIsRefusedWhileAFetchRunsWhileOffAndRightAfterLaunch() async throws {
        let device = await deviceSyncedInA()
        let inA = await cloud.records(account: "A")
        await device.setStatus(.available(accountID: "B"))
        let before = try companionFiles(device)
        #expect(await device.engine.status.canTakeOver)

        // A fetch under way: its first batch arrived, its end not yet.
        let payload = try SyncSample.record(SyncedDeck(lastOpened: SyncSample.time(5)), fingerprint: MatchingPDF.budget).encoded()
        let arriving = SyncFetchedRecord(name: UUID().uuidString, payload: payload, changeTag: "t")
        await device.transport.deliver(.fetched(changed: [arriving], deleted: [], accountID: "B"))
        #expect(await device.engine.status.canTakeOver == false)
        #expect(await device.engine.status.otherAccountQuestionCount == 0)
        #expect(await device.engine.takeOverOtherAccountEntries(into: "B") == false)
        await device.transport.deliver(.fetchFinished(accountID: "B"))
        #expect(await device.engine.status.canTakeOver)

        // Sync off.
        await device.setEnabled(false)
        #expect(await device.engine.status.canTakeOver == false)
        #expect(await device.engine.takeOverOtherAccountEntries(into: "B") == false)
        await device.setEnabled(true)
        #expect(await device.engine.status.canTakeOver)

        // Right after launch, before the first fetch finished.
        await device.restart()
        #expect(await device.engine.status.canTakeOver == false)
        #expect(await device.engine.status.otherAccountQuestionCount == 0)
        #expect(await device.engine.takeOverOtherAccountEntries(into: "B") == false)
        await device.settle()
        await device.send()

        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await cloud.records(account: "A") == inA)
        #expect(try companionFiles(device) == before)
        let talk = try await id(device)
        #expect(await device.engine.status.takeableEntryIDs == [talk])
        await device.fetch()
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
    }

    // MARK: - 5. Deleting

    /// Under B the user deletes an entry that belongs to A. It is deleted on this device only:
    /// nothing goes to B, and no mark waits for A, whose devices keep their data (SET-07).
    @Test func deletingAnEntryOfAnotherAccountNeverTouchesTheCurrentOne() async throws {
        let main = await deviceSyncedInA()
        let secondA = await secondDevice(account: "A")
        let inA = await cloud.records(account: "A")
        await upload(MatchingPDF.copy, note: "b", account: "B")
        let inB = await cloud.records(account: "B")
        await main.setStatus(.available(accountID: "B"))

        await main.companions.delete(try await id(main))
        await main.settle()
        await main.sync()
        await main.restart()
        await main.sync()
        #expect(await cloud.records(account: "B") == inB)
        #expect(await cloud.records(account: "A") == inA)
        #expect(await main.transport.pending.isEmpty)
        #expect(await main.engine.status.otherAccountEntryCount == 0)

        // Back in A: no mark goes up; A's record and its other device stay as they were.
        await main.setStatus(.available(accountID: "A"))
        await main.sync()
        #expect(await hasNoMarks("A", "B"))
        #expect(await cloud.records(account: "A") == inA)
        await secondA.sync()
        #expect(await secondA.entry()?.note() == "one")
        #expect(await cloud.records(account: "B") == inB)
    }

    /// After a takeover the deletion goes to the current account only; the old account's record
    /// stays, without a mark, and its other devices keep their data.
    @Test func deletingAfterATakeoverMarksOnlyTheCurrentAccount() async throws {
        let main = await deviceSyncedInA()
        let secondA = await secondDevice(account: "A")
        let inA = await cloud.records(account: "A")
        await main.setStatus(.available(accountID: "B"))
        #expect(await take(main, into: "B"))
        let secondB = await secondDevice(account: "B")
        #expect(await secondB.entry()?.note() == "one")

        await main.companions.delete(try await id(main))
        await main.settle()
        await main.sync()
        #expect(await cloud.marks(account: "B").count == 1)
        #expect(await cloud.records(account: "A") == inA)
        await secondB.sync()
        #expect(await secondB.companions.entries().isEmpty)

        await main.setStatus(.available(accountID: "A"))
        await main.sync()
        await main.restart()
        await main.sync()
        #expect(await cloud.records(account: "A") == inA)
        #expect(await hasNoMarks("A"))
        #expect(await main.transport.pending.isEmpty)
        await secondA.sync()
        #expect(await secondA.entry()?.note() == "one")
    }

    // MARK: - 6. Save drawings, entries that cannot sync, later versions

    @Test func turningSaveDrawingsOffUnderAnotherAccountNeverRemovesDrawingsInICloud() async throws {
        let main = await deviceSyncedInA()
        let secondA = await secondDevice(account: "A")
        #expect(await secondA.entry()?.strokeNumbers() == [1, 2])
        await main.setStatus(.available(accountID: "B"))
        await main.setCarriesDrawings(false)
        await main.sync()
        #expect(await cloud.records(account: "B").isEmpty)

        // Back in A with Save drawings still off: A keeps its strokes.
        await main.setStatus(.available(accountID: "A"))
        await main.sync()
        #expect(await strokeCounts(inAccount: "A") == [2])
        await secondA.sync()
        #expect(await secondA.entry()?.strokeNumbers() == [1, 2])

        // Taken to B without drawings, turned on there, taken back: A's strokes return.
        await main.setStatus(.available(accountID: "B"))
        #expect(await take(main, into: "B"))
        #expect(await strokeCounts(inAccount: "B") == [0])
        #expect(await strokeCounts(inAccount: "A") == [2])
        await main.setCarriesDrawings(true)
        await main.sync()
        await main.setStatus(.available(accountID: "A"))
        #expect(await take(main, into: "A"))
        #expect(await main.entry()?.strokeNumbers() == [1, 2])
        #expect(await strokeCounts(inAccount: "A") == [2])
        #expect(await main.entry()?.note() == "one")
        #expect(await hasNoMarks("A", "B"))
    }

    @Test func aReadOnlyEntryStaysWithItsAccountAndKeepsItsBytes() async throws {
        let device = await deviceSyncedInA()
        let inA = await cloud.records(account: "A")
        // The entry's file as a later app version wrote it.
        await device.engine.stop()
        for (path, data) in try companionFiles(device) {
            guard var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["entry"] != nil else { continue }
            json["formatVersion"] = 99
            try JSONSerialization.data(withJSONObject: json).write(to: URL(filePath: path))
        }
        let before = try companionFiles(device)
        await device.restart()
        await device.setStatus(.available(accountID: "B"))
        let talk = try await id(device)
        #expect(await device.engine.status.otherAccountEntryCount == 1)
        #expect(await device.engine.status.takeableEntryIDs.isEmpty)
        #expect(await device.engine.status.otherAccountQuestionCount == 0)
        #expect(await take(device, [talk], into: "B"))
        #expect(await take(device, into: "B"))
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await cloud.records(account: "A") == inA)
        #expect(try companionFiles(device) == before)
        #expect(await device.engine.status.exceptions == [talk: .otherAccountCannotSync(.laterAppVersion)])
    }

    /// The old account's sync state was written by a later app version, so this version cannot
    /// read its links. Its entries were synced with that account: they must not go up into
    /// another account without the user's answer.
    @Test func entriesOfALaterVersionAccountAreNotUploadedIntoTheNewAccountUnasked() async throws {
        let device = await deviceSyncedInA()
        let syncFolder = device.root.appending(path: "Sync")
        let accountFolder = try #require(try FileManager.default.contentsOfDirectory(at: syncFolder, includingPropertiesForKeys: nil).first)
        try Data(#"{"formatVersion": 99, "accountID": "A"}"#.utf8).write(to: accountFolder.appending(path: "account.json"))
        await device.restart()

        await device.setStatus(.available(accountID: "B"))
        await device.sync()
        #expect(await cloud.records(account: "B").isEmpty)
    }

    // MARK: - 7. Three accounts and no account

    @Test func oneEntryTakenThroughThreeAccountsLeavesOneRecordInEach() async throws {
        let device = await deviceSyncedInA()
        let inA = await cloud.records(account: "A")
        let before = try companionFiles(device)
        await device.setStatus(.available(accountID: "B"))
        #expect(await take(device, into: "B"))
        let inB = await cloud.records(account: "B")
        await device.setStatus(.available(accountID: "C"))
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
        await device.sync()
        #expect(await cloud.records(account: "C").isEmpty)
        #expect(await take(device, into: "C"))
        // A new record each time: the entry itself never changed.
        #expect(try companionFiles(device) == before)
        #expect(await cloud.records(account: "A") == inA)
        #expect(await cloud.records(account: "B") == inB)
        #expect(await cloud.records(account: "C").count == 1)
        #expect(await hasNoMarks("A", "B", "C"))

        // No account for a while, with edits and a relaunch meanwhile.
        await device.setStatus(.paused(.signedOut, accountID: nil))
        await device.setNote("one|offline")
        await device.restart()
        await device.sync()
        await device.setNote("one|offline|more")
        #expect(await device.engine.status.otherAccountQuestionCount == 0)
        await device.setStatus(.available(accountID: "C"))
        await device.sync()
        #expect(await notes(inAccount: "C") == ["one|offline|more"])
        #expect(await cloud.records(account: "A") == inA)
        #expect(await cloud.records(account: "B") == inB)
        #expect(await device.engine.status.exceptions.isEmpty)
        #expect(await device.engine.status.state == .upToDate)

        // Back in A after all that: the entry is C's, A's record is the old one.
        await device.setStatus(.available(accountID: "A"))
        await device.sync()
        #expect(await cloud.records(account: "A") == inA)
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
        #expect(await take(device, into: "A"))
        #expect(await cloud.records(account: "A").count == 1)
        #expect(Set(await paragraphs(device)) == ["one", "offline", "more"])
        #expect(await hasNoMarks("A", "B", "C"))
    }

    /// The user agreed to B. The entry was released from A and waits for an answer about a
    /// record in B (no link anywhere). If the account then changes to C, the entry must not go
    /// up into C without a question.
    @Test func anEntryReleasedForOneAccountIsNotUploadedIntoAThirdUnasked() async throws {
        let device = await deviceSyncedInA()
        await upload(MatchingPDF.recompiled, note: "b", account: "B")
        await device.setStatus(.available(accountID: "B"))
        #expect(await take(device, into: "B"))
        let talk = try await id(device)
        #expect(await device.engine.status.exceptions == [talk: .waitingForAnswer])

        await device.setStatus(.available(accountID: "C"))
        await device.sync()
        #expect(await cloud.records(account: "C").isEmpty)
    }

    // MARK: - 8. A crash between the steps of a takeover

    @Test func afterACrashMidTakeoverTheEntryIsDecidedInTheSameAccount() async throws {
        let device = await deviceSyncedInA()
        let inA = await cloud.records(account: "A")
        await device.setStatus(.available(accountID: "B"))
        let before = try companionFiles(device)
        await releaseOnDiskAsACrashWould(device)
        await device.restart()
        // Before the first fetch the entry has no link and no record yet.
        #expect(await device.engine.status.state == .syncing)
        await device.sync()
        let talk = try await id(device)
        #expect(await device.engine.links().values.compactMap { $0 } == [talk])
        #expect(await cloud.records(account: "B").count == 1)
        #expect(await cloud.records(account: "A") == inA)
        #expect(try companionFiles(device) == before)
        #expect(await hasNoMarks("A", "B"))
        #expect(await device.engine.status.exceptions.isEmpty)
    }

    @Test func afterACrashMidTakeoverWithSyncOffOrSignedOutTheEntryWaitsAndIsDecidedLater() async throws {
        let device = await deviceSyncedInA()
        let inA = await cloud.records(account: "A")
        await device.setStatus(.available(accountID: "B"))
        await releaseOnDiskAsACrashWould(device)
        device.isEnabled = false
        await device.restart()
        await device.setNote("one|while off")
        await device.sync()
        #expect(await cloud.records(account: "B").isEmpty)
        await device.setStatus(.paused(.signedOut, accountID: nil))
        await device.setEnabled(true)
        await device.setNote("one|while off|signed out")
        await device.restart()
        await device.sync()
        #expect(await cloud.records(account: "B").isEmpty)

        await device.setStatus(.available(accountID: "B"))
        await device.sync()
        #expect(await notes(inAccount: "B") == ["one|while off|signed out"])
        #expect(await cloud.records(account: "A") == inA)
        #expect(await device.engine.status.exceptions.isEmpty)
    }

    /// The release for B went through before the crash: under A the entry is B's, exactly as after
    /// a finished takeover, so A asks and a takeover brings it back to its old record.
    @Test func afterACrashMidTakeoverBackInTheOldAccountTheEntryIsOfferedBack() async throws {
        let device = await deviceSyncedInA()
        let nameInA = try #require(await cloud.records(account: "A").keys.first)
        await device.setStatus(.available(accountID: "B"))
        let before = try companionFiles(device)
        await releaseOnDiskAsACrashWould(device)
        await device.transport.setStatus(.available(accountID: "A"))
        await device.restart()
        await device.sync()
        let talk = try await id(device)
        #expect(await device.engine.links().values.compactMap { $0 }.isEmpty)
        #expect(await device.engine.status.exceptions == [talk: .otherAccount])
        #expect(await device.engine.status.otherAccountQuestionCount == 1)
        #expect(try companionFiles(device) == before)
        #expect(await take(device, into: "A"))
        #expect(await device.engine.links() == [nameInA: talk])
        #expect(try companionFiles(device) == before)
        #expect(await cloud.records(account: "A").count == 1)
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await device.entry()?.note() == "one")
        #expect(await hasNoMarks("A"))
    }

    /// The crash left the entry released for B and undecided; the next launch runs under a
    /// third account. The user never agreed to C.
    @Test func afterACrashMidTakeoverAThirdAccountDoesNotGetTheEntryUnasked() async throws {
        let device = await deviceSyncedInA()
        await device.setStatus(.available(accountID: "B"))
        await releaseOnDiskAsACrashWould(device)
        await device.transport.setStatus(.available(accountID: "C"))
        await device.restart()
        await device.sync()
        #expect(await cloud.records(account: "C").isEmpty)
    }

    /// The crash came after the stamp for B and before the release: the old link wins. Under A
    /// the entry stays with its record, under B the takeover goes on, under C it is A's entry.
    @Test(arguments: ["A", "B", "C"])
    func afterACrashBetweenStampAndReleaseTheOldLinkWins(restartedUnder account: String) async throws {
        let device = await deviceSyncedInA()
        let nameInA = try #require(await cloud.records(account: "A").keys.first)
        let inA = await cloud.records(account: "A")
        await device.setStatus(.available(accountID: "B"))
        let before = try companionFiles(device)
        await releaseOnDiskAsACrashWould(device, for: "B", isReleased: false)
        await device.transport.setStatus(.available(accountID: account))
        await device.restart()
        await device.sync()
        let talk = try await id(device)
        #expect(try companionFiles(device) == before)
        #expect(await cloud.records(account: "A") == inA)
        #expect(await hasNoMarks("A", "B", "C"))
        switch account {
        case "A":
            #expect(await device.engine.links() == [nameInA: talk])
            #expect(await device.engine.status.exceptions.isEmpty)
            #expect(await cloud.records(account: "B").isEmpty)
            // The stale stamp is gone: B later asks like for any entry of A.
            await device.setStatus(.available(accountID: "B"))
            await device.sync()
            #expect(await cloud.records(account: "B").isEmpty)
            #expect(await device.engine.status.otherAccountQuestionCount == 1)
        case "B":
            #expect(await cloud.records(account: "B").count == 1)
            #expect(await device.engine.status.exceptions.isEmpty)
        default:
            #expect(await cloud.records(account: "C").isEmpty)
            #expect(await device.engine.status.exceptions == [talk: .otherAccount])
            #expect(await device.engine.status.otherAccountQuestionCount == 1)
        }
    }

    /// A later version stamped the entry, released for B, in a file this version cannot read: it
    /// must not go up into the current account, and the file must stay as it is.
    @Test(arguments: ["B", "C"])
    func stampsOfALaterVersionPauseSyncAndStayUntouched(restartedUnder account: String) async throws {
        let device = await deviceSyncedInA()
        await device.setStatus(.available(accountID: "B"))
        await releaseOnDiskAsACrashWould(device)
        let file = device.root.appending(path: "Sync").appending(path: "unlinked-pdfs.json")
        let later = Data(#"{"formatVersion": 99, "pdfs": {}}"#.utf8)
        try later.write(to: file)
        await device.transport.setStatus(.available(accountID: account))
        await device.restart()
        await device.sync()
        await device.setNote("one|later")
        await device.sync()
        #expect(await cloud.records(account: account).isEmpty)
        #expect(await device.engine.status.state == .paused(.needsNewerVersion))
        #expect(await device.engine.status.otherAccountQuestionCount == 0)
        #expect(try Data(contentsOf: file) == later)
    }

    /// A link file of a later version, in another account: its entry is not uploaded elsewhere.
    @Test func aLinkFileOfALaterVersionPausesSync() async throws {
        let device = await deviceSyncedInA()
        await device.engine.stop()
        let syncFolder = device.root.appending(path: "Sync")
        let accountFolder = try #require(try FileManager.default.contentsOfDirectory(at: syncFolder, includingPropertiesForKeys: nil).first { $0.hasDirectoryPath })
        let records = accountFolder.appending(path: "records")
        let link = try #require(try FileManager.default.contentsOfDirectory(at: records, includingPropertiesForKeys: nil).first)
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: link)) as? [String: Any])
        json["formatVersion"] = 99
        let later = try JSONSerialization.data(withJSONObject: json)
        try later.write(to: link)
        await device.restart()
        await device.setStatus(.available(accountID: "B"))
        await device.sync()
        #expect(await cloud.records(account: "B").isEmpty)
        #expect(await device.engine.status.state == .paused(.needsNewerVersion))
        #expect(try Data(contentsOf: link) == later)
    }
}
